import SwiftUI
import XCTest
@testable import UsageMac

final class OverviewLimitsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    func testWeeklyOnlyCodexUsesOneMeterIncludingZeroUsage() throws {
        for key in ["primary_window", "secondary_window"] {
            let rate: JSONValue = .object([
                "plan_type": .string("promax"), "credits": .object(["balance": .string("52348.110000")]),
                "rate_limit": .object([key: .object(["used_percent": .integer(0),
                                                     "reset_after_seconds": .integer(3600)])])
            ])
            let data: JSONValue = .object([
                "retrieved_at_unix_ms": .number(now.timeIntervalSince1970 * 1000),
                "endpoints": .object(["rate_limit_status": .object(["data": rate])])
            ])
            let info = OverviewLimitInfo(source: .codex, data: data, error: nil,
                                         now: now.addingTimeInterval(90), language: .en)
            XCTAssertEqual(info.windows.map(\.id), [.weekly])
            let weekly = try XCTUnwrap(info.windows.first)
            XCTAssertEqual(weekly.used, 0)
            XCTAssertEqual(weekly.title(.en), "7 days")
            XCTAssertEqual(weekly.resetAt, now.addingTimeInterval(3600))
            XCTAssertEqual(info.balance, "52,348.11")
            XCTAssertNil(info.notice)
        }
    }

    func testClaudeKeepsStaleAndMissingCaptureVisible() {
        let stale: JSONValue = .object(["rate_limits": .object([
            "available": .bool(true), "capture_ready": .bool(true),
            "captured_at_epoch": .number(now.timeIntervalSince1970 - 901),
            "five_hour": .object(["used_percentage": .integer(100)])
        ])])
        let info = OverviewLimitInfo(source: .claude, data: stale, error: nil, now: now, language: .zh)
        XCTAssertEqual(info.windows.map(\.id), [.primary])
        XCTAssertEqual(info.windows.first?.used, 100)
        XCTAssertNil(info.notice)
        XCTAssertEqual(info.staleMessage, "快照已过期。")
        let failed = OverviewLimitInfo(source: .claude, data: stale, error: "Could not refresh", now: now, language: .en)
        XCTAssertEqual(failed.staleMessage, "This snapshot is stale.")
        XCTAssertEqual(failed.notice, "Could not refresh")
        let missing = OverviewLimitInfo(source: .claude, data: .object([:]), error: nil, now: now, language: .en)
        XCTAssertTrue(missing.windows.isEmpty)
        XCTAssertNotNil(missing.notice)
    }

    @MainActor
    func testStaleBadgeDoesNotIncreaseQuotaCardHeight() throws {
        let model = DashboardModel(demo: true)
        model.sources = ["claude"]
        var rate = try XCTUnwrap(DemoData.reports[.claude]?["rate_limits"].object)
        let now = Date.now.timeIntervalSince1970
        for language in Language.allCases {
            model.language = language
            func height(age: Double) throws -> Int {
                rate["captured_at_epoch"] = .number(now - age)
                model.reports = [.claude: .object(["rate_limits": .object(rate)])]
                let view = OverviewLimits(model: model) { _ in }.frame(width: 388)
                return try XCTUnwrap(ImageRenderer(content: view).cgImage).height
            }
            XCTAssertEqual(try height(age: 60), try height(age: 1200))
        }
    }

    @MainActor
    func testOverviewFitsOneRowAndWrapsAtNarrowWidths() throws {
        let model = DashboardModel(demo: true)
        model.reports = DemoData.reports
        func height(_ width: CGFloat) throws -> CGFloat {
            let renderer = ImageRenderer(content: OverviewLimits(model: model) { _ in }.frame(width: width))
            return CGFloat(try XCTUnwrap(renderer.cgImage).height)
        }
        for language in Language.allCases {
            model.language = language
            model.sources = ["codex", "claude"]
            let wide = try height(862)
            XCTAssertGreaterThan(wide, 0)
            XCTAssertLessThan(wide, 170)
            let narrow = try height(450)
            XCTAssertGreaterThan(narrow, wide * 1.8)
            for source in ["codex", "claude"] {
                model.sources = [source]
                XCTAssertEqual(try height(450), wide, accuracy: 3)
            }
        }
    }
}
