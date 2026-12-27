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
