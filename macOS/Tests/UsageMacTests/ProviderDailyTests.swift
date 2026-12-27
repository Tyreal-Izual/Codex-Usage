import XCTest
@testable import UsageMac

final class ProviderDailyTests: XCTestCase {
    private func day(_ date: String, _ value: JSONValue) -> JSONValue {
        .object(["date": .string(date), "total_tokens": value])
    }

    func testCodexKeepsCollectorTotalsAndSubsets() {
        let days = ProviderDays([.object([
            "date": .string("2026-11-10"), "sessions": .integer(2),
            "total_tokens": .integer(70), "input_tokens": .integer(50), "output_tokens": .integer(20),
            "cached_input_tokens": .integer(32), "reasoning_output_tokens": .integer(6)
        ])], claude: false)
        XCTAssertEqual(days.metrics, [.total, .input, .output, .sessions])
        XCTAssertEqual(days.summary(.total).total, 70)
        XCTAssertEqual(days.summary(.cache).total, 32)
        XCTAssertEqual(days.summary(.reasoning).total, 6)
        XCTAssertEqual(days.columns(fitting: 4), [.sessions, .input, .output, .total])
        XCTAssertEqual(days.columns(fitting: 6), [.sessions, .input, .cache, .reasoning, .output, .total])
    }

    func testClaudeRequestsAndSessionsAreDistinctAcrossScopes() {
        var item: [String: JSONValue] = [
            "date": .string("2026-11-01"), "requests": .integer(23), "sessions": .integer(4),
            "total_tokens": .integer(46), "input_tokens": .integer(5), "output_tokens": .integer(10),
            "cache_read_input_tokens": .integer(30), "cache_creation_input_tokens": .integer(1)
        ]
        let local = ProviderDays([.object(item)], claude: true)
        XCTAssertEqual(local.metrics.last, .requests)
        XCTAssertEqual(local.fields, [.sessions, .requests, .input, .cache, .writes, .output, .total])
        XCTAssertEqual(local.columns(fitting: 4), [.requests, .input, .output, .total])
        XCTAssertEqual(local.summary(.total).total, 46)
        XCTAssertEqual(local.summary(.sessions).total, 4)
        XCTAssertEqual(local.summary(.requests).total, 23)
        item["sessions"] = nil
        let remote = ProviderDays([.object(item)], claude: true)
        XCTAssertFalse(remote.fields.contains(.sessions))
        XCTAssertEqual(remote.metrics.last, .requests)
        XCTAssertEqual(remote.summary(.cache).total, 30)
        XCTAssertEqual(remote.summary(.writes).total, 1)
        let legacy = ProviderDays([.object(["sessions": .integer(3)])], claude: true)
        XCTAssertEqual(legacy.metrics.last, .sessions)
    }

    func testInvalidDatesAndMissingMetricsStayOutOfTheAverageButZerosCount() {
        let days = ProviderDays([
            day("unknown", .integer(77)), day("2026-02-29", .integer(50)),
            day("2026-02-28", .integer(0)), day("2026-02-01", .null),
            day("2026-01-30", .integer(42)), day("2026-01-01", .integer(-1))
        ], claude: false)
        XCTAssertEqual(days.rows.count, 6)
        XCTAssertEqual(days.dated.count, 4)
        XCTAssertEqual(days.dated.first?.id.key, "2026-01-01")
        XCTAssertEqual(days.rows.first?.id.key, "2026-02-28")
        XCTAssertEqual(days.rows.last?.title(.zh), "日期未知")
        let stats = days.summary(.total)
        XCTAssertEqual(stats.count, 2)
        XCTAssertEqual(stats.average, 21)
        XCTAssertEqual(stats.peak?.id.key, "2026-01-30")
        XCTAssertNil(days.summary(.output).total)
        XCTAssertNil(days.summary(.output).average)
        XCTAssertEqual(ProviderDays([], claude: false).page(containing: nil), 0..<0)
    }

    func testChartSelectionFindsCorrectPageEvenWithAnUndatedRow() {
        let records = (1...15).map { day(String(format: "2026-11-%02d", $0), .integer($0)) }
        let days = ProviderDays(records + [day("", .null)], claude: false)
        XCTAssertEqual(days.page(containing: nil), 0..<7)
        XCTAssertEqual(days.page(containing: days.dated[7].id), 7..<14)
        XCTAssertEqual(days.page(containing: days.dated[0].id), 14..<16)
        XCTAssertEqual(days.page(containing: days.dated[14].id), 0..<7)
        let refreshed = ProviderDays(Array(records.suffix(2)), claude: false)
        XCTAssertEqual(refreshed.page(containing: days.dated[0].id), 0..<2)
    }

    func testDenseDateLabelsAndBarHitTesting() {
        for width in [310, 425, 732, 1210] {
            for n in [1, 2, 7, 30, 90, 365] {
                let plot = ProviderDayPlot(size: CGSize(width: width, height: 126), count: n)
                XCTAssertNil(plot.index(0))
                XCTAssertNil(plot.index(CGFloat(width)))
                XCTAssertEqual(plot.index(plot.left + plot.width), n - 1)
                for index in 0..<n { XCTAssertEqual(plot.index(plot.x(index)), index) }
                if plot.labelStride < n {
                    XCTAssertGreaterThanOrEqual(plot.labelX(n - 1) - plot.labelX(n - 1 - plot.labelStride), 54.99)
                }
            }
        }
        XCTAssertEqual(ProviderDayPlot.ceiling(0), 1)
        XCTAssertGreaterThanOrEqual(ProviderDayPlot.ceiling(1_234_567_890), 1_234_567_890)
    }
}
