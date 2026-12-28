import AppKit
import ServiceManagement
import XCTest
@testable import UsageMac

private final class FakeLoginService: LoginItemService {
    var status: SMAppService.Status = .notRegistered
    var changes: [Bool] = []
    var fail = false
    var approval = false
    func register() throws {
        changes.append(true)
        if fail { throw CocoaError(.fileWriteNoPermission) }
        status = approval ? .requiresApproval : .enabled
    }
    func unregister() throws {
        changes.append(false)
        if fail { throw CocoaError(.fileWriteNoPermission) }
        status = .notRegistered
    }
}

final class LoginItemTests: XCTestCase {
    private func isolatedDefaults() -> UserDefaults {
        let name = "UsageLoginTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    @MainActor
    func testOptInPersistsWithoutRegisteringAgainAndRespectsExternalChanges() {
        let defaults = isolatedDefaults()
        let service = FakeLoginService()
        service.status = .notFound
        let item = LoginItem(defaults: defaults, demo: false, service: service)
        XCTAssertTrue(item.available)
        XCTAssertFalse(item.registered)
        XCTAssertTrue(service.changes.isEmpty)
        item.setRegistered(true)
        XCTAssertTrue(defaults.bool(forKey: "launchAtLogin"))
        let next = LoginItem(defaults: defaults, demo: false, service: service)
        next.setRegistered(true)
        XCTAssertTrue(next.registered)
        service.status = .notRegistered
        next.refresh()
        XCTAssertFalse(next.registered)
        XCTAssertFalse(defaults.bool(forKey: "launchAtLogin"))
        XCTAssertEqual(service.changes, [true])
        service.status = .enabled
        next.refresh()
        XCTAssertTrue(next.registered)
        next.setRegistered(false)
        XCTAssertFalse(defaults.bool(forKey: "launchAtLogin"))
        XCTAssertEqual(service.changes, [true, false])
    }

    @MainActor
    func testRequiresApprovalAndFailedChangesReflectSystemState() {
        let defaults = isolatedDefaults()
        let service = FakeLoginService()
        let item = LoginItem(defaults: defaults, demo: false, service: service)
        service.fail = true
        item.setRegistered(true)
        XCTAssertTrue(item.failed)
        XCTAssertFalse(item.registered)
        XCTAssertFalse(defaults.bool(forKey: "launchAtLogin"))
        service.fail = false
        service.approval = true
        item.setRegistered(true)
        XCTAssertTrue(item.needsApproval)
        XCTAssertFalse(item.enabled)
        XCTAssertFalse(item.failed)
        service.status = .enabled
        item.refresh()
        XCTAssertFalse(item.needsApproval)
        service.fail = true
        item.setRegistered(false)
        XCTAssertTrue(item.failed)
        XCTAssertTrue(defaults.bool(forKey: "launchAtLogin"))
    }

    @MainActor
    func testDemoAndMissingServiceDoNotModifyRegistrationOrPreferences() {
        let defaults = isolatedDefaults()
        let service = FakeLoginService()
        service.status = .enabled
        let demo = LoginItem(defaults: defaults, demo: true, service: service)
        demo.setRegistered(false)
        XCTAssertFalse(demo.available)
        let unavailable = LoginItem(defaults: defaults, demo: false, service: nil)
        unavailable.setRegistered(true)
        XCTAssertNil(defaults.object(forKey: "launchAtLogin"))
        XCTAssertTrue(service.changes.isEmpty)
    }

    @MainActor
    func testOnlyLoginOpenEventTriggersSilentLaunch() {
        func event(_ id: AEEventID, login: Bool = true) -> NSAppleEventDescriptor {
            let descriptor = NSAppleEventDescriptor(eventClass: kCoreEventClass, eventID: id,
                targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
            if login {
                descriptor.setParam(NSAppleEventDescriptor(enumCode: keyAELaunchedAsLogInItem), forKeyword: keyAEPropData)
            }
            return descriptor
        }
        XCTAssertTrue(LoginItem.isLoginLaunch(event(kAEOpenApplication)))
        XCTAssertFalse(LoginItem.isLoginLaunch(event(kAEReopenApplication)))
        XCTAssertFalse(LoginItem.isLoginLaunch(nil))
        XCTAssertFalse(LoginItem.isLoginLaunch(event(kAEOpenApplication, login: false)))
    }

    @MainActor
    func testMenuOnlyLoginPreservesManualWindowAndFloatingPreferences() {
        let defaults = isolatedDefaults()
        defaults.set(true, forKey: "dashboardWasOpen")
        let model = DashboardModel(defaults: defaults, demo: false)
        let first = LocalMonitor(model: model)
        first.options.showMeters(true)
        first.neon.enabled = true
        let login = LocalMonitor(model: model)
        login.start(menuBarOnly: true)
        XCTAssertFalse(login.options.floating)
        XCTAssertFalse(login.neon.enabled)
        login.options.minutes = 5
        login.neon.opacity = 0.75
        login.stop()
        let manual = LocalMonitor(model: DashboardModel(defaults: defaults, demo: false))
        XCTAssertTrue(manual.model.opensDashboardAtLaunch)
        XCTAssertTrue(manual.options.floating)
        XCTAssertTrue(manual.neon.enabled)
        XCTAssertEqual(manual.neon.opacity, 0.75)
        XCTAssertEqual(manual.options.minutes, 5)
        login.options.showMeters(true)
        login.options.showMeters(false)
        login.neon.enabled = true
        login.neon.enabled = false
        let last = LocalMonitor(model: model)
        XCTAssertFalse(last.options.floating)
        XCTAssertFalse(last.neon.enabled)
    }
}
