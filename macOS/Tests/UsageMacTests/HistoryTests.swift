import XCTest
@testable import UsageMac

final class HistoryTests: XCTestCase {
    private func date(_ y: Int, _ m: Int, _ d: Int) -> Date {
        HistorySpan.calendar.date(from: DateComponents(year: y, month: m, day: d))!
    }

    func testInclusiveHistoryRangesAndSameLengthComparison() {
        let today = date(2026, 12, 26)
        for (period, days, first) in [(HistoryPeriod.today, 1, "2026-12-26"), (.yesterday, 1, "2026-12-25"),
                                      (.week, 7, "2026-12-20"), (.month, 30, "2026-11-27"),
                                      (.quarter, 90, "2026-09-28"), (.thisMonth, 26, "2026-12-01"),
                                      (.lastMonth, 30, "2026-11-01")] {
            let span = HistorySpan(period, today: today, start: today, end: today)
            XCTAssertEqual(HistorySpan.key(span.first), first)
            XCTAssertEqual(span.days, days)
            XCTAssertEqual(HistorySpan.shifted(span.prior, days), span.first)
        }
        let leap = HistorySpan(.lastMonth, today: date(2024,3,10), start: today, end: today)
        XCTAssertEqual(HistorySpan.key(leap.last), "2024-02-29")
        XCTAssertEqual(leap.days, 29)
        let capped = HistorySpan(.custom, today: today, start: date(2024, 1, 1), end: date(2027, 1, 1))
        XCTAssertEqual(capped.days, 365)
        XCTAssertEqual(capped.last, today)
    }

    func testDailyFilterWeightedSpeedSharedTrafficAndCSV() throws {
        let today = date(2026,12,26)
        let span = HistorySpan(.custom, today: today, start: date(2026,12,25), end: today)
        func row(_ day: String, _ provider: String, _ tokens: Int, _ seconds: Int, _ unknown: Int = 0) -> JSONValue {
            .object(["day": .string(day), "source": .string(provider), "model": .string("demo"),
                     "output": .integer(tokens), "inputs": .integer(100), "requests": .integer(1),
                     "cost": .number(unknown > 0 ? 0 : 1.25), "unknown": .integer(unknown),
                     "seconds": .integer(seconds), "timedOutput": .integer(tokens)])
        }
        let data = JSONValue.object(["rows": .array([row("2026-12-24","codex",8,3),
                         row("2026-12-25","codex",50,2),row("2026-12-25","claude",100,1,1),
                         row("2026-12-25","desktop",10,1)]),
                         "traffic": .object(["2026-12-25": .object(["claude": .array([.integer(300), .integer(50)])])])])
        let combined = HistoryReport(data: data, span: span, sources: [.codex,.claude,.desktop])
        XCTAssertEqual(combined.total.output, 160)
        XCTAssertEqual(combined.total.speed, 40)
        XCTAssertEqual(combined.previous.output, 8)
        XCTAssertEqual(combined.total.costLabel, "≥$2.50")
        XCTAssertEqual(combined.total.unknown, 1)
        XCTAssertEqual(combined.days.first?.traffic?.down, 300)
        XCTAssertEqual(combined.days.first?.traffic?.up, 50)
        XCTAssertNil(combined.days.last?.traffic)
        XCTAssertEqual(combined.active, 1)
        XCTAssertEqual(combined.models.count, 3)
        let single = HistoryReport(data: data, span: span, sources: [.codex])
        XCTAssertNil(single.trafficStart)
        XCTAssertEqual(single.total.speed, 25)
        XCTAssertEqual(single.total.input, 100)
        let csv = String(decoding: single.csv(), as: UTF8.self)
        XCTAssertTrue(csv.contains("2026-12-25,codex,50,100,1,25.0000,1.25000000,0,,"))
        XCTAssertTrue(csv.contains("2026-12-26,codex,0,0,0,,,0,,"))
        XCTAssertFalse(csv.contains("2026-12-24"))
        XCTAssertFalse(csv.contains("claude"))
    }

    func testReviewPeriodsStayAdjacentWithoutDoubleCountingTheDay() {
        let day = date(2026, 10, 6)
        let span = HistorySpan(.today, today: day, start: day, end: day)
        func row(_ model: String, _ period: String, _ output: Int) -> JSONValue {
            .object(["day": .string("2026-10-06"), "source": .string("codex"), "model": .string(model),
                     "reviewPeriod": .string(period), "requests": .integer(1), "output": .integer(output),
                     "unknown": .integer(period == "before" ? 1 : 0)])
        }
        let data = JSONValue.object(["rows": .array([row("codex-auto-review", "free", 10),
            row("other", "", 25), row("codex-auto-review", "before", 20)])])
        let report = HistoryReport(data: data, span: span, sources: [.codex])
        XCTAssertEqual(report.models.map(\.key.reviewPeriod), [.before, .free, nil])
        XCTAssertEqual(report.models.map(\.value.amount), [nil, 0, 0])
        XCTAssertEqual(report.total.requests, 3)
        XCTAssertEqual(report.total.output, 55)
        XCTAssertEqual(report.total.unknown, 1)
    }

    @MainActor
    func testDemoHistoryDoesNotReplaceDashboardReports() async {
        let model = DashboardModel(demo: true)
        await model.start()
        defer { model.stop() }
        let reports = model.reports
        let book = HistoryBook()
        await book.load(model)
        XCTAssertTrue(book.covers(["codex", "claude"]))
        let summary = HistoryReport(data: book.data, span: book.span, sources: [.codex])
        XCTAssertEqual(summary.days.count, 30)
        XCTAssertTrue(summary.total.output > 0)
        XCTAssertEqual(model.reports, reports)
    }

    @MainActor
    func testHistoryStartsCombinedAndSwitchesWithoutChangingOtherScopes() async {
        let model = DashboardModel(demo: true)
        await model.start()
        defer { model.stop() }
        model.selectedUsageScope = .local
        let book = HistoryBook(), sources = [HistorySource.codex, .claude, .desktop]
        let devices = model.liveDevices
        XCTAssertEqual(book.scope, .combined)
        await book.load(model)
        let combined = HistoryReport(data: book.data, span: book.span, sources: sources, scopeID: book.scope.id)
        var sum = 0.0
        for scope in [UsageScope.local, .remote("Lab Machine"), .remote("Windows PC")] {
            book.scope = scope
            XCTAssertFalse(book.covers(["codex", "claude"]))
            await book.load(model)
            XCTAssertTrue(book.covers(["codex", "claude"]))
            let report = HistoryReport(data: book.data, span: book.span, sources: sources, scopeID: scope.id)
            XCTAssertEqual(report.trafficStart == nil, scope != .local)
            XCTAssertTrue(String(decoding: report.csv(), as: UTF8.self).contains("," + scope.id + ","))
            sum += report.total.output
        }
        XCTAssertEqual(combined.total.output, sum)
        book.reconcile(hosts: ["Lab Machine"])
        XCTAssertEqual(book.scope, .combined)
        XCTAssertEqual(model.selectedUsageScope, .local)
        XCTAssertEqual(model.liveDevices, devices)
    }

    @MainActor
    func testTimeZoneChangeRetiresLoadedDataAndPreservesPickedDays() async throws {
        let model = DashboardModel(demo: true)
        await model.start()
        defer { model.stop() }
        let book = HistoryBook()
        book.period = .custom
        book.customStart = date(2025, 3, 29)
        book.customEnd = date(2025, 3, 31)
        await book.load(model)
        XCTAssertTrue(book.covers(["codex", "claude"]))
        let london = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
        let shanghai = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        book.syncTimeZone(london)
        book.syncTimeZone(shanghai)
        XCTAssertFalse(book.covers(["codex", "claude"]))
        XCTAssertEqual(book.data, .null)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = shanghai
        XCTAssertEqual(calendar.component(.day, from: book.customStart), 29)
        XCTAssertEqual(calendar.component(.day, from: book.customEnd), 31)
        book.syncTimeZone()
        await book.load(model)
        XCTAssertTrue(book.covers(["codex", "claude"]))
    }

    func testCSVRetainedAndUnfinishedColumnsFollowDateAndProvider() {
        let day = date(2026,12,26)
        let span = HistorySpan(.today, today: day, start: day, end: day)
        let row: JSONValue = .object(["day": .string("2026-12-26"), "source": .string("desktop"),
                                      "unfinished": .integer(2), "requests": .integer(1), "output": .integer(90)])
        let data: JSONValue = .object(["rows": .array([row]),
                                      "retainedDays": .array([.string("2026-12-26"), .string("2026-12-18")])])
        let report = HistoryReport(data: data, span: span, sources: [.desktop])
        XCTAssertEqual(report.total.unfinished, 2)
        XCTAssertEqual(report.total.output, 90)
        XCTAssertEqual(report.retainedDays, ["2026-12-26"])
        XCTAssertTrue(String(decoding: report.csv(), as: UTF8.self).hasSuffix(",2,1\r\n"))
        XCTAssertEqual(HistoryReport(data: data, span: span, sources: [.codex]).total.unfinished, 0)
    }

    func testAllDeviceCSVExposesCoverageAndLimitsTrafficToMac() {
        let day = date(2026,12,26)
        let span = HistorySpan(.today, today: day, start: day, end: day)
        let data = JSONValue.object([
            "devices": .object(["lab":.object(["state":.string("missing")]),
                                "pc":.object(["state":.string("cached")])]),
            "traffic": .object(["2026-12-26": .object(["codex": .array([.integer(200), .integer(10)])])])
        ])
        let csv = HistoryReport(data: data, span: span, sources: [.codex], scopeID: "all").csv()
        XCTAssertTrue(String(decoding: csv, as: UTF8.self).contains(",200,10,all,1,1,local"))
        let remote = HistoryReport(data: data, span: span, sources: [.codex], scopeID: "ssh:pc")
        XCTAssertNil(remote.days.first?.traffic)
    }
}
