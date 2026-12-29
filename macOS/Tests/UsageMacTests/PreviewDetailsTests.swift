import Foundation
import XCTest
@testable import UsageMac

final class PreviewDetailsTests: XCTestCase {
    private let all = Set(PreviewField.allCases)

    @MainActor
    func testQuotaSamplingIsPerSessionAndDoesNotCreateDemoIdentity() {
        let preview = ReportQuotaSampler()
        let publisher = ReportQuotaSampler()
        let original = preview.book
        let publicBook = publisher.book
        XCTAssertFalse(original === publicBook)
        let monitor = LocalMonitor(model: DashboardModel(demo: true))
        defer { monitor.stop() }
        publisher.refresh(monitor) {
            XCTFail("Demo mode must not load or create a publishing identity")
            return nil
        }
        preview.reset()
        XCTAssertFalse(preview.book === original)
        XCTAssertTrue(publisher.book === publicBook)
    }

    func testRequiredSampleIgnoresOptionalBreakdownDuringDecoding() throws {
        let example = PreviewSample.example
        var value = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(example)).object
        value["previewDetails"] = .object(["ignored": .number(.nan)])
        let decoded = try PreviewSample.decode(.object(value))
        XCTAssertEqual(decoded.frame?.delta.output, example.frame?.delta.output)
        value.removeValue(forKey: "live")
        XCTAssertThrowsError(try PreviewSample.decode(.object(value)))
    }

    @MainActor
    func testSharingSwitchesAreLocalOffAndConstrained() throws {
        let simulation = ReportSimulation()
        XCTAssertTrue(simulation.fields.isEmpty)
        simulation.select(.performance, enabled: true)
        XCTAssertEqual(simulation.fields, [.models, .performance])
        simulation.select(.quotas, enabled: true)
        simulation.select(.models, enabled: false)
        XCTAssertEqual(simulation.fields, [.quotas])
        simulation.setEnabled(true)
        simulation.select(.sources, enabled: true)
        XCTAssertEqual(simulation.fields, [.quotas])
        simulation.setEnabled(false)
        XCTAssertTrue(ReportSimulation().fields.isEmpty)
    }

    func testExtendedPreviewWithTemporaryIdentity() throws {
        let session = try MockSession()
        try session.example(fields: all)
        let packet = try XCTUnwrap(session.receiver.report)
        XCTAssertLessThanOrEqual(packet.body.count, 16384)
        XCTAssertTrue(packet.headers["Host"]?.hasPrefix("127.0.0.1:") == true)
        let body = try JSONDecoder().decode(JSONValue.self, from: packet.body)
        let models = body["models"].items
        XCTAssertEqual(models.map { $0["generating"].number }, [2, 1])
        XCTAssertEqual(models.map { $0["requests"].number }, [2, 1])
        XCTAssertEqual(models.first?["harnessRequests"].items.first?["requests"].number, 2)
        XCTAssertEqual(body["sources"].items.count, 2)
        XCTAssertEqual(body["quotas"].items.count, 2)
        XCTAssertEqual(body["cost"]["deltaMicroUsd"].number, 19029)
        XCTAssertEqual(body["perfScore"]["form"].text, "live")
        XCTAssertFalse(packet.wireText.contains("tokenUsage"))
        XCTAssertFalse(packet.wireText.contains("traffic"))
        XCTAssertNotEqual(try MockSession().quotaTags, session.quotaTags)
        // Explicit test output uses the isolated sample only.
        if let folder = ProcessInfo.processInfo.environment["USAGE_DETAIL_FIXTURE"] {
            let root = URL(fileURLWithPath: folder, isDirectory: true)
            try packet.body.write(to: root.appendingPathComponent("report.json"))
            try packet.wireText.write(to: root.appendingPathComponent("report.http"), atomically: true, encoding: .utf8)
            try XCTUnwrap(session.receiver.registration).body.write(to: root.appendingPathComponent("registration.json"))
        }
    }

    func testLargerThan16KiBDropsWholeModelSectionAndKeepsAggregates() throws {
        let session = try MockSession()
        let allDetails = try PreviewDetails.sample(all, tags: session.quotaTags)
        let example = try XCTUnwrap(allDetails.sections["models"]?.items.first)
        var ids = Set<String>()
        let items = (1...16).map { index -> JSONValue in
            var row = index == 2 ? allDetails.sections["models"]!.items[1].object : example.object
            if index > 2 {
                for key in ["requests", "generating", "output", "measuredOutput", "measuredMs"] {
                    row[key] = .integer(0)
                }
            }
            let id = "example-\(index)"
            row["id"] = .string(id)
            // Ensure the model section still exceeds the limit without modes.
            let sources: [JSONValue] = [.string("codex"), .string("claudeCode")]
            row["sources"] = .array(sources)
            row["perfStats"] = .array(sources.map { source in
                var stats = example["perfStats"].items[0].object
                stats["source"] = source
                stats["n"] = .integer(64)
                stats["latencyBins"] = .array((0..<64).map { .array([.integer($0), .integer(1)]) })
                return .object(stats)
            })
            ids.insert(id)
            return .object(row)
        }
        var raw = allDetails.sections
        raw["models"] = .array(items)
        let details = try PreviewDetails(.object(raw), fields: [.models, .sources, .performance], catalog: ids, quotas: nil)
        try session.accept(.example, details: details)
        let packet = try XCTUnwrap(session.receiver.report)
        XCTAssertLessThanOrEqual(packet.body.count, 16_384)
        XCTAssertEqual(session.omitted, ["models"])
        let body = try JSONDecoder().decode(JSONValue.self, from: packet.body)
        XCTAssertNil(body.object["models"])
        XCTAssertEqual(body["delta"]["output"].number, 366)
        XCTAssertEqual(body["sources"].items.count, 2)
    }

    func testOptionalProjectionsDoNotLeakOtherCategories() throws {
        let session = try MockSession()
        try session.example(fields: [.quotas])
        let body = try JSONDecoder().decode(JSONValue.self, from: XCTUnwrap(session.receiver.report).body)
        XCTAssertTrue(body["quotas"].items.allSatisfy { $0["mix"].items.isEmpty })
        XCTAssertNil(body.object["models"])
        let details = try PreviewDetails.sample([.sources,.models,.effort], tags: session.quotaTags)
        XCTAssertNil(details.sections["perfScore"])
        XCTAssertNil(details.sections["cost"])
        XCTAssertNil(details.sections["quotas"])
        for model in try XCTUnwrap(details.sections["models"]).items {
            XCTAssertNil(model.object["deltaMicroUsd"])
            XCTAssertNil(model.object["harnessRequests"])
            XCTAssertNil(model.object["perfStats"])
            XCTAssertTrue(model["modeUsage"].items.allSatisfy { $0["kind"].text == "effort" })
        }
        XCTAssertTrue(try PreviewDetails.sample([], tags: [:]).sections.isEmpty)
    }

    func testPrivateFieldsAndUnlistedModelsAreRejected() throws {
        for row: JSONValue in [.object(["id":.string("secret-deployment")]),
                               .object(["id":.string("unknown"),"host":.string("private")]),
                               .object(["id":.string("unknown"),"modeUsage":.array([
                                .object(["kind":.string("effort"),"mode":.string("private")])])])] {
            XCTAssertThrowsError(try PreviewDetails(.object(["models":.array([row])]),
                                                     fields: all, catalog: [], quotas: []))
        }
    }

    @MainActor
    func testQuotaPrivacyAndFreshness() throws {
        let session = try MockSession()
        let now = Date.now
        func quota(age: Double, mixed: Bool = false) -> JSONValue? {
            let window = QuotaWindow(source: "codex", seconds: 18000, used: 10, reset: now.addingTimeInterval(40),
                                     observed: now.addingTimeInterval(-age), plan: "private", stale: false)
            return PreviewDetails.quota(window, entry: .object(["cost":.number(5),"priceVersion":.integer(20),
                "unknown":.integer(0), "periods":.integer(0), "multipleAccounts":.bool(mixed)]),
                tags: session.quotaTags, now: now)
        }
        XCTAssertNil(quota(age: 620))
        XCTAssertNil(quota(age: 1, mixed: true))
        let live = try XCTUnwrap(quota(age: 10))
        XCTAssertEqual(live["plan"], .null)
        XCTAssertEqual(live["account"].text, session.quotaTags["codex"])
        XCTAssertEqual(live["usedMicroUsd"].number, 5_000_000)
        XCTAssertEqual(live["resetsInMs"].number, 40_000)
        XCTAssertNil(live.object["tokenUsage"])
    }
}
