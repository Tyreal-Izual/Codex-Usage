import Darwin
import Foundation

/// Shared by the GUI and the one-shot relauncher. The only update target is
/// the running bundle. Both directories are on the same volume.
struct UpdateBundle: Sendable {
    static let identifier = "com.tyreal.codex-usage.mac"
    static let helper = "Contents/Helpers/UsageUpdate"
    let target: URL
    let token: UUID

    var parent: URL { target.deletingLastPathComponent() }
    var stage: URL { parent.appendingPathComponent(".usage-update-" + token.uuidString, isDirectory: true) }
    var candidate: URL { stage.appendingPathComponent("expanded/Usage.app", isDirectory: true) }
    var lock: URL { parent.appendingPathComponent(".usage-install.lock", isDirectory: true) }

    func prepare() throws {
        let fm = FileManager.default
        guard target.pathExtension == "app", !target.pathComponents.contains("AppTranslocation"),
              fm.isWritableFile(atPath: parent.path), !fm.fileExists(atPath: lock.path) else {
            throw fm.fileExists(atPath: lock.path) ? UpdateFailure.busy : .permission
        }
        do {
            try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch { throw UpdateFailure.permission }
    }

    func clean() { try? FileManager.default.removeItem(at: stage) }

    static func fileID(_ url: URL) throws -> UInt64 {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attrs[.type] as? FileAttributeType == .typeDirectory,
              let inode = attrs[.systemFileNumber] as? NSNumber else { throw UpdateFailure.invalidApp }
        return inode.uint64Value
    }

    @discardableResult
    static func run(_ executable: String, _ arguments: [String], failure: UpdateFailure,
                    capture: Bool = false) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C"]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        if capture { process.standardOutput = pipe } else { process.standardOutput = FileHandle.nullDevice }
        do { try process.run() } catch { throw failure }
        var result = Data()
        if capture {
            let reader = pipe.fileHandleForReading
            do {
                while let data = try reader.read(upToCount: 65536), !data.isEmpty {
                    guard result.count + data.count <= 2_097_152 else { throw failure }
                    result.append(data)
                }
            } catch {
                try? reader.close()
                if process.isRunning { process.terminate() }
                throw failure
            }
        }
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else { throw failure }
        return result
    }

    static func validate(_ app: URL, version: String) throws {
        let fm = FileManager.default
        let info = app.appendingPathComponent("Contents/Info.plist")
        let binary = app.appendingPathComponent("Contents/MacOS/UsageMac")
        let collector = app.appendingPathComponent("Contents/Resources/helper/usage-helper")
        let updater = app.appendingPathComponent(Self.helper)
        let root = app.resolvingSymlinksInPath().path
        guard (try? fileID(app)) != nil, let data = try? Data(contentsOf: info),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              dict["CFBundleIdentifier"] as? String == identifier,
              dict["CFBundleShortVersionString"] as? String == version,
              dict["CFBundleExecutable"] as? String == "UsageMac",
              [binary, collector, updater].allSatisfy({ fm.isExecutableFile(atPath: $0.path) }),
              [info, binary, collector, updater].allSatisfy({ $0.resolvingSymlinksInPath().path.hasPrefix(root + "/") }),
              let minimum = dict["LSMinimumSystemVersion"] as? String else { throw UpdateFailure.invalidApp }
        let parts = minimum.split(separator: ".", omittingEmptySubsequences: false)
        let values = parts.compactMap { Int($0) }
        guard (1...3).contains(parts.count), values.count == parts.count, values.allSatisfy({ $0 >= 0 }) else {
            throw UpdateFailure.invalidApp
        }
        let padded = values + [0, 0]
        let required = OperatingSystemVersion(majorVersion: padded[0], minorVersion: padded[1], patchVersion: padded[2])
        guard ProcessInfo.processInfo.isOperatingSystemAtLeast(required) else { throw UpdateFailure.incompatible }
        #if arch(arm64)
        for executable in [binary, updater] {
            guard let architectures = CFBundleCopyExecutableArchitecturesForURL(executable as CFURL) as? [NSNumber],
                  architectures.contains(NSNumber(value: CPU_TYPE_ARM64)) else { throw UpdateFailure.invalidApp }
        }
        #endif
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path], failure: .invalidApp)
    }

    func exchange() throws {
        let result = target.withUnsafeFileSystemRepresentation { current in
            candidate.withUnsafeFileSystemRepresentation { next in
                renamex_np(current, next, UInt32(RENAME_SWAP))
            }
        }
        guard result == 0 else { throw UpdateFailure.install }
    }

    /// The old application stays at candidate until the replacement launches.
    /// Never delete the backup when a rollback itself cannot complete.
    func finish(oldID: UInt64, newID: UInt64, version: String, launch: (URL) -> Bool) throws {
        guard mkdir(lock.path, 0o700) == 0 else { throw UpdateFailure.busy }
        defer { _ = rmdir(lock.path) }
        guard try Self.fileID(target) == oldID, try Self.fileID(candidate) == newID else {
            throw UpdateFailure.invalidApp
        }
        try Self.validate(candidate, version: version)
        try exchange()
        do {
            guard try Self.fileID(target) == newID else { throw UpdateFailure.invalidApp }
            try Self.validate(target, version: version)
            guard launch(target) else { throw UpdateFailure.restart }
        } catch {
            guard try Self.fileID(candidate) == oldID, try Self.fileID(target) == newID else {
                throw UpdateFailure.install
            }
            try exchange()
            throw error
        }
        clean()
    }
}
