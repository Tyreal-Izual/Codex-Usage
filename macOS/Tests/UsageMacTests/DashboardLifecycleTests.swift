import XCTest
import Observation
import SwiftUI
@testable import UsageMac

final class DashboardLifecycleTests: XCTestCase {
    @MainActor
    func testLiveScalePersistsAcrossLaunchAndIgnoresHistoricalPeaks() async throws {
        let fixture = ModelFixture()
        defer { fixture.close() }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: fixture.name))
        let model = fixture.model
        await model.start()
        let ready = await eventually { model.canRefresh }
        XCTAssertTrue(ready)
        fixture.client.heldReports = ["mac-live"]
        let monitor = LocalMonitor(model: model, defaults: defaults)
        defer { monitor.stop() }
        monitor.options.showSystem = false
        monitor.options.showNetwork = false
        monitor.options.redline = 600
        monitor.showPanel(true)
        let waiting = await eventually { !fixture.client.held.isEmpty }
        XCTAssertTrue(waiting)
        let call = try XCTUnwrap(fixture.client.held.first)
        fixture.client.held.removeFirst()
        call.1.resume(returning: .object(["peak": .number(999), "sources": .object([
            "codex": .object(["speed": .number(120), "estimated": .bool(true)]),
            "claude": .object(["speed": .number(50)]), "desktop": .object(["speed": .number(30)])
        ])]))
        let updated = await eventually { monitor.data != .null }
        XCTAssertTrue(updated)
        XCTAssertEqual(monitor.badge.steps, 32)
        XCTAssertEqual(monitor.speedScale(), 200)
        XCTAssertEqual(monitor.speedScale(for: "claude"), 80)
        monitor.showPanel(false)
        let reopened = LocalMonitor(model: model, defaults: defaults)
        XCTAssertEqual(reopened.speedScale(), 200)
        var profile = OrbProfile()
        profile.orbSource = "codex"
        profile.redline = 450
        XCTAssertEqual(reopened.speedScale(for: profile), 120)
        reopened.options.automaticScale = false
        XCTAssertEqual(reopened.speedScale(), 600)
        XCTAssertEqual(reopened.speedScale(for: profile), 450)
        reopened.options.automaticScale = true
        reopened.resetSpeedPeak(for: "all")
        let reset = LocalMonitor(model: model, defaults: defaults)
        XCTAssertEqual(reset.speedPeaks["all"], 0)
        XCTAssertEqual(reset.speedScale(for: profile), 120)
    }

    @MainActor
    func testLiveDevicesPersistIndependentlyAndAlwaysKeepOneDevice() {
        let suite = "LiveDeviceTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        func reopen() -> DashboardModel { DashboardModel(defaults: defaults, demo: false, client: FakeCollectorConnection()) }
        let model = reopen()
        model.sshHosts = ["local", "pc"]
        XCTAssertEqual(model.liveDevices, [.local, .remote("local"), .remote("pc")])
        model.selectedUsageScope = .remote("pc")
        model.setLiveDevice(.remote("pc"), enabled: false)
        model.setLiveDevice(.local, enabled: false)
        model.setLiveDevice(.remote("local"), enabled: false)
        let restored = reopen()
        XCTAssertEqual(restored.liveDevices, [.remote("local")])
        XCTAssertEqual(restored.usageScope, .remote("pc"))
        restored.sshHosts.removeFirst()
        XCTAssertEqual(restored.liveDevices, [.local])
        restored.sshHosts = []
        XCTAssertTrue(reopen().excludedLiveDevices.isEmpty)
    }

    @MainActor
    func testLiveRequestSendsOnlySelectedDevicesAndSkipsTrafficOnly() async throws {
        let fixture = ModelFixture()
        defer { fixture.close() }
        let model = fixture.model
        model.sshHosts = ["lab", "pc"]
        model.selectedUsageScope = .local
        model.setLiveDevice(.remote("pc"), enabled: false)
        model.setLiveDevice(.local, enabled: false)
        await model.start()
        let ready = await eventually { model.canRefresh }
        XCTAssertTrue(ready)
        _ = try await model.localActivity(traffic: false, compact: true)
        let live = fixture.client.requests.last?.values
        XCTAssertEqual(live?["live_hosts"], .array([.string("lab")]))
        XCTAssertEqual(live?["live_local"], .bool(false))
        XCTAssertEqual(live?["sshNames"], .null)
        XCTAssertEqual(live?["reportMaxModels"], .integer(16))
        _ = try await model.localActivity(traffic: false, compact: true, mockRun: "sample",
                                          schedule: ReportSchedule(maxModels: 3), previewSections: [.models])
        XCTAssertEqual(fixture.client.requests.last?.values["reportMaxModels"], .integer(3))
        _ = try await model.localActivity(traffic: false, compact: true, board: "all", sshNames: "board")
        XCTAssertEqual(fixture.client.requests.last?.values["sshNames"], .string("board"))
        _ = try await model.localActivity(traffic: true, compact: true, trafficOnly: true, sshNames: "all")
        XCTAssertEqual(fixture.client.requests.last?.values["sshNames"], .null)
        XCTAssertEqual(fixture.client.requests.last?.values["live_hosts"], .array([]))
        XCTAssertEqual(model.usageScope, .local)
    }

    @MainActor
    func testUsageScopePreferenceSurvivesRestartAndDoesNotCollideWithHostNames() {
        let suite = "UsageScopeTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        func reopen() -> DashboardModel { DashboardModel(defaults: defaults, demo: false, client: FakeCollectorConnection()) }
        let first = reopen()
        XCTAssertEqual(first.selectedUsageScope, .combined)
        first.sshHosts = ["all", "local"]
        XCTAssertEqual(first.usageScope, .combined)
        for selection in [UsageScope.local, .remote("local"), .remote("all"), .combined] {
            first.selectedUsageScope = selection
            XCTAssertEqual(reopen().usageScope, selection)
        }
        first.selectedUsageScope = .remote("all")
        first.sshHosts = ["local"]
        XCTAssertEqual(reopen().usageScope, .combined)
        defaults.set("ssh:missing", forKey: "codexUsageScope")
        let repaired = reopen()
        XCTAssertEqual(repaired.usageScope, .combined)
        repaired.sshHosts.append("missing")
        XCTAssertEqual(reopen().usageScope, .combined)
    }

    @MainActor
    func testUsageScopeTracksHostSelectionAcrossReportsAndRemoval() {
        let fixture = ModelFixture()
        defer { fixture.close() }
        let model = fixture.model
        XCTAssertEqual(model.usageScope, .local)
        model.sshHosts = ["devbox", "other"]
        XCTAssertEqual(model.usageScope, .combined)
        model.selectedUsageScope = .local
        XCTAssertEqual(model.usageScope, .local)
        model.selectedUsageScope = .remote("devbox")
        model.sshHosts.removeAll { $0 == "other" }
        XCTAssertEqual(model.usageScope, .remote("devbox"))
        model.sshHosts = ["other"]
        XCTAssertEqual(model.usageScope, .combined)
        model.sshHosts = []
        XCTAssertEqual(model.usageScope, .local)
    }

    @MainActor
    func testSSHHostsAreOptInAndRemovedHostReportIsClearedFromExport() async throws {
        let fixture = ModelFixture()
        defer { fixture.close() }
        let model = fixture.model
        await model.start()
        let ready = await eventually { model.canRefresh }
        XCTAssertTrue(ready)
        XCTAssertNil(model.reports[.hosts])
        XCTAssertNil(model.reports[.claudeHosts])
        model.sshHosts = ["fixture"]
        let added = await eventually { model.reports[.hosts] != nil && model.reports[.claudeHosts] != nil && model.canRefresh }
        XCTAssertTrue(added)
        let configuration = fixture.client.requests.last { $0.action == "configure" }
        XCTAssertEqual(configuration?.values["ssh_hosts"], .array([.string("fixture")]))
        model.sshHosts = []
        let removed = await eventually { model.reports[.hosts] == nil && model.reports[.claudeHosts] == nil && model.canRefresh }
        XCTAssertTrue(removed)
        let snapshot = try JSONDecoder().decode(JSONValue.self, from: model.exportData())
        XCTAssertEqual(snapshot["reports"]["host-usage"], .null)
        XCTAssertEqual(snapshot["reports"]["claude-host-usage"], .null)
    }

    @MainActor
    func testOnlyManualRefreshForcesAllEnabledReportsIncludingRadarAndHosts() async {
        let fixture = ModelFixture()
        defer { fixture.close() }
        let model = fixture.model, client = fixture.client
        model.sshHosts = ["fixture"]
        await model.start()
        let ready = await eventually { model.canRefresh }
        XCTAssertTrue(ready)
        for force in [false, true, false] {
            client.requests.removeAll()
            model.refresh(force: force)
            let finished = await eventually { model.canRefresh }
            XCTAssertTrue(finished)
            XCTAssertEqual(client.requests.count, Report.allCases.count)
            XCTAssertEqual(Set(client.requests.compactMap { $0.values["report"]?.text }),
                           Set(Report.allCases.map(\.rawValue)))
            for request in client.requests {
                XCTAssertEqual(request.values["force"], .bool(force))
                XCTAssertEqual(request.action, request.values["report"] == .string("radar") ? "radar" : "report")
            }
        }
    }

    @MainActor
    func testHostChangesOnlyRefreshHostReportsAfterLatestConfiguration() async {
        let fixture = ModelFixture()
        defer { fixture.close() }
        let model = fixture.model, client = fixture.client
        await model.start()
        let ready = await eventually { model.canRefresh }
        XCTAssertTrue(ready)
        client.requests.removeAll()
        client.holdNextConfigure = true
        model.sshHosts = ["old"]
        model.sshHosts = ["new"]
        XCTAssertFalse(model.canRefresh)
        let configuring = await eventually { client.held.count == 1 }
        XCTAssertTrue(configuring)
        model.refresh(reports: [.hosts])
        XCTAssertTrue(model.pending.isEmpty)
        XCTAssertEqual(client.requests.map(\.action), ["configure"])
        XCTAssertEqual(client.requests.first?.values["ssh_hosts"], .array([.string("new")]))
        client.releaseFirst()
        let done = await eventually { model.canRefresh }
        XCTAssertTrue(done)
        XCTAssertEqual(client.requests.count, 3)
        XCTAssertEqual(Set(client.requests.compactMap { $0.values["report"]?.text }), ["host-usage", "claude-host-usage"])
    }

    @MainActor
    func testFailedConfigurationStopsPollingPreviousHosts() async {
        let fixture = ModelFixture()
        defer { fixture.close() }
        let model = fixture.model, client = fixture.client
        model.sshHosts = ["old"]
        await model.start()
        let ready = await eventually { model.canRefresh }
        XCTAssertTrue(ready)
        client.requests.removeAll()
        client.rejectConfiguration = true
        model.sshHosts = ["new"]
        let stopped = await eventually { model.needsReconnect }
        XCTAssertTrue(stopped)
        model.refresh()
        XCTAssertTrue(model.pending.isEmpty)
        XCTAssertNil(model.reports[.hosts])
        XCTAssertNotNil(model.reports[.local])
        XCTAssertEqual(client.requests.map(\.action), ["configure"])
    }

    @MainActor
    func testHostErrorsStayWithTheirOwnReportAndClearWhenDisabled() async throws {
        let fixture = ModelFixture()
        defer { fixture.close() }
        let model = fixture.model, client = fixture.client
        model.sshHosts = ["fixture"]
        client.failNextReports = ["claude-host-usage"]
        await model.start()
        let ready = await eventually { model.canRefresh }
        XCTAssertTrue(ready)
        XCTAssertNil(model.reportState(.hosts).error)
        XCTAssertNotNil(model.reportState(.claudeHosts).error)
        let snapshot = try JSONDecoder().decode(JSONValue.self, from: model.exportData())
        XCTAssertEqual(snapshot["errors"]["claude-host-usage"].text, model.reportState(.claudeHosts).error)
        model.claudeEnabled = false
        XCTAssertNil(model.reportState(.claudeHosts).error)
        XCTAssertFalse(model.offersReconnect)
    }

    @MainActor
    func testSourceObservationIsIsolatedAndFullExportRetainsEveryField() async throws {
        let model = DashboardModel(demo: true)
        await model.start()
        defer { model.stop() }
        let unrelated = expectation(description: "Local updates must not invalidate Claude")
        unrelated.isInverted = true
        withObservationTracking { _ = model.reportState(.claude).data } onChange: { unrelated.fulfill() }
        let value: JSONValue = .object(["extra": .array([.integer(42), .string("preserved")])])
        model.reports[.local] = value
        await fulfillment(of: [unrelated], timeout: 0.05)
        XCTAssertTrue(model.loadedReports.contains(.local))
        let exported = try JSONDecoder().decode(JSONValue.self, from: model.exportData())
        XCTAssertEqual(exported["reports"]["local-usage"], value)
        model.reports.removeValue(forKey: .local)
        XCTAssertNil(model.reportState(.local).data)
        XCTAssertFalse(model.loadedReports.contains(.local))
    }

    @MainActor
    func testUnchangedReportStillRefreshesWithoutInvalidatingReportObservers() async throws {
        let fixture = ModelFixture()
        defer { fixture.close() }
        await fixture.model.start()
        let ready = await eventually { fixture.model.canRefresh }
        XCTAssertTrue(ready)
        let before = fixture.model.reports[.local]
        let checkedAt = fixture.model.updated[.local]
        let requests = fixture.client.requests.count
        let changed = expectation(description: "Unchanged data must not invalidate report views")
        changed.isInverted = true
        withObservationTracking { _ = fixture.model.reports[.local] } onChange: { changed.fulfill() }
        fixture.model.refresh(reports: [.local])
        let refreshed = await eventually { fixture.model.canRefresh }
        XCTAssertTrue(refreshed)
        await fulfillment(of: [changed], timeout: 0.05)
        XCTAssertEqual(fixture.client.requests.count, requests + 1)
        XCTAssertEqual(fixture.model.reports[.local], before)
        XCTAssertNotEqual(fixture.model.updated[.local], checkedAt)
    }

    @MainActor
    func testIsolatedTimeoutKeepsPollingAndRecoveryUntilNextReply() async throws {
        let fixture = ModelFixture()
        defer { fixture.close() }
        fixture.model.interval = 3
        fixture.model.automatic = true
        fixture.client.failNextReports = ["online-usage"]
        await fixture.model.start()
        let loaded = await eventually { fixture.model.canRefresh }
        XCTAssertTrue(loaded)
        let local = fixture.model.reports[.local]
        XCTAssertTrue(fixture.model.connected)
        XCTAssertNil(fixture.model.connectionError)
        XCTAssertNotNil(fixture.model.errors[.online])
        XCTAssertTrue(fixture.model.offersReconnect)
        let recovered = await eventually { fixture.model.errors[.online] == nil && fixture.model.canRefresh }
        XCTAssertTrue(recovered, "Automatic polling must continue after an isolated timeout")
        XCTAssertFalse(fixture.model.offersReconnect)
        XCTAssertEqual(fixture.client.starts, 1)
        XCTAssertEqual(fixture.model.reports[.local], local)
    }

    @MainActor
    func testIntervalChangeReplacesTheCurrentLongSleep() async throws {
        let fixture = ModelFixture()
        defer { fixture.close() }
        fixture.model.interval = 300
        fixture.model.automatic = true
        await fixture.model.start()
        let loaded = await eventually { fixture.model.canRefresh }
        XCTAssertTrue(loaded)
        let count = fixture.client.requests.count
        fixture.model.interval = 3
        let refreshed = await eventually { fixture.client.requests.count > count }
        XCTAssertTrue(refreshed, "The old 300-second sleep must be cancelled")
    }

    @MainActor
    func testAppOwnedStartupSurvivesCancelledWindowTask() async throws {
        let fixture = ModelFixture()
        defer { fixture.close() }
        let delegate = AppDelegate(model: fixture.model)
        fixture.client.holdNextHello = true
        let windowTask = Task {
            delegate.applicationDidFinishLaunching(Notification(name: Notification.Name("testLaunch")))
            try? await Task.sleep(for: .seconds(30))
        }
        defer { windowTask.cancel() }
        let waiting = await eventually { fixture.client.held.count == 1 }
        XCTAssertTrue(waiting)
        XCTAssertTrue(fixture.model.connecting)
        XCTAssertFalse(fixture.model.needsReconnect)
        windowTask.cancel()
        await windowTask.value
        fixture.client.releaseFirst()
        let ready = await eventually { fixture.model.canRefresh }
        XCTAssertTrue(ready)
        XCTAssertFalse(fixture.model.needsReconnect)
        XCTAssertFalse(fixture.model.reports.isEmpty)
    }

    @MainActor
    func testLaunchWithoutAWindowStartsAndTerminationStopsCollectors() async throws {
        let fixture = ModelFixture()
        defer { fixture.close() }
        let delegate = AppDelegate(model: fixture.model)
        XCTAssertTrue(delegate.model === fixture.model)
        delegate.applicationDidFinishLaunching(Notification(name: Notification.Name("testLaunch")))
        let ready = await eventually { delegate.model.canRefresh }
        XCTAssertTrue(ready)
        XCTAssertEqual(fixture.client.starts, 1)
        delegate.applicationWillTerminate(Notification(name: Notification.Name("testTermination")))
        XCTAssertFalse(fixture.model.connected)
        XCTAssertTrue(fixture.model.pending.isEmpty)
    }

    @MainActor
    func testFastRefreshDoesNotShowDelayedReconnect() async throws {
        let fixture = ModelFixture()
        defer { fixture.close() }
        await fixture.model.start()
        XCTAssertFalse(fixture.model.offersReconnect)
        let ready = await eventually { fixture.model.canRefresh }
        XCTAssertTrue(ready)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(fixture.model.offersReconnect)
        XCTAssertFalse(fixture.model.collectionIsSlow)
    }

    @MainActor
    func testOtherSourceRefreshesDoNotResetTheSlowRequestsDeadline() async throws {
        let fixture = ModelFixture()
        defer { fixture.close() }
        fixture.client.heldReports = ["local-usage"]
        await fixture.model.start()
        let poll = Task {
            while !Task.isCancelled {
                fixture.model.refresh(reports: [.online])
                do { try await Task.sleep(for: .milliseconds(20)) }
                catch { return }
            }
        }
        defer { poll.cancel() }
        let slow = await eventually { fixture.model.offersReconnect }
        XCTAssertTrue(slow)
        poll.cancel()
        fixture.client.releaseFirst()
        let ready = await eventually { fixture.model.canRefresh }
        XCTAssertTrue(ready)
        XCTAssertFalse(fixture.model.offersReconnect)
    }

    @MainActor
    func testBusyCollectorCanBeReconnectedWithoutWaitingForTimeout() async throws {
        let fixture = ModelFixture()
        defer { fixture.close() }
        await fixture.model.start()
        let loaded = await eventually { fixture.model.canRefresh }
        XCTAssertTrue(loaded)

        // Check the initial state in the same main-actor turn as refresh.
        // Waiting for the fake client can take longer than the reconnect delay.
        fixture.client.heldReports = ["local-usage"]
        fixture.model.refresh(reports: [.local])
        XCTAssertTrue(fixture.model.pending.contains(.local))
        XCTAssertFalse(fixture.model.canRefresh)
        XCTAssertFalse(fixture.model.offersReconnect)

        let pending = await eventually { fixture.client.held.count == 1 }
        XCTAssertTrue(pending)
        let slow = await eventually { fixture.model.offersReconnect }
        XCTAssertTrue(slow)
        XCTAssertFalse(fixture.model.canRefresh)
        fixture.client.heldReports = []
        await fixture.model.reconnect()
        let ready = await eventually { fixture.model.canRefresh }
        XCTAssertTrue(ready)
        XCTAssertFalse(fixture.model.offersReconnect)
        XCTAssertEqual(fixture.client.starts, 2)
    }

    @MainActor
    func testSourceEditsDuringStartupAndReconnectAreAppliedBeforeRefreshing() async throws {
        for reconnecting in [false, true] {
            let fixture = ModelFixture()
            defer { fixture.close() }
            let model = fixture.model, client = fixture.client
            model.sources = ["codex"]
            if reconnecting {
                await model.start()
                let loaded = await eventually { model.canRefresh }
                XCTAssertTrue(loaded)
            }
            client.requests.removeAll()
            client.holdNextConfigure = true
            let connecting = Task {
                if reconnecting { await model.reconnect() }
                else { await model.start() }
            }
            let held = await eventually { client.held.count == 1 }
            XCTAssertTrue(held)
            XCTAssertTrue(model.connecting)
            model.sources = ["claude"]
            client.releaseFirst()
            await connecting.value
            let ready = await eventually { model.canRefresh }
            XCTAssertTrue(ready)
            let configurations = client.requests.filter { $0.action == "configure" }
            XCTAssertEqual(configurations.count, 2)
            XCTAssertEqual(configurations.last?.values["sources"], .array([.string("claude")]))
            XCTAssertEqual(Set(model.reports.keys), [.claude])
            XCTAssertEqual(client.requests.filter { $0.action == "report" }.map { $0.values["report"]?.text }, ["claude-usage"])
        }
    }

    @MainActor
    func testSupersededConfigurationReplyCannotUndoLatestSelection() async throws {
        let fixture = ModelFixture()
        defer { fixture.close() }
        let model = fixture.model, client = fixture.client
        await model.start()
        let loaded = await eventually { model.canRefresh }
        XCTAssertTrue(loaded)
        client.holdNextConfigure = true
        model.sources.remove("radar")
        let held = await eventually { client.held.count == 1 }
        XCTAssertTrue(held)
        model.sources.remove("isambard")
        let applied = await eventually {
            client.requests.last(where: { $0.action == "configure" })?.values["sources"] == .array([.string("claude"), .string("codex")])
                && model.canRefresh
        }
        XCTAssertTrue(applied)
        client.releaseFirst()
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertNil(model.reports[.radar])
        XCTAssertNil(model.reports[.isambard])
        XCTAssertNil(model.connectionError)
    }

    @MainActor
    func testDisconnectPreservesSnapshotDisablesRefreshAndReconnects() async throws {
        let fixture = ModelFixture()
        defer { fixture.close() }
        let model = fixture.model, client = fixture.client
        await model.start()
        let loaded = await eventually { model.canRefresh }
        XCTAssertTrue(loaded)
        let snapshot = model.reports
        client.onDisconnect?("Helper exited")
        XCTAssertFalse(model.connected)
        XCTAssertFalse(model.connecting)
        XCTAssertFalse(model.canRefresh)
        XCTAssertTrue(model.needsReconnect)
        XCTAssertTrue(model.pending.isEmpty)
        XCTAssertEqual(model.connectionError, "Helper exited")
        XCTAssertEqual(model.reports, snapshot)
        let count = client.requests.count
        model.refresh(force: true)
        XCTAssertEqual(client.requests.count, count)
        await model.reconnect()
        let reloaded = await eventually { model.canRefresh }
        XCTAssertTrue(reloaded)
        XCTAssertFalse(model.needsReconnect)
        XCTAssertNil(model.connectionError)
        XCTAssertEqual(client.starts, 2)
    }

    @MainActor
    func testOverviewManualRefreshDuringHistoryLoadRechecksAfterTheActiveRead() async throws {
        let fixture = ModelFixture()
        defer { fixture.close() }
        let model = fixture.model, client = fixture.client
        await model.start()
        let ready = await eventually { model.canRefresh }
        XCTAssertTrue(ready)
        client.heldReports = ["mac-history"]
        let book = HistoryBook()
        let root = OverviewSummary(model: model, book: book, metric: .constant(.output)) { _ in }
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 862, height: 320),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: root)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let checkingCache = await eventually { client.held.count == 1 }
        guard checkingCache else { return XCTFail("Overview did not request history") }
        XCTAssertTrue(client.held[0].0.values["cached"]?.flag == true)
        client.releaseFirst()
        let scanning = await eventually { client.held.count == 1 }
        guard scanning else { return XCTFail("Overview did not scan after the cache read") }
        XCTAssertTrue(book.loading)
        model.refresh(force: true)
        host.layoutSubtreeIfNeeded()
        let refreshed = await eventually { model.canRefresh }
        XCTAssertTrue(refreshed)
        XCTAssertEqual(client.held.count, 1)
        client.heldReports = []
        client.releaseFirst()
        let forced = await eventually {
            client.requests.contains { $0.values["report"]?.text == "mac-history" && $0.values["force"]?.flag == true }
        }
        XCTAssertTrue(forced, "Manual refresh must not be dropped during the first history scan")
    }

    @MainActor
    func testHistoryDropsInFlightReplyEvenAfterTimeZoneRoundTrip() async throws {
        let fixture = ModelFixture()
        defer { fixture.close() }
        await fixture.model.start()
        let book = HistoryBook()
        let initial = TimeZone.current
        let alternative = try XCTUnwrap(TimeZone(secondsFromGMT: initial.secondsFromGMT() == 0 ? 28800 : 0))
        fixture.client.heldReports = ["mac-history"]
        let pending = Task { await book.load(fixture.model, force: true) }
        let held = await eventually { !fixture.client.held.isEmpty }
        XCTAssertTrue(held)
        XCTAssertEqual(fixture.client.held.first?.0.values["timeZone"]?.text, initial.identifier)
        book.syncTimeZone(alternative)
        book.syncTimeZone(initial)
        fixture.client.releaseFirst()
        await pending.value
        XCTAssertEqual(book.data, .null)
        XCTAssertFalse(book.loading)
        fixture.client.heldReports = []
        await book.load(fixture.model)
        XCTAssertNotEqual(book.data, .null)
        let requests = fixture.client.requests.filter { $0.values["report"]?.text == "mac-history" }
        XCTAssertEqual(requests.map { $0.values["cached"]?.flag }, [false, true, false])
        XCTAssertTrue(requests.allSatisfy { $0.values["timeZone"]?.text == initial.identifier })
    }

    @MainActor
    func testHistoryChangesCoalesceWithoutConfiguringOrRefreshingOtherSources() async throws {
        let fixture = ModelFixture()
        defer { fixture.close() }
        let model = fixture.model, client = fixture.client
        await model.start()
        let loaded = await eventually { model.canRefresh }
        XCTAssertTrue(loaded)
        let count = client.requests.count
        model.days = 31
        model.days = 32
        model.days = 33
        XCTAssertEqual(client.requests.count, count)
        let refreshed = await eventually { client.requests.count >= count + 3 && model.pending.isEmpty }
        XCTAssertTrue(refreshed)
        let requests = Array(client.requests.dropFirst(count))
        XCTAssertEqual(requests.count, 3)
        XCTAssertTrue(requests.allSatisfy { $0.action == "report" && $0.values["days"]?.number == 33 })
        XCTAssertEqual(Set(requests.compactMap { $0.values["report"]?.text }), ["local-usage", "claude-usage", "api-usage"])
    }

    @MainActor
    func testOldHistoryReplyCannotOverwriteNewRequestOrClearItsPendingState() async throws {
        let fixture = ModelFixture()
        defer { fixture.close() }
        let model = fixture.model, client = fixture.client
        client.heldReports = ["local-usage"]
        await model.start()
        let first = await eventually { client.held.count == 1 }
        XCTAssertTrue(first)
        model.days = 31
        let replacement = await eventually { client.held.count == 2 }
        XCTAssertTrue(replacement)
        client.releaseFirst()
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(model.pending.contains(.local))
        XCTAssertNil(model.reports[.local])
        client.releaseFirst()
        let done = await eventually { model.pending.isEmpty }
        XCTAssertTrue(done)
        XCTAssertEqual(model.reports[.local]?["days"].number, 31)
    }

    @MainActor
    func testInterruptedHandshakeCannotStopNewConnection() async throws {
        let fixture = ModelFixture()
        defer { fixture.close() }
        let model = fixture.model, client = fixture.client
        client.holdNextHello = true
        let oldStart = Task { await model.start() }
        let waiting = await eventually { client.held.count == 1 }
        XCTAssertTrue(waiting)
        model.stop()
        await model.start()
        await oldStart.value
        let ready = await eventually { model.canRefresh }
        XCTAssertTrue(ready)
        XCTAssertNil(model.connectionError)
        XCTAssertEqual(client.starts, 2)
    }

    @MainActor
    func testDisconnectDuringHandshakeEndsConnectingState() async throws {
        let fixture = ModelFixture()
        defer { fixture.close() }
        fixture.client.holdNextHello = true
        let start = Task { await fixture.model.start() }
        let waiting = await eventually { fixture.client.held.count == 1 }
        XCTAssertTrue(waiting)
        fixture.client.onDisconnect?("Handshake disconnected")
        await start.value
        XCTAssertFalse(fixture.model.connected)
        XCTAssertFalse(fixture.model.connecting)
        XCTAssertTrue(fixture.model.needsReconnect)
        XCTAssertEqual(fixture.model.connectionError, "Handshake disconnected")
    }

    @MainActor
    func testCancelledStartupCleansUpWithoutShowingConnectionFailure() async throws {
        let fixture = ModelFixture()
        defer { fixture.close() }
        fixture.client.holdNextHello = true
        let start = Task { await fixture.model.start() }
        let waiting = await eventually { fixture.client.held.count == 1 }
        XCTAssertTrue(waiting)
        start.cancel()
        fixture.client.releaseFirst()
        await start.value
        XCTAssertFalse(fixture.model.connected)
        XCTAssertFalse(fixture.model.connecting)
        XCTAssertFalse(fixture.model.canRefresh)
        XCTAssertNil(fixture.model.connectionError)
        XCTAssertTrue(fixture.model.offersReconnect)
    }
}

@MainActor
private func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<600 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return false
}

@MainActor
private final class ModelFixture {
    let name = "UsageMacTests." + UUID().uuidString
    let client = FakeCollectorConnection()
    let model: DashboardModel
    init() {
        let defaults = UserDefaults(suiteName: name)!
        defaults.set(["codex", "claude", "isambard", "radar"], forKey: "sources")
        defaults.set(false, forKey: "automatic")
        model = DashboardModel(defaults: defaults, demo: false, client: client, reconnectDelay: .milliseconds(80))
    }
    func close() {
        model.stop()
        UserDefaults.standard.removePersistentDomain(forName: name)
    }
}

@MainActor
private final class FakeCollectorConnection: CollectorConnection {
    struct Request {
        let action: String
        let values: [String: JSONValue]
        var result: JSONValue {
            if action == "hello" { return .object(["protocol": .number(1), "admin_enabled": .bool(true)]) }
            if action == "report" { return .object(["data": .object(["ok": .bool(true), "days": values["days"] ?? .null])]) }
            return .object(["ok": .bool(true)])
        }
    }
    var onDisconnect: ((String) -> Void)?
    var starts = 0
    var requests: [Request] = []
    var heldReports: Set<String> = []
    var failNextReports: Set<String> = []
    var holdNextHello = false
    var holdNextConfigure = false
    var rejectConfiguration = false
    var held: [(Request, CheckedContinuation<JSONValue, Error>)] = []
    func start() { starts += 1 }
    func request(_ action: String, values: [String: JSONValue]) async throws -> JSONValue {
        let request = Request(action: action, values: values)
        requests.append(request)
        if action == "configure" && rejectConfiguration { throw BridgeError.message("Rejected") }
        if action == "report", let report = values["report"]?.text,
           failNextReports.remove(report) != nil { throw BridgeError.reportTimeout }
        let holdHello = action == "hello" && holdNextHello
        let holdConfigure = action == "configure" && holdNextConfigure
        if holdHello || holdConfigure || heldReports.contains(values["report"]?.text ?? "") {
            if holdHello { holdNextHello = false }
            if holdConfigure { holdNextConfigure = false }
            return try await withCheckedThrowingContinuation { held.append((request, $0)) }
        }
        return request.result
    }
    func releaseFirst() {
        guard !held.isEmpty else { return }
        let (request, continuation) = held.removeFirst()
        continuation.resume(returning: request.result)
    }
    func stop() {
        let pending = held
        held.removeAll()
        pending.forEach { $0.1.resume(throwing: CancellationError()) }
    }
}
