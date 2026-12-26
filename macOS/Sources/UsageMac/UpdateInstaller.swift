import Foundation

enum UpdateStage: Equatable, Sendable {
    case downloading(Double), verifying, installing, restarting
}

/// Uses only the running app's helper. No downloaded scripts or privileged services.
struct UpdateInstaller: Sendable {
    let target: URL
    let current: String
    let source: any UpdateSource

    static func validateArchive(_ listing: Data) throws {
        guard let text = String(data: listing, encoding: .utf8) else { throw UpdateFailure.archive }
        // zipinfo -l prints two header lines, a row for each entry and one summary.
        let lines = text.split(separator: "\n")
        guard lines.count >= 4 else { throw UpdateFailure.archive }
        var remaining = 768 * 1024 * 1024
        var names = Set<String>()
        var links = Set<String>()
        for line in lines.dropFirst(2).dropLast() {
            let fields = line.split(maxSplits: 9, whereSeparator: \.isWhitespace)
            guard fields.count == 10, let type = fields[0].first, "-dl".contains(type),
                  let size = Int(fields[3]), (0...remaining).contains(size) else { throw UpdateFailure.archive }
            remaining -= size
            let name = String(fields[9])
            guard name.hasPrefix("Usage.app/"), !name.contains("\\"), !name.contains("\r"),
                  !name.split(separator: "/").contains(".."), !name.contains("//"),
                  names.insert(name.lowercased()).inserted else { throw UpdateFailure.archive }
            if type == "l" { links.insert(name.lowercased()) }
        }
        // Framework aliases are expected, but an archive cannot write through one.
        guard names.contains("usage.app/contents/info.plist"), links.count <= 128,
              !links.contains(where: { link in names.contains { $0.hasPrefix(link + "/") } }) else {
            throw UpdateFailure.archive
        }
    }

    static func unpack(_ archive: URL, into bundle: UpdateBundle, version: String) throws {
        let entries = try UpdateBundle.run("/usr/bin/zipinfo", ["-l", archive.path], failure: .archive, capture: true)
        try validateArchive(entries)
        try UpdateBundle.run("/usr/bin/ditto", ["-x", "-k", archive.path, bundle.candidate.deletingLastPathComponent().path],
                             failure: .archive)
        let app = bundle.candidate
        let root = app.resolvingSymlinksInPath().path + "/"
        guard let items = FileManager.default.enumerator(at: app, includingPropertiesForKeys: [.isSymbolicLinkKey])
        else { throw UpdateFailure.archive }
        for case let item as URL in items {
            if try item.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
                let path = try FileManager.default.destinationOfSymbolicLink(atPath: item.path)
                guard !path.hasPrefix("/"), item.resolvingSymlinksInPath().path.hasPrefix(root) else {
                    throw UpdateFailure.archive
                }
            }
        }
        try UpdateBundle.validate(app, version: version)
    }

    /// This nonisolated async operation keeps hashing, extraction and signature
    /// validation off the main actor. Only progress events cross back to the UI.
    func prepare(_ release: UpdateRelease, progress: @escaping @Sendable (UpdateStage) -> Void) async throws -> UpdateBundle {
        guard let local = AppVersion(current), let remote = AppVersion(release.version), remote > local else {
            throw UpdateFailure.metadata
        }
        let bundle = UpdateBundle(target: target, token: UUID())
        try bundle.prepare()
        do {
            try Task.checkCancellation()
            let checksum = try await source.download(release.checksum, to: nil, progress: { _ in })
            try UpdateIntegrity.check(checksum, size: release.checksum.size, digest: release.checksum.digest)
            let digest = try release.expectedDigest(checksum)
            try Task.checkCancellation()
            let archive = bundle.stage.appendingPathComponent(UpdateRelease.filename)
            _ = try await source.download(release.archive, to: archive) { progress(.downloading($0)) }
            try Task.checkCancellation()
            progress(.verifying)
            let data = try Data(contentsOf: archive, options: .mappedIfSafe)
            try UpdateIntegrity.check(data, size: release.archive.size, digest: digest)
            try Task.checkCancellation()
            // Check the current bundle and matching relauncher before asking
            // the running app to quit, including when another installer ran.
            try UpdateBundle.validate(target, version: current)
            try Self.unpack(archive, into: bundle, version: release.version)
            try Task.checkCancellation()
            return bundle
        } catch {
            bundle.clean()
            throw error
        }
    }

    static func handoff(_ bundle: UpdateBundle, current: String, release: UpdateRelease) throws {
        let helper = bundle.target.appendingPathComponent(UpdateBundle.helper)
        let process = Process()
        process.executableURL = helper
        process.arguments = [String(ProcessInfo.processInfo.processIdentifier), bundle.token.uuidString,
                             current, release.version, String(try UpdateBundle.fileID(bundle.target)),
                             String(try UpdateBundle.fileID(bundle.candidate))]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        do { try process.run() } catch { throw UpdateFailure.install }
    }
}
