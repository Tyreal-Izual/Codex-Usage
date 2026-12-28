import XCTest
@testable import UsageMac

final class DefaultSettingsTests: XCTestCase {
    private func isolatedDefaults() throws -> UserDefaults {
        let name = "UsageSettingsTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    @MainActor
    func testLaunchPreferenceRemembersDashboardIndependentlyOfSettingsAndDemo() throws {
        let defaults = try isolatedDefaults()
        func launch() -> DashboardModel { DashboardModel(defaults: defaults, demo: false) }
        let first = launch()
        XCTAssertEqual(first.dashboardLaunch, .remember)
        XCTAssertFalse(first.opensDashboardAtLaunch)
        first.rememberDashboard(open: true)
        XCTAssertTrue(launch().opensDashboardAtLaunch)
        first.dashboardLaunch = .menuOnly
        XCTAssertFalse(launch().opensDashboardAtLaunch)
        first.rememberDashboard(open: false)
        first.dashboardLaunch = .open
        XCTAssertTrue(launch().opensDashboardAtLaunch)
        first.dashboardLaunch = .remember
        let demo = DashboardModel(defaults: defaults, demo: true)
        XCTAssertTrue(demo.opensDashboardAtLaunch)
        demo.rememberDashboard(open: true)
        demo.dashboardLaunch = .open
        XCTAssertFalse(launch().opensDashboardAtLaunch)
    }

    @MainActor
    func testDockTracksBothWindowsAndTerminationPreservesLastDashboardState() throws {
        let defaults = try isolatedDefaults()
        defaults.set(true, forKey: "dashboardWasOpen")
        let model = DashboardModel(defaults: defaults, demo: false)
        let windows = UsageWindows(model: model)
        windows.resolveInitialDashboard(show: true)
        XCTAssertFalse(windows.needsDock)
        windows.appeared(.dashboard)
        windows.appeared(.settings)
        windows.closed(.dashboard)
        XCTAssertTrue(windows.needsDock)
        XCTAssertFalse(defaults.bool(forKey: "dashboardWasOpen"))
        windows.closed(.settings)
        XCTAssertFalse(windows.needsDock)
        windows.appeared(.settings)
        windows.closed(.settings)
        XCTAssertFalse(defaults.bool(forKey: "dashboardWasOpen"))
        windows.appeared(.dashboard)
        windows.terminating = true
        windows.closed(.dashboard)
        XCTAssertTrue(DashboardModel(defaults: defaults, demo: false).opensDashboardAtLaunch)
    }

    @MainActor
    func testFirstLaunchSavesUntouchedDefaultsAndWaitsForDetection() async throws {
        let defaults = try isolatedDefaults()
        let client = SettingsCollector()
        let model = DashboardModel(defaults: defaults, demo: false, client: client)
        defer { model.stop() }
        XCTAssertEqual(defaults.integer(forKey: "settingsSchemaVersion"), 1)
        XCTAssertEqual(defaults.string(forKey: "language"), model.language.rawValue)
        XCTAssertEqual(defaults.integer(forKey: "interval"), 15)
        XCTAssertEqual(defaults.integer(forKey: "days"), 30)
        XCTAssertTrue(defaults.bool(forKey: "automatic"))
        XCTAssertTrue(defaults.bool(forKey: "automaticPriceSync"))
        XCTAssertTrue(defaults.bool(forKey: "updates.automatic"))
        XCTAssertEqual(defaults.stringArray(forKey: "sshHosts"), [])
        XCTAssertEqual(defaults.stringArray(forKey: "radar.v1.optionalFields"), [])
        XCTAssertEqual(MeterOptions.load(try XCTUnwrap(defaults.data(forKey: "localMeter.v1"))), MeterOptions())
        XCTAssertEqual(NeonOptions.load(try XCTUnwrap(defaults.data(forKey: "neonCockpit.v1"))), NeonOptions())
        XCTAssertFalse(model.isambardEnabled)
        XCTAssertNil(defaults.object(forKey: "sources"))
        await model.start()
        XCTAssertEqual(client.configured, ["claude", "codex", "radar"])
        XCTAssertEqual(defaults.stringArray(forKey: "sources"), client.configured)
        client.detected = ["isambard", "radar"]
        await model.reconnect()
        XCTAssertEqual(client.configured, ["claude", "codex", "radar"])
    }

    @MainActor
    func testFailedDetectionCanRetryAndManualSelectionsWin() async throws {
        let defaults = try isolatedDefaults()
        let client = SettingsCollector()
        client.detected = nil
        let model = DashboardModel(defaults: defaults, demo: false, client: client)
        await model.start()
        XCTAssertNil(defaults.object(forKey: "sources"))
        client.detected = []
        await model.reconnect()
        XCTAssertNil(defaults.object(forKey: "sources"))
        client.detected = ["claude", "isambard", "radar"]
        await model.reconnect()
        XCTAssertEqual(client.configured, ["claude", "radar"])
        model.stop()
        model.isambardEnabled = true
        let reopened = DashboardModel(defaults: defaults, demo: false, client: client)
        await reopened.start()
        XCTAssertEqual(client.configured, ["claude", "isambard", "radar"])
        reopened.stop()
        reopened.sources = []
        let disabled = DashboardModel(defaults: defaults, demo: false, client: client)
        await disabled.start()
        XCTAssertEqual(client.configured, [])
        disabled.stop()
    }

    @MainActor
    func testLegacyInstallKeepsChoicesAndRepairsOnlyInvalidFields() throws {
        let defaults = try isolatedDefaults()
        defaults.set(["isambard"], forKey: "sources")
        defaults.set(false, forKey: "automatic")
        defaults.set(44, forKey: "interval")
        defaults.set(false, forKey: "updates.automatic")
        defaults.set(false, forKey: "automaticPriceSync")
        defaults.set(["lab"], forKey: "sshHosts")
        defaults.set("ssh:lab", forKey: "codexUsageScope")
        defaults.set(["cost"], forKey: "radar.v1.optionalFields")
        defaults.set(Data(#"""
            {"showProjects":false,"processTraffic":false,"minutes":"bad","diameter":170,
             "style":"pilot","opacity":"bad","additional":[{"id":"other","name":"Second"}]}
            """#.utf8), forKey: "localMeter.v1")
        defaults.set(Data(#"""
            {"enabled":true,"size":420,"appearance":"unknown","source":"claude","cost":false,
             "rankCount":"bad","positions":{"external":[45,90]}}
            """#.utf8), forKey: "neonCockpit.v1")
        let model = DashboardModel(defaults: defaults, demo: false)
        let monitor = LocalMonitor(model: model)
        XCTAssertEqual(model.sources, ["isambard"])
        XCTAssertFalse(model.automatic)
        XCTAssertEqual(model.interval, 44)
        XCTAssertEqual(model.usageScope, .remote("lab"))
        XCTAssertEqual(defaults.object(forKey: "updates.automatic") as? Bool, false)
        XCTAssertFalse(monitor.prices.automatic)
        XCTAssertEqual(monitor.uploader.fields, [.cost])
        XCTAssertFalse(monitor.uploader.enabled)
        XCTAssertFalse(monitor.simulation.enabled)
        XCTAssertFalse(monitor.options.showProjects)
        XCTAssertFalse(monitor.options.processTraffic)
        XCTAssertEqual(monitor.options.minutes, 2)
        XCTAssertEqual(monitor.options.diameter, 170)
        XCTAssertEqual(monitor.options.style, "pilot")
        XCTAssertEqual(monitor.options.additional.first?.name, "Second")
        XCTAssertTrue(monitor.neon.enabled)
        XCTAssertFalse(monitor.neon.cost)
        XCTAssertEqual(monitor.neon.size, .large)
        XCTAssertEqual(monitor.neon.source, "claude")
        XCTAssertEqual(monitor.neon.positions["external"], CGPoint(x: 45, y: 90))
        let saved = try XCTUnwrap(defaults.data(forKey: "neonCockpit.v1"))
        XCTAssertEqual(try JSONDecoder().decode(NeonOptions.self, from: saved), monitor.neon)
        model.days = 90
        monitor.options.showBarSpeed = false
        monitor.neon.autoDock = false
        let next = LocalMonitor(model: DashboardModel(defaults: defaults, demo: false))
        XCTAssertEqual(next.model.days, 90)
        XCTAssertEqual(next.options, monitor.options)
        XCTAssertEqual(next.neon, monitor.neon)
    }

    @MainActor
    func testDemoDoesNotInitializePreferencesOrSaveChanges() async throws {
        let defaults = try isolatedDefaults()
        let model = DashboardModel(defaults: defaults, demo: true)
        let monitor = LocalMonitor(model: model)
        await model.start()
        model.interval = 50
        monitor.neon.enabled = true
        monitor.options.showProjects = false
        model.stop()
        for key in ["settingsSchemaVersion", "interval", "sources", "localMeter.v1", "neonCockpit.v1"] {
            XCTAssertNil(defaults.object(forKey: key), key)
        }
    }

    func testUnreadableAndFuturePreferencesAreNotOverwritten() throws {
        let defaults = try isolatedDefaults()
        let invalid = Data("not JSON".utf8)
        defaults.set(invalid, forKey: "neonCockpit.v1")
        DefaultSettings.prepare(defaults)
        XCTAssertEqual(defaults.data(forKey: "neonCockpit.v1"), invalid)
        let future = Data(#"{"newSetting":true}"#.utf8)
        defaults.set(99, forKey: "settingsSchemaVersion")
        defaults.set(future, forKey: "localMeter.v1")
        DefaultSettings.prepare(defaults)
        XCTAssertEqual(defaults.integer(forKey: "settingsSchemaVersion"), 99)
        XCTAssertEqual(defaults.data(forKey: "localMeter.v1"), future)
    }
}

@MainActor
private final class SettingsCollector: CollectorConnection {
    var onDisconnect: ((String) -> Void)?
    var detected: [String]? = ["codex", "claude", "isambard", "radar"]
    var configured: [String]?
    func start() {}
    func stop() {}
    func request(_ action: String, values: [String: JSONValue]) async throws -> JSONValue {
        if action == "hello" {
            return .object(["protocol": .integer(1),
                            "detected_sources": detected.map { .array($0.map(JSONValue.string)) } ?? .null])
        }
        if action == "configure" { configured = values["sources"]?.items.map(\.text) }
        return .object([:])
    }
}
