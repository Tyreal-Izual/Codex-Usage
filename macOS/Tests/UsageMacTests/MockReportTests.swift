import Foundation
import XCTest
@testable import UsageMac

final class MockReportTests: XCTestCase {
    private func object(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testRequiredOnlySignedRoundTrip() throws {
        let now = Date()
        let session = try MockSession(now: now)
        try session.accept(.example, now: now)
        let device = try XCTUnwrap(session.receiver.registration)
        let report = try XCTUnwrap(session.receiver.report)
        XCTAssertEqual(Set(try object(device.body).keys), ["schema","deviceId","username","publicKey","client"])
        XCTAssertEqual(Set(try object(report.body).keys), ["schema","client","deviceId","username","run","sentAt",
                                                            "windowMs","activity","live","peak","delta","title"])
        let fresh = LocalReportReceiver()
        try fresh.receive(device, now: now)
        try fresh.receive(report, now: now)
        XCTAssertThrowsError(try fresh.receive(report, now: now)) { XCTAssertEqual($0 as? PreviewError, .replay) }
        try session.accept(.example, now: now.addingTimeInterval(5))
        let next = try XCTUnwrap(session.receiver.report)
        XCTAssertNotEqual(next.headers["X-AgentSpeed-Nonce"],report.headers["X-AgentSpeed-Nonce"])
        XCTAssertEqual(try JSONDecoder().decode(ReportDocument.self, from:next.body).run.seq, 2)
        XCTAssertNil(next.headers["Authorization"])
    }

    func testRejectsUnknownFieldsForeignHostAndChangedContent() throws {
        let now = Date()
        let session = try MockSession(now: now)
        try session.accept(.example, now: now)
        let packet = try XCTUnwrap(session.receiver.report)
        var headers = packet.headers
        headers["Cookie"] = "secret"
        XCTAssertThrowsError(try session.receiver.receive(.init(route: .reports, headers: headers, body: packet.body), now: now))
        headers = packet.headers
        headers["Host"] = "outside.invalid"
        XCTAssertThrowsError(try session.receiver.receive(.init(route: .reports, headers: headers, body: packet.body), now: now))
        var body = try object(packet.body)
        body["models"] = ["do not share"]
        let extra = try JSONSerialization.data(withJSONObject: body,options:.sortedKeys)
        headers = packet.headers
        headers["Content-Length"] = String(extra.count)
        XCTAssertThrowsError(try session.receiver.receive(.init(route: .reports, headers: headers, body: extra),now:now)) {
            XCTAssertEqual($0 as? PreviewError, .unexpectedFields)
        }
        let changed = Data(String(decoding:packet.body,as:UTF8.self)
            .replacingOccurrences(of:"\"requests\":3",with:"\"requests\":2").utf8)
        XCTAssertThrowsError(try session.receiver.receive(.init(route: .reports, headers: packet.headers, body: changed), now: now)) {
            XCTAssertEqual($0 as? PreviewError,.badSignature)
        }
        XCTAssertThrowsError(try session.receiver.receive(packet, now: now.addingTimeInterval(80)))
    }

    @MainActor
    func testSimulationOffAtStartupAndIdentityDestroyedOnStop() throws {
        let preview = ReportSimulation()
        XCTAssertFalse(preview.enabled)
        XCTAssertNil(preview.registration)
        let sample = try JSONDecoder().decode(JSONValue.self,from: JSONEncoder().encode(PreviewSample.example))
        preview.consume(sample)
        XCTAssertNil(preview.latest)
        preview.setEnabled(true)
        let first = try XCTUnwrap(preview.runID)
        let registration = try XCTUnwrap(preview.registration)
        var fields = sample.object
        fields["host"] = .string("private-account@machine")
        fields["sessionId"] = .string("private-session")
        fields["apiKey"] = .string("supersecret")
        preview.consume(.object(fields))
        XCTAssertEqual(preview.count, 1)
        XCTAssertEqual(preview.speed, 122)
        let packet = try XCTUnwrap(preview.latest)
        for privateValue in ["supersecret","private-account","private-session","connected","remote","apiKey","traffic","cost","source","model"] {
            XCTAssertFalse(packet.wireText.contains(privateValue))
        }
        preview.setEnabled(false)
        XCTAssertNil(preview.latest)
        XCTAssertNil(preview.registration)
        XCTAssertTrue(preview.nickname.isEmpty)
        preview.setEnabled(true)
        XCTAssertNotEqual(first, preview.runID)
        XCTAssertNotEqual(registration.body, preview.registration?.body)
        XCTAssertFalse(ReportSimulation().enabled)
    }

    @MainActor
    func testLocalMockDoesNotTurnOnProcessOrMachineMonitoring() {
        var options = MeterOptions()
        options.floating = false
        options.showBarSpeed = false
        let demand = MeterDemand(options,panel:false,networkPage:false,started:true,mock:true)
        XCTAssertTrue(demand.activity)
        XCTAssertFalse(demand.processes)
        XCTAssertFalse(demand.interfaces)
        XCTAssertFalse(demand.system)
    }

    /// Optional export of the synthetic fixture to the local HTTP test harness only.
    func testLoopbackFixture() throws {
        let env = ProcessInfo.processInfo.environment
        guard let root = env["USAGE_MOCK_FIXTURE_DIR"], let number = env["USAGE_MOCK_PORT"],
              let port = UInt16(number) else {
            XCTAssertEqual(PreviewSample.example.live.outputTokS,122)
            return
        }
        let dir = URL(fileURLWithPath: root, isDirectory: true)
        let sample = try JSONDecoder().decode(PreviewSample.self, from: Data(contentsOf:dir.appendingPathComponent("sample.json")))
        XCTAssertEqual(sample.live.outputTokS,122)
        XCTAssertEqual(sample.frame?.delta.output,366)
        let session = try MockSession(port: port)
        if env["USAGE_MOCK_DETAILS"] == "1" {
            try session.example(fields: Set(PreviewField.allCases))
        } else {
            try session.accept(sample)
        }
        let requests = [try XCTUnwrap(session.receiver.registration), try XCTUnwrap(session.receiver.report)]
        for packet in requests {
            let filename = packet.route == .devices ? "registration.http" : "report.http"
            try Data(packet.wireText.utf8).write(to: dir.appendingPathComponent(filename),options:.withoutOverwriting)
        }
    }
}
