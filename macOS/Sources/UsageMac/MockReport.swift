import CryptoKit
import Foundation

/// Minimal Agent Speed v1 wire types. The mock and the opt-in publisher share
/// serialization and signing, with independent device credentials and transports.
enum PreviewError: Error { case invalid, unexpectedFields, badSignature, replay }

private func json<T: Encodable>(_ value: T) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(value)
}

private extension Data {
    var url64: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    init(url64: String) throws {
        let standard = url64.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        guard let raw = Data(base64Encoded: standard + String(repeating: "=", count: (4 - standard.count % 4) % 4)),
              raw.url64 == url64 else { throw PreviewError.invalid }
        self = raw
    }
}

// The allowlist is structural. No general-purpose dictionaries from the
// collector, agent records, host strings or timestamps are serialized.
struct PreviewSample: Codable {
    struct Agents: Codable { let generating, tools, active: Int }
    struct Live: Codable {
        let outputTokS, totalTokS, estimatedShare: Double
        let agents: Agents
    }
    struct Peak: Codable { let outputTokS, totalTokS: Double }
    struct Delta: Codable {
        let requests, output, input, cachedInput, cacheWriteInput, reasoning, measuredOutput, measuredMs: Int
    }
    enum Activity: String, Codable { case active, idle, leaving }
    struct Frame: Codable {
        let activity: Activity
        let windowMs: Int
        let peak: Peak
        let delta: Delta
    }
    let live: Live
    let frame: Frame?
    let connected: Int // Local status only.

    static func decode(_ value: JSONValue) throws -> Self {
        // Optional model details are validated separately. Avoid serializing
        // the whole breakdown again just to decode the mandatory fields.
        let fields = ["live": value["live"], "frame": value["frame"], "connected": value["connected"]]
        return try JSONDecoder().decode(Self.self, from: JSONEncoder().encode(fields))
    }

    static let example = Self(
        live: Live(outputTokS: 122, totalTokS: 422, estimatedShare: 0,
                   agents: Agents(generating: 3, tools: 0, active: 3)),
        frame: Frame(activity: .active, windowMs: 5000, peak: Peak(outputTokS: 122, totalTokS: 422),
                     delta: Delta(requests: 3, output: 366, input: 900, cachedInput: 240,
                                  cacheWriteInput: 20, reasoning: 36, measuredOutput: 366, measuredMs: 9000)),
        connected: 3)
}

struct ReportClient: Codable, Equatable {
    let app, version, platform: String
    let osMajor: Int
    private static var appVersion: String {
        // XCTest's main bundle belongs to the test runner, not Usage.
        guard Bundle.main.bundleIdentifier == "com.tyreal.codex-usage.mac",
              let number = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              number.count <= 32,
              number.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil
        else { return "0.3.18" }
        return number
    }
    static let current = Self(app: "AgentSpeed", // Required by the v1 schema. The HTTP user agent identifies Usage.
                              version: appVersion,
                              platform: "macOS", osMajor: ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
}

struct DeviceRegistration: Codable {
    struct PublicKey: Codable { let kty, crv, x, y: String }
    let schema: Int
    let client: ReportClient
    let deviceId, username: String
    let publicKey: PublicKey
}

struct ReportDocument: Codable {
    struct Run: Codable { let id: String; let seq: Int }
    struct Title: Codable {
        let level: Int
        let metric: String
        let redline, heat: Double
        init(output: Double) {
            metric = "output"
            redline = SpeedScale.standard
            level = SpeedScale.tier(output, scale: redline).rawValue
            heat = (min(1, pow(max(0, output) / redline, 0.6)) * 1000).rounded() / 1000
        }
    }
    let schema: Int
    let client: ReportClient
    let deviceId, username, sentAt: String
    let run: Run
    let windowMs: Int
    let activity: PreviewSample.Activity
    let live: PreviewSample.Live
    let peak: PreviewSample.Peak
    let delta: PreviewSample.Delta
    let title: Title

    func validate() throws {
        let counts = [delta.requests, delta.output, delta.input, delta.cachedInput, delta.cacheWriteInput,
                      delta.reasoning, delta.measuredOutput, delta.measuredMs]
        let a = live.agents
        let speeds = [live.outputTokS, live.totalTokS, peak.outputTokS, peak.totalTokS]
        guard schema == 1, client == ReportClient.current,
              run.seq > 0, UUID(uuidString: run.id) != nil,
              (0...900_000).contains(windowMs), (0...1).contains(live.estimatedShare),
              speeds.allSatisfy({ (0...1e9).contains($0) && abs($0 * 10 - ($0 * 10).rounded()) < 1e-6 }),
              [a.active, a.generating, a.tools].allSatisfy({ (0...100_000).contains($0) }),
              a.generating + a.tools <= a.active, live.totalTokS >= live.outputTokS,
              peak.outputTokS >= live.outputTokS, peak.totalTokS >= live.totalTokS,
              peak.totalTokS >= peak.outputTokS,
              counts.allSatisfy({ (0...9_007_199_254_740_991).contains($0) }),
              delta.cachedInput + delta.cacheWriteInput <= delta.input,
              delta.measuredOutput <= delta.output, title.metric == "output", title.redline == SpeedScale.standard,
              (0...13).contains(title.level), title.heat == Title(output: live.outputTokS).heat
        else { throw PreviewError.invalid }
    }
}

struct ReportPacket {
    enum Route: String {
        case devices = "/api/agent-speed/v1/devices"
        case reports = "/api/agent-speed/v1/reports"
        case rename = "/api/agent-speed/v1/devices/"
        var method: String { self == .rename ? "PATCH" : "POST" }
        func path(device: String) -> String { self == .rename ? rawValue + device : rawValue }
    }
    let route: Route
    let headers: [String: String]
    let body: Data

    static func canonical(route: Route, headers: [String: String], body: Data) throws -> Data {
        guard let host = headers["Host"], let stamp = headers["X-AgentSpeed-Timestamp"],
              let nonce = headers["X-AgentSpeed-Nonce"], let device = headers["X-AgentSpeed-Device"] else {
            throw PreviewError.invalid
        }
        let hash = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
        return Data(["AGENTSPEED-V1",route.method,host,route.path(device: device),stamp,nonce,device,hash].joined(separator: "\n").utf8)
    }

    var headerText: String {
        (["\(route.method) \(route.path(device: headers["X-AgentSpeed-Device"] ?? "")) HTTP/1.1"] + headers.keys.sorted().map { "\($0): \(headers[$0]!)" }).joined(separator: "\r\n")
    }
    var wireText: String { headerText + "\r\n\r\n" + String(decoding: body, as: UTF8.self) }
    var formatted: String {
        guard let obj = try? JSONSerialization.jsonObject(with: body),
              let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes])
        else { return "" }
        return String(decoding: pretty, as: UTF8.self)
    }
}

/// Deliberately narrower than a public report receiver: only our own
/// canonical JSON, known headers and freshly generated identities are valid.
final class LocalReportReceiver {
    private let authority: String
    private var registered: (id: String, name: String, key: P256.Signing.PublicKey)?
    private var lastSequence = 0
    private var run: String?
    private(set) var registration: ReportPacket?
    private(set) var report: ReportPacket?

    init(port: UInt16 = 8765) { authority = "127.0.0.1:\(port)" }

    func receive(_ packet: ReportPacket, now: Date, preview: PreviewDetails = .init()) throws {
        let h = packet.headers
        let allowed = ["Host","Accept","Content-Type","Content-Length","User-Agent",
                       "X-AgentSpeed-Device","X-AgentSpeed-Timestamp","X-AgentSpeed-Nonce","X-AgentSpeed-Signature"]
        guard Set(h.keys) == Set(allowed) else { throw PreviewError.unexpectedFields }
        guard h["Host"] == authority, h["Accept"] == "application/json", h["Content-Type"] == "application/json",
              h["User-Agent"] == "AgentSpeed/\(ReportClient.current.version) (macOS)",
              packet.body.count <= 16384, h["Content-Length"] == String(packet.body.count),
              let device = h["X-AgentSpeed-Device"], UUID(uuidString: device) != nil,
              let stamp = Double(h["X-AgentSpeed-Timestamp"] ?? ""), abs(stamp - now.timeIntervalSince1970) <= 30,
              try Data(url64: h["X-AgentSpeed-Nonce"] ?? "").count == 16 else { throw PreviewError.invalid }
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: Data(url64: h["X-AgentSpeed-Signature"] ?? ""))
        let canonical = try ReportPacket.canonical(route: packet.route, headers: h, body: packet.body)
        switch packet.route {
        case .rename: throw PreviewError.invalid
        case .devices:
            let v = try JSONDecoder().decode(DeviceRegistration.self, from: packet.body)
            guard try json(v) == packet.body else { throw PreviewError.unexpectedFields }
            guard registered == nil, v.deviceId == device, v.schema == 1, v.client == .current,
                  v.username.range(of: #"^Guest-[0-9A-F]{10}$"#, options: .regularExpression) != nil,
                  v.publicKey.kty == "EC", v.publicKey.crv == "P-256" else { throw PreviewError.invalid }
            let coords = try Data(url64: v.publicKey.x) + Data(url64: v.publicKey.y)
            let key = try P256.Signing.PublicKey(x963Representation: Data([4]) + coords)
            guard key.isValidSignature(signature, for: canonical) else { throw PreviewError.badSignature }
            registered = (device, v.username, key)
            registration = packet
        case .reports:
            let v = try JSONDecoder().decode(ReportDocument.self, from: packet.body)
            guard try preview.bytes(for: v).data == packet.body else { throw PreviewError.unexpectedFields }
            try v.validate()
            let format = ISO8601DateFormatter()
            format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            guard let account = registered, device == account.id, device == v.deviceId,
                  v.username == account.name, let instant = format.date(from: v.sentAt),
                  abs(instant.timeIntervalSince1970 - stamp) < 1.001 else { throw PreviewError.invalid }
            guard account.key.isValidSignature(signature, for: canonical) else { throw PreviewError.badSignature }
            guard v.run.seq > lastSequence, run == nil || v.run.id == run else { throw PreviewError.replay }
            lastSequence = v.run.seq
            run = v.run.id
            report = packet
        }
    }
}

struct ReportSigner {
    let runID = UUID().uuidString.lowercased()
    let device: String
    let nickname: String
    let key: P256.Signing.PrivateKey
    let authority: String
    let userAgent: String

    func registration(now: Date) throws -> ReportPacket {
        let pub = key.publicKey.x963Representation
        let body = DeviceRegistration(schema: 1, client: .current, deviceId: device, username: nickname,
            publicKey: .init(kty: "EC", crv: "P-256", x: pub.subdata(in: 1..<33).url64, y: pub.suffix(32).url64))
        return try sign(body, route: .devices, now: now)
    }

    func rename(now: Date) throws -> ReportPacket {
        struct Rename: Encodable { let username: String }
        return try sign(Rename(username: nickname), route: .rename, now: now)
    }

    private func document(_ sample: PreviewSample, sequence: Int, now: Date) throws -> ReportDocument {
        guard let frame = sample.frame else { throw PreviewError.invalid }
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let body = ReportDocument(schema: 1, client: .current, deviceId: device, username: nickname,
                                  sentAt: format.string(from: now), run: .init(id: runID, seq: sequence),
                                  windowMs: frame.windowMs, activity: frame.activity, live: sample.live,
                                  peak: frame.peak, delta: frame.delta, title: .init(output: sample.live.outputTokS))
        try body.validate()
        return body
    }

    func report(_ sample: PreviewSample, sequence: Int, now: Date) throws -> ReportPacket {
        try sign(document(sample, sequence: sequence, now: now), route: .reports, now: now)
    }

    /// Always build optional sections from the consented projection. Never
    /// merge unfiltered collector JSON or a local preview packet into a report.
    @MainActor func publicReport(_ sample: PreviewSample, sequence: Int, now: Date,
                      selected: Set<PreviewField>, capabilities: ReportCapabilities,
                      raw: JSONValue, catalog: Set<String>, quotas: [JSONValue]?) throws
        -> (packet: ReportPacket, omitted: Set<PreviewField>) {
        guard authority == RadarServiceClient.authority else { throw PreviewError.invalid }
        let base = try document(sample, sequence: sequence, now: now)
        let allowed = selected.intersection(capabilities.supported)
        var fields = allowed
        if !fields.contains(.models) || raw["models"].items.count > capabilities.maxModels {
            PreviewField.select(.models, enabled: false, in: &fields)
        }
        let details = try PreviewDetails(raw, fields: fields, catalog: catalog, quotas: quotas)
        let result = try details.bytes(for: base, limit: capabilities.maxBytes)
        let omitted = allowed.subtracting(fields).union(result.omitted.intersection(allowed))
        return (try signBytes(result.data, route: .reports, now: now), omitted)
    }

    fileprivate func localPacket(_ sample: PreviewSample, sequence: Int, now: Date,
                                 preview: PreviewDetails) throws -> (ReportPacket, [String]) {
        guard authority.hasPrefix("127.0.0.1:") else { throw PreviewError.invalid }
        let result = try preview.bytes(for: document(sample, sequence: sequence, now: now))
        return (try signBytes(result.data, route: .reports, now: now), result.omitted.map(\.rawValue).sorted())
    }

    private func sign<T: Encodable>(_ body: T, route: ReportPacket.Route, now: Date) throws -> ReportPacket {
        try signBytes(json(body), route: route, now: now)
    }

    private func signBytes(_ bytes: Data, route: ReportPacket.Route, now: Date) throws -> ReportPacket {
        guard bytes.count <= 16384 else { throw PreviewError.invalid }
        var headers = ["Host": authority, "User-Agent": userAgent,
                       "Accept": "application/json", "Content-Type": "application/json", "Content-Length": String(bytes.count),
                       "X-AgentSpeed-Device": device, "X-AgentSpeed-Timestamp": String(Int(now.timeIntervalSince1970)),
                       "X-AgentSpeed-Nonce": Data((0..<16).map { _ in UInt8.random(in: 0...255) }).url64]
        let message = try ReportPacket.canonical(route: route, headers: headers, body: bytes)
        headers["X-AgentSpeed-Signature"] = try key.signature(for: message).rawRepresentation.url64
        return ReportPacket(route: route, headers: headers, body: bytes)
    }
}

private extension PreviewDetails {
    // Fit the same projection on both paths. Never split a window into
    // multiple reports or truncate a list of models to fit the byte limit.
    func bytes(for base: ReportDocument, limit: Int = 16_384) throws -> (data: Data, omitted: Set<PreviewField>) {
        let basic = try json(base)
        guard basic.count <= limit else { throw PreviewError.invalid }
        guard !sections.isEmpty else { return (basic, []) }
        var fields = try JSONDecoder().decode(JSONValue.self, from: basic).object
        fields.merge(sections) { existing, _ in existing }
        var bytes = try json(JSONValue.object(fields))
        var omitted = Set<PreviewField>()
        if bytes.count > limit, fields.removeValue(forKey: "quotas") != nil {
            omitted.insert(.quotas)
            bytes = try json(JSONValue.object(fields))
        }
        if bytes.count > limit, let models = fields["models"]?.items {
            fields["models"] = .array(models.map { model in
                var row = model.object
                if row.removeValue(forKey: "harnessRequests") != nil { omitted.insert(.harness) }
                if let modes = row.removeValue(forKey: "modeUsage") {
                    for mode in modes.items {
                        omitted.insert(mode["kind"].text == "effort" ? .effort : .acceleration)
                    }
                }
                return .object(row)
            })
            bytes = try json(JSONValue.object(fields))
        }
        for (key, field) in [("models", PreviewField.models), ("sources", .sources),
                             ("perfScore", .performance), ("cost", .cost)] where bytes.count > limit {
            if fields.removeValue(forKey: key) != nil {
                omitted.insert(field)
                bytes = try json(JSONValue.object(fields))
            }
        }
        if let models = fields["models"]?.items {
            try Self.checkTotals(models, base: base, cost: fields["cost"])
        }
        guard bytes.count <= limit else { throw PreviewError.invalid }
        return (bytes, omitted)
    }

    private static func checkTotals(_ models: [JSONValue], base: ReportDocument, cost: JSONValue?) throws {
        let delta = base.delta
        var expected = ["requests": delta.requests, "output": delta.output, "measuredMs": delta.measuredMs,
                        "measuredOutput": delta.measuredOutput, "generating": base.live.agents.generating]
        if let cost {
            guard case .integer(let amount) = cost["deltaMicroUsd"] else { throw PreviewError.invalid }
            expected["deltaMicroUsd"] = amount
        }
        for (field, total) in expected {
            // At most 16 nonnegative, previously range-checked v1 integers.
            var sum = 0
            for model in models {
                guard case .integer(let value) = model[field] else { throw PreviewError.invalid }
                sum += value
            }
            guard sum == total else { throw PreviewError.invalid }
        }
    }
}

final class MockSession {
    let receiver: LocalReportReceiver
    private let signer: ReportSigner
    var runID: String { signer.runID }
    var nickname: String { signer.nickname }
    private(set) var count = 0
    private(set) var omitted: [String] = []
    // These are unrelated to real accounts, the public device ID or Keychain.
    let quotaTags = Dictionary(uniqueKeysWithValues: ["codex", "claudeCode"].map {
        ($0, String(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(16)))
    })

    init(port: UInt16 = 8765, now: Date = .now) throws {
        signer = ReportSigner(device: UUID().uuidString.lowercased(),
                              nickname: "Guest-" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10),
                              key: P256.Signing.PrivateKey(), authority: "127.0.0.1:\(port)",
                              userAgent: "AgentSpeed/\(ReportClient.current.version) (macOS)")
        receiver = LocalReportReceiver(port: port)
        try receiver.receive(signer.registration(now: now), now: now)
    }

    func accept(_ sample: PreviewSample, now: Date = .now, details: PreviewDetails = .init()) throws {
        guard sample.frame != nil else { return }
        let (packet, dropped) = try signer.localPacket(sample, sequence: count + 1, now: now, preview: details)
        try receiver.receive(packet, now: now, preview: details)
        omitted = dropped
        count += 1
    }

    func example(fields: Set<PreviewField>, now: Date = .now) throws {
        try accept(.example, now: now, details: PreviewDetails.sample(fields, tags: quotaTags))
    }
}
