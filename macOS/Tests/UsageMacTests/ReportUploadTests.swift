import XCTest
import Foundation
import CryptoKit
@testable import UsageMac

/// This transport has no network client. It validates the real production
/// request builder against a disposable key and an in-memory server.
@MainActor
private final class RecordingTransport: ReportingTransport {
    let key = P256.Signing.PrivateKey()
    var requests: [URLRequest] = []
    var cancelled = false
    var serverName: String?
    var foreign = false
    var reject: String?
    var blocked = false
    var pending: CheckedContinuation<Void, Never>?
    var delayReport = false
    var delayRegistration = false
    var signatures = 0
    var interval = 5
    var maxAge = 15

    func cancel() { cancelled = true }

    func perform(_ request: URLRequest) async throws -> (Int, Data) {
        func response(_ status: Int, _ data: [String: Any]) throws -> (Int, Data) {
            (status, try JSONSerialization.data(withJSONObject: data))
        }
        requests.append(request)
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(url.scheme, "https")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        XCTAssertTrue(request.value(forHTTPHeaderField: "User-Agent")?.hasPrefix("Usage/") == true)
        if url.absoluteString == RadarServiceClient.discovery {
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertNil(request.httpBody)
            if blocked { await withCheckedContinuation { pending = $0 } }
            return try response(200,["protocol":"agent-speed-report","versions":[1],
                "api":foreign ? "https://outside.invalid" : RadarServiceClient.base, "apiKey":["mode":"none"],
                "limits":["intervalSeconds":interval,"heartbeatSeconds":50,"maxBodyBytes":16_384,
                          "maxAgeSeconds": maxAge]])
        }
        XCTAssertEqual(url.host,RadarServiceClient.authority)
        let body = try XCTUnwrap(request.httpBody)
        let dict = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let device = try XCTUnwrap(request.value(forHTTPHeaderField:"X-AgentSpeed-Device"))
        let timestamp = try XCTUnwrap(request.value(forHTTPHeaderField:"X-AgentSpeed-Timestamp"))
        let nonce = try XCTUnwrap(request.value(forHTTPHeaderField:"X-AgentSpeed-Nonce"))
        let signature = try XCTUnwrap(request.value(forHTTPHeaderField:"X-AgentSpeed-Signature"))
        let bytes = try XCTUnwrap(Data(base64Encoded: signature.replacingOccurrences(of:"-",with:"+")
            .replacingOccurrences(of:"_",with:"/")+"=="))
        let digest = SHA256.hash(data:body).map { String(format:"%02x",$0) }.joined()
        let signed = ["AGENTSPEED-V1",request.httpMethod!,url.host!,url.path,timestamp,nonce,device,digest].joined(separator:"\n")
        XCTAssertTrue(key.publicKey.isValidSignature(try P256.Signing.ECDSASignature(rawRepresentation:bytes),
                                                      for:Data(signed.utf8)))
        signatures += 1
        if let reject { return try response(409,["error":["code":reject]]) }
        if url.path.hasSuffix("/v1/devices") {
            XCTAssertEqual(request.httpMethod,"POST")
            XCTAssertEqual(Set(dict.keys),["schema","client","publicKey","username","deviceId"])
            XCTAssertEqual(dict["deviceId"] as? String,device)
            let existing = serverName != nil
            if serverName == nil { serverName = dict["username"] as? String }
            if delayRegistration { await withCheckedContinuation { pending = $0 } }
            return try response(existing ? 200 : 201,["status":existing ? "exists":"created","deviceId":device,
                                                       "username":serverName!])
        }
        if request.httpMethod == "PATCH" {
            XCTAssertEqual(url.path,"/api/agent-speed/v1/devices/"+device)
            XCTAssertEqual(Set(dict.keys),["username"])
            serverName = dict["username"] as? String
            return try response(200,["status":"updated","username":serverName!])
        }
        XCTAssertEqual(url.path, "/api/agent-speed/v1/reports")
        XCTAssertEqual(Set(dict.keys),["schema","client","deviceId","username","run","sentAt",
                                       "windowMs","activity","live","peak","delta","title"])
        XCTAssertEqual(dict["username"] as? String,serverName)
        XCTAssertEqual(dict["deviceId"] as? String,device)
        if delayReport { await withCheckedContinuation { pending = $0 } }
        return try response(200,["status":"accepted","intervalSeconds":8])
    }
}

final class ReportUploadTests: XCTestCase {
    @MainActor private func waitFor(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<200 {
            if condition() { return }
            try? await Task.sleep(for:.milliseconds(5))
        }
        XCTFail("Reporting state did not settle",file:file,line:line)
    }

    private func isolatedDefaults() -> UserDefaults {
        let name = "QuotaReportingTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName:name)!
        addTeardownBlock { UserDefaults(suiteName:name)?.removePersistentDomain(forName:name) }
        return defaults
    }

    @MainActor private func make(_ defaults: UserDefaults, _ mock: RecordingTransport, demo: Bool = false) -> ReportUploader {
        ReportUploader(defaults:defaults,demo:demo,keyLoader:{ _,_ in mock.key },makeTransport:{ mock })
    }

    func testNicknameRules() {
        XCTAssertEqual(ReportIdentity.normalized("  咖啡 机-2.0  "), "咖啡 机-2.0")
        XCTAssertEqual(ReportIdentity.normalized("Ｕｓａｇｅ"), "Usage")
        for invalid in ["", ".role", "X", "a  b", "a/b", "hello\n", "a@b.com",
                        String(repeating:"0",count:33), "😀hi", "a\u{200b}b"] {
            XCTAssertNil(ReportIdentity.normalized(invalid))
        }
    }

    @MainActor func testRelaunchNeverRestoresConsentButKeepsIDAndName() async throws {
        let defaults = isolatedDefaults()
        let mock = RecordingTransport()
        let a = make(defaults,mock)
        XCTAssertFalse(a.enabled)
        XCTAssertNil(a.runID)
        XCTAssertTrue(a.edit("测试用户_1"))
        XCTAssertTrue(mock.requests.isEmpty)
        a.startConfirmed()
        await waitFor { a.runID != nil }
        XCTAssertTrue(a.enabled)
        XCTAssertFalse(a.edit("no-change"))
        let b = make(defaults,mock)
        XCTAssertFalse(b.enabled)
        XCTAssertNil(b.runID)
        XCTAssertEqual(b.deviceID, a.deviceID)
        XCTAssertEqual(b.nickname,"测试用户_1")
        XCTAssertEqual(mock.requests.count,2)
        a.stop()
        XCTAssertTrue(mock.cancelled)
        XCTAssertNil(a.registration)
        XCTAssertEqual(b.deviceID,a.deviceID)
    }

    @MainActor func testRegistrationRenameAndMinimalRequestAreSigned() async throws {
        let mock = RecordingTransport()
        mock.interval = 7
        mock.serverName = "OldName"
        let upload = make(isolatedDefaults(),mock)
        XCTAssertTrue(upload.edit("小明 2026"))
        upload.startConfirmed()
        await waitFor { upload.runID != nil }
        XCTAssertEqual(upload.schedule.interval,7)
        XCTAssertEqual(mock.serverName,"小明 2026")
        var sample = try JSONDecoder().decode(JSONValue.self,from: JSONEncoder().encode(PreviewSample.example)).object
        sample["source"] = .string("secret-model")
        sample["keys"] = .string("do-not-share")
        sample["host"] = .string("private-host")
        upload.consume(.object(sample))
        await waitFor { upload.count == 1 }
        XCTAssertEqual(mock.requests.map(\.httpMethod),["GET","POST","PATCH","POST"])
        XCTAssertEqual(mock.signatures,3)
        XCTAssertEqual(upload.schedule.interval,8)
        let sent = try XCTUnwrap(upload.latest)
        XCTAssertFalse(sent.wireText.contains("secret-model"))
        XCTAssertFalse(sent.wireText.contains("do-not-share"))
        XCTAssertFalse(sent.wireText.contains("private-host"))
        let report = try JSONDecoder().decode(ReportDocument.self,from:sent.body)
        XCTAssertEqual(report.live.outputTokS,122)
        XCTAssertEqual(report.run.seq,1)
        XCTAssertEqual(report.username,"小明 2026")
        upload.stop()
        upload.consume(.object(sample))
        XCTAssertNil(upload.latest)
        XCTAssertEqual(mock.requests.count,4)
    }

    @MainActor func testDemoAndUnexpectedServiceCannotRegister() async {
        let mock = RecordingTransport()
        let defaults = isolatedDefaults()
        let demo = make(defaults,mock,demo:true)
        demo.startConfirmed()
        XCTAssertTrue(mock.requests.isEmpty)
        XCTAssertFalse(demo.enabled)
        mock.foreign = true
        let upload = make(defaults,mock)
        upload.startConfirmed()
        await waitFor { upload.failure != nil }
        XCTAssertEqual(upload.failure,.service)
        XCTAssertEqual(mock.requests.count,1)
        XCTAssertFalse(upload.enabled)
        XCTAssertNil(upload.runID)
    }

    @MainActor func testNicknameConflictAndKeychainErrorStopSafely() async {
        let mock = RecordingTransport()
        mock.reject = "username_taken"
        let upload = make(isolatedDefaults(),mock)
        upload.startConfirmed()
        await waitFor { upload.failure != nil }
        XCTAssertEqual(upload.failure,.nameTaken)
        XCTAssertFalse(upload.enabled)
        XCTAssertTrue(upload.edit("new-name"))
        let other = RecordingTransport()
        let noKey = ReportUploader(defaults: isolatedDefaults(),demo:false,keyLoader:{ _,_ in
            throw ReportingFailure.keychain
        },makeTransport:{ other })
        noKey.startConfirmed()
        await waitFor { noKey.failure != nil }
        XCTAssertEqual(noKey.failure,.keychain)
        XCTAssertEqual(other.requests.count,1)
    }

    @MainActor func testSlowAcknowledgementDeliversOnlyLatestWaitingWindow() async throws {
        let mock = RecordingTransport()
        mock.delayReport = true
        let upload = make(isolatedDefaults(), mock)
        upload.startConfirmed()
        await waitFor { upload.runID != nil }
        let first = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(PreviewSample.example))
        func step(_ count: Int) -> JSONValue {
            var obj = first.object, frame = first["frame"].object, delta = first["frame"]["delta"].object
            delta["requests"] = .integer(count)
            frame["delta"] = .object(delta)
            obj["frame"] = .object(frame)
            return .object(obj)
        }
        upload.consume(step(2))
        await waitFor { mock.pending != nil }
        upload.consume(step(3))
        mock.delayReport = false
        mock.pending?.resume()
        await waitFor { upload.count == 2 }
        XCTAssertEqual(upload.discarded, 0)
        mock.pending = nil
        mock.delayReport = true
        upload.consume(step(4))
        await waitFor { mock.pending != nil }
        upload.consume(step(5))
        upload.consume(step(6))
        XCTAssertEqual(upload.discarded, 1)
        mock.delayReport = false
        mock.pending?.resume()
        await waitFor { upload.count == 4 }
        let reports = try mock.requests.filter { $0.url!.path.hasSuffix("/reports") }.map { request in
            try JSONDecoder().decode(JSONValue.self, from: request.httpBody!)["delta"]["requests"].number
        }
        XCTAssertEqual(reports, [2, 3, 4, 6])
        upload.stop()
    }

    @MainActor func testExpiredUnsentWindowIsNotReplayed() async throws {
        let mock = RecordingTransport()
        mock.delayReport = true
        mock.maxAge = 1
        let upload = make(isolatedDefaults(), mock)
        upload.startConfirmed()
        await waitFor { upload.runID != nil }
        let sample = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(PreviewSample.example))
        upload.consume(sample)
        await waitFor { mock.pending != nil }
        upload.consume(sample)
        try await Task.sleep(for: .milliseconds(1050))
        mock.pending?.resume()
        await waitFor { upload.count == 1 }
        XCTAssertEqual(upload.discarded, 1)
        XCTAssertEqual(mock.requests.filter { $0.url!.path.hasSuffix("/reports") }.count, 1)
        upload.stop()
    }

    @MainActor func testStopCancelsEveryStageAndLateResultsAreIgnored() async throws {
        for stage in 0...2 {
            let mock = RecordingTransport()
            mock.blocked = stage == 0
            mock.delayRegistration = stage == 1
            mock.delayReport = stage == 2
            let upload = make(isolatedDefaults(), mock)
            upload.startConfirmed()
            if stage == 2 {
                await waitFor { upload.runID != nil }
                upload.consume(try JSONDecoder().decode(JSONValue.self,from:JSONEncoder().encode(PreviewSample.example)))
            }
            await waitFor { mock.pending != nil }
            if stage == 2 {
                upload.consume(try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(PreviewSample.example)))
            }
            let sent = mock.requests.count
            upload.stop()
            mock.pending?.resume()
            await Task.yield()
            XCTAssertFalse(upload.enabled)
            XCTAssertTrue(mock.cancelled)
            XCTAssertNil(upload.runID)
            XCTAssertNil(upload.latest)
            XCTAssertNil(upload.registration)
            XCTAssertEqual(upload.count,0)
            XCTAssertEqual(mock.requests.count,sent)
        }
    }
}
