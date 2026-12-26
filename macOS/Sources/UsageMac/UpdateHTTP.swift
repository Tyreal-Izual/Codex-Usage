import Foundation
import CryptoKit
import os

/// Each transfer owns one ephemeral session. URLSession invokes all delegate
/// callbacks on its serial queue. No account credentials or cookies are used.
private final class ReleaseTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let limit: Int
    let expected: Int?
    let progress: @Sendable (Double) -> Void
    private var file: FileHandle?
    private var received = 0
    private var bytes = Data()
    private var failure: UpdateFailure?
    private var lastPercent = -1
    private var completion: CheckedContinuation<Data, Error>?

    init(limit: Int, expected: Int?, file: FileHandle?, progress: @escaping @Sendable (Double) -> Void) {
        self.limit = limit
        self.expected = expected
        self.file = file
        self.progress = progress
    }

    func get(_ url: URL) async throws -> Data {
        guard UpdateRelease.trusted(url) else { throw UpdateFailure.untrustedURL }
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = file == nil ? 30 : 300
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.setValue("Usage-Mac-Updater", forHTTPHeaderField: "User-Agent")
        if url == UpdateRelease.feed {
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        }
        // Cancellation can arrive before the continuation is registered.
        // Publish the task only after installing the delegate's completion.
        let active = OSAllocatedUnfairLock<URLSessionDataTask?>(initialState: nil)
        let result = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { wait in
                let transfer = session.dataTask(with: request)
                completion = wait
                active.withLock { $0 = transfer }
                transfer.resume()
                if Task.isCancelled { transfer.cancel() }
            }
        } onCancel: {
            active.withLock { $0 }?.cancel()
        }
        try Task.checkCancellation()
        return result
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, UpdateRelease.trusted(url) else {
            failure = .untrustedURL
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, let url = http.url, UpdateRelease.trusted(url) else {
            failure = .untrustedURL
            completionHandler(.cancel)
            return
        }
        if http.statusCode != 200 {
            failure = failure ?? ([403, 429].contains(http.statusCode) ? .rateLimit : .network)
        } else if response.expectedContentLength > Int64(limit) {
            failure = .size
        }
        completionHandler(failure == nil ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil else { return }
        guard data.count <= limit - received else { failure = .size; dataTask.cancel(); return }
        received += data.count
        do {
            if let file {
                try file.write(contentsOf: data)
                let percent = received * 100 / limit
                if percent != lastPercent {
                    lastPercent = percent
                    progress(Double(percent) / 100)
                }
            } else {
                bytes.append(data)
            }
        } catch {
            failure = .install
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        do { try file?.close() } catch { failure = .install }
        file = nil
        if let failure { completion?.resume(throwing: failure) }
        else if let error { completion?.resume(throwing: error) }
        else if let expected, received != expected { completion?.resume(throwing: UpdateFailure.size) }
        else { completion?.resume(returning: bytes) }
        completion = nil
    }
}

protocol UpdateSource: Sendable {
    func latest() async throws -> Data
    func download(_ file: UpdateRelease.Asset, to target: URL?, progress: @escaping @Sendable (Double) -> Void) async throws -> Data
}

struct GitHubUpdates: UpdateSource {
    func latest() async throws -> Data {
        try await ReleaseTransfer(limit: UpdateRelease.maxFeed, expected: nil, file: nil, progress: { _ in })
            .get(UpdateRelease.feed)
    }

    func download(_ file: UpdateRelease.Asset, to target: URL?, progress: @escaping @Sendable (Double) -> Void) async throws -> Data {
        var handle: FileHandle?
        if let target {
            guard FileManager.default.createFile(atPath: target.path, contents: nil),
                  let output = try? FileHandle(forWritingTo: target) else { throw UpdateFailure.install }
            handle = output
        }
        return try await ReleaseTransfer(limit: file.size, expected: file.size, file: handle, progress: progress).get(file.url)
    }
}

enum UpdateIntegrity {
    static func check(_ data: Data, size: Int, digest: String?) throws {
        guard data.count == size else { throw UpdateFailure.size }
        if let digest {
            let value = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard value == digest else { throw UpdateFailure.checksum }
        }
    }
}
