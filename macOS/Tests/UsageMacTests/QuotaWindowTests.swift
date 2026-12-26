import XCTest
@testable import UsageMac

final class QuotaWindowTests: XCTestCase {
    func testCurrencyMarkersPrecedeUnitAcrossCompactViews() {
        XCTAssertEqual(CostSummary.dollars(0.001, compact: true), "<$0.01")
        XCTAssertEqual(CostSummary.dollars(0.001, compact: true, partial: true), ">$0")
        XCTAssertEqual(CostSummary.dollars(1098.8, compact: true, partial: true, wholeDollars: true), "≥$1,098")
        XCTAssertEqual(HistoryTotals(requests: 2, cost: 0.001, unknown: 1).costLabel, ">$0")
    }

    func testClockAndSourceDiagnosticsDoNotConfuseMissingWithIdle() {
        let sample: JSONValue = .object(["rttMs": .number(10.5), "clockOffset": .number(-5),
                                        "missingSources": .array([.string("codex")])])
        let detail = LiveDeviceStatus.diagnostics(sample, language: .zh)
        XCTAssertTrue(detail.contains("11 ms"))
        XCTAssertTrue(detail.contains("-5.00"))
        XCTAssertTrue(detail.contains("Codex"))
        XCTAssertTrue(LiveDeviceStatus.diagnostics(.null, language: .en).isEmpty)
    }
    func testCodexSingleWindowKeepsItsActualDurationAndUsedDirection() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let raw: JSONValue = .object(["used_percent": .integer(12), "limit_window_seconds": .integer(18_000),
                                      "reset_after_seconds": .integer(12_600)])
        let endpoint: JSONValue = .object(["plan_type": .string("Pro"),
                                            "rate_limit": .object(["primary_window": raw])])
        let online: JSONValue = .object(["retrieved_at_unix_ms": .number(now.timeIntervalSince1970 * 1000),
            "endpoints": .object(["rate_limit_status": .object(["data": endpoint])])])
        let windows = QuotaWindow.windows(codex: online, claude: .null, now: now)
        XCTAssertEqual(windows.count, 1)
        let window = try XCTUnwrap(windows.first)
        XCTAssertEqual(window.id, "codex-18000")
        XCTAssertEqual(window.period, "5h")
        XCTAssertEqual(window.percent, "12%")
        XCTAssertEqual(try XCTUnwrap(window.elapsed(at: now)), 0.30, accuracy: 1e-7)
        XCTAssertEqual(window.request(at: now)?["plan"].text, "Pro")
        XCTAssertNil(window.request(at: now.addingTimeInterval(12_600)))
    }

    func testStaleClaudeSampleAndWindowBoundary() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let claude: JSONValue = .object(["available": .bool(true),
            "captured_at_epoch": .number(now.timeIntervalSince1970 - 1200),
            "five_hour": .object(["used_percentage": .number(12.5), "resets_at": .number(now.timeIntervalSince1970 + 60)]),
            "seven_day": .object(["used_percentage": .number(120)])])
        let rows = QuotaWindow.windows(codex: .null, claude: claude, now: now)
        XCTAssertEqual(rows.count, 1)
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row.id, "claude-18000")
        XCTAssertEqual(row.percent, "12.5%")
        XCTAssertTrue(row.stale)
        XCTAssertNil(row.request(at: now.addingTimeInterval(62)))
    }

    func testCompactAmountsKeepBoundsAndThousandsSeparators() {
        let row = JSONValue.object(["cost": .number(1098.80), "unknown": .integer(2),
                                    "requests": .integer(70), "cap": .number(9506.53)])
        XCTAssertEqual(QuotaMoney.used(row), "≥$1,098")
        XCTAssertEqual(QuotaMoney.used(row, full: true), "≥US$1,098.80")
        XCTAssertEqual(QuotaMoney.cap(row), "≈9,507")
        XCTAssertEqual(QuotaMoney.cap(.null), "—")
        XCTAssertEqual(QuotaMoney.used(.object(["requests": .integer(0), "cost": .number(0)])), "—")
        XCTAssertEqual(QuotaMoney.used(.object(["requests": .integer(1), "cost": .number(2.80)])), "$2.80")
        let tiny = JSONValue.object(["requests": .integer(1), "cost": .number(0.002)])
        XCTAssertEqual(QuotaMoney.used(tiny), "<$0.01")
        XCTAssertEqual(QuotaMoney.used(tiny, full: true), "<US$0.01")
        XCTAssertEqual(QuotaMoney.used(.object(["requests": .integer(2), "unknown": .integer(1),
                                              "cost": .number(0.002)])), ">$0")
    }
}
