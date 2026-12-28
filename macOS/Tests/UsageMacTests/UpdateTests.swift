import Foundation
import XCTest
@testable import UsageMac

private actor FixtureSource: UpdateSource {
    let data: Data
    let delay: Bool
    private(set) var count = 0

    init(_ data: Data, delay: Bool = false) {
        self.data = data
        self.delay = delay
    }
    func latest() async throws -> Data {
        count += 1
        if delay { try await Task.sleep(for: .seconds(30)) }
        return data
    }
    func download(_ file: UpdateRelease.Asset, to target: URL?,
                  progress: @escaping @Sendable (Double) -> Void) async throws -> Data {
        throw UpdateFailure.network
    }
}

final class UpdateTests: XCTestCase {
    private let digest = String(repeating: "a", count: 64)

    private func feed(_ tag: String = "v1.10.0", draft: Bool = false, prerelease: Bool = false,
                      host: String = "github.com", size: Int = 120, duplicate: Bool = false,
                      repository: String = "Tyreal-Izual/MultiAgent-Usage", checksumRepository: String? = nil) throws -> Data {
        func asset(_ name: String, _ length: Int) -> [String: Any] {
            let path = name.hasSuffix(".sha256") ? checksumRepository ?? repository : repository
            return ["name": name, "size": length, "digest": "sha256:" + digest,
                    "browser_download_url": "https://\(host)/\(path)/releases/download/\(tag)/\(name)"]
        }
        var files = [asset(UpdateRelease.filename, size), asset(UpdateRelease.filename + ".sha256", 88)]
        if duplicate { files.append(files[0]) }
        return try JSONSerialization.data(withJSONObject: ["tag_name": tag, "draft": draft,
            "prerelease": prerelease, "assets": files, "body": "https://outside.invalid/notes"])
    }

    func testReleaseVersionMatchesReportClientAndUpdater() throws {
        let plist = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Info.plist")
        let info = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any])
        let version = try XCTUnwrap(info["CFBundleShortVersionString"] as? String)
        XCTAssertEqual(version, ReportClient.current.version)
        XCTAssertEqual(info["CFBundleIdentifier"] as? String, UpdateBundle.identifier)
        XCTAssertNil(try UpdateRelease.newer(in: feed("v" + version), than: version))
    }

    func testOnlyNewerStableTriplesAreOffered() throws {
        XCTAssertLessThan(try XCTUnwrap(AppVersion("1.9.23")), try XCTUnwrap(AppVersion("1.10.0")))
        for malformed in ["", "1", "1.2", "1.0.beta", "1.0.0-rc1", "01.1.1", "1.1.2\n", "1.2.3.4"] {
            XCTAssertNil(AppVersion(malformed))
        }
        let release = try XCTUnwrap(UpdateRelease.newer(in: feed(), than: "1.9.3"))
        XCTAssertEqual(release.version, "1.10.0")
        XCTAssertEqual(try UpdateRelease.newer(in: XCTUnwrap(release.cache), than: "1.8.0"), release)
        XCTAssertNil(try UpdateRelease.newer(in: feed(), than: "1.10.0"))
        XCTAssertNil(try UpdateRelease.newer(in: feed(), than: "2.0.0"))
        XCTAssertNil(try UpdateRelease.newer(in: feed(draft:true), than: "1.0.0"))
        XCTAssertNil(try UpdateRelease.newer(in: feed(prerelease:true), than: "1.0.0"))
        XCTAssertThrowsError(try UpdateRelease.newer(in: feed("v2.0.0\n"), than: "1.0.0"))
        XCTAssertThrowsError(try UpdateRelease.newer(in: feed(), than: "development"))
    }

    func testAssetAndRedirectRestrictions() throws {
        for host in ["elsewhere.invalid", "github.com.evil.invalid", "github.com:8888", "user@github.com"] {
            XCTAssertFalse(UpdateRelease.trusted(try XCTUnwrap(URL(string:"https://" + host))))
        }
        XCTAssertFalse(UpdateRelease.trusted(URL(string: "http://github.com/")!))
        XCTAssertTrue(UpdateRelease.trusted(URL(string: "https://release-assets.githubusercontent.com/a?b=c")!))
        XCTAssertThrowsError(try UpdateRelease.newer(in: feed(host: "outside.invalid"), than: "0.3.2"))
        XCTAssertThrowsError(try UpdateRelease.newer(in: feed(size: 0), than: "0.3.2"))
        XCTAssertThrowsError(try UpdateRelease.newer(in: feed(size: UpdateRelease.maxArchive + 1), than: "0.3.2"))
        XCTAssertThrowsError(try UpdateRelease.newer(in: feed(duplicate:true), than: "0.3.2"))
        XCTAssertThrowsError(try UpdateRelease.newer(in: Data("{}".utf8), than: "0.3.2"))
    }

    func testRepositoryRenamePreservesReleaseLinksAndCachedOffers() throws {
        XCTAssertEqual(UpdateRelease.releases.absoluteString, "https://github.com/Tyreal-Izual/MultiAgent-Usage/releases")
        XCTAssertEqual(UpdateRelease.feed.absoluteString, "https://api.github.com/repositories/1291404934/releases/latest")
        for repository in ["Tyreal-Izual/Codex-Usage", "Tyreal-Izual/MultiAgent-Usage"] {
            let data = try feed("v0.3.16", repository: repository)
            let offer = try XCTUnwrap(UpdateRelease.newer(in: data, than: "0.3.15"))
            let base = "https://github.com/\(repository)/releases"
            XCTAssertEqual(offer.page.absoluteString, base + "/tag/v0.3.16")
            XCTAssertEqual(offer.archive.url.absoluteString, base + "/download/v0.3.16/Usage-macOS-arm64.zip")
            XCTAssertEqual(offer.checksum.url.absoluteString, offer.archive.url.absoluteString + ".sha256")
            XCTAssertEqual(try UpdateRelease.newer(in: XCTUnwrap(offer.cache), than: "0.3.15"), offer)
        }
    }

    func testMigrationRejectsMixedOrLookalikeRepositories() throws {
        let previous = "Tyreal-Izual/Codex-Usage"
        let current = "Tyreal-Izual/MultiAgent-Usage"
        for (zip, sum) in [(previous, current), (current, previous), ("other/MultiAgent-Usage", "other/MultiAgent-Usage"),
                           (current + "-mirror", current + "-mirror"), (current + "/extra", current + "/extra")] {
            XCTAssertThrowsError(try UpdateRelease.newer(in: feed(repository: zip, checksumRepository: sum),
                                                         than: "0.3.15")) {
                XCTAssertEqual($0 as? UpdateFailure, .untrustedURL)
            }
        }
    }

    func testReleaseNotesOnlyShowMatchingLanguageAndSkipInstallCommands() throws {
        var release = try XCTUnwrap(UpdateRelease.newer(in: feed(), than: "0.1.2"))
        release.notes = "### English\n- New meters\n\n### 简体中文\n- 新增悬浮球\n### Installation\n- Unzip the app"
        XCTAssertEqual(release.highlights(.zh), ["新增悬浮球"])
        XCTAssertEqual(release.highlights(.en), ["New meters"])
    }

    func testStagingRefusesExistingLockAndMissingFolder() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let bundle = UpdateBundle(target: folder.appendingPathComponent("Usage.app"), token: UUID())
        XCTAssertThrowsError(try bundle.prepare()) { XCTAssertEqual($0 as? UpdateFailure, .permission) }
        try FileManager.default.createDirectory(at: bundle.lock, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertThrowsError(try bundle.prepare()) { XCTAssertEqual($0 as? UpdateFailure, .busy) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: bundle.stage.path))
    }

    func testChecksumBoundToFileAndRelease() throws {
        let release = try XCTUnwrap(UpdateRelease.newer(in: feed(), than: "0.3.2"))
        let file = UpdateRelease.filename
        XCTAssertEqual(try release.expectedDigest(Data("\(digest)  \(file)\n".utf8)), digest)
        for bad in [digest + "  " + file + "\nextra", digest + "  " + file.uppercased() + "\n",
                    String(repeating:"b", count:64) + "  " + file + "\n"] {
            XCTAssertThrowsError(try release.expectedDigest(Data(bad.utf8)))
        }
        XCTAssertThrowsError(try UpdateIntegrity.check(Data([1]), size: 2, digest: nil))
        XCTAssertThrowsError(try UpdateIntegrity.check(Data([1]), size: 1, digest: digest))
    }

    func testArchivePathsAndInflatedSizeAreBounded() throws {
        func listing(_ text: String) -> Data {
            Data("archive\nheader\n-rwxr-xr-x 2.1 unx 1 bX 1 defN 20-Dec-26 12:00 Usage.app/Contents/Info.plist\n\(text)\nsummary\n".utf8)
        }
        let row = "-rwxr-xr-x 2.1 unx 1 bX 1 defN 20-Dec-26 12:00 "
        try UpdateInstaller.validateArchive(listing(row + "Usage.app/Contents/MacOS/UsageMac"))
        for path in ["Elsewhere.app/data", "/absolute", "Usage.app/../data", "Usage.app/Contents/Info.plist"] {
            XCTAssertThrowsError(try UpdateInstaller.validateArchive(listing(row + path)))
        }
        XCTAssertThrowsError(try UpdateInstaller.validateArchive(listing(row.replacingOccurrences(
            of: "unx 1 ", with: "unx 999999999 ") + "Usage.app/large")))
        let symlink = "lrwxr-xr-x 2.1 unx 1 bX 1 defN 20-Dec-26 12:00 Usage.app/alias"
        XCTAssertThrowsError(try UpdateInstaller.validateArchive(listing(symlink + "\n" + row + "Usage.app/alias/file")))
    }

    func testCheckSchedule() {
        let now = Date.now
        XCTAssertEqual(UpdateController.nextDelay(lastCheck: nil, now: now), 30)
        XCTAssertEqual(UpdateController.nextDelay(lastCheck: now.addingTimeInterval(-3600), now: now), 18000)
        XCTAssertEqual(UpdateController.nextDelay(lastCheck: now.addingTimeInterval(-86400), now: now), 30)
        XCTAssertEqual(UpdateController.nextDelay(lastCheck: now.addingTimeInterval(600), now: now), 30)
    }

    private func isolatedDefaults() -> UserDefaults {
        let name = "UpdateTests." + UUID().uuidString
        addTeardownBlock { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        return UserDefaults(suiteName: name)!
    }

    @MainActor private func wait(_ condition: () -> Bool) async {
        for _ in 0..<200 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Update controller did not settle")
    }

    @MainActor func testManualCheckAndSkipSurviveRestartWithoutAutomaticConsentToInstall() async throws {
        let source = FixtureSource(try feed())
        let defaults = isolatedDefaults()
        let controller = UpdateController(defaults: defaults, demo: false, source: source, current: "1.2.0")
        controller.check()
        controller.check()
        await wait { !controller.busy }
        let count = await source.count
        XCTAssertEqual(count, 1)
        XCTAssertNotNil(controller.lastChecked)
        XCTAssertEqual(controller.release?.version, "1.10.0")
        XCTAssertFalse(controller.canInstall)
        controller.skip()
        controller.automatic = false
        let restored = UpdateController(defaults: defaults, demo: false, source: source, current: "1.2.0")
        XCTAssertNil(restored.release)
        XCTAssertFalse(restored.automatic)
        XCTAssertEqual(restored.skipped, "1.10.0")
        restored.check()
        await wait { !restored.busy }
        XCTAssertEqual(restored.release?.version, "1.10.0")
        let upgraded = UpdateController(defaults: defaults, demo: false, source: source, current: "1.10.0")
        XCTAssertNil(upgraded.release)
        XCTAssertNil(upgraded.skipped)
    }

    @MainActor func testDemoNeverChecksAndStoppingBackgroundCheckCancels() async throws {
        let source = FixtureSource(try feed(), delay: true)
        let defaults = isolatedDefaults()
        let demo = UpdateController(defaults: defaults, demo: true, source: source, current: "1.0.0")
        demo.check()
        XCTAssertFalse(demo.busy)
        let count = await source.count
        XCTAssertEqual(count, 0)
        let active = UpdateController(defaults: defaults, demo: false, source: source, current: "1.0.0",
                                      target: FileManager.default.temporaryDirectory.appendingPathComponent("Usage.app"))
        active.check(manual: false)
        XCTAssertTrue(active.checking)
        active.automatic = false
        XCTAssertFalse(active.busy)
        XCTAssertNil(active.failure)
        XCTAssertNil(active.lastChecked)
    }

    @MainActor func testDownloadFailureLeavesTargetAndRemovesTemporaryFiles() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = folder.appendingPathComponent("Usage.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let failed = UpdateController(defaults: isolatedDefaults(), demo: false, source: FixtureSource(try feed()),
                                      current: "0.3.2", target: app)
        failed.onRestart = { XCTFail("Cannot restart on failure") }
        failed.check()
        await wait { !failed.busy }
        failed.install()
        await wait { !failed.busy }
        XCTAssertEqual(failed.failure, .network)
        XCTAssertTrue(failed.canInstall)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["Usage.app"])
    }
}
