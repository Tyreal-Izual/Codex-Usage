import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model: DashboardModel
    lazy var monitor = LocalMonitor(model: model)
    lazy var statusMenu = StatusMenuController(monitor: monitor)
    private var startup: Task<Void, Never>?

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
        model.updates.onRestart = {
            RunLoop.main.perform { NSApplication.shared.terminate(nil) }
        }
        model.updates.start()
        monitor.start()
        startup = Task { [model] in await model.start() }
    }
    func applicationWillTerminate(_ notification: Notification) {
        startup?.cancel()
        model.updates.stop()
        statusMenu.stop()
        monitor.stop()
        model.stop()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main
struct UsageMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private var model: DashboardModel { delegate.model }
    var body: some Scene {
        Window("Usage", id: "dashboard") {
            DashboardView(model: model, monitor: delegate.monitor)
                .modifier(DashboardAppearance())
                .modifier(StatusMenuRoutes(controller: delegate.statusMenu))
                .environment(\.locale, model.language.locale)
        }
        .defaultSize(width: 1120, height: 800)
        .commands { UsageCommands(model: model) }
        Settings {
            SettingsView(model: model, monitor: delegate.monitor)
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
