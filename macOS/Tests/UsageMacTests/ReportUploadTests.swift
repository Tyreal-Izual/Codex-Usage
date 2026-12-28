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
    var maxModels = 16
    var retryAfter: Int?
    var discoveryError: URLError.Code?
    var reportError: URLError.Code?
    var status: Int?
    var sections: [String] = []
    var extensions: [String: Int] = [:]
    var expectedOptionalKeys: Set<String> = []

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
            if let discoveryError { throw URLError(discoveryError) }
            return try response(200,["protocol":"agent-speed-report","versions":[1],
                "api":foreign ? "https://outside.invalid" : RadarServiceClient.base, "apiKey":["mode":"none"],
                "sections":sections, "extensions":extensions,
                "limits":["intervalSeconds":interval,"heartbeatSeconds":50,"maxBodyBytes":16_384,
                          "maxModels": maxModels, "maxAgeSeconds": maxAge]])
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
        if let status { return try response(status, [:]) }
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
        let required: Set<String> = ["schema","client","deviceId","username","run","sentAt",
                                     "windowMs","activity","live","peak","delta","title"]
        XCTAssertEqual(Set(dict.keys), required.union(expectedOptionalKeys))
        XCTAssertEqual(dict["username"] as? String,serverName)
        XCTAssertEqual(dict["deviceId"] as? String,device)
        if delayReport { await withCheckedContinuation { pending = $0 } }
        if let reportError { throw URLError(reportError) }
        return try response(200,["status":"accepted","intervalSeconds":8])
    }
}

/// Release the sleeper explicitly, even after cancellation, to exercise the
/// same late-result guards as a slow registration or in-flight request.
@MainActor
private final class RetryGate {
    var delays: [Int] = []
    var pending: CheckedContinuation<Void, Never>?
    func wait(_ seconds: Int) async {
        delays.append(seconds)
        await withCheckedContinuation { continuation in
            XCTAssertNil(pending)
            pending = continuation
        }
    }
    func resume() {
        let current = pending
        pending = nil
        current?.resume()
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

    @MainActor private func retrying(_ mock: RecordingTransport, _ gate: RetryGate,
                                    defaults: UserDefaults? = nil) -> ReportUploader {
        ReportUploader(defaults: defaults ?? isolatedDefaults(), demo: false,
                       keyLoader: { _,_ in mock.key }, retryWait: { await gate.wait($0) },
                       makeTransport: { mock })
    }

    private func sample(requests: Int) throws -> JSONValue {
        let sample = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(PreviewSample.example))
        var body = sample.object, frame = sample["frame"].object, delta = sample["frame"]["delta"].object
        delta["requests"] = .integer(requests)
        frame["delta"] = .object(delta)
        body["frame"] = .object(frame)
        return .object(body)
    }

    @MainActor func testOptionalConsentDoesNotStartSharingOrImportPreviewChoices() {
        let defaults = isolatedDefaults(), transport = RecordingTransport()
        let upload = make(defaults, transport)
        let local = ReportSimulation()
        local.select(.performance, enabled: true)
        XCTAssertTrue(upload.fields.isEmpty)
        upload.select(.effort, enabled: true)
        upload.select(.quotas, enabled: true)
        XCTAssertEqual(upload.fields, [.models, .effort, .quotas])
        XCTAssertEqual(local.fields, [.models, .performance])
        let restored = make(defaults, transport)
        XCTAssertEqual(restored.fields, upload.fields)
        XCTAssertFalse(restored.enabled)
        XCTAssertTrue(restored.activeFields.isEmpty)
        restored.select(.models, enabled: false)
        XCTAssertEqual(restored.fields, [.quotas])
        XCTAssertTrue(make(defaults, transport, demo: true).fields.isEmpty)
        XCTAssertTrue(transport.requests.isEmpty)
    }

    @MainActor func testSignedSelectionIsRenegotiatedOnReconnect() async throws {
        let mock = RecordingTransport(), gate = RetryGate()
        mock.sections = ["models","cost","traffic"]
        mock.maxModels = 3
        mock.extensions = ["executionModes":2,"perfScore":1]
        mock.expectedOptionalKeys = ["models"]
        let upload = retrying(mock, gate)
        defer { upload.stop(); gate.resume() }
        upload.select(.effort, enabled: true)
        upload.select(.sources, enabled: true)
        upload.startConfirmed()
        await waitFor { upload.runID != nil }
        XCTAssertEqual(upload.activeFields, [.models,.effort])
        XCTAssertEqual(upload.schedule.maxModels, 3)
        upload.select(.cost, enabled: true)
        XCTAssertFalse(upload.fields.contains(.cost))
        let monitor = LocalMonitor(model: DashboardModel(demo:true))
        var input = try sample(requests:3).object
        let details = try PreviewDetails.sample(Set(PreviewField.allCases), tags: MockSession().quotaTags)
        input["previewDetails"] = .object(details.sections)
        upload.consume(.object(input), monitor:monitor)
        await waitFor { upload.count == 1 }
        let body = try JSONDecoder().decode(JSONValue.self,from:XCTUnwrap(upload.latest?.body))
        XCTAssertEqual(body["models"].items.count, 2)
        for model in body["models"].items {
            XCTAssertEqual(Set(model["modeUsage"].items.map { $0["kind"].text }), ["effort"])
            XCTAssertNil(model.object["deltaMicroUsd"])
            XCTAssertNil(model.object["perfStats"])
        }
        upload.collectionFailed(CancellationError(), connected:true)
        await waitFor { gate.pending != nil }
        XCTAssertTrue(upload.activeFields.isEmpty)
        mock.sections = ["sources"]
        mock.maxModels = 0
        mock.expectedOptionalKeys = ["sources"]
        gate.resume()
        await waitFor { upload.runID != nil }
        XCTAssertEqual(upload.activeFields, [.sources])
        XCTAssertEqual(upload.schedule.maxModels, 0)
        upload.consume(.object(input), monitor:monitor)
        await waitFor { upload.count == 2 }
        let second = try JSONDecoder().decode(JSONValue.self,from:XCTUnwrap(upload.latest?.body))
        XCTAssertNil(second.object["models"])
        XCTAssertEqual(second["sources"].items.count, 2)
        XCTAssertTrue(second["sources"].items.allSatisfy { $0.object["cost"] == nil })
    }

    @MainActor func testRecoverableErrorsAndServerDelays() {
        for (code, reason) in [(URLError.Code.notConnectedToInternet, ReportingFailure.offline),
                               (.cannotFindHost, .dns), (.dnsLookupFailed, .dns), (.cannotConnectToHost, .unreachable),
                               (.timedOut, .timeout), (.networkConnectionLost, .connection),
                               (.secureConnectionFailed, .handshake)] {
            XCTAssertEqual(ReportingFailure.network(URLError(code)), reason)
            XCTAssertEqual(reason.retryDelay(attempt: 1, retryAfter: nil), 5)
        }
        XCTAssertEqual(ReportingFailure.network(URLError(.serverCertificateUntrusted)), .tls)
        for error: ReportingFailure in [.tls,.identity,.keychain,.service,.signature,.clock,.http(403),.http(422)] {
            XCTAssertNil(error.retryDelay(attempt: 1, retryAfter: nil))
        }
        XCTAssertEqual(ReportingFailure.rateLimited.retryDelay(attempt: 1, retryAfter: nil), 60)
        XCTAssertEqual(ReportingFailure.http(503).retryDelay(attempt: 1, retryAfter: 90), 90)
        XCTAssertEqual(ReportingFailure.http(408).retryDelay(attempt: 50, retryAfter: nil), 300)
        XCTAssertEqual(ReportingFailure.keychainLocked.retryDelay(attempt: 2, retryAfter: nil), 10)
        XCTAssertEqual(RadarHTTPS.retrySeconds(" 12 "), 12)
        XCTAssertEqual(RadarHTTPS.retrySeconds("1"), 5)
        XCTAssertEqual(RadarHTTPS.retrySeconds("9000"), 3600)
        XCTAssertNil(RadarHTTPS.retrySeconds("n/a"))
        XCTAssertEqual(RadarHTTPS.retrySeconds("Thu, 01 Jan 1970 00:01:30 GMT", now: Date(timeIntervalSince1970:0)),90)
    }

    @MainActor func testLegacyDeviceTriesSignedReportsWithoutRegisteringOnLaunchOrRetry() async throws {
        let defaults = isolatedDefaults()
        let mock = RecordingTransport(), gate = RetryGate()
        let device = UUID().uuidString.lowercased()
        defaults.set(device, forKey:"radar.v1.deviceId")
        defaults.set(device, forKey:"radar.v1.keyedDevice")
        defaults.set("Established", forKey:"radar.v1.nickname")
        mock.serverName = "Established"
        let upload = retrying(mock, gate, defaults: defaults)
        defer { upload.stop(); gate.resume() }
        upload.startConfirmed()
        await waitFor { upload.runID != nil }
        XCTAssertEqual(mock.requests.map(\.httpMethod), ["GET"])
        XCTAssertNil(upload.registration)
        let firstRun = upload.runID
        upload.consume(try sample(requests:1))
        await waitFor { upload.count == 1 }
        mock.status = 429
        mock.retryAfter = 75
        upload.consume(try sample(requests:2))
        await waitFor { gate.pending != nil }
        XCTAssertEqual(upload.rateLimits, 1)
        XCTAssertEqual(gate.delays, [75])
        mock.status = nil
        gate.resume()
        await waitFor { upload.runID != nil }
        XCTAssertNotEqual(upload.runID, firstRun)
        XCTAssertEqual(upload.registrations, 0)
        XCTAssertEqual(upload.reuses, 2)
        XCTAssertEqual(upload.reconnects, 1)
        upload.consume(try sample(requests:3))
        await waitFor { upload.count == 2 }
        XCTAssertEqual(mock.requests.compactMap { $0.url?.lastPathComponent },
                       ["agent-speed-report","reports","reports","agent-speed-report","reports"])
        XCTAssertEqual(upload.deviceID, device)
    }

    @MainActor func testRegisteredDeviceChangesNameWithPatchOnlyAfterRelaunch() async throws {
        let mock = RecordingTransport(), defaults = isolatedDefaults()
        let first = make(defaults, mock)
        XCTAssertTrue(first.edit("FirstName"))
        first.startConfirmed()
        await waitFor { first.runID != nil }
        first.stop()
        mock.requests.removeAll()
        let next = make(defaults, mock)
        defer { next.stop() }
        XCTAssertFalse(next.enabled)
        XCTAssertTrue(next.edit("NewName"))
        XCTAssertTrue(mock.requests.isEmpty)
        next.startConfirmed()
        await waitFor { next.runID != nil }
        XCTAssertEqual(mock.requests.map(\.httpMethod), ["GET","PATCH"])
        XCTAssertEqual(mock.serverName, "NewName")
        XCTAssertEqual(next.registrations, 0)
        next.consume(try sample(requests:1))
        await waitFor { next.count == 1 }
    }

    @MainActor func testOnlyUnknownDeviceMayRepairAndRecoveryIsBoundedAcrossLaunches() async throws {
        let mock = RecordingTransport(), gate = RetryGate(), defaults = isolatedDefaults()
        let upload = retrying(mock, gate, defaults: defaults)
        defer { upload.stop(); gate.resume() }
        upload.startConfirmed()
        await waitFor { upload.runID != nil }
        let oldID = upload.deviceID
        let oldRun = upload.runID
        mock.reject = "unknown_device"
        upload.consume(try sample(requests:1))
        await waitFor { gate.pending != nil }
        XCTAssertEqual(upload.failure,.unknownDevice)
        XCTAssertEqual(upload.registrations,1)
        mock.reject = nil
        mock.serverName = nil
        gate.resume()
        await waitFor { upload.runID != nil }
        XCTAssertEqual(upload.registrations,2)
        XCTAssertEqual(upload.deviceID,oldID)
        XCTAssertNotEqual(oldRun,upload.runID)
        XCTAssertEqual(mock.requests.filter { $0.url?.lastPathComponent == "reports" }.count,1)
        upload.consume(try sample(requests:2))
        await waitFor { upload.count == 1 }
        mock.reject = "unknown_device"
        upload.consume(try sample(requests:3))
        await waitFor { gate.pending != nil }
        XCTAssertGreaterThan(try XCTUnwrap(gate.delays.last),3500)
        upload.stop()
        gate.resume()
        let next = retrying(mock,gate,defaults:defaults)
        defer { next.stop() }
        mock.reject = nil
        next.startConfirmed()
        await waitFor { gate.pending != nil }
        XCTAssertGreaterThan(try XCTUnwrap(gate.delays.last),3500)
        XCTAssertEqual(next.registrations,0)
        XCTAssertEqual(mock.requests.filter { $0.url?.lastPathComponent == "devices" }.count,2)
    }

    @MainActor func testServerNameMismatchRenamesOnceAndNeverRegistersAgain() async throws {
        let mock = RecordingTransport(), gate = RetryGate()
        let upload = retrying(mock,gate)
        defer { upload.stop(); gate.resume() }
        upload.startConfirmed()
        await waitFor { upload.runID != nil }
        mock.reject = "username_mismatch"
        upload.consume(try sample(requests:1))
        await waitFor { gate.pending != nil }
        mock.reject = nil
        gate.resume()
        await waitFor { upload.runID != nil }
        XCTAssertEqual(mock.requests.last?.httpMethod,"PATCH")
        mock.reject = "username_mismatch"
        upload.consume(try sample(requests:2))
        await waitFor { !upload.enabled }
        XCTAssertEqual(upload.failure,.invalidName)
        XCTAssertEqual(upload.registrations,1)
        XCTAssertEqual(mock.requests.filter { $0.httpMethod == "PATCH" }.count,1)
    }

    @MainActor func testConflictsAndInvalidSignaturesNeverCauseRegistration() async throws {
        for code in ["device_mismatch","device_conflict","signature_invalid","username_invalid"] {
            let mock = RecordingTransport()
            let upload = make(isolatedDefaults(),mock)
            upload.startConfirmed()
            await waitFor { upload.runID != nil }
            mock.reject = code
            upload.consume(try sample(requests:1))
            await waitFor { !upload.enabled }
            XCTAssertNil(upload.retryAt)
            XCTAssertEqual(upload.registrations,1)
            XCTAssertEqual(mock.requests.count,3)
        }
    }

    @MainActor func testUnexpectedKeyChangeDoesNotRebindDevice() async throws {
        let defaults = isolatedDefaults(), original = RecordingTransport()
        let first = make(defaults, original)
        first.startConfirmed()
        await waitFor { first.runID != nil }
        first.stop()
        let replacement = RecordingTransport()
        let next = make(defaults, replacement)
        next.startConfirmed()
        await waitFor { next.failure != nil }
        XCTAssertEqual(next.failure,.identity)
        XCTAssertFalse(next.enabled)
        XCTAssertEqual(replacement.requests.map(\.httpMethod),["GET"])
    }

    @MainActor func testMenuColorTracksConnectionEvenWhenSharingRemainsEnabled() async {
        let mock = RecordingTransport(), gate = RetryGate()
        let upload = retrying(mock, gate)
        let control = MenuReportingControl(uploader: upload, language: .en)
        defer { upload.stop(); gate.resume() }
        XCTAssertEqual(control.tint, .secondary)
        upload.startConfirmed()
        XCTAssertEqual(control.tint, .secondary)
        await waitFor { upload.runID != nil }
        XCTAssertEqual(control.tint, .orange)
        upload.collectionFailed(ReportingFailure.collectorDisconnected, connected: false)
        await waitFor { gate.pending != nil }
        XCTAssertTrue(upload.enabled)
        XCTAssertEqual(control.tint, .secondary)
        gate.resume()
        await waitFor { upload.runID != nil }
        XCTAssertEqual(control.tint, .orange)
        upload.stop()
        XCTAssertEqual(control.tint, .secondary)
    }

    @MainActor func testRetryKeepsConsentAndBacksOffAcrossStages() async throws {
        let mock = RecordingTransport(), gate = RetryGate()
        let upload = retrying(mock, gate)
        defer { upload.stop(); gate.resume() }
        mock.discoveryError = .notConnectedToInternet
        upload.startConfirmed()
        await waitFor { gate.pending != nil }
        XCTAssertTrue(upload.enabled)
        XCTAssertNil(upload.runID)
        XCTAssertEqual(upload.stage, .discovery)
        XCTAssertEqual(upload.failure, .offline)
        XCTAssertNotNil(upload.retryAt)
        mock.discoveryError = nil
        mock.status = 503
        gate.resume()
        await waitFor { gate.pending != nil }
        XCTAssertEqual(upload.stage, .registration)
        XCTAssertEqual(upload.failure, .http(503))
        mock.status = 429
        mock.retryAfter = 97
        gate.resume()
        await waitFor { gate.pending != nil }
        XCTAssertEqual(upload.failure, .rateLimited)
        XCTAssertEqual(gate.delays, [5,10,97])
        XCTAssertEqual(upload.registrations, 2)
        XCTAssertEqual(upload.rateLimits, 1)
        mock.status = nil
        mock.retryAfter = nil
        gate.resume()
        await waitFor { upload.runID != nil }
        XCTAssertNil(upload.retryAt)
        XCTAssertNil(upload.failure)
        upload.consume(try sample(requests: 1))
        await waitFor { upload.count == 1 }
        XCTAssertEqual(upload.retryAttempt, 0)
    }

    @MainActor func testDroppedInFlightAndQueuedReportsAreNeverReplayed() async throws {
        let mock = RecordingTransport(), gate = RetryGate()
        let upload = retrying(mock, gate)
        defer { upload.stop(); gate.resume() }
        var ended: [String] = []
        upload.demandChanged = { if let id = $0 { ended.append(id) } }
        upload.startConfirmed()
        await waitFor { upload.runID != nil }
        let old = try XCTUnwrap(upload.runID)
        upload.consume(try sample(requests: 1))
        await waitFor { upload.count == 1 }
        mock.delayReport = true
        mock.reportError = .timedOut
        upload.consume(try sample(requests: 2))
        await waitFor { mock.pending != nil }
        upload.consume(try sample(requests: 3))
        mock.pending?.resume()
        await waitFor { gate.pending != nil }
        XCTAssertEqual(upload.failure, .timeout)
        XCTAssertEqual(upload.stage, .reporting)
        XCTAssertEqual(ended,[old])
        XCTAssertTrue(upload.enabled)
        XCTAssertNil(upload.runID)
        XCTAssertNil(upload.latest)
        XCTAssertEqual(upload.discarded, 1)
        upload.consume(try sample(requests: 4))
        mock.delayReport = false
        mock.reportError = nil
        gate.resume()
        await waitFor { upload.runID != nil }
        XCTAssertNotEqual(upload.runID, old)
        XCTAssertEqual(mock.requests.filter { $0.url?.path.hasSuffix("/reports") == true }.count, 2)
        upload.consume(try sample(requests: 5))
        await waitFor { upload.count == 2 }
        let sent = try mock.requests.filter { $0.url?.path.hasSuffix("/reports") == true }.map {
            try JSONDecoder().decode(JSONValue.self, from: XCTUnwrap($0.httpBody))
        }
        XCTAssertEqual(sent.map { $0["delta"]["requests"].number }, [1,2,5])
        XCTAssertEqual(sent.map { $0["run"]["seq"].number }, [1,2,1])
        XCTAssertEqual(sent.last?["run"]["id"].text, upload.runID)
        XCTAssertEqual(upload.registrations, 1)
        XCTAssertEqual(upload.reuses, 1)
        XCTAssertNil(upload.registration)
    }

    @MainActor func testStopWhileWaitingPreventsRetryAndReopeningIsOff() async throws {
        let defaults = isolatedDefaults(), mock = RecordingTransport(), gate = RetryGate()
        let upload = retrying(mock, gate, defaults: defaults)
        mock.discoveryError = .cannotFindHost
        upload.startConfirmed()
        await waitFor { gate.pending != nil }
        XCTAssertFalse(retrying(mock, gate, defaults: defaults).enabled)
        upload.stop()
        XCTAssertFalse(upload.enabled)
        XCTAssertNil(upload.failure)
        XCTAssertNil(upload.retryAt)
        mock.discoveryError = nil
        gate.resume()
        try await Task.sleep(for: .milliseconds(25))
        XCTAssertEqual(mock.requests.count, 1)
        XCTAssertNil(upload.runID)
    }

    @MainActor func testCollectorRecoveryWaitsLocallyAndIgnoresLateAcknowledgement() async throws {
        let mock = RecordingTransport(), gate = RetryGate()
        let upload = retrying(mock, gate)
        defer { upload.stop(); gate.resume() }
        upload.startConfirmed()
        await waitFor { upload.runID != nil }
        let old = upload.runID
        mock.delayReport = true
        upload.consume(try sample(requests: 7))
        await waitFor { mock.pending != nil }
        upload.collectionFailed(BridgeError.reportTimeout, connected:true)
        await waitFor { gate.pending != nil }
        XCTAssertEqual(upload.failure, .collectorTimeout)
        XCTAssertTrue(upload.enabled)
        let requests = mock.requests.count
        upload.prepareCollector = { throw ReportingFailure.collectorDisconnected }
        gate.resume()
        await waitFor { gate.pending != nil }
        XCTAssertEqual(upload.stage,.collector)
        XCTAssertEqual(upload.failure,.collectorDisconnected)
        XCTAssertEqual(mock.requests.count, requests)
        upload.prepareCollector = nil
        gate.resume()
        await waitFor { upload.runID != nil }
        XCTAssertNotEqual(upload.runID, old)
        mock.pending?.resume()
        await Task.yield()
        XCTAssertEqual(upload.count, 0)
        XCTAssertNil(upload.latest)
        XCTAssertEqual(upload.registrations,1)
        XCTAssertEqual(upload.reuses,1)
    }

    @MainActor func testPreviousRetryCannotRestartAfterManualOffAndNewConsent() async throws {
        let mock = RecordingTransport(), gate = RetryGate()
        let upload = retrying(mock, gate)
        defer { upload.stop(); gate.resume() }
        mock.discoveryError = .networkConnectionLost
        upload.startConfirmed()
        await waitFor { gate.pending != nil }
        upload.stop()
        mock.discoveryError = nil
        upload.startConfirmed()
        await waitFor { upload.runID != nil }
        let current = try XCTUnwrap(upload.runID)
        let requests = mock.requests.count
        gate.resume()
        try await Task.sleep(for: .milliseconds(25))
        XCTAssertEqual(mock.requests.count, requests)
        XCTAssertEqual(upload.runID, current)
        XCTAssertEqual(upload.retryAttempt, 0)
    }

    @MainActor func testCertificateFailureNeverRetriesOrRegisters() async {
        let mock = RecordingTransport(), gate = RetryGate()
        let upload = retrying(mock, gate)
        defer { upload.stop(); gate.resume() }
        mock.discoveryError = .serverCertificateUntrusted
        upload.startConfirmed()
        await waitFor { upload.failure != nil }
        XCTAssertEqual(upload.failure, .tls)
        XCTAssertFalse(upload.enabled)
        XCTAssertNil(upload.retryAt)
        XCTAssertEqual(mock.requests.count,1)
        XCTAssertTrue(gate.delays.isEmpty)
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
        let preview = try MockSession()
        try preview.example(fields: Set(PreviewField.allCases))
        let extended = try JSONDecoder().decode(JSONValue.self, from: XCTUnwrap(preview.receiver.report).body)
        sample["previewDetails"] = extended
        sample["models"] = extended["models"]
        sample["quotas"] = extended["quotas"]
        upload.consume(.object(sample))
        await waitFor { upload.count == 1 }
        XCTAssertEqual(mock.requests.map(\.httpMethod),["GET","POST","PATCH","POST"])
        XCTAssertEqual(mock.signatures,3)
        XCTAssertEqual(upload.schedule.interval,8)
        let sent = try XCTUnwrap(upload.latest)
        XCTAssertFalse(sent.wireText.contains("secret-model"))
        XCTAssertFalse(sent.wireText.contains("do-not-share"))
        XCTAssertFalse(sent.wireText.contains("private-host"))
        let body = try JSONDecoder().decode(JSONValue.self, from: sent.body)
        for key in ["previewDetails", "models", "sources", "quotas", "cost", "perfScore", "traffic"] {
            XCTAssertNil(body.object[key])
        }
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
        upload.consume(try sample(requests: 2))
        await waitFor { mock.pending != nil }
        upload.consume(try sample(requests: 3))
        mock.delayReport = false
        mock.pending?.resume()
        await waitFor { upload.count == 2 }
        XCTAssertEqual(upload.discarded, 0)
        mock.pending = nil
        mock.delayReport = true
        upload.consume(try sample(requests: 4))
        await waitFor { mock.pending != nil }
        upload.consume(try sample(requests: 5))
        upload.consume(try sample(requests: 6))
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
