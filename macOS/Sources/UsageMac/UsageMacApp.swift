import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model: DashboardModel
    lazy var monitor = LocalMonitor(model: model)
    lazy var statusMenu = StatusMenuController(monitor: monitor)
    lazy var windows = UsageWindows(model: model)
    private var startup: Task<Void, Never>?
    private var pendingDashboard = false

    override init() {
        model = DashboardModel()
        super.init()
    }
    init(model: DashboardModel) {
        self.model = model
        super.init()
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard startup == nil else { return }
        let login = !model.demo && LoginItem.isLoginLaunch(NSAppleEventManager.shared().currentAppleEvent)
        let showDashboard = !login && model.opensDashboardAtLaunch
        if #available(macOS 15, *) {
            pendingDashboard = showDashboard
            showDashboardIfReady()
        } else {
            windows.resolveInitialDashboard(show: showDashboard)
        }
        model.updates.onRestart = {
            RunLoop.main.perform { NSApplication.shared.terminate(nil) }
        }
        model.updates.start()
        monitor.start(menuBarOnly: login)
        startup = Task { [model] in await model.start() }
    }
    // Installation of SwiftUI's scene actions can precede or follow the
    // application delegate callback. Consume the request exactly once.
    func showDashboardIfReady() {
        guard pendingDashboard, let navigate = monitor.navigate else { return }
        pendingDashboard = false
        DispatchQueue.main.async { navigate(.dashboard) }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        windows.terminating = true
        return .terminateNow
    }
    func applicationWillTerminate(_ notification: Notification) {
        windows.terminating = true
        startup?.cancel()
        model.updates.stop()
        statusMenu.stop()
        monitor.stop()
        model.stop()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

// SceneBuilder doesn't support if/else modifiers. Select the scene configuration
// once, before SwiftUI creates a window or restores the previous session.
@main
enum UsageMacApp {
    @MainActor static func main() {
        if #available(macOS 15, *) { MenuBarApp.main() }
        else { SonomaApp.main() }
    }
}

@available(macOS 15, *)
private struct MenuBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    var body: some Scene {
        UsageDashboard(delegate: delegate)
            .defaultLaunchBehavior(.suppressed)
            .restorationBehavior(.disabled)
        UsageSettings(delegate: delegate)
            .defaultLaunchBehavior(.suppressed)
            .restorationBehavior(.disabled)
    }
}

private struct SonomaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    var body: some Scene {
        UsageDashboard(delegate: delegate)
        UsageSettings(delegate: delegate)
    }
}

private struct UsageDashboard: Scene {
    let delegate: AppDelegate
    var body: some Scene {
        Window("Usage", id: "dashboard") {
            DashboardView(model: delegate.model, monitor: delegate.monitor)
                .modifier(DashboardAppearance())
                .environment(\.locale, delegate.model.language.locale)
                .modifier(UsageWindowLifecycle(windows: delegate.windows, destination: .dashboard))
        }
        .defaultSize(width: 1120, height: 800)
        .commands { UsageCommands(model: delegate.model) }
    }
}

private struct UsageSettings: Scene {
    let delegate: AppDelegate
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some Scene {
        Settings {
            SettingsView(model: delegate.model, monitor: delegate.monitor)
                .modifier(UsageWindowLifecycle(windows: delegate.windows, destination: .settings))
        }
        // Scene actions exist even when neither window has been created.
        .onChange(of: ObjectIdentifier(delegate), initial: true) {
            delegate.statusMenu.install { [openWindow, openSettings, windows = delegate.windows] target in
                // A retained window can reopen behind another app without
                // reappearing in SwiftUI or immediately becoming key.
                windows.appeared(target)
                if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
                switch target {
                case .dashboard: openWindow(id: "dashboard")
                case .settings: openSettings()
                }
                // The Dock transition can resign the menu panel's activation.
                DispatchQueue.main.async { NSApp.activate() }
            }
            delegate.showDashboardIfReady()
        }
    }
}

private struct UsageCommands: Commands {
    let model: DashboardModel
    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button(model.language.text("Refresh usage", "刷新用量")) { model.refresh(force: true) }
                .keyboardShortcut("r").disabled(!model.canRefresh)
        }
    }
}
