import AppKit
import Observation
import ServiceManagement

protocol LoginItemService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginItemService {}

@MainActor @Observable
final class LoginItem {
    private let defaults: UserDefaults
    private let service: (any LoginItemService)?
    private(set) var status: SMAppService.Status = .notFound
    private(set) var failed = false
    // A signed app with no login item yet can report .notFound on first launch.
    var available: Bool { service != nil }
    var enabled: Bool { status == .enabled }
    var registered: Bool { status == .enabled || status == .requiresApproval }
    var needsApproval: Bool { status == .requiresApproval }

    static var mainApp: SMAppService? {
        guard Bundle.main.bundleIdentifier == UpdateBundle.identifier,
              Bundle.main.bundleURL.pathExtension == "app" else { return nil }
        return SMAppService.mainApp
    }

    init(defaults: UserDefaults, demo: Bool, service: (any LoginItemService)?) {
        self.defaults = defaults
        self.service = demo ? nil : service
        refresh()
    }

    // macOS owns registration. A stale local preference must never undo a
    // change made in System Settings or re-register a removed login item.
    func refresh() {
        guard let service else { return }
        let current = service.status
        if current != status { failed = false }
        status = current
        // Remember the registered choice including pending approval. Only
        // status == .enabled means automatic launch is currently effective.
        if defaults.object(forKey: "launchAtLogin") as? Bool != registered {
            defaults.set(registered, forKey: "launchAtLogin")
        }
    }

    func setRegistered(_ value: Bool) {
        refresh()
        guard let service, value != registered else { return }
        // Registration may throw even when macOS has accepted the request
        // pending approval. Check the resulting status after either operation.
        if value { try? service.register() }
        else { try? service.unregister() }
        refresh()
        failed = registered != value
    }

    func openSettings() {
        guard service != nil else { return }
        SMAppService.openSystemSettingsLoginItems()
    }

    // The launch event is available in applicationDidFinishLaunching, after
    // SwiftUI has already evaluated the initial scene configuration.
    static func isLoginLaunch(_ event: NSAppleEventDescriptor?) -> Bool {
        guard let event, event.eventID == kAEOpenApplication else { return false }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }
}
