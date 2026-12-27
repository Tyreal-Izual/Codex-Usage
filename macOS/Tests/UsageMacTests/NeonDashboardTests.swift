import AppKit
import SwiftUI
import XCTest
@testable import UsageMac

final class NeonDashboardTests: XCTestCase {
    @MainActor func testOverviewScrollPausesDockEffectsUntilVisibleAndSettled() async throws {
        _ = NSApplication.shared
        let model = DashboardModel(demo: true)
        let monitor = LocalMonitor(model: model)
        monitor.neon.enabled = true
        monitor.dashboardInFullScreen = true
        let host = NSHostingView(rootView: ScrollView {
            VStack(spacing: 0) {
                NeonDashboardDock(monitor: monitor).frame(width: 376, height: 376)
                Color.clear.frame(height: 1200)
            }
        }.frame(width: 420, height: 480))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 480),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(220))
        let slot = try XCTUnwrap(monitor.activeNeonDock)
        let clip = try XCTUnwrap(slot.enclosingScrollView?.contentView)
        XCTAssertFalse(monitor.dockEffectsPaused)
        clip.scroll(to: NSPoint(x: 0, y: 75))
        XCTAssertTrue(monitor.dockEffectsPaused)
        try await Task.sleep(for: .milliseconds(220))
        XCTAssertFalse(monitor.dockEffectsPaused)
        clip.scroll(to: NSPoint(x: 0, y: 780))
        try await Task.sleep(for: .milliseconds(220))
        XCTAssertTrue(monitor.dockEffectsPaused)
        XCTAssertTrue(monitor.activeNeonDock === slot)
        clip.scroll(to: .zero)
        try await Task.sleep(for: .milliseconds(220))
        XCTAssertFalse(monitor.dockEffectsPaused)
        clip.scroll(to: NSPoint(x: 0, y: 80))
        monitor.detachCockpit(from: slot)
        XCTAssertFalse(monitor.dockEffectsPaused)
        monitor.setDockEffectsPaused(true, from: slot)
        XCTAssertFalse(monitor.dockEffectsPaused)
    }

    func testHeldDevicePreservesTraceAndRemoteOnlyAvailabilityUntilExpiry() {
        let history = NeonBoardHistory()
        let devices: [UsageScope] = [.remote("lab")]
        func sample(_ state: String, held: Bool, tick: Int) -> NeonReading {
            let info = JSONValue.object(["state": .string(state), "held": .bool(held)])
            let data = JSONValue.object([
                "devices": .object(["lab": info]), "timestamp": .integer(tick),
                "board": .object(["source": .string("all"), "speed": .integer(85), "held": .bool(held)])
            ])
            let online = LiveDeviceStatus.contributors(devices: devices, data: data)
            let value = NeonReading.read(data, selection: "all", showProjects: false, available: !online.isEmpty)
            history.update(value, scope: NeonScope(source: "all", providers: ["codex"], online: online))
            return value
        }
        XCTAssertTrue(sample("online", held: false, tick: 1).available)
        let held = sample("delayed", held: true, tick: 2)
        XCTAssertTrue(held.held)
        XCTAssertEqual(held.speed, 85)
        XCTAssertFalse(sample("online", held: false, tick: 3).held)
        XCTAssertEqual(history.trace.points.count, 3)
        XCTAssertFalse(sample("delayed", held: false, tick: 4).available)
        XCTAssertTrue(history.trace.points.isEmpty)
        XCTAssertFalse(sample("offline", held: true, tick: 5).available)
    }

    @MainActor
    func testManualFloatOverridesFocusAndRestoresTheSameSurface() throws {
        _ = NSApplication.shared
        let monitor = LocalMonitor(model: DashboardModel(demo: true))
        monitor.neon.enabled = true
        monitor.neon.allSpaces = false
        monitor.neon.ignoreClicks = true
        monitor.neon.opacity = 0
        monitor.neon.positions = ["saved": CGPoint(x: 240, y: 380)]
        let original = monitor.neon
        let slot = NSView(frame: NSRect(x: 0, y: 0, width: 376, height: 376))
        monitor.dashboardInFullScreen = true
        monitor.attachCockpit(to: slot)
        monitor.start()
        defer { monitor.stop() }
        let surface = try XCTUnwrap(slot.subviews.first)
        monitor.neon.autoDock = false
        XCTAssertNil(monitor.activeNeonDock)
        XCTAssertTrue(slot.subviews.isEmpty)
        let panel = try XCTUnwrap(surface.window as? NSPanel)
        XCTAssertTrue(panel.contentView === surface)
        XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        XCTAssertFalse(panel.collectionBehavior.contains(.canJoinAllSpaces))
        monitor.dashboardInFullScreen = false
        monitor.dashboardInFullScreen = true
        XCTAssertTrue(panel.contentView === surface)
        XCTAssertFalse(monitor.shouldDockCockpit)
        monitor.detachCockpit(from: slot)
        monitor.neon.autoDock = true
        monitor.attachCockpit(to: slot)
        XCTAssertTrue(slot.subviews.first === surface)
        XCTAssertFalse(panel.isVisible)
        XCTAssertEqual(monitor.neon, original)
    }

    @MainActor
    func testEarlierPreferencesDefaultToAutomaticAndManualChoicePersists() throws {
        let suite = "UsageMacTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var old = NeonOptions()
        old.enabled = true
        old.size = .large
        old.source = "claude"
        old.rankCount = 5
        old.positions = ["display": CGPoint(x: 130, y: 240)]
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
        fields.removeValue(forKey: "autoDock")
        defaults.set(try JSONSerialization.data(withJSONObject: fields), forKey: "neonCockpit.v1")
        let model = DashboardModel(defaults: defaults, demo: false)
        let monitor = LocalMonitor(model: model, defaults: defaults)
        XCTAssertEqual(monitor.neon, old)
        XCTAssertTrue(monitor.neon.autoDock)
        monitor.neon.autoDock = false
        let restored = LocalMonitor(model: model, defaults: defaults)
        restored.dashboardInFullScreen = true
        XCTAssertEqual(restored.neon, monitor.neon)
        XCTAssertFalse(restored.shouldDockCockpit)
        restored.neon.autoDock = true
        XCTAssertTrue(restored.shouldDockCockpit)
        XCTAssertEqual(restored.neon, old)
    }

    func testVisibleFullScreenOverviewCanLoseFocusOnAnotherDisplay() {
        var visibility = NeonDashboardWindow.Visibility(fullScreen: true, visible: true,
                                                         onActiveSpace: true, appActive: false, displayCount: 2)
        XCTAssertTrue(visibility.shouldEmbed)
        visibility.displayCount = 1
        XCTAssertFalse(visibility.shouldEmbed, "Single-display app switching should still float")
        visibility.appActive = true
        XCTAssertTrue(visibility.shouldEmbed)
        visibility.displayCount = 2
        visibility.fullScreen = false
        XCTAssertFalse(visibility.shouldEmbed)
        visibility.fullScreen = true
        visibility.visible = false
        XCTAssertFalse(visibility.shouldEmbed)
        visibility.visible = true
        visibility.onActiveSpace = false
        XCTAssertFalse(visibility.shouldEmbed)
    }

    @MainActor
    func testProbeKeepsDockThroughFocusChangesAndRechecksSpaceAndScreenChanges() async throws {
        let app = NSApplication.shared
        let center = NotificationCenter.default
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let probe = NeonDashboardWindow.Probe()
        defer { probe.stop(); window.close() }
        var state = NeonDashboardWindow.Visibility(fullScreen: true, visible: true,
                                                    onActiveSpace: true, appActive: true, displayCount: 2)
        var changes: [Bool] = []
        probe.visibility = { _ in state }
        probe.changed = { changes.append($0) }
        window.contentView = probe
        func settle() async throws { try await Task.sleep(for: .milliseconds(60)) }
        try await settle()
        XCTAssertEqual(changes, [true])

        state.appActive = false
        center.post(name: NSApplication.didResignActiveNotification, object: app)
        try await settle()
        XCTAssertEqual(changes, [true], "A focus change alone must never emit a floating transition")
        state.visible = false
        center.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        try await settle()
        state.visible = true
        center.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        try await Task.sleep(for: .milliseconds(220))
        XCTAssertEqual(changes, [true], "Temporary occlusion must not flash the floating panel")

        state.onActiveSpace = false
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        try await Task.sleep(for: .milliseconds(240))
        XCTAssertEqual(changes, [true, false])
        state.onActiveSpace = true
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        try await settle()
        XCTAssertEqual(changes.last, true, "Returning to the visible Space must dock even without app focus")
        state.displayCount = 1
        center.post(name: NSApplication.didChangeScreenParametersNotification, object: app)
        try await settle()
        XCTAssertEqual(changes.last, false)
        state.displayCount = 2
        center.post(name: NSWindow.didChangeScreenNotification, object: window)
        try await settle()
        XCTAssertEqual(changes.last, true)
        center.post(name: NSApplication.didHideNotification, object: app)
        XCTAssertEqual(changes.last, false)
    }

    func testReattachmentRetainsTraceAndDoesNotCreateFalseOvertakes() {
        let history = NeonBoardHistory()
        let scope = NeonScope(source: "all", providers: ["codex", "claude"], online: [.local])
        var sample = NeonReading.demo(step: 1, source: "all", scale: 2_000)
        history.update(sample, scope: scope)
        let leader = history.rows[0].id
        let challenger = history.rows[1].id
        sample.rows[1].speed = sample.rows[0].speed * 1.25
        sample.tick += 1
        history.update(sample, scope: scope)
        history.update(sample, scope: scope)
        XCTAssertEqual(history.trace.points.count, 2)
        XCTAssertEqual(history.rows.first?.id, leader)
        sample.tick += 1
        history.update(sample, scope: scope)
        XCTAssertEqual(history.rows.first?.id, challenger)
        XCTAssertEqual(history.trace.points.count, 3)
        history.update(sample, scope: NeonScope(source: "all", providers: ["codex", "claude"],
                                                online: [.local, .remote("lab")]))
        XCTAssertEqual(history.trace.points.count, 1)
        XCTAssertTrue(history.ranking.gains.isEmpty)
    }

    func testFullScreenQuotasUseOneQuarterAndLeaveRoomForHistory() {
        for size in NeonSize.allCases {
            let layout = NeonSummaryLayout(side: size.side)
            let wide = layout.columns(width: 1252)
            XCTAssertEqual(wide.limits, 313)
            XCTAssertFalse(wide.stacked)
            XCTAssertEqual(wide.limits + 32 + size.side + wide.history, 1252)
            for width in stride(from: CGFloat(450), through: 1252, by: 4) {
                let plan = layout.columns(width: width)
                XCTAssertGreaterThanOrEqual(plan.limits, 248)
                XCTAssertGreaterThanOrEqual(plan.history, 388)
                if plan.stacked {
                    XCTAssertEqual(plan.history, width)
                    if !plan.single { XCTAssertEqual(plan.limits + 16 + size.side, width) }
                } else {
                    XCTAssertEqual(plan.limits + 32 + size.side + plan.history, width)
                }
            }
        }
    }

    @MainActor
    func testSingleSurfaceReturnsToItsPanelAndIgnoresAnOldSlot() throws {
        _ = NSApplication.shared
        let model = DashboardModel(demo: true)
        let monitor = LocalMonitor(model: model)
        monitor.neon.enabled = true
        monitor.neon.ignoreClicks = true
        monitor.neon.opacity = 0
        monitor.neon.positions = ["saved": CGPoint(x: 200, y: 300)]
        let saved = monitor.neon
        let first = NSView(frame: NSRect(x: 0, y: 0, width: 376, height: 376))
        let replacement = NSView(frame: first.frame)
        monitor.dashboardInFullScreen = true
        monitor.attachCockpit(to: first)
        monitor.start()
        defer { monitor.stop() }
        let surface = try XCTUnwrap(first.subviews.first)
        XCTAssertEqual(first.subviews.count, 1)

        // Cmd-Tab can happen before SwiftUI dismantles the covered dashboard.
        monitor.dashboardInFullScreen = false
        XCTAssertTrue(first.subviews.isEmpty)
        let panel = try XCTUnwrap(surface.window as? NSPanel)
        XCTAssertTrue(panel.contentView === surface)
        XCTAssertTrue(panel.ignoresMouseEvents)
        let original = panel.frame
        monitor.dashboardInFullScreen = true
        XCTAssertFalse(panel.isVisible)
        XCTAssertTrue(first.subviews.first === surface)
        monitor.attachCockpit(to: replacement)
        monitor.detachCockpit(from: first)
        XCTAssertTrue(replacement.subviews.first === surface)
        XCTAssertFalse(panel.isVisible)

        // Opening a detail page removes the slot even though the window is full screen.
        monitor.detachCockpit(from: replacement)
        XCTAssertTrue(panel.contentView === surface)
        XCTAssertEqual(panel.frame, original)
        XCTAssertEqual(monitor.neon, saved)
        monitor.neon.enabled = false
        XCTAssertFalse(panel.isVisible)
        XCTAssertNil(surface.superview)
        monitor.attachCockpit(to: first)
        XCTAssertNil(monitor.neonDock)
    }

    @MainActor
    func testSummaryMountsOnlyWhenCockpitIsEnabledAndDashboardIsVisible() async throws {
        _ = NSApplication.shared
        let model = DashboardModel(demo: true)
        await model.start()
        defer { model.stop() }
        let monitor = LocalMonitor(model: model)
        let history = HistoryBook()
        await history.load(model)
        let content = OverviewSummary(model: model, book: history, metric: .constant(.output),
                                      monitor: monitor) { _ in }.frame(width: 1252)
        let host = NSHostingView(rootView: content)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1252, height: 340),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }

        func settle() async throws {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(80))
            host.layoutSubtreeIfNeeded()
        }
        try await settle()
        XCTAssertNil(monitor.neonDock)
        monitor.neon.enabled = true
        try await settle()
        XCTAssertNil(monitor.neonDock)
        monitor.dashboardInFullScreen = true
        try await settle()
        let dock = try XCTUnwrap(monitor.neonDock)
        XCTAssertEqual(dock.bounds.width, 340 + 2 * NeonBoard.margin, accuracy: 1)
        XCTAssertEqual(dock.convert(dock.bounds, to: host).minX + NeonBoard.margin, 329, accuracy: 1)
        monitor.neon.autoDock = false
        try await settle()
        XCTAssertNil(monitor.neonDock)
        monitor.neon.autoDock = true
        try await settle()
        XCTAssertNotNil(monitor.neonDock)
        monitor.dashboardInFullScreen = false
        try await settle()
        XCTAssertNil(monitor.neonDock)
        monitor.dashboardInFullScreen = true
        try await settle()
        XCTAssertNotNil(monitor.neonDock)
        monitor.neon.enabled = false
        try await settle()
        XCTAssertNil(monitor.neonDock)
    }
}
