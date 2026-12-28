import XCTest
import CryptoKit
@testable import UsageMac

final class PublicFieldsTests: XCTestCase {
    private let all = Set(PreviewField.allCases)

    private func capabilities(maxModels: Int = 16, maxBytes: Int = 16384) -> ReportCapabilities {
        ReportCapabilities(.object([
            "sections": .array([.string("sources"),.string("models"),.string("cost")]),
            "limits": .object(["maxModels":.integer(maxModels), "maxBodyBytes":.integer(maxBytes)]),
            "extensions": .object(["executionModes":.integer(2), "modelHarnessRequests":.integer(1),
                                   "quotaEstimate":.integer(1), "perfScore":.integer(1)])
        ]))
    }

    func testCapabilitiesFailClosedForOlderOrInvalidExtensions() {
        XCTAssertEqual(capabilities().supported, all)
        XCTAssertTrue(ReportCapabilities(.null).supported.isEmpty)
        XCTAssertEqual(capabilities(maxModels: 0).supported, [.cost,.sources,.quotas])
        let partial = ReportCapabilities(.object([
            "sections": .array([.string("models"),.string("traffic")]),
            "extensions": .object(["executionModes": .integer(1), "perfScore": .bool(true),
                                   "modelHarnessRequests": .string("1"), "quotaEstimate": .integer(2)])
        ]))
        XCTAssertEqual(partial.supported, [.models,.acceleration])
    }

    @MainActor private func signer() -> ReportSigner {
        ReportSigner(device:UUID().uuidString.lowercased(), nickname:"Sample", key:P256.Signing.PrivateKey(),
                     authority:RadarServiceClient.authority, userAgent:RadarServiceClient.agent)
    }

    @MainActor
    func testEntireCatalogueOnBothSigningPaths() throws {
        let monitor = LocalMonitor(model: DashboardModel(demo: true))
        let catalog = monitor.prices.reportModelIDs
        let keys = catalog.sorted()
        XCTAssertEqual(keys.count, 214)
        let env = ProcessInfo.processInfo.environment
        let windows: [JSONValue]
        if let path = env["USAGE_TEST_MODEL_WINDOWS"] {
            // Optional full collector fixtures from test_report_models.py.
            windows = try JSONDecoder().decode([JSONValue].self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        } else {
            // Exercise every ID even when the Python suite runs separately.
            windows = try stride(from: 0, to: keys.count, by: 16).map { index in
                let batch = keys[index..<min(keys.count, index + 16)]
                let n = batch.count
                let rows = batch.map { id in
                    JSONValue.object(["id": .string(id), "sources": .array([.string("codex")]),
                        "requests": .integer(1), "output": .integer(1), "measuredOutput": .integer(0),
                        "measuredMs": .integer(0), "generating": .integer(0)])
                }
                let sample = PreviewSample(live: .init(outputTokS: 0, totalTokS: 0, estimatedShare: 0,
                    agents: .init(generating: 0, tools: 0, active: 0)),
                    frame: .init(activity: .active, windowMs: 5000, peak: .init(outputTokS: 0, totalTokS: 0),
                    delta: .init(requests: n, output: n, input: n, cachedInput: 0, cacheWriteInput: 0,
                                 reasoning: 0, measuredOutput: 0, measuredMs: 0)), connected: 1)
                var value = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(sample)).object
                value["previewDetails"] = .object(["models": .array(rows)])
                return .object(value)
            }
        }
        let fields: Set<PreviewField> = env["USAGE_TEST_MODEL_WINDOWS"] == nil ? [.models] : all.subtracting([.quotas])
        var supported = capabilities()
        if let path = env["USAGE_TEST_DISCOVERY"] {
            supported = ReportCapabilities(try JSONDecoder().decode(JSONValue.self,
                from: Data(contentsOf: URL(fileURLWithPath: path))))
        }
        let publisher = signer()
        let simulation = ReportSimulation()
        for field in fields { simulation.select(field, enabled: true) }
        simulation.setEnabled(true)
        defer { simulation.setEnabled(false) }
        var sent = Set<String>()
        for (index, window) in windows.enumerated() {
            let sample = try JSONDecoder().decode(PreviewSample.self, from: JSONEncoder().encode(window))
            let (packet, _) = try publisher.publicReport(sample, sequence: index + 1, now: .now,
                selected: fields, capabilities: supported, raw: window["previewDetails"], catalog: catalog, quotas: nil)
            simulation.consume(window, monitor: monitor)
            XCTAssertFalse(simulation.failed)
            XCTAssertEqual(simulation.count, index + 1)
            let local = try XCTUnwrap(simulation.latest)
            let doc = try JSONDecoder().decode(JSONValue.self, from: packet.body)
            let preview = try JSONDecoder().decode(JSONValue.self, from: local.body)
            for group in ["delta", "sources", "models", "cost", "perfScore"] {
                XCTAssertEqual(doc[group], preview[group])
            }
            XCTAssertLessThanOrEqual(packet.body.count, supported.maxBytes)
            XCTAssertLessThanOrEqual(local.body.count, 16384)
            XCTAssertLessThanOrEqual(doc["models"].items.count, supported.maxModels)
            for row in doc["models"].items {
                XCTAssertTrue(sent.insert(row["id"].text).inserted)
            }
            if let folder = env["USAGE_TEST_PUBLIC_FIXTURES"] {
                for (prefix, data) in [("signed", packet.body), ("local", local.body)] {
                    let path = URL(fileURLWithPath: folder).appendingPathComponent("\(prefix)-\(index).json")
                    try data.write(to: path)
                }
            }
        }
        XCTAssertEqual(sent, catalog)
    }

    @MainActor
    func testDuplicateAndInflatedModelBreakdownsCannotBeSigned() throws {
        let fields: Set<PreviewField> = [.models, .cost]
        let fixture = try PreviewDetails.sample(fields, tags: [:])
        let rows = try XCTUnwrap(fixture.sections["models"]?.items)
        var inflated = rows[0].object
        inflated["requests"] = .integer(99)
        var mispriced = rows[0].object
        mispriced["deltaMicroUsd"] = .integer(0)
        for bad in [[rows[0], rows[0]], [.object(inflated), rows[1]], [.object(mispriced), rows[1]]] {
            var raw = fixture.sections
            raw["models"] = .array(bad)
            XCTAssertThrowsError(try signer().publicReport(.example, sequence: 1, now: .now, selected: fields,
                capabilities: capabilities(), raw: .object(raw), catalog: ["gpt-6.1-sol", "claude-opus-5"], quotas: nil))
        }
    }

    @MainActor func testEverySelectionOnPublicSigningPath() throws {
        let signer = signer()
        let example = try PreviewDetails.sample(all, tags: MockSession().quotaTags)
        var effective = capabilities()
        let env = ProcessInfo.processInfo.environment
        if let path = env["USAGE_TEST_DISCOVERY"] {
            effective = ReportCapabilities(try JSONDecoder().decode(JSONValue.self,
                from: Data(contentsOf: URL(fileURLWithPath:path))))
            XCTAssertEqual(effective.supported,all)
        }
        let list = PreviewField.allCases
        for mask in 0..<(1 << list.count) {
            var chosen = Set<PreviewField>()
            for (i, field) in list.enumerated() where mask & (1 << i) != 0 {
                PreviewField.select(field, enabled:true, in:&chosen)
            }
            let (packet, omitted) = try signer.publicReport(.example, sequence:mask+1, now:.now,
                selected:chosen, capabilities:effective, raw:.object(example.sections),
                catalog:["gpt-6.1-sol","claude-opus-5"], quotas:example.sections["quotas"]?.items)
            XCTAssertTrue(omitted.isEmpty)
            let data = try JSONDecoder().decode(JSONValue.self, from:packet.body)
            for (key, field) in [("models",PreviewField.models), ("sources",.sources), ("cost",.cost),
                                 ("quotas",.quotas), ("perfScore",.performance)] {
                XCTAssertEqual(data.object[key] != nil, chosen.contains(field))
            }
            for model in data["models"].items {
                XCTAssertEqual(model.object["harnessRequests"] != nil, chosen.contains(.harness))
                XCTAssertEqual(model.object["perfStats"] != nil, chosen.contains(.performance))
                XCTAssertEqual(model.object["perfScore"] != nil, chosen.contains(.performance))
                XCTAssertEqual(model.object["deltaMicroUsd"] != nil, chosen.contains(.cost))
                let kinds = Set(model["modeUsage"].items.map { $0["kind"].text })
                XCTAssertEqual(kinds.contains("effort"), chosen.contains(.effort))
                XCTAssertEqual(kinds.contains("serviceTier"), chosen.contains(.acceleration))
            }
            for item in data["quotas"].items {
                if !chosen.contains(.models) { XCTAssertTrue(item["mix"].items.isEmpty) }
                XCTAssertNil(item.object["tokenUsage"])
            }
            XCTAssertFalse(packet.wireText.contains("traffic"))
            XCTAssertFalse(packet.wireText.contains("previewDetails"))
            if let folder = env["USAGE_TEST_PUBLIC_FIXTURES"] {
                try packet.body.write(to: URL(fileURLWithPath:folder).appendingPathComponent("sample-\(mask).json"))
            }
        }
    }

    @MainActor func testLimitsAndUntrustedFields() throws {
        let details = try PreviewDetails.sample(all, tags: MockSession().quotaTags)
        let signer = signer()
        let (packet, omitted) = try signer.publicReport(.example, sequence:1, now:.now,
            selected:all, capabilities:capabilities(maxModels:1,maxBytes:950), raw:.object(details.sections),
            catalog:["gpt-6.1-sol","claude-opus-5"], quotas:details.sections["quotas"]?.items)
        XCTAssertLessThanOrEqual(packet.body.count, 950)
        XCTAssertTrue(omitted.isSuperset(of:[.models,.effort,.harness,.performance,.acceleration,.quotas]))
        let data = try JSONDecoder().decode(JSONValue.self, from:packet.body)
        XCTAssertNil(data.object["models"])
        XCTAssertNil(data.object["perfScore"])
        XCTAssertEqual(data["delta"]["output"].number, 366)
        XCTAssertThrowsError(try signer.publicReport(.example, sequence:2, now:.now, selected:all,
            capabilities:capabilities(), raw:.object(["sources":.array([.object(["host":.string("private")])])]),
            catalog:[], quotas:nil))
    }

    func testQuotaCadenceDoesNotRenewOnUnsentWindows() {
        var cadence = ReportQuotaCadence()
        let t = Date.now
        let rows: [JSONValue] = [.object(["account":.string("0123456789abcdef"),"usedPercent":.integer(20)])]
        XCTAssertNil(cadence.due([],now:t,leaving:false))
        XCTAssertEqual(cadence.due(rows,now:t,leaving:false),rows)
        XCTAssertEqual(cadence.due(rows,now:t.addingTimeInterval(3),leaving:false),rows)
        cadence.sent(rows,now:t)
        XCTAssertNil(cadence.due(rows,now:t.addingTimeInterval(59),leaving:false))
        XCTAssertNotNil(cadence.due(rows,now:t.addingTimeInterval(60),leaving:false))
        XCTAssertNotNil(cadence.due(rows,now:t,leaving:true))
        XCTAssertEqual(cadence.due([],now:t,leaving:false),[])
    }
}
