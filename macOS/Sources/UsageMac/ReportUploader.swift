import Foundation
import CryptoKit
import Observation

/// A public identity survives restarts. Consent, the run, in-flight work,
/// and packet snapshots have deliberately no persistence path.
@MainActor @Observable
final class ReportUploader {
    typealias KeyLoader = (String, Bool) async throws -> P256.Signing.PrivateKey
    typealias RetryWait = @MainActor (Int) async throws -> Void
    enum Stage {
        case collector, discovery, key, registration, rename, reporting

        func title(_ l: Language) -> String {
            switch self {
            case .collector: l.text("Collector", "本机采集")
            case .discovery: l.text("Service check", "服务检查")
            case .key: l.text("Keychain", "钥匙串")
            case .registration: l.text("Registration", "设备注册")
            case .rename: l.text("Nickname sync", "昵称同步")
            case .reporting: l.text("Report", "用量上报")
            }
        }
    }
    private enum Preference {
        static let device = "radar.v1.deviceId"
        static let name = "radar.v1.nickname"
        static let keyed = "radar.v1.keyedDevice"
        static let fields = "radar.v1.optionalFields"
        static let quotaInstall = "radar.v1.quotaInstall"
    }
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let demo: Bool
    @ObservationIgnored private let keyLoader: KeyLoader
    @ObservationIgnored private let retryWait: RetryWait
    @ObservationIgnored private let makeTransport: @MainActor () -> any ReportingTransport
    @ObservationIgnored private var service: RadarServiceClient?
    @ObservationIgnored private var signer: ReportSigner?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var pending: (sample: PreviewSample, captured: Date, details: JSONValue)?
    @ObservationIgnored private weak var monitor: LocalMonitor?
    @ObservationIgnored private var quotaBook = QuotaBook()
    @ObservationIgnored private var quotaTask: Task<Void, Never>?
    @ObservationIgnored private var nextQuotaRead = ContinuousClock.now
    @ObservationIgnored private var quotaCadence = ReportQuotaCadence()
    @ObservationIgnored private var cycle = UUID()
    @ObservationIgnored private var sequence = 0
    @ObservationIgnored var demandChanged: ((String?) -> Void)?
    @ObservationIgnored var prepareCollector: (@MainActor () async throws -> Void)?
    let deviceID: String
    private(set) var nickname: String
    private(set) var enabled = false
    private(set) var fields: Set<PreviewField> = []
    private(set) var activeFields: Set<PreviewField> = []
    private(set) var omitted: Set<PreviewField> = []
    private(set) var runID: String?
    private(set) var failure: ReportingFailure?
    private(set) var stage: Stage = .discovery
    private(set) var retryAt: Date?
    private(set) var retryAttempt = 0
    private(set) var schedule = ReportSchedule()
    private(set) var registration: ReportPacket?
    private(set) var latest: ReportPacket?
    private(set) var connected = 0
    private(set) var speed: Double?
    private(set) var count = 0
    private(set) var discarded = 0
    private(set) var lastAccepted: Date?

    init(defaults: UserDefaults, demo: Bool,
         keyLoader: @escaping KeyLoader = ReportIdentity.signingKey,
         retryWait: @escaping RetryWait = { try await Task.sleep(for: .seconds($0)) },
         makeTransport: @escaping @MainActor () -> any ReportingTransport = { RadarHTTPS() }) {
        self.defaults = defaults
        self.demo = demo
        self.keyLoader = keyLoader
        self.retryWait = retryWait
        self.makeTransport = makeTransport
        let saved = demo ? nil : defaults.string(forKey: Preference.device)
        deviceID = (saved.flatMap(UUID.init(uuidString:)) ?? UUID()).uuidString.lowercased()
        nickname = (demo ? nil : defaults.string(forKey: Preference.name).flatMap(ReportIdentity.normalized))
            ?? ReportIdentity.guest()
        if !demo {
            fields = Set((defaults.stringArray(forKey: Preference.fields) ?? []).compactMap(PreviewField.init(rawValue:)))
            if !fields.contains(.models) { fields = fields.filter { !$0.needsModels } }
        }
    }

    func select(_ field: PreviewField, enabled value: Bool) {
        guard !enabled, !demo else { return }
        PreviewField.select(field, enabled: value, in: &fields)
        defaults.set(fields.map(\.rawValue).sorted(), forKey: Preference.fields)
    }

    func refreshQuotasIfNeeded(_ monitor: LocalMonitor) {
        guard enabled, runID != nil, activeFields.contains(.quotas), !monitor.model.demo,
              quotaTask == nil, ContinuousClock.now >= nextQuotaRead else { return }
        nextQuotaRead = ContinuousClock.now.advanced(by: .seconds(15))
        let book = quotaBook
        let install: String
        if let saved = defaults.string(forKey: Preference.quotaInstall) {
            install = saved
        } else {
            install = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
            defaults.set(install, forKey: Preference.quotaInstall)
        }
        quotaTask = Task { [weak self, weak monitor] in
            guard let monitor, !Task.isCancelled else { return }
            await book.refresh(monitor, preview: true, reportInstall: install)
            if !Task.isCancelled { self?.quotaTask = nil }
        }
    }

    private func quotaEntries(at now: Date) -> [JSONValue] {
        guard activeFields.contains(.quotas), let monitor, !quotaBook.failed else { return [] }
        return monitor.quotaWindows.compactMap { window in
            let entry = quotaBook.entry(window, now: now)
            let source = window.source == "codex" ? "codex" : "claudeCode"
            guard !entry["reportTag"].text.isEmpty else { return nil }
            return PreviewDetails.quota(window, entry: entry, tags: [source: entry["reportTag"].text], now: now)
        }
    }

    func saveProfile() {
        guard !demo else { return }
        defaults.set(deviceID, forKey: Preference.device)
        defaults.set(nickname, forKey: Preference.name)
    }

    @discardableResult
    func edit(_ value: String) -> Bool {
        guard !enabled, let name = ReportIdentity.normalized(value) else { return false }
        nickname = name
        failure = nil
        saveProfile()
        return true
    }

    /// Called only by the affirmative button on the public sharing confirmation.
    func startConfirmed() {
        guard !demo, !enabled, ReportIdentity.normalized(nickname) == nickname else { return }
        saveProfile()
        enabled = true
        connect()
    }

    /// Consent outlives a connection, but neither a signer nor a collection
    /// window can cross a disconnect. A new signer starts a new run at seq 1.
    private func connect() {
        guard enabled else { return }
        let token = cycle
        retryAt = nil
        failure = nil
        stage = .collector
        task = Task { [weak self] in
            guard let self, enabled, cycle == token, !Task.isCancelled else { return }
            do {
                try await prepareCollector?()
                guard cycle == token, !Task.isCancelled else { return }
                stage = .discovery
                let client = RadarServiceClient(transport: makeTransport())
                service = client
                try await client.confirmService()
                guard cycle == token else { return }
                stage = .key
                let key = try await keyLoader(deviceID, defaults.string(forKey: Preference.keyed) == deviceID)
                guard cycle == token else { return }
                defaults.set(deviceID, forKey: Preference.keyed)
                let identity = ReportSigner(device: deviceID, nickname: nickname, key: key,
                                            authority: RadarServiceClient.authority, userAgent: RadarServiceClient.agent)
                stage = .registration
                let packet = try identity.registration(now: .now)
                let result = try await client.send(packet)
                guard cycle == token else { return }
                if result["username"].text != nickname {
                    guard result["status"].text == "exists" else { throw ReportingFailure.invalidName }
                    stage = .rename
                    let changed = try await client.send(identity.rename(now: .now))
                    guard cycle == token else { return }
                    guard changed["username"].text == nickname else { throw ReportingFailure.invalidName }
                }
                registration = packet
                signer = identity
                schedule = client.schedule
                activeFields = fields.intersection(client.capabilities.supported)
                stage = .reporting
                runID = identity.runID
                task = nil
                demandChanged?(nil)
            } catch {
                guard cycle == token else { return }
                if stage == .collector { interrupt(error as? ReportingFailure ?? .collector(error, connected: true)) }
                else if stage == .key { interrupt(error as? ReportingFailure ?? .keychain) }
                else if error is CryptoKitError { interrupt(.signing) }
                else { interrupt(.network(error)) }
            }
        }
    }

    func collectionFailed(_ error: Error, connected: Bool) {
        guard enabled, runID != nil else { return }
        stage = .collector
        interrupt(.collector(error, connected: connected))
    }

    func consume(_ value: JSONValue, monitor: LocalMonitor? = nil) {
        guard !demo, enabled, signer != nil, service != nil else { return }
        self.monitor = monitor
        do {
            let sample = try JSONDecoder().decode(PreviewSample.self, from: JSONEncoder().encode(value))
            speed = sample.live.outputTokS
            connected = sample.connected
            guard sample.frame != nil else { return }
            // One unsent window at most. A sent window is never replayed.
            if pending != nil { discarded += 1 }
            pending = (sample, .now, activeFields.isEmpty ? .null : value["previewDetails"])
            deliverPending()
        } catch {
            stage = .collector
            interrupt(.invalidSample)
        }
    }

    private func deliverPending() {
        guard enabled, task == nil, let signer, let client = service, let next = pending else { return }
        pending = nil
        let age = -next.captured.timeIntervalSinceNow
        guard age >= 0, age <= schedule.maxAge else { discarded += 1; return }
        let sample = next.sample
        do {
            let now = Date.now
            let entries = quotaEntries(at: now)
            let quotas = activeFields.contains(.quotas)
                ? quotaCadence.due(entries, now: now, leaving: sample.frame?.activity == .leaving) : nil
            let catalog = activeFields.contains(.models)
                ? Set(monitor?.prices.catalog["models"].items.map { $0["id"].text } ?? []) : []
            let (packet, dropped) = try signer.publicReport(sample, sequence: sequence + 1, now: now,
                selected: activeFields, capabilities: client.capabilities, raw: next.details,
                catalog: catalog, quotas: quotas)
            let token = cycle
            task = Task { [weak self] in
                guard let self, enabled, cycle == token, !Task.isCancelled else { return }
                do {
                    _ = try await client.send(packet)
                    guard cycle == token else { return }
                    latest = packet
                    omitted = dropped
                    if let quotas, !dropped.contains(.quotas) { quotaCadence.sent(quotas, now: now) }
                    sequence += 1
                    count += 1
                    retryAttempt = 0
                    lastAccepted = .now
                    schedule = client.schedule
                    task = nil
                    deliverPending()
                } catch {
                    if cycle == token { interrupt(.network(error)) }
                }
            }
        } catch {
            interrupt(error is CryptoKitError ? .signing : .invalidSample)
        }
    }

    private func disconnect() {
        let previous = runID
        cycle = UUID()
        runID = nil
        sequence = 0
        task?.cancel()
        task = nil
        if pending != nil { discarded += 1 }
        pending = nil
        activeFields = []
        omitted = []
        monitor = nil
        quotaTask?.cancel()
        quotaTask = nil
        nextQuotaRead = .now
        quotaBook = QuotaBook()
        quotaCadence = ReportQuotaCadence()
        service?.cancel()
        service = nil
        signer = nil
        registration = nil
        latest = nil
        speed = nil
        lastAccepted = nil
        connected = 0
        retryAt = nil
        if let previous { demandChanged?(previous) }
    }

    private func interrupt(_ reason: ReportingFailure) {
        guard enabled else { return }
        guard let delay = reason.retryDelay(attempt: retryAttempt + 1, retryAfter: service?.retryAfter) else {
            stop()
            failure = reason
            return
        }
        disconnect()
        failure = reason
        retryAttempt += 1
        retryAt = Date.now.addingTimeInterval(Double(delay))
        let token = cycle
        task = Task { [weak self, retryWait] in
            do { try await retryWait(delay) } catch { return }
            guard let self, cycle == token, enabled, !Task.isCancelled else { return }
            connect()
        }
    }

    func stop() {
        enabled = false
        disconnect()
        retryAttempt = 0
        count = 0
        discarded = 0
        failure = nil
    }
}
