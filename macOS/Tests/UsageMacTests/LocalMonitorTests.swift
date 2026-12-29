import AppKit
import SwiftUI
import XCTest
@testable import UsageMac

final class LocalMonitorTests: XCTestCase {
    func testSelectedDeviceHealthDoesNotTreatDisconnectionAsIdle() {
        let data = JSONValue.object(["devices": .object([
            "lab": .object(["state": .string("online")]),
            "pc": .object(["state": .string("offline")]),
            "other": .object(["state": .string("delayed")])
        ])])
        XCTAssertEqual(LiveDeviceStatus.onlineCount(devices: [.local], data: .null), 0)
        XCTAssertEqual(LiveDeviceStatus.onlineCount(devices: [.remote("pc"), .remote("other")], data: data), 0)
        XCTAssertEqual(LiveDeviceStatus.onlineCount(devices: [.local, .remote("lab"), .remote("pc")], data: data), 2)
        XCTAssertEqual(LiveDeviceStatus.reading(speed: 0, phase: "generating", language: .zh), "生成中")
        XCTAssertEqual(LiveDeviceStatus.reading(speed: 0, phase: "tools", language: .zh), "工具执行中")
        XCTAssertEqual(LiveDeviceStatus.reading(speed: 0, phase: "idle", language: .en), "Online · idle")
        XCTAssertEqual(LiveDeviceStatus.reading(speed: 34, phase: "tools", language: .en), "34 tok/s")
    }

    @MainActor
    func testSettingsWindowFitsContentAndOnlyMovesItsTopToStayOnScreen() {
        let screen = CGRect(x: -1500, y: 30, width: 1500, height: 900)
        let current = CGRect(x: -1200, y: 160, width: 704, height: 660)
        let small = SettingsFormObserver.fittedFrame(current: current, visible: screen, content: 417, chrome: 80)
        XCTAssertEqual(small.maxY, current.maxY)
        XCTAssertEqual(small.height, 497)
        XCTAssertEqual(small.minX, current.minX)
        let large = SettingsFormObserver.fittedFrame(current: small, visible: screen, content: 1200, chrome: 80)
        XCTAssertTrue(screen.contains(large))
        XCTAssertEqual(large.height, 880)
        XCTAssertEqual(large.maxY, 920)
        let fit = StatusMenuController.fittedFrame(current, height: 419)
        XCTAssertEqual(fit.height, 419)
        XCTAssertEqual(fit.maxY, current.maxY)
        XCTAssertEqual(StatusMenuController.fittedFrame(current, height: 1400), current)
    }

    func testChangingMeterSizeKeepsSavedCenters() {
        var options = MeterOptions()
        options.rememberPosition(CGPoint(x: 410, y: 230), on: "screen")
        let x = 410 + MeterOptions.panelSide(options.diameter)/2
        for size in [164.0, 192.0, 80.0, 140.0] {
            options.diameter = size
            XCTAssertEqual((options.positions["screen"]?.first ?? 0) + MeterOptions.panelSide(size)/2, x)
        }
    }

    func testPriceTableShowsActivePeriodAndContextRate() throws {
        let data = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
        {"models":[{"provider":"openai","id":"test","prices":{"input":1},
        "ultrafast":{"prices":{"input":6},"periods":[{"to":"2027-03-01T08:00Z","prices":{"input":3},
        "tiers":[{"above":272000,"input":6}]}]}}]}
        """#.utf8))
        let boundary = try XCTUnwrap(ISO8601DateFormatter().date(from: "2027-03-01T08:00:00Z"))
        let promo = ModelPrice.rows(data, mode: .ultrafast, now: boundary.addingTimeInterval(-1))
        XCTAssertEqual(promo.map(\.above), [0, 272000])
        XCTAssertEqual(promo.map { $0.rate("input") }, ["3", "6"])
        XCTAssertEqual(ModelPrice.rows(data, mode: .ultrafast, now: boundary).first?.rate("input"), "6")
        XCTAssertTrue(ModelPrice.rows(data, mode: .fast, now: boundary).isEmpty)
    }

    @MainActor
    func testAllModelPricesIncludeFreeAliasesAndUTCOffPeakRates() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: root.appendingPathComponent("backend/model-prices.json")))
        let monday = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-21T01:00:00Z"))
        let rows = ModelPrice.rows(data, mode: .standard, now: monday)
        XCTAssertEqual(Set(rows.map(\.model)).count, 214)
        XCTAssertEqual(Set(rows.map(\.provider)).count, 13)
        let book = PriceBook(model: DashboardModel(demo: true), defaults: .standard)
        XCTAssertEqual(book.reportModelIDs, Set(rows.map(\.model)))
        XCTAssertTrue(book.reportModelIDs.contains("deepseek-v4-pro"))
        XCTAssertFalse(book.reportModelIDs.contains("k3"))
        XCTAssertEqual(Set(rows.map(\.id)).count, rows.count)
        XCTAssertEqual(rows.filter(\.free).count, 3)
        XCTAssertTrue(rows.filter(\.free).allSatisfy { $0.rate("output") == "0" })
        XCTAssertEqual(Set(rows.filter { $0.matches("Gemini 3.1 Pro (High)") }.map(\.model)), ["gemini-3.1-pro-preview"])
        XCTAssertEqual(rows.first { $0.model == "deepseek-v4-pro" }?.rate("output"), "3.96")
        let fixture = try Data(contentsOf: root.appendingPathComponent("tests/fixtures/price-windows.json"))
        for row in try JSONDecoder().decode([JSONValue].self, from: fixture) {
            let utc = row["utc"].text
            let date = try XCTUnwrap(ISO8601DateFormatter().date(from: String(utc.dropLast()) + ":00Z"))
            let prices = ModelPrice.rows(data, mode: .standard, now: date)
            let pro = try XCTUnwrap(prices.first { $0.model == "deepseek-v4-pro" })
            XCTAssertEqual(pro.prices["output"].number, row["output"].number, utc)
            XCTAssertEqual(pro.offPeak, row["output"].number == 1.98, utc)
        }
    }

    func testPriceBreakdownKeepsUnknownTierOutOfPricedSubtotal() {
        let data: JSONValue = .object(["modes": .object([
            "fast": .object(["requests": .integer(2), "cost": .number(1.5)]),
            "ultrafast": .object(["requests": .integer(1), "cost": .number(0), "unknown": .integer(1)])
        ])])
        let summary = CostSummary(rows: [data,data])
        XCTAssertEqual(summary.breakdown(.fast).amount, 3)
        XCTAssertEqual(summary.breakdown(.fast).requests, 4)
        XCTAssertEqual(summary.breakdown(.ultrafast).label(), "—")
    }

    @MainActor
    func testSettingsToolbarHasDistinctLocalizedPanesAndSymbols() {
        let pages = SettingsPage.allCases
        XCTAssertEqual(pages, [.general, .sources, .connections, .panel, .orb, .effects, .network, .prices, .api, .about])
        for language in Language.allCases {
            let titles = pages.map { $0.title(language) }
            XCTAssertEqual(Set(titles).count, pages.count)
            XCTAssertFalse(titles.contains(""))
        }
        for page in pages {
            XCTAssertNotNil(NSImage(systemSymbolName: page.symbol, accessibilityDescription: nil), page.rawValue)
        }
    }

    func testScreenPositionsPersistIndependentlyAndPreferredDisplayReturns() throws {
        var options = MeterOptions()
        options.rememberPosition(CGPoint(x: 120, y: 40), on: "one")
        options.rememberPosition(CGPoint(x: 75, y: 320), on: "two")
        let restored = MeterOptions.load(try JSONEncoder().encode(options))
        XCTAssertEqual(restored.positions["one"], [120, 40])
        XCTAssertEqual(restored.positions["two"], [75, 320])
        XCTAssertEqual(restored.displayID(available: ["one", "two"], main: "one"), "two")
        XCTAssertEqual(restored.displayID(available: ["one"], main: "one"), "one")
        XCTAssertEqual(restored.displayID(available: ["two", "one"], main: "one"), "two")
        XCTAssertEqual(restored.displayID(available: ["other"], main: "other"), "other")
        XCTAssertNil(restored.displayID(available: [], main: nil))
    }

    func testUnmovedOrbIgnoresKeyboardFocusUntilReset() {
        let options = MeterOptions()
        let screens = ["A", "B"]
        XCTAssertEqual(options.displayID(available: screens, main: "A"), "A")
        XCTAssertEqual(options.displayID(available: screens, main: "B", current: "A"), "A")
        XCTAssertEqual(options.displayID(available: screens, main: nil, current: "B"), "B")
        XCTAssertEqual(options.displayID(available: screens, main: "B"), "B")
    }

    func testUnpluggedPreferredDisplayKeepsOrbOnItsCurrentScreen() {
        var options = MeterOptions()
        options.rememberPosition(CGPoint(x: 100, y: 50), on: "B")
        options.rememberPosition(CGPoint(x: 200, y: 70), on: "C")
        XCTAssertEqual(options.displayID(available: ["B", "A"], main: "B", current: "A"), "A")
        XCTAssertEqual(options.displayID(available: ["B", "A"], main: nil, current: "A"), "A")
        XCTAssertEqual(options.displayID(available: ["B", "A", "C"], main: nil, current: "A"), "C")
        XCTAssertNil(options.displayID(available: [], main: nil, current: "A"))
    }

    @MainActor
    func testSamplingSessionSurvivesMenuOverlapButNotDisablingOrClosing() throws {
        let monitor = LocalMonitor(model: DashboardModel(demo: true))
        defer { monitor.stop() }
        monitor.options.showBarSpeed = false
        monitor.showNetworkPage(true)
        let first = try XCTUnwrap(monitor.trafficSession)
        monitor.showPanel(true)
        monitor.showNetworkPage(false)
        XCTAssertEqual(monitor.trafficSession, first)
        monitor.options.processTraffic = false
        XCTAssertNil(monitor.trafficSession)
        monitor.options.processTraffic = true
        let second = try XCTUnwrap(monitor.trafficSession)
        XCTAssertNotEqual(first, second)
        monitor.showPanel(false)
        XCTAssertNil(monitor.trafficSession)
        monitor.showNetworkPage(true)
        XCTAssertNotEqual(try XCTUnwrap(monitor.trafficSession), second)
    }

    func testTrafficSettingsDemandDoesNotStartLogOrCPUSampling() {
        var options = MeterOptions.load(Data(#"{"showBarSpeed":false,"showProjects":false}"#.utf8))
        func demand(page: Bool = true) -> MeterDemand {
            MeterDemand(options, panel: false, networkPage: page, started: true)
        }
        XCTAssertTrue(options.processTraffic)
        XCTAssertFalse(options.showProjects)
        XCTAssertFalse(demand().activity)
        XCTAssertFalse(demand().system)
        XCTAssertTrue(demand().interfaces)
        XCTAssertTrue(demand().processes)
        XCTAssertFalse(demand(page: false).interfaces)
        XCTAssertFalse(demand(page: false).processes)
        options.processTraffic = false
        XCTAssertTrue(demand().interfaces)
        XCTAssertFalse(demand().processes)
        options.floating = true
        XCTAssertFalse(demand(page: false).processes)
        options.processTraffic = true
        XCTAssertTrue(demand(page: false).processes)
        XCTAssertFalse(demand(page: false).interfaces)
        options.showNetwork = false
        XCTAssertFalse(demand().interfaces)
        XCTAssertFalse(demand().processes)
        XCTAssertFalse(demand(page: false).processes)
    }

    func testPriceSummaryKeepsUnpricedAndTinyAmountsSeparateFromZero() {
        let unavailable: JSONValue = .object(["requests": .integer(1), "unknown": .integer(1), "cost": .number(0)])
        let priced: JSONValue = .object(["requests": .integer(3), "cost": .number(7.1251),
                                         "costParts": .object(["input": .number(7.1251)])])
        XCTAssertEqual(CostSummary(rows: []).label(), "—")
        XCTAssertEqual(CostSummary(rows: [unavailable]).label(), "—")
        XCTAssertEqual(CostSummary.dollars(0), "US$0.00")
        XCTAssertEqual(CostSummary.dollars(0.0002), "<US$0.01")
        let sum = CostSummary(rows: [priced, priced, unavailable])
        XCTAssertEqual(sum.priced, 6)
        XCTAssertEqual(sum.unknown, 1)
        XCTAssertEqual(sum.parts["input"], sum.amount)
        XCTAssertEqual(sum.label(), "≥US$14.25")
        XCTAssertEqual(sum.label(compact: true), "≥$14.25")
    }

    func testChartFocusUsesSampleCentersAtEveryRange() throws {
        XCTAssertNil(ChartFocus(hover: 12, width: 0, count: 60))
        XCTAssertNil(ChartFocus(hover: 12, width: 300, count: 0))
        for n in [60, 120, 300] {
            let point = try XCTUnwrap(ChartFocus(hover: 81, width: 300, count: n))
            XCTAssertEqual(point.x, 300 * CGFloat(point.index) / CGFloat(n - 1), accuracy: 0.001)
            XCTAssertEqual(ChartFocus(hover: -1, width: 300, count: n)?.index, 0)
            XCTAssertEqual(ChartFocus(hover: 310, width: 300, count: n)?.index, n - 1)
        }
    }

    func testInvalidStoredRangesRecoverWithoutLosingPrivacyChoice() {
        let data = Data(#"{"minutes":-2,"orbSource":"old","style":"old","opacity":4,"showProjects":false}"#.utf8)
        let options = MeterOptions.load(data)
        XCTAssertEqual(options.minutes, 2)
        XCTAssertEqual(options.orbSource, "all")
        XCTAssertEqual(options.style, "led")
        XCTAssertEqual(options.opacity, 1)
        XCTAssertFalse(options.showProjects)
    }

    func testNetworkCounterResetsDoNotProduceMultiGigabyteSpikes() {
        XCTAssertEqual(MacSampler.byteDelta(1000, previous: 990), 10)
        XCTAssertEqual(MacSampler.byteDelta(9, previous: 1_500_000), 0)
        XCTAssertEqual(MacSampler.byteDelta(9, previous: 9), 0)
    }

    func testAccelerationRequiresAnExplicitTierAndRecognizesBothFastLevels() {
        for tier in ["priority", "Fast", "highspeed"] {
            XCTAssertEqual(AgentAcceleration(tier: tier), .fast)
        }
        for tier in ["superfast", "ultrafast", "Ultra-Fast", "super_fast"] {
            XCTAssertEqual(AgentAcceleration(tier: tier), .superfast)
        }
        for tier in ["", "default", "standard", "auto", "flex", "xhigh", "ultra", "unknown"] {
            XCTAssertNil(AgentAcceleration(tier: tier))
        }
    }

    @MainActor
    func testInspectorPlacementAndScale() {
        let screen = CGRect(x: -1440, y: 22, width: 1440, height: 820)
        let row = CGRect(x: -400, y: 90, width: 308, height: 28)
        let leftMenu = CGRect(x: -980, y: 55, width: 366, height: 782)
        let rightMenu = CGRect(x: -380, y: 55, width: 366, height: 782)
        let right = MenuInspector.frame(menu: leftMenu, row: row, screen: screen)
        let left = MenuInspector.frame(menu: rightMenu, row: row, screen: screen)
        XCTAssertTrue(screen.contains(right) && screen.contains(left))
        XCTAssertGreaterThan(right.minX, leftMenu.maxX)
        XCTAssertLessThan(left.maxX, rightMenu.minX)
        let small = CGRect(x: 0, y: 0, width: 820, height: 550)
        XCTAssertTrue(small.contains(MenuInspector.frame(menu: .zero, row: row, screen: small)))
        XCTAssertEqual(PerformanceScale.fraction(500), 0.25)
        XCTAssertEqual(PerformanceScale.fraction(1000), 0.5)
        XCTAssertEqual(PerformanceScale.fraction(2000), 0.75)
        XCTAssertEqual(PerformanceScale.fraction(9000), 1)
    }

    func testScoreColumnKeepsPreviousSpeedChoices() throws {
        var options = MeterOptions()
        for value in ["score", "relative", "avg"] {
            options.agentColumn = value
            let restored = try MeterOptions.load(JSONEncoder().encode(options))
            XCTAssertEqual(restored.agentColumn, value)
        }
    }

    @MainActor
    func testCompactBadgeHugsTheNumberAndDistinguishesMissingFromIdle() {
        let badges = [nil, 0, 9, 85, 123, 999, 1550, 45000].map { rate in
            MenuSpeedBadge(speed: rate, scale: 200, showsValue: true)
        }
        XCTAssertEqual(badges[0].value, "—")
        XCTAssertEqual(badges[1].value, "0")
        XCTAssertEqual(badges[3].label, "Usage · 85 tok/s")
        XCTAssertTrue(badges.allSatisfy { !$0.image().isTemplate })
        XCTAssertLessThanOrEqual(badges[3].size.width, 57)
        XCTAssertEqual(badges[3].size.width, MenuSpeedBadge(speed: 38, scale: 2000, showsValue: true).size.width)
        XCTAssertLessThan(badges[3].size.width, badges[4].size.width)
        XCTAssertEqual(badges[4].size, badges[5].size)
        XCTAssertEqual(MenuSpeedBadge(speed: nil, scale: 2000, showsValue: false).size.width, 16)
        XCTAssertLessThan(badges[2].steps, badges[3].steps)
        XCTAssertEqual(badges.last?.steps, 32)
    }

    @MainActor
    func testMenuBarUsesOnlyTheCurrentReadingWidth() {
        func width(_ speed: Double) -> CGFloat {
            MenuSpeedBadge(speed: speed, scale: 2000, showsValue: true).image().size.width
        }
        let idle = width(0)
        XCTAssertLessThanOrEqual(idle, 49)
        XCTAssertLessThan(width(38), width(154))
        XCTAssertEqual(width(38), width(99))
        XCTAssertGreaterThan(width(1250), width(154))
        XCTAssertEqual(width(0), idle)
    }

    @MainActor
    func testPanelAnchorsToTheCorrectScreenAndAvoidsTheDock() {
        let screen = CGRect(x: -1440, y: 71, width: 1440, height: 740)
        for x in [-1438, -750, -75] {
            let button = CGRect(x: x, y: 811, width: 65, height: 22)
            let panel = StatusMenuController.frame(anchor: button, visible: screen)
            XCTAssertTrue(screen.contains(panel))
            XCTAssertEqual(panel.width, 366)
            XCTAssertLessThan(panel.maxY, button.minY)
            if x == -750 { XCTAssertEqual(panel.midX, button.midX, accuracy: 0.5) }
        }
    }

    func testProcessAndInterfaceIdleHoldsAreIndependent() {
        var traffic = TrafficVisibility()
        let busy = Transfer(down: 5500), idle = Transfer()
        traffic.update(["mac": busy, "codex": idle], now: 0)
        XCTAssertEqual(traffic.activeSources, ["mac"])
        XCTAssertNil(traffic.current["codex"])
        traffic.update(["mac": idle, "codex": busy], now: 1)
        XCTAssertEqual(traffic.current["mac"], busy)
        XCTAssertEqual(traffic.activeSources, ["codex"])
        traffic.update(["mac": idle, "codex": idle], now: 3)
        XCTAssertNil(traffic.current["mac"])
        XCTAssertEqual(traffic.current["codex"], busy)
        XCTAssertTrue(traffic.activeSources.isEmpty)
        traffic.update(["mac": idle, "codex": idle], now: 4)
        XCTAssertTrue(traffic.current.isEmpty)
        traffic.update(["claude": Transfer(up: 88)], now: 5)
        XCTAssertTrue(traffic.current["claude"]?.active == true)
        traffic.update([:], now: 5.1)
        XCTAssertTrue(traffic.current.isEmpty)
    }

    func testOrbWaitsForActivityAndReappearsAfterTimeout() {
        var gate = OrbVisibility()
        let options = MeterOptions()
        XCTAssertEqual(gate.opacity(active: false, now: 1, options: options), 0)
        XCTAssertEqual(gate.opacity(active: true, now: 2, options: options), 1)
        XCTAssertEqual(gate.opacity(active: false, now: 3.99, options: options), 1)
        XCTAssertEqual(gate.opacity(active: false, now: 4, options: options), 0.35)
        XCTAssertEqual(gate.opacity(active: false, now: 6, options: options), 0)
        XCTAssertEqual(gate.opacity(active: true, now: 8, options: options), 1)
    }

    func testIdleActionsAreIndependentAndRelativeToTheChosenOpacity() {
        var gate = OrbVisibility()
        var options = MeterOptions()
        options.opacity = 0.6
        options.fadeFraction = 0.5
        options.autoHide = false
        XCTAssertEqual(gate.opacity(active: false, now: 1, options: options), 0.3)
        XCTAssertEqual(gate.opacity(active: true, now: 2, options: options), 0.6)
        XCTAssertEqual(gate.opacity(active: false, now: 5, options: options), 0.3)
        XCTAssertEqual(gate.opacity(active: true, now: 5.1, options: options), 0.6)
        XCTAssertEqual(gate.opacity(active: false, now: 6, options: options), 0.6)
        XCTAssertEqual(gate.opacity(active: false, now: 60, options: options), 0.3)
        options.autoFade = false
        XCTAssertEqual(gate.opacity(active: false, now: 61, options: options), 0.6)
        options.autoHide = true
        XCTAssertEqual(gate.opacity(active: true, now: 62, options: options), 0.6)
        XCTAssertEqual(gate.opacity(active: false, now: 65, options: options), 0.6)
        XCTAssertEqual(gate.opacity(active: false, now: 66, options: options), 0)
    }

    func testIdlePreferenceMigrationAndDelayOrdering() throws {
        let pinned = MeterOptions.load(Data(#"{"autoHide":false,"opacity":0.7}"#.utf8))
        XCTAssertFalse(pinned.autoHide || pinned.autoFade)
        XCTAssertEqual(pinned.opacity, 0.7)
        var short = MeterOptions.load(Data(#"{"autoHide":true,"hideDelay":1}"#.utf8))
        XCTAssertFalse(short.autoFade)
        XCTAssertEqual(short.hideDelay, 1)
        short.autoFade = true
        XCTAssertEqual(short.fadeDelay, 1)
        XCTAssertEqual(short.hideDelay, 2)
        var saved = MeterOptions.load(Data(#"{"hideDelay":8,"fadeDelay":99,"fadeFraction":-1}"#.utf8))
        XCTAssertEqual(saved.fadeDelay, 7)
        XCTAssertEqual(saved.fadeFraction, 0.1)
        saved.autoHide = false
        saved.fadeDelay = 30
        saved.fadeFraction = 0.65
        XCTAssertEqual(try MeterOptions.load(JSONEncoder().encode(saved)), saved)
        saved.autoHide = true
        XCTAssertEqual(saved.fadeDelay, 7)
        XCTAssertEqual(saved.hideDelay, 8)
    }

    func testChangingSpeedDoesNotJumpTheComet() {
        var clock = OrbitPhase()
        clock.setHeat(0.3, at: 30)
        let original = clock.phase(at: 30.3)
        clock.setHeat(1, at: 30.3)
        XCTAssertEqual(original, clock.phase(at: 30.3))
        XCTAssertGreaterThan(clock.phase(at: 30.4), original)
    }

    func testPreferencesFromFirstMeterKeepOriginalValues() {
        let old = Data(#"{"diameter":136,"showProjects":false,"orbSource":"claude","floating":true}"#.utf8)
        let saved = MeterOptions.load(old)
        XCTAssertEqual(saved.diameter, 136)
        XCTAssertFalse(saved.showProjects)
        XCTAssertEqual(saved.orbSource, "claude")
        XCTAssertTrue(saved.floating && saved.autoHide && saved.showBarSpeed)
        XCTAssertEqual(saved.hideDelay, 4)
    }

    @MainActor
    func testBarUpdatesWithoutOpeningPanelAndIconOnlyStopsPolling() async throws {
        let model = DashboardModel(demo: true)
        await model.start()
        let monitor = LocalMonitor(model: model)
        monitor.start()
        defer { monitor.stop() }
        for _ in 0..<60 where monitor.data == .null { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNotNil(monitor.data["timestamp"].number)
        XCTAssertEqual(monitor.badge.value, MeterPalette.speed(monitor.total("speed")))
        XCTAssertTrue(monitor.speedPeaks.values.isEmpty)
        XCTAssertTrue(monitor.samples.isEmpty)
        monitor.options.showBarSpeed = false
        XCTAssertEqual(monitor.data, .null)
        XCTAssertFalse(monitor.badge.showsValue)
    }

    func testOnlyRequestedSystemCountersAreSampled() throws {
        var sampler = MacSampler()
        let off = sampler.read(system: false, network: false)
        XCTAssertNil(off.cpu)
        XCTAssertNil(off.memory)
        XCTAssertNil(off.down)
        let memory = try XCTUnwrap(sampler.read(system: true, network: false).memory)
        XCTAssertTrue((0...1).contains(memory))
    }

    @MainActor
    func testFloatingPlacementOnSecondaryScreen() {
        let bounds = CGRect(x: -1440, y: 20, width: 1440, height: 830)
        XCTAssertEqual(OrbController.placement(origin: CGPoint(x: -1430, y: 790), size: 100, screen: bounds, snap: true),
                       CGRect(x: -1434, y: 744, width: 100, height: 100))
        XCTAssertEqual(OrbController.placement(origin: CGPoint(x: -1430, y: 700), size: 100, screen: bounds, snap: false).minX, -1430)
    }

    @MainActor
    func testPreferencesAreIndependentOfSourceAndDemoSettings() throws {
        let suite = "Meter." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = DashboardModel(defaults: defaults, demo: false)
        let first = LocalMonitor(model: model, defaults: defaults)
        first.options.minutes = 5
        first.options.showProjects = false
        let other = LocalMonitor(model: DashboardModel(defaults: defaults, demo: true), defaults: defaults)
        other.options.minutes = 1
        let saved = LocalMonitor(model: model, defaults: defaults)
        XCTAssertEqual(saved.options.minutes, 5)
        XCTAssertFalse(saved.options.showProjects)
        XCTAssertFalse(saved.options.floating)
        XCTAssertNil(defaults.array(forKey: "sources"))
    }

    @MainActor
    func testDemandAndFilteredDemoNeverReplaceDashboardReports() async throws {
        let model = DashboardModel(demo: true)
        await model.start()
        let reports = model.reports
        let monitor = LocalMonitor(model: model)
        defer { monitor.stop() }
        monitor.showPanel(true)
        for _ in 0..<60 where monitor.data == .null { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(monitor.total("requests"), 59)
        XCTAssertEqual(monitor.data["history"].items.count, 300)
        XCTAssertEqual(model.reports, reports)
        monitor.options.orbSource = "codex"
        XCTAssertEqual(monitor.reading(for: monitor.options.primary).speed, monitor.data["sources"]["codex"]["speed"].number)
        monitor.options.floating = true
        monitor.showPanel(false)
        XCTAssertNotEqual(monitor.data, .null)
        XCTAssertTrue(monitor.samples.isEmpty)
        monitor.options.floating = false
        XCTAssertEqual(monitor.data, .null)
    }

    @MainActor
    func testLiveReportWithBundledProtocolAndNoSSH() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sessions = root.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let timestamp = ISO8601DateFormatter().string(from: .now)
        let line = """
        {"type":"token_usage_record","timestamp":"\(timestamp)","payload":{"response_id":"r","usage":{"output_tokens":40}}}

        """
        try line.write(to: sessions.appendingPathComponent("demo.jsonl"), atomically: true, encoding: .utf8)
        let client = CollectorClient(environment: ["CODEX_HOME": root.path, "CLAUDE_CONFIG_DIR": root.path,
                                                     "CODEX_USAGE_CACHE_DIR": root.path])
        try client.start()
        defer { client.stop() }
        let value = try await client.request("report", values: ["report": .string("mac-live"), "codex": .bool(true)])
        XCTAssertEqual(value["sources"]["codex"]["output"].number, 40)
        XCTAssertEqual(value["sources"]["claude"], .null)
        XCTAssertEqual(value["traffic"], .null)
    }
}
