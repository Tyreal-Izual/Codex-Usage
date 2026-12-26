import Foundation
import CryptoKit
import Observation

/// A public identity survives restarts. Consent, the run, in-flight work,
/// and packet snapshots have deliberately no persistence path.
@MainActor @Observable
final class ReportUploader {
    typealias KeyLoader = (String, Bool) async throws -> P256.Signing.PrivateKey
    private enum Preference {
        static let device = "radar.v1.deviceId"
        static let name = "radar.v1.nickname"
        static let keyed = "radar.v1.keyedDevice"
    }
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let demo: Bool
    @ObservationIgnored private let keyLoader: KeyLoader
    @ObservationIgnored private let makeTransport: @MainActor () -> any ReportingTransport
    @ObservationIgnored private var service: RadarServiceClient?
    @ObservationIgnored private var signer: ReportSigner?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var pending: (sample: PreviewSample, captured: Date)?
    @ObservationIgnored private var cycle = UUID()
    @ObservationIgnored var demandChanged: ((String?) -> Void)?
    let deviceID: String
    private(set) var nickname: String
    private(set) var enabled = false
    private(set) var runID: String?
    private(set) var failure: ReportingFailure?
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
         makeTransport: @escaping @MainActor () -> any ReportingTransport = { RadarHTTPS() }) {
        self.defaults = defaults
        self.demo = demo
        self.keyLoader = keyLoader
        self.makeTransport = makeTransport
        let saved = demo ? nil : defaults.string(forKey: Preference.device)
        deviceID = (saved.flatMap(UUID.init(uuidString:)) ?? UUID()).uuidString.lowercased()
        nickname = (demo ? nil : defaults.string(forKey: Preference.name).flatMap(ReportIdentity.normalized))
            ?? ReportIdentity.guest()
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
        failure = nil
        cycle = UUID()
        let token = cycle
        let client = RadarServiceClient(transport: makeTransport())
        service = client
        task = Task { [weak self] in
            guard let self, self.cycle == token else { return }
            do {
                try await client.confirmService()
                guard cycle == token else { return }
                let key = try await keyLoader(deviceID, defaults.string(forKey: Preference.keyed) == deviceID)
                guard cycle == token else { return }
                defaults.set(deviceID, forKey: Preference.keyed)
                let identity = ReportSigner(device: deviceID, nickname: nickname, key: key,
                                            authority: RadarServiceClient.authority, userAgent: RadarServiceClient.agent)
                let packet = try identity.registration(now: .now)
                let result = try await client.send(packet)
                guard cycle == token else { return }
                if result["username"].text != nickname {
                    guard result["status"].text == "exists" else { throw ReportingFailure.invalidName }
                    let changed = try await client.send(identity.rename(now: .now))
                    guard cycle == token else { return }
                    guard changed["username"].text == nickname else { throw ReportingFailure.invalidName }
                }
                registration = packet
                signer = identity
                schedule = client.schedule
                runID = identity.runID
                task = nil
                demandChanged?(nil)
            } catch {
                if cycle == token { stop(error: error as? ReportingFailure ?? .connection) }
            }
        }
    }

    func consume(_ value: JSONValue) {
        guard !demo, enabled, signer != nil, service != nil else { return }
        do {
            let sample = try JSONDecoder().decode(PreviewSample.self, from: JSONEncoder().encode(value))
            speed = sample.live.outputTokS
            connected = sample.connected
            guard sample.frame != nil else { return }
            // One unsent window at most. A sent window is never replayed.
            if pending != nil { discarded += 1 }
            pending = (sample, .now)
            deliverPending()
        } catch {
            stop(error: .rejected)
        }
    }

    private func deliverPending() {
        guard enabled, task == nil, let signer, let client = service, let next = pending else { return }
        pending = nil
        let age = -next.captured.timeIntervalSinceNow
        guard age >= 0, age <= schedule.maxAge else { discarded += 1; return }
        let sample = next.sample
        do {
            let packet = try signer.report(sample, sequence: count + 1, now: .now)
            let token = cycle
            task = Task { [weak self] in
                guard let self, self.cycle == token else { return }
                do {
                    _ = try await client.send(packet)
                    guard cycle == token else { return }
                    latest = packet
                    count += 1
                    lastAccepted = .now
                    schedule = client.schedule
                    task = nil
                    deliverPending()
                } catch {
                    if cycle == token { stop(error: error as? ReportingFailure ?? .connection) }
                }
            }
        } catch {
            stop(error: .rejected)
        }
    }

    func stop(error: ReportingFailure? = nil) {
        let wasActive = enabled
        let previous = runID
        cycle = UUID()
        enabled = false
        runID = nil
        task?.cancel()
        task = nil
        pending = nil
        service?.cancel()
        service = nil
        signer = nil
        registration = nil
        latest = nil
        speed = nil
        lastAccepted = nil
        count = 0
        discarded = 0
        connected = 0
        failure = error
        if wasActive { demandChanged?(previous) }
    }
}
