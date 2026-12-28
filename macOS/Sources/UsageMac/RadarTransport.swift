import Foundation
import CryptoKit
import Security

enum ReportingFailure: Error, Equatable {
    case unknownDevice, nicknameMismatch
    case keychain, nameTaken, invalidName, identity, service, signature, clock, rejected, invalidSample, signing
    case offline, timeout, dns, unreachable, connection, tls, rateLimited, http(Int), expired, runConflict
    case collectorDisconnected, collectorBusy, collectorTimeout, collectorRead
    case handshake, keychainLocked

    static func network(_ error: Error) -> Self {
        if let failure = error as? Self { return failure }
        guard let url = error as? URLError else { return .connection }
        switch url.code {
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: return .offline
        case .timedOut: return .timeout
        case .cannotFindHost, .dnsLookupFailed: return .dns
        case .cannotConnectToHost: return .unreachable
        case .secureConnectionFailed: return .handshake
        case .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid, .serverCertificateHasBadDate, .clientCertificateRejected,
             .clientCertificateRequired, .appTransportSecurityRequiresSecureConnection: return .tls
        default: return .connection
        }
    }

    static func collector(_ error: Error, connected: Bool) -> Self {
        if !connected { return .collectorDisconnected }
        if case BridgeError.reportTimeout = error { return .collectorTimeout }
        return error is CancellationError ? .collectorBusy : .collectorRead
    }

    /// Re-establish the session only. Never retry the failed report itself.
    func retryDelay(attempt: Int, retryAfter: Int?) -> Int? {
        let delay = min(300, 5 << (min(7, max(1, attempt)) - 1))
        switch self {
        case .rateLimited:
            return max(delay, retryAfter ?? 60)
        case .http(let code) where code == 408 || code == 425 || (500...599).contains(code):
            return max(delay, retryAfter ?? 0)
        case .unknownDevice, .nicknameMismatch,
             .offline, .timeout, .dns, .unreachable, .connection, .expired, .runConflict, .handshake, .keychainLocked,
             .collectorDisconnected, .collectorBusy, .collectorTimeout, .collectorRead:
            return delay
        default: return nil
        }
    }

    func message(_ language: Language) -> String {
        switch self {
        case .keychain: language.text("Keychain unavailable. Unlock it and try again.", "无法使用钥匙串，请解锁后重试。")
        case .keychainLocked: language.text("Keychain temporarily unavailable. Unlock your Mac.", "钥匙串暂不可用，请解锁 Mac。")
        case .nameTaken: language.text("Nickname taken. Choose another name.", "昵称已被使用，请换一个。")
        case .invalidName: language.text("Choose another public nickname.", "请换一个符合规则的公开昵称。")
        case .identity: language.text("The device identity could not be verified.", "无法核对设备身份，请检查钥匙串。")
        case .unknownDevice: language.text("The service needs this device to register again.", "服务端要求重新注册此设备。")
        case .nicknameMismatch: language.text("The saved nickname needs to sync.", "需要同步已保存的昵称。")
        case .service: language.text("Service settings changed or are unavailable.", "服务配置有变或暂不可用。")
        case .signature: language.text("The server rejected the signature.", "服务端拒绝了签名。")
        case .clock: language.text("Timestamp rejected. Check the Mac clock.", "时间戳被拒绝，请检查 Mac 系统时间。")
        case .signing: language.text("Couldn’t sign the request locally.", "本机请求签名失败。")
        case .invalidSample: language.text("The local report failed validation.", "本机上报数据校验失败。")
        case .offline: language.text("Network unavailable.", "网络不可用。")
        case .timeout: language.text("Network request timed out.", "网络请求超时。")
        case .dns: language.text("Couldn’t resolve the server name.", "DNS 无法解析服务器域名。")
        case .unreachable: language.text("Couldn’t connect to the server.", "无法连接服务器。")
        case .handshake: language.text("TLS handshake failed.", "TLS 握手失败。")
        case .tls: language.text("Certificate or security policy rejected the connection.", "证书或系统安全策略拒绝了连接。")
        case .connection: language.text("The network connection was interrupted.", "网络连接中断。")
        case .rateLimited: language.text("Rate limited by the service.", "服务端限制了请求频率。")
        case .http(let code): language.text("Server returned HTTP \(code).", "服务端返回 HTTP \(code)。")
        case .expired: language.text("Report expired and was discarded.", "报文已过期并丢弃。")
        case .runConflict: language.text("Reporting session conflict.", "上报会话序号冲突。")
        case .collectorDisconnected: language.text("The local collector disconnected.", "本机采集器已断开。")
        case .collectorBusy: language.text("The local collector is starting or reconfiguring.", "本机采集器正在启动或切换配置。")
        case .collectorTimeout: language.text("Local collection timed out.", "本机采集超时。")
        case .collectorRead: language.text("Couldn’t read the local activity sample.", "读取本机实时采样失败。")
        case .rejected: language.text("The service rejected this request.", "请求未通过服务端校验。")
        }
    }
}

enum ReportIdentity {
    static func guest() -> String {
        "Guest-" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10)
    }

    static func normalized(_ value: String) -> String? {
        let name = value.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .init(charactersIn: " "))
        guard (2...32).contains(name.unicodeScalars.count), !name.contains("  "),
              name.range(of: #"^[\p{L}\p{N}][\p{L}\p{M}\p{N} _.-]*\z"#, options: .regularExpression) != nil,
              name.range(of: #"\p{M}{5}"#, options: .regularExpression) == nil else { return nil }
        return name
    }

    /// Called only after the user confirms a public upload. An existing
    /// device must not silently acquire a different key if access fails.
    static func signingKey(device: String, existing: Bool) async throws -> P256.Signing.PrivateKey {
        try await Task.detached(priority: .userInitiated) {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "com.tyreal.codex-usage.mac.speed-api.codexradar.com.v1",
                kSecAttrAccount as String: device,
                kSecAttrSynchronizable as String: false
            ]
            var lookup = query
            lookup[kSecReturnData as String] = true
            lookup[kSecMatchLimit as String] = kSecMatchLimitOne
            var value: CFTypeRef?
            let status = SecItemCopyMatching(lookup as CFDictionary, &value)
            if status == errSecInteractionNotAllowed || status == errSecNotAvailable {
                throw ReportingFailure.keychainLocked
            }
            if status == errSecSuccess, let data = value as? Data,
               let key = try? P256.Signing.PrivateKey(rawRepresentation: data) { return key }
            guard status == errSecItemNotFound else { throw ReportingFailure.keychain }
            guard !existing else { throw ReportingFailure.identity }
            let key = P256.Signing.PrivateKey()
            var insert = query
            insert[kSecValueData as String] = key.rawRepresentation
            insert[kSecAttrLabel as String] = "Usage · Codex Radar"
            insert[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(insert as CFDictionary, nil) == errSecSuccess else { throw ReportingFailure.keychain }
            return key
        }.value
    }
}

private final class RefuseRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
protocol ReportingTransport: AnyObject {
    var retryAfter: Int? { get }
    func perform(_ request: URLRequest) async throws -> (Int, Data)
    func cancel()
}

extension ReportingTransport {
    var retryAfter: Int? { nil }
}

@MainActor
final class RadarHTTPS: ReportingTransport {
    private let session: URLSession
    private(set) var retryAfter: Int?

    static func retrySeconds(_ header: String?, now: Date = .now) -> Int? {
        guard let value = header?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        if let seconds = Int(value), seconds >= 0 { return min(3600, max(5, seconds)) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss 'GMT'"
        guard let date = formatter.date(from: value) else { return nil }
        return Int(min(3600, max(5, ceil(date.timeIntervalSince(now)))))
    }

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        session = URLSession(configuration: config, delegate: RefuseRedirects(), delegateQueue: nil)
    }

    func perform(_ request: URLRequest) async throws -> (Int, Data) {
        try Task.checkCancellation()
        retryAfter = nil
        let (stream, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.url == request.url,
              !(300..<400).contains(http.statusCode)
        else { throw ReportingFailure.service }
        if [429, 503].contains(http.statusCode) {
            retryAfter = Self.retrySeconds(http.value(forHTTPHeaderField: "Retry-After"))
        }
        // An HTML error page may exceed the JSON budget. Use the status directly.
        if [408, 425, 429].contains(http.statusCode) || (500...599).contains(http.statusCode) {
            return (http.statusCode, Data())
        }
        guard http.expectedContentLength <= 65_536 else { throw ReportingFailure.service }
        var body = Data()
        for try await byte in stream {
            guard body.count < 65_536 else { throw ReportingFailure.service }
            body.append(byte)
        }
        try Task.checkCancellation()
        return (http.statusCode, body)
    }

    func cancel() { session.invalidateAndCancel() }
}

struct ReportSchedule: Equatable {
    var interval = 5
    var heartbeat = 50
    var maxAge: TimeInterval = 15
    var maxModels = 16
}

/// The public path only accepts the two fixed HTTPS origins and a signed
/// v1 packet. No custom server, credentials, redirects or arbitrary payload.
/// Only known protocol versions grant a capability. Missing or malformed
/// declarations can only reduce what a confirmed run sends.
struct ReportCapabilities {
    let supported: Set<PreviewField>
    let maxModels: Int
    let maxBytes: Int

    init(_ document: JSONValue) {
        let sections = Set(document["sections"].items.map(\.text))
        let ext = document["extensions"]
        let limits = document["limits"]
        func limit(_ key: String, _ ceiling: Int) -> Int {
            switch limits[key] {
            case .null: ceiling
            case .integer(let n): min(ceiling, max(0, n))
            default: 0
            }
        }
        maxModels = limit("maxModels", 16)
        maxBytes = limit("maxBodyBytes", 16_384)
        var fields: Set<PreviewField> = []
        if sections.contains("sources") { fields.insert(.sources) }
        if sections.contains("cost") { fields.insert(.cost) }
        if ext["quotaEstimate"] == .integer(1) { fields.insert(.quotas) }
        if sections.contains("models"), maxModels > 0 {
            fields.insert(.models)
            if ext["modelHarnessRequests"] == .integer(1) { fields.insert(.harness) }
            if ext["perfScore"] == .integer(1) { fields.insert(.performance) }
            switch ext["executionModes"] {
            case .integer(1): fields.insert(.acceleration)
            case .integer(2): fields.formUnion([.acceleration, .effort])
            default: break
            }
        }
        supported = fields
    }
}

@MainActor
final class RadarServiceClient {
    static let discovery = "https://deng.codexradar.com/.well-known/agent-speed-report"
    static let authority = "speed-api.codexradar.com"
    static let base = "https://" + authority + "/api/agent-speed"
    static let agent = "Usage/\(ReportClient.current.version) (macOS; AgentSpeed-v1)"
    private let transport: any ReportingTransport
    private(set) var schedule = ReportSchedule()
    private(set) var capabilities = ReportCapabilities(.null)
    private var confirmed = false
    var retryAfter: Int? { transport.retryAfter }

    init(transport: any ReportingTransport) { self.transport = transport }
    func cancel() { confirmed = false; transport.cancel() }

    private func exchange(_ request: URLRequest) async throws -> JSONValue {
        try Task.checkCancellation()
        let (code, data) = try await transport.perform(request)
        try Task.checkCancellation()
        let value = (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .null
        guard (200..<300).contains(code) else {
            if code == 429 { throw ReportingFailure.rateLimited }
            if (500...599).contains(code) { throw ReportingFailure.http(code) }
            switch value["error"]["code"].text {
            case "username_taken": throw ReportingFailure.nameTaken
            case "username_invalid": throw ReportingFailure.invalidName
            case "username_mismatch": throw ReportingFailure.nicknameMismatch
            case "unknown_device": throw ReportingFailure.unknownDevice
            case "device_conflict", "device_mismatch": throw ReportingFailure.identity
            case "signature_invalid": throw ReportingFailure.signature
            case "clock_skew", "timestamp_out_of_window": throw ReportingFailure.clock
            case "report_stale": throw ReportingFailure.expired
            case "seq_conflict", "run_conflict": throw ReportingFailure.runConflict
            case "rate_limited": throw ReportingFailure.rateLimited
            default: throw ReportingFailure.http(code)
            }
        }
        return value
    }

    func confirmService() async throws {
        confirmed = false
        capabilities = ReportCapabilities(.null)
        var request = URLRequest(url: URL(string: Self.discovery)!)
        request.setValue(Self.agent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let doc = try await exchange(request)
        guard doc["protocol"].text == "agent-speed-report",
              doc["versions"].items.contains(where: { $0.number == 1 }),
              doc["api"].text == Self.base, doc["apiKey"]["mode"].text == "none"
        else { throw ReportingFailure.service }
        if let raw = doc["limits"]["intervalSeconds"].number {
            schedule.interval = Int(min(300, max(5, raw)))
        }
        schedule.heartbeat = max(schedule.interval, Int(min(900, max(30, doc["limits"]["heartbeatSeconds"].number ?? 50))))
        schedule.maxAge = min(15, max(0, doc["limits"]["maxAgeSeconds"].number ?? 15))
        capabilities = ReportCapabilities(doc)
        schedule.maxModels = capabilities.maxModels
        confirmed = true
    }

    func send(_ packet: ReportPacket) async throws -> JSONValue {
        guard confirmed, packet.body.count <= capabilities.maxBytes, packet.headers["Host"] == Self.authority,
              let id = packet.headers["X-AgentSpeed-Device"], UUID(uuidString: id) != nil
        else { throw ReportingFailure.service }
        let path = packet.route.path(device: id)
        var request = URLRequest(url: URL(string: "https://" + Self.authority + path)!)
        request.httpMethod = packet.route.method
        request.httpBody = packet.body
        for field in ["Accept","Content-Type","User-Agent","X-AgentSpeed-Device","X-AgentSpeed-Timestamp",
                      "X-AgentSpeed-Nonce","X-AgentSpeed-Signature"] {
            guard let content = packet.headers[field] else { throw ReportingFailure.rejected }
            request.setValue(content, forHTTPHeaderField: field)
        }
        let reply = try await exchange(request)
        let status = reply["status"].text
        switch packet.route {
        case .devices:
            guard ["created","exists"].contains(status), reply["deviceId"].text == id,
                  !reply["username"].text.isEmpty else { throw ReportingFailure.identity }
        case .rename:
            guard ["updated","unchanged"].contains(status) else { throw ReportingFailure.rejected }
        case .reports:
            guard ["accepted","duplicate"].contains(status) else { throw ReportingFailure.rejected }
            if let next = reply["intervalSeconds"].number {
                schedule.interval = Int(min(300, max(5, next)))
                schedule.heartbeat = max(schedule.heartbeat, schedule.interval)
            }
        }
        return reply
    }
}
