import SwiftUI
import XCTest
@testable import UsageMac

final class OverviewHistoryTests: XCTestCase {
    @MainActor
    func testOfflineNoticeFitsOneHeaderRowAndPreservesTheBreakdown() throws {
        let data: JSONValue = .object(["devices": .object([
            "one": .object(["state": .string("online")]),
            "two": .object(["state": .string("missing")]),
            "three": .object(["state": .string("cached"), "synced": .integer(1700000000), "partial": .bool(true)])
        ])])
        XCTAssertNil(HistoryStatus.current(.null, failed: false, language: .en))
        for language in Language.allCases {
            let status = try XCTUnwrap(HistoryStatus.current(data, failed: false, language: language))
            XCTAssertEqual(status.title, language.text("2 offline", "2 台离线"))
            XCTAssertTrue(status.details.contains("two"))
            XCTAssertTrue(status.details.contains("three"))
            XCTAssertFalse(status.details.contains("one"))
            for width: CGFloat in [388, 422, 616] {
                func size(_ status: HistoryStatus?) throws -> CGSize {
                    let view = OverviewHistoryHeader(language: language, metric: .constant(.output), status: status)
                        .dashboardHeader().frame(width: width)
                    let image = try XCTUnwrap(ImageRenderer(content: view).cgImage)
                    return CGSize(width: image.width, height: image.height)
                }
                XCTAssertEqual(try size(status), try size(nil))
                XCTAssertEqual(try size(status).height, 46, accuracy: 1)
            }
        }
    }

    @MainActor
    func testOverviewReusesCombinedHistoryWithoutAdoptingPageFilters() async throws {
        let model = DashboardModel(demo: true)
        await model.start()
        defer { model.stop() }
        let book = HistoryBook()
        book.source = .desktop
        book.metric = .cost
        await book.load(model)
        let summary = try XCTUnwrap(book.overviewReport(model))
        XCTAssertEqual(summary.sources, [.codex, .claude, .desktop])
        XCTAssertEqual(summary.days.count, 30)
        XCTAssertEqual(summary.scopeID, "all")
        XCTAssertGreaterThan(summary.previous.output, 0)
        XCTAssertEqual(book.source, .desktop)
        XCTAssertEqual(book.metric, .cost)
        book.period = .week
        XCTAssertNil(book.overviewReport(model))
        book.period = .month
        book.scope = .remote("Lab Machine")
        XCTAssertNil(book.overviewReport(model))
        book.scope = .combined
        model.sources = ["codex"]
        XCTAssertNil(book.overviewReport(model))
        await book.load(model)
        XCTAssertEqual(book.overviewReport(model)?.sources, [.codex])
    }

    @MainActor
    func testDashboardUsesRealCollectorAndRefreshesChangedHistory() async throws {
        let id = UUID().uuidString
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        let file = home.appendingPathComponent("sessions/overview.jsonl")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        defaults.set(["codex"], forKey: "sources")
        defaults.set(false, forKey: "automatic")
        let client = CollectorClient(environment: ["CODEX_HOME": home.path, "CLAUDE_CONFIG_DIR": home.path,
            "CODEX_USAGE_CACHE_DIR": home.appendingPathComponent("cache").path, "OPENAI_ADMIN_KEY": ""])
        let model = DashboardModel(defaults: defaults, demo: false, client: client)
        defer { model.stop() }
        let timestamp = ISO8601DateFormatter().string(from: Date.now.addingTimeInterval(-120))
        func row(_ id: String) -> String {
            #"{"timestamp":"\#(timestamp)","type":"token_usage_record","payload":{"response_id":"\#(id)","usage":{"input_tokens":12,"output_tokens":7}}}"# + "\n"
        }
        try row("a").write(to: file, atomically: true, encoding: .utf8)
        await model.start()
        let book = HistoryBook()
        await book.load(model)
        let first = try XCTUnwrap(book.overviewReport(model))
        XCTAssertEqual(first.scopeID, "local")
        XCTAssertEqual(first.total.output, 7)
        try (row("a") + row("b")).write(to: file, atomically: true, encoding: .utf8)
        await book.load(model, force: true)
        let second = try XCTUnwrap(book.overviewReport(model))
        XCTAssertEqual(second.total.requests, 2)
        XCTAssertEqual(second.total.output, 14)
        XCTAssertEqual(second.total.input, 24)
        XCTAssertEqual(second.total.unknown, 2)
        XCTAssertNil(second.total.amount)
    }

    @MainActor
    func testHalfWidthHistoryFitsAllMetricsAndStacksOnNarrowWindows() async throws {
        let model = DashboardModel(demo: true)
        await model.start()
        defer { model.stop() }
        let book = HistoryBook()
        await book.load(model)
        func height(_ width: CGFloat, metric: HistoryMetric) throws -> CGFloat {
            let summary = OverviewSummary(model: model, book: book, metric: .constant(metric)) { _ in }
            let renderer = ImageRenderer(content: summary.frame(width: width))
            return CGFloat(try XCTUnwrap(renderer.cgImage).height)
        }
        for language in Language.allCases {
            model.language = language
            let wide = try height(862, metric: .output)
            XCTAssertGreaterThan(wide, 270)
            XCTAssertLessThan(wide, 325)
            for metric in HistoryMetric.allCases {
                XCTAssertEqual(try height(794, metric: metric), wide, accuracy: 5)
            }
            XCTAssertGreaterThan(try height(450, metric: .output), wide * 1.8)
        }
    }
}
