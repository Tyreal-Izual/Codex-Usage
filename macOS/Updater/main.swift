import AppKit
import Darwin
import Foundation

// Launched from the old signed bundle only after validation and explicit consent.
// Derive all paths from this binary and a UUID. Never accept an app path from a feed.
func launch(_ app: URL) -> Bool {
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = ["-n", app.path]
    do { try open.run() } catch { return false }
    open.waitUntilExit()
    guard open.terminationStatus == 0 else { return false }
    let deadline = ProcessInfo.processInfo.systemUptime + 25
    repeat {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: UpdateBundle.identifier)
        if let next = running.first(where: { $0.bundleURL?.resolvingSymlinksInPath().path == app.path && !$0.isTerminated }) {
            if next.isFinishedLaunching { return true }
            // Never swap a bundle back under a still-starting process.
            if ProcessInfo.processInfo.systemUptime >= deadline { return true }
        } else if ProcessInfo.processInfo.systemUptime >= deadline { return false }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
    } while true
}

func run() {
    let args = CommandLine.arguments
    guard args.count == 7, let pid = Int32(args[1]), pid > 1, let token = UUID(uuidString: args[2]),
          let old = AppVersion(args[3]), let new = AppVersion(args[4]), new > old,
          let oldID = UInt64(args[5]), let newID = UInt64(args[6]),
          let binary = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return }
    let app = binary.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    guard binary.path == app.appendingPathComponent(UpdateBundle.helper).path, app.pathExtension == "app" else { return }
    let bundle = UpdateBundle(target: app, token: token)
    guard (try? UpdateBundle.fileID(app)) == oldID,
          (try? UpdateBundle.fileID(bundle.candidate)) == newID else { return }
    for _ in 0..<300 {
        if kill(pid, 0) != 0 && errno == ESRCH { break }
        Thread.sleep(forTimeInterval: 0.1)
    }
    guard kill(pid, 0) != 0 && errno == ESRCH else {
        if (try? UpdateBundle.fileID(bundle.candidate)) == newID { bundle.clean() }
        return
    }
    do {
        try UpdateBundle.validate(app, version: args[3])
        try bundle.finish(oldID: oldID, newID: newID, version: args[4], launch: launch)
    } catch {
        if (try? UpdateBundle.fileID(bundle.candidate)) == newID { bundle.clean() }
        if (try? UpdateBundle.fileID(app)) == oldID { _ = launch(app) }
    }
}

run()
