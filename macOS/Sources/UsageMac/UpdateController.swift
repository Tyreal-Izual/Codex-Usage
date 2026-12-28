import Foundation
import Observation

@MainActor @Observable
final class UpdateController {
    private enum Key {
        static let automatic = "updates.automatic"
        static let checked = "updates.lastChecked"
        static let skipped = "updates.skippedVersion"
        static let pending = "updates.restartVersion"
        static let offer = "updates.release"
    }

    nonisolated static let interval: TimeInterval = 6 * 3600
    static var installedBundle: URL? {
        #if USAGE_PACKAGED_RELEASE && arch(arm64)
        guard Bundle.main.bundleIdentifier == UpdateBundle.identifier else { return nil }
        return Bundle.main.bundleURL
        #else
        return nil
        #endif
    }
    private let defaults: UserDefaults
    private let source: any UpdateSource
    let current: String?
    private let target: URL?
    let demo: Bool

    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var backgroundCheck = false
    @ObservationIgnored private var revision = UUID()
    @ObservationIgnored var onRestart: (() -> Void)?

    private(set) var checking = false
    private(set) var stage: UpdateStage?
    private(set) var release: UpdateRelease?
    private(set) var failure: UpdateFailure?
    private(set) var lastChecked: Date?
    private(set) var skipped: String?
    private(set) var justUpdated = false
    var openAbout = false
    var busy: Bool { checking || stage != nil }
    var canCheck: Bool { !demo && current != nil }
    var supportsInstall: Bool { canCheck && target != nil }
    var canInstall: Bool { canCheck && target != nil && release != nil && !busy }

    var automatic: Bool {
        didSet {
            guard !demo, oldValue != automatic else { return }
            defaults.set(automatic, forKey: Key.automatic)
            if !automatic && backgroundCheck { cancel() }
            schedule()
        }
    }

    init(defaults: UserDefaults, demo: Bool, source: any UpdateSource = GitHubUpdates(),
         current: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
         target: URL? = nil) {
        self.defaults = defaults
        self.demo = demo
        self.source = source
        self.current = current.flatMap { AppVersion($0) == nil ? nil : $0 }
        self.target = target
        self.automatic = !demo && target != nil &&
            (defaults.object(forKey: Key.automatic) as? Bool ?? DefaultSettings.automaticUpdates)
        guard !demo, let current = self.current else { return }
        if let date = defaults.object(forKey: Key.checked) as? Date, date <= .now {
            lastChecked = date
        }
        if let saved = defaults.data(forKey: Key.offer),
           let known = try? UpdateRelease.newer(in: saved, than: current) {
            if defaults.string(forKey: Key.skipped) == known.version { skipped = known.version }
            else { release = known }
        }
    }

    func start() {
        guard !started, !demo, target != nil else { return }
        started = true
        if let version = defaults.string(forKey: Key.pending) {
            defaults.removeObject(forKey: Key.pending)
            if version == current { justUpdated = true } else { failure = .restart }
        }
        schedule()
    }

    func stop() {
        started = false
        timer?.cancel()
        timer = nil
        revision = UUID()
        operation?.cancel()
        operation = nil
        backgroundCheck = false
        checking = false
        stage = nil
    }

    nonisolated static func nextDelay(lastCheck: Date?, now: Date) -> TimeInterval {
        guard let lastCheck, lastCheck <= now else { return 30 }
        return max(30, interval - now.timeIntervalSince(lastCheck))
    }

    private func schedule(retry: Bool = false) {
        timer?.cancel()
        guard started, automatic, canCheck, target != nil else { return }
        let delay = retry ? Self.interval : Self.nextDelay(lastCheck: lastChecked, now: .now)
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, self.automatic, self.started else { return }
            if self.busy { self.schedule(retry: true) }
            else { self.check(manual: false) }
        }
    }

    func check(manual: Bool = true) {
        guard canCheck, let current, !busy, manual || automatic else { return }
        let token = UUID()
        revision = token
        checking = true
        backgroundCheck = !manual
        if manual { failure = nil; justUpdated = false }
        operation = Task { [weak self, source] in
            do {
                try Task.checkCancellation()
                let data = try await source.latest()
                let new = try UpdateRelease.newer(in: data, than: current)
                guard let self, self.revision == token, !Task.isCancelled else { return }
                self.lastChecked = .now
                self.defaults.set(self.lastChecked, forKey: Key.checked)
                self.defaults.set(new?.cache, forKey: Key.offer)
                if self.skipped != new?.version {
                    self.skipped = nil
                    self.defaults.removeObject(forKey: Key.skipped)
                }
                self.release = manual || new?.version != self.skipped ? new : nil
                self.failure = nil
                self.finish()
            } catch {
                guard let self, self.revision == token else { return }
                if manual { self.failure = error as? UpdateFailure ?? .network }
                self.finish(retry: true)
            }
        }
    }

    func skip() {
        guard let release, !busy else { return }
        skipped = release.version
        defaults.set(skipped, forKey: Key.skipped)
        self.release = nil
        failure = nil
    }

    func cancel() {
        guard checking || cancellable else { return }
        revision = UUID()
        operation?.cancel()
        finish()
    }

    var cancellable: Bool {
        switch stage {
        case .downloading, .verifying: true
        default: false
        }
    }

    private func finish(retry: Bool = false) {
        operation = nil
        checking = false
        backgroundCheck = false
        stage = nil
        schedule(retry: retry)
    }

    private func progress(_ next: UpdateStage, token: UUID) {
        guard token == revision, cancellable else { return }
        if case .downloading(let value) = next {
            guard case .downloading(let previous) = stage, value >= previous else { return }
        }
        stage = next
    }

    func install() {
        guard canInstall, let release, let current, let target, onRestart != nil else { return }
        let token = UUID()
        revision = token
        stage = .downloading(0)
        failure = nil
        timer?.cancel()
        let installer = UpdateInstaller(target: target, current: current, source: source)
        operation = Task { [weak self] in
            do {
                let bundle = try await installer.prepare(release) { [weak self] status in
                    Task { @MainActor [weak self] in self?.progress(status, token: token) }
                }
                guard let self, self.revision == token, !Task.isCancelled, let restart = self.onRestart else {
                    bundle.clean()
                    return
                }
                self.stage = .installing
                do { try UpdateInstaller.handoff(bundle, current: current, release: release) }
                catch { bundle.clean(); throw error }
                self.defaults.set(release.version, forKey: Key.pending)
                self.stage = .restarting
                restart()
            } catch {
                guard let self, self.revision == token else { return }
                self.failure = error as? UpdateFailure ?? (error is URLError ? .network : .install)
                self.finish(retry: true)
            }
        }
    }
}
