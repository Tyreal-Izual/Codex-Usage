import Foundation

/// Release tags are numeric triples. Never compare version strings lexically.
struct AppVersion: Comparable, Sendable {
    let numbers: [Int]

    init?(_ version: String) {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ part in
            !part.isEmpty && part.count <= 9 && (part.count == 1 || part.first != "0") &&
                part.utf8.allSatisfy { (48...57).contains($0) }
        }) else { return nil }
        numbers = parts.compactMap { Int($0) }
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.numbers.lexicographicallyPrecedes(rhs.numbers)
    }
}

enum UpdateFailure: Error, Equatable {
    case network, rateLimit, metadata, untrustedURL, size, checksum, archive
    case invalidApp, incompatible, permission, busy, install, restart

    #if !USAGE_UPDATE_HELPER
    func message(_ l: Language) -> String {
        switch self {
        case .network: l.text("Couldn’t reach GitHub. Check your connection.", "无法连接 GitHub，请检查网络。")
        case .rateLimit: l.text("GitHub request limit reached. Try again later.", "GitHub 请求已达上限，请稍后再试。")
        case .metadata: l.text("The release information is incomplete.", "发布信息不完整，暂时无法更新。")
        case .untrustedURL: l.text("Unexpected download address. Update stopped.", "下载地址异常，已停止更新。")
        case .size: l.text("Unexpected download size. Please retry.", "下载大小不符，请重试。")
        case .checksum: l.text("SHA-256 verification failed.", "SHA-256 校验失败。")
        case .archive: l.text("The update archive could not be unpacked safely.", "无法安全解压更新包。")
        case .invalidApp: l.text("The app identity, version or signature failed verification.", "应用标识、版本或签名校验失败。")
        case .incompatible: l.text("This release requires a newer version of macOS.", "此版本需要更新的 macOS。")
        case .permission: l.text("Move Usage to a writable Applications folder and reopen it.", "请将 Usage 移到可写的「应用程序」目录，重新打开后再试。")
        case .busy: l.text("Another installation is in progress.", "另一项安装正在进行。")
        case .install: l.text("Couldn’t install the update. Check disk space and permissions.", "更新安装失败，请检查剩余空间和写入权限。")
        case .restart: l.text("Couldn’t restart the new version. The previous version is running.", "新版未能启动，已恢复运行原版本。")
        }
    }
    #endif
}

struct UpdateRelease: Equatable, Sendable {
    // The repository ID survives the rename. Never discover an update by
    // probing an unclaimed name or accepting an arbitrary repository URL.
    static let feed = URL(string: "https://api.github.com/repositories/1291404934/releases/latest")!
    static let project = "https://github.com/Tyreal-Izual/Codex-Usage"
    static let releases = URL(string: project + "/releases")!
    private static let releaseRoots = [
        releases,
        URL(string: "https://github.com/Tyreal-Izual/MultiAgent-Usage/releases")!
    ]
    static let filename = "Usage-macOS-arm64.zip"
    static let maxArchive = 300 * 1024 * 1024
    static let maxFeed = 2 * 1024 * 1024
    static let maxChecksum = 4096

    struct Asset: Equatable, Sendable {
        let url: URL
        let size: Int
        let digest: String?
    }

    let version: String
    let archive: Asset
    let checksum: Asset
    var notes = ""
    private(set) var releaseRoot: URL = Self.releases
    var page: URL { releaseRoot.appendingPathComponent("tag/v\(version)") }

    private struct Feed: Codable {
        struct File: Codable {
            let name: String
            let size: Int
            let browser_download_url: String
            let digest: String?
        }
        let tag_name: String
        let draft, prerelease: Bool
        let assets: [File]
        let body: String?
    }

    /// Persist only validated public metadata. Revalidate it on the next launch.
    var cache: Data? {
        let files = [archive, checksum].map { asset in
            Feed.File(name: asset.url.lastPathComponent, size: asset.size,
                      browser_download_url: asset.url.absoluteString,
                      digest: asset.digest.map { "sha256:" + $0 })
        }
        return try? JSONEncoder().encode(Feed(tag_name: "v" + version, draft: false, prerelease: false,
                                             assets: files, body: notes))
    }

    static func digest(_ value: String) throws -> String {
        guard value.utf8.count == 64,
              value.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw UpdateFailure.checksum
        }
        return value
    }

    static func newer(in data: Data, than current: String) throws -> Self? {
        guard data.count <= maxFeed, let local = AppVersion(current),
              let feed = try? JSONDecoder().decode(Feed.self, from: data) else { throw UpdateFailure.metadata }
        guard !feed.draft, !feed.prerelease else { return nil }
        let tag = feed.tag_name
        let version = String(tag.dropFirst())
        guard tag.first == "v", let remote = AppVersion(version) else { throw UpdateFailure.metadata }
        guard remote > local else { return nil }
        func asset(_ name: String, limit: Int) throws -> (Asset, URL) {
            let matches = feed.assets.filter { $0.name == name }
            guard matches.count == 1, let file = matches.first else { throw UpdateFailure.metadata }
            guard file.size > 0, file.size <= limit else { throw UpdateFailure.size }
            let path = "download/\(tag)/\(name)"
            guard let root = releaseRoots.first(where: {
                $0.appendingPathComponent(path).absoluteString == file.browser_download_url
            }) else { throw UpdateFailure.untrustedURL }
            let hash = try file.digest.map { value -> String in
                guard value.hasPrefix("sha256:") else { throw UpdateFailure.checksum }
                return try digest(String(value.dropFirst(7)))
            }
            return (Asset(url: root.appendingPathComponent(path), size: file.size, digest: hash), root)
        }
        let (archive, root) = try asset(filename, limit: maxArchive)
        let (checksum, checksumRoot) = try asset(filename + ".sha256", limit: maxChecksum)
        guard root == checksumRoot else { throw UpdateFailure.untrustedURL }
        return Self(version: version, archive: archive, checksum: checksum,
                    notes: String((feed.body ?? "").prefix(12_000)), releaseRoot: root)
    }

    func expectedDigest(_ data: Data) throws -> String {
        guard data.count == checksum.size, let line = String(data: data, encoding: .ascii) else {
            throw UpdateFailure.checksum
        }
        let fields = line.split(whereSeparator: \.isWhitespace)
        guard fields.count == 2, fields[1] == Self.filename else { throw UpdateFailure.checksum }
        let hash = try Self.digest(String(fields[0]))
        if let expected = archive.digest, hash != expected { throw UpdateFailure.checksum }
        return hash
    }

    static func trusted(_ url: URL) -> Bool {
        let hosts = ["api.github.com", "github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"]
        guard url.scheme == "https", let host = url.host?.lowercased(), hosts.contains(host),
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return false }
        return true
    }
}
