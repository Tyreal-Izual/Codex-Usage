import Foundation
import CryptoKit
import Security

enum ReportingFailure: Error, Equatable {
    case keychain, nameTaken, invalidName, identity, service, signature, connection, rateLimited, rejected

    func message(_ language: Language) -> String {
        switch self {
        case .keychain: language.text("Keychain unavailable. Unlock it and try again.", "无法使用钥匙串，请解锁后重试。")
        case .nameTaken: language.text("Nickname taken. Choose another name.", "昵称已被使用，请换一个。")
        case .invalidName: language.text("Choose another public nickname.", "请换一个符合规则的公开昵称。")
        case .identity: language.text("The device identity could not be verified.", "无法核对设备身份，请检查钥匙串。")
        case .service: language.text("Service settings changed or are unavailable.", "服务配置有变或暂不可用。")
        case .signature: language.text("Signature or timestamp rejected. Check the Mac clock.", "签名或时间戳被拒绝，请检查系统时间。")
        case .connection: language.text("Connection interrupted. No reports will be replayed.", "连接中断，不会补发历史报文。")
        case .rateLimited: language.text("Rate limited. Try again later.", "请求过于频繁，请稍后再试。")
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
    func perform(_ request: URLRequest) async throws -> (Int, Data)
    func cancel()
}

@MainActor
final class RadarHTTPS: ReportingTransport {
    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.ephemeral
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
        let (stream, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.url == request.url,
              http.expectedContentLength <= 65_536, !(300..<400).contains(http.statusCode)
        else { throw ReportingFailure.service }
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
}

/// The public path only accepts the two fixed HTTPS origins and a signed
/// v1 packet. No custom server, credentials, redirects or arbitrary payload.
@MainActor
final class RadarServiceClient {
    static let discovery = "https://deng.codexradar.com/.well-known/agent-speed-report"
    static let authority = "speed-api.codexradar.com"
    static let base = "https://" + authority + "/api/agent-speed"
    static let agent = "Usage/\(ReportClient.current.version) (macOS; AgentSpeed-v1)"
    private let transport: any ReportingTransport
    private(set) var schedule = ReportSchedule()
    private var limit = 16_384
    private var confirmed = false

    init(transport: any ReportingTransport) { self.transport = transport }
    func cancel() { confirmed = false; transport.cancel() }

    private func exchange(_ request: URLRequest) async throws -> JSONValue {
        try Task.checkCancellation()
        let (code, data) = try await transport.perform(request)
        try Task.checkCancellation()
        let value = (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .null
        guard (200..<300).contains(code) else {
            switch value["error"]["code"].text {
            case "username_taken": throw ReportingFailure.nameTaken
            case "username_invalid", "username_mismatch": throw ReportingFailure.invalidName
            case "unknown_device", "device_conflict", "device_mismatch": throw ReportingFailure.identity
            case "signature_invalid", "clock_skew", "report_stale": throw ReportingFailure.signature
            case "rate_limited": throw ReportingFailure.rateLimited
            default: throw code == 429 ? ReportingFailure.rateLimited : ReportingFailure.rejected
            }
        }
        return value
    }

    func confirmService() async throws {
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
        limit = Int(max(0, min(16_384, doc["limits"]["maxBodyBytes"].number ?? 16_384)))
        confirmed = true
    }

    func send(_ packet: ReportPacket) async throws -> JSONValue {
        guard confirmed, packet.body.count <= limit, packet.headers["Host"] == Self.authority,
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
