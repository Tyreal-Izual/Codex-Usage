"""macOS-only offline update smoke test with disposable, ad-hoc signed apps."""
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
SWIFT = ROOT / "macOS" / "Sources" / "UsageMac"

# This replaces only the test application's entry point. The updater, archive
# verifier and relauncher come from production sources, with an isolated ID.
FIXTURE = r"""
import AppKit
import CryptoKit
import Foundation

struct LocalAssets: UpdateSource {
    let zip: URL
    let checksum: Data
    func latest() async throws -> Data { throw UpdateFailure.network }
    func download(_ asset: UpdateRelease.Asset, to target: URL?,
                  progress: @escaping @Sendable (Double) -> Void) async throws -> Data {
        guard let target else { return checksum }
        try FileManager.default.copyItem(at: zip, to: target)
        return Data()
    }
}

@MainActor final class LaunchMarker: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        let url = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("launched")
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as! String
        try! version.write(to: url, atomically: true, encoding: .utf8)
        Timer.scheduledTimer(withTimeInterval: 2, repeats: false) { _ in NSApplication.shared.terminate(nil) }
    }
}

@main struct Fixture {
    @MainActor static func launch() {
        let delegate = LaunchMarker()
        NSApplication.shared.delegate = delegate
        withExtendedLifetime(delegate) { NSApplication.shared.run() }
    }
    static func main() async throws {
        guard CommandLine.arguments.count == 3 else { launch(); return }
        let command = CommandLine.arguments[1]
        let zip = URL(fileURLWithPath: CommandLine.arguments[2])
        if command == "reject-incomplete" {
            do {
                try UpdateBundle.validate(zip, version: "0.3.3")
                fatalError("Accepted a release without its update helper")
            } catch UpdateFailure.invalidApp {}
            return
        }
        let target = Bundle.main.bundleURL
        let original = try UpdateBundle.fileID(target)
        let data = try Data(contentsOf: zip)
        let hash = SHA256.hash(data: data).map { String(format:"%02x", $0) }.joined()
        let sum = Data((hash + "  " + UpdateRelease.filename + "\n").utf8)
        let source = LocalAssets(zip: zip, checksum: sum)
        let release = UpdateRelease(version: "0.3.3", archive: .init(url: zip, size: data.count, digest: hash),
                                    checksum: .init(url: zip, size: sum.count, digest: nil))
        let installer = UpdateInstaller(target: target, current: "0.3.2", source: source)
        let bundle = try await installer.prepare(release) { _ in }
        if command == "rollback" {
            let candidate = try UpdateBundle.fileID(bundle.candidate)
            do {
                try bundle.finish(oldID: original, newID: candidate, version: release.version) { _ in false }
                fatalError("Missing rollback")
            } catch UpdateFailure.restart {}
            try UpdateBundle.validate(target, version: "0.3.2")
            let restored = try UpdateBundle.fileID(target)
            precondition(original == restored)
            bundle.clean()
        } else {
            try UpdateInstaller.handoff(bundle, current: "0.3.2", release: release)
        }
    }
}
"""


def run(*args):
    subprocess.run(args, check=True, timeout=90)


def make_app(folder, identifier, version, binaries, *, updater=True):
    app = folder / "Usage.app"
    contents = app / "Contents"
    for directory in ("MacOS", "Helpers", "Resources/helper"):
        (contents / directory).mkdir(parents=True)
    shutil.copy2(binaries / "UsageMac", contents / "MacOS/UsageMac")
    if updater:
        shutil.copy2(binaries / "UsageUpdate", contents / "Helpers/UsageUpdate")
    mock = contents / "Resources/helper/usage-helper"
    mock.write_text("#!/bin/sh\nexit 0\n")
    mock.chmod(0o755)
    info = dict(CFBundleExecutable="UsageMac", CFBundleIdentifier=identifier, CFBundlePackageType="APPL",
                CFBundleName="Update Fixture", CFBundleShortVersionString=version, CFBundleVersion="1",
                LSMinimumSystemVersion="14.4", LSUIElement=True)
    (contents / "Info.plist").write_bytes(plistlib.dumps(info))
    run("codesign", "-fs", "-", app)
    return app


def check(temp):
    identifier = "com.tyreal.usage-update-test." + uuid.uuid4().hex
    code = (SWIFT / "UpdateBundle.swift").read_text()
    assert code.count('"com.tyreal.codex-usage.mac"') == 1
    shared = temp / "UpdateBundle.swift"
    shared.write_text(code.replace("com.tyreal.codex-usage.mac", identifier))
    test = temp / "Fixture.swift"
    test.write_text(FIXTURE)
    compiler = ["xcrun", "swiftc", "-DUSAGE_UPDATE_HELPER", shared, SWIFT / "UpdateRelease.swift"]
    run(*compiler, ROOT / "macOS/Updater/main.swift", "-o", temp / "UsageUpdate")
    run(*compiler, "-parse-as-library", SWIFT / "UpdateHTTP.swift", SWIFT / "UpdateInstaller.swift", test,
        "-o", temp / "UsageMac")
    run("codesign", "-fs", "-", temp / "UsageUpdate")
    directory = temp / "User's Applications 测试"
    app = make_app(directory, identifier, "0.3.2", temp)
    new = make_app(temp / "release", identifier, "0.3.3", temp)
    zipfile = temp / "release.zip"
    run("ditto", "-c", "-k", "--norsrc", "--noextattr", "--noacl", "--keepParent", new, zipfile)
    exe = app / "Contents/MacOS/UsageMac"
    incomplete = make_app(temp / "incomplete", identifier, "0.3.3", temp, updater=False)
    run(exe, "reject-incomplete", incomplete)
    print("Rejected a signed candidate missing its updater", flush=True)
    run(exe, "rollback", zipfile)
    assert not list(directory.glob(".usage-*"))
    print("Forced restart failure restored the original signed application", flush=True)
    run(exe, "upgrade", zipfile)
    marker = directory / "launched"
    for _ in range(350):
        if marker.exists() and not list(directory.glob(".usage-*")):
            break
        time.sleep(0.1)
    assert marker.exists() and marker.read_text() == "0.3.3", "The new app did not finish launching"
    assert not list(directory.glob(".usage-*")), "Temporary update files remain"
    run("codesign", "--verify", "--deep", "--strict", app)
    time.sleep(2.1)
    print("Verified application replacement, automatic relaunch and cleanup")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="usage-relaunch-") as tmp:
        check(Path(tmp).resolve())
