import Foundation
import Darwin
import os

/// Consume a burst without moving its remaining bytes after every reply.
struct ReplyBuffer {
    private var storage = Data()
    private var cursor = 0
    private var searchStart = 0
    let limit: Int
    init(limit: Int = 32 * 1024 * 1024) { self.limit = limit }
    var pendingBytes: Int { storage.endIndex - cursor }

    mutating func append(_ data: Data) -> Bool {
        guard data.count <= limit - pendingBytes else { return false }
        if cursor > storage.startIndex {
            let searchedBytes = searchStart - cursor
            storage.removeSubrange(storage.startIndex..<cursor)
            cursor = storage.startIndex
            searchStart = cursor + searchedBytes
        }
        storage.append(data)
        return true
    }

    mutating func nextLine() -> Data? {
        guard let end = storage[searchStart...].firstIndex(of: 0x0A) else {
            // A fragmented reply may span many pipe reads. Only search new bytes next time.
            searchStart = storage.endIndex
            return nil
        }
        let line = storage.subdata(in: cursor..<end)
        cursor = storage.index(after: end)
        searchStart = cursor
        if cursor == storage.endIndex { reset() }
        return line
    }

    mutating func consume(_ data: Data, deliver: (Result<BridgeReply, BridgeError>) -> Void) {
        guard !data.isEmpty else {
            deliver(.failure(.message("Collector disconnected. Use Reconnect to try again.")))
            return
        }
        guard append(data) else {
            deliver(.failure(.message("Collector response exceeded the size limit. Reconnect to try again.")))
            return
        }
        while let line = nextLine() {
            do {
                let reply = try autoreleasepool { try JSONDecoder().decode(BridgeReply.self, from: line) }
                deliver(.success(reply))
            } catch {
                deliver(.failure(.message("Invalid collector response. Use Reconnect to try again.")))
                return
            }
        }
    }

    mutating func reset() {
        storage = Data()
        cursor = storage.startIndex
        searchStart = cursor
    }
}

@MainActor
protocol CollectorConnection: AnyObject {
    var onDisconnect: ((String) -> Void)? { get set }
    func start() throws
    func request(_ action: String, values: [String: JSONValue]) async throws -> JSONValue
    func stop()
}

@MainActor
final class CollectorClient: CollectorConnection {
    var onDisconnect: ((String) -> Void)?
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var nextID = 0
    private var generation = UUID()
    private var pending: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var timeouts: [Int: Task<Void, Never>] = [:]
    private struct QueuedReport {
        let id: Int
        let data: Data
    }
    private var activeReports: [String: Int] = [:]
    private var queuedReports: [String: QueuedReport] = [:]
    private var healthProbe: Task<Void, Never>?
    private let environmentOverrides: [String: String]
    private let reportTimeout: Duration
    private let controlTimeout: Duration
    private static let ignoreBrokenPipe: Void = { _ = signal(SIGPIPE, SIG_IGN) }()

    init(environment: [String: String] = [:], reportTimeout: Duration = .seconds(120),
         controlTimeout: Duration = .seconds(15)) {
        environmentOverrides = environment
        self.reportTimeout = reportTimeout
        self.controlTimeout = controlTimeout
        _ = Self.ignoreBrokenPipe
    }

    func start() throws {
        guard process?.isRunning != true else { return }
        stop()
        let task = Process()
        let resources = Bundle.main.resourceURL
        let bundled = resources?.appendingPathComponent("helper/usage-helper")
        var environment = ProcessInfo.processInfo.environment
        environment.merge(environmentOverrides) { _, override in override }
        // Finder does not inherit the interactive shell PATH.
        environment["PATH"] = [environment["PATH"] ?? "", NSHomeDirectory() + "/.local/bin",
                               "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"].joined(separator: ":")
        environment["PYTHONUNBUFFERED"] = "1"
        environment["PYTHONDONTWRITEBYTECODE"] = "1"
        environment["PYTHONUTF8"] = "1"
        if let bundled, FileManager.default.isExecutableFile(atPath: bundled.path) {
            task.executableURL = bundled
        } else {
            #if USAGE_PACKAGED_RELEASE
            throw BridgeError.message("The bundled usage collector is missing. Reinstall Usage.app.")
            #else
            let root = environment["USAGE_PROJECT_DIR"].map { URL(fileURLWithPath: $0) }
                ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let python = environment["USAGE_PYTHON"] ?? "/usr/bin/env"
            task.executableURL = URL(fileURLWithPath: python)
            task.arguments = (python == "/usr/bin/env" ? ["python3"] : []) + ["-B", root.appendingPathComponent("backend/native_backend.py").path]
            #endif
        }
        // Configuration is applied before any network collectors start.
        task.arguments = (task.arguments ?? []) + ["--sources", "codex,claude"]
        task.environment = environment
        let incoming = Pipe(), outgoing = Pipe()
        task.standardInput = incoming
        task.standardOutput = outgoing
        task.standardError = FileHandle.nullDevice
        let session = UUID()
        generation = session
        // Each pipe owns its partial line. Decode on the file handler's queue,
        // then deliver complete replies in wire order to this session only.
        let buffer = OSAllocatedUnfairLock(initialState: ReplyBuffer())
        let deliver: @Sendable (Result<BridgeReply, BridgeError>) -> Void = { [weak self] result in
            DispatchQueue.main.async {
                guard let self, self.generation == session else { return }
                switch result {
                case .success(let reply): self.receive(reply)
                case .failure(let error): self.disconnected(error.localizedDescription)
                }
            }
        }
        outgoing.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            buffer.withLock { $0.consume(data, deliver: deliver) }
        }
        task.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.generation == session else { return }
                self.disconnected("Collector stopped. Use Reconnect to try again.")
            }
        }
        do { try task.run() }
        catch {
            outgoing.fileHandleForReading.readabilityHandler = nil
            throw BridgeError.message("Could not launch the Python collector: \(error.localizedDescription)")
        }
        process = task
        input = incoming.fileHandleForWriting
        output = outgoing.fileHandleForReading
    }

    func request(_ action: String, values: [String: JSONValue] = [:]) async throws -> JSONValue {
        try Task.checkCancellation()
        guard process?.isRunning == true, input != nil else {
            disconnected("Collector is not connected. Reconnect to try again.")
            throw BridgeError.message("Collector is not connected.")
        }
        nextID += 1
        let id = nextID
        var payload = values
        payload["action"] = .string(action)
        payload["id"] = .integer(id)
        var data = try JSONEncoder().encode(JSONValue.object(payload))
        data.append(0x0A)
        // Manual Radar requests perform network I/O. Give them the same queue,
        // timeout and recovery behavior as the other interactive reports.
        let manualRadar = action == "radar" && values["force"]?.flag == true
        let collecting = action == "report" || manualRadar
        let timeout = collecting ? reportTimeout : controlTimeout
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending[id] = continuation
                timeouts[id] = Task { [weak self] in
                    // System sleep must not consume a report or health-probe timeout.
                    do { try await Task.sleep(for: timeout, clock: .suspending) }
                    catch { return }
                    guard let self, self.pending[id] != nil else { return }
                    if collecting {
                        self.finish(id, result: .failure(BridgeError.reportTimeout))
                        self.checkHealth()
                    } else {
                        self.disconnected("Collector control request timed out. Reconnect to try again.")
                    }
                }
                if collecting, let report = manualRadar ? "radar" : values["report"]?.text, !report.isEmpty {
                    if activeReports[report] != nil {
                        // Settings changes keep only the latest replacement, outside the helper pool.
                        if let previous = queuedReports[report] {
                            finish(previous.id, result: .failure(CancellationError()))
                        }
                        queuedReports[report] = QueuedReport(id: id, data: data)
                        return
                    }
                    activeReports[report] = id
                }
                send(data)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(id, result: .failure(CancellationError())) }
        }
    }

    private func receive(_ reply: BridgeReply) {
        finish(reply.id, result: reply.ok ? .success(reply.result ?? .null)
               : .failure(BridgeError.message(reply.error ?? "Collection failed")))
        if let report = activeReports.first(where: { $0.value == reply.id })?.key {
            activeReports.removeValue(forKey: report)
            if let next = queuedReports.removeValue(forKey: report) {
                activeReports[report] = next.id
                send(next.data)
            }
        }
    }

    private func finish(_ id: Int, result: Result<JSONValue, Error>) {
        // Cancelling a Swift waiter does not cancel the collection already sent to Python.
        // Its active slot is released only by a helper reply or by closing the session.
        if let report = queuedReports.first(where: { $0.value.id == id })?.key {
            queuedReports.removeValue(forKey: report)
        }
        timeouts.removeValue(forKey: id)?.cancel()
        pending.removeValue(forKey: id)?.resume(with: result)
    }

    private func send(_ data: Data) {
        guard let input else { return }
        do { try input.write(contentsOf: data) }
        catch { disconnected("Collector connection failed: \(error.localizedDescription)") }
    }

    private func checkHealth() {
        guard healthProbe == nil else { return }
        let session = generation
        healthProbe = Task { [weak self] in
            guard let self, self.generation == session, !Task.isCancelled else { return }
            defer { if self.generation == session { self.healthProbe = nil } }
            do {
                // hello runs on the helper's input thread, independently of report workers.
                let reply = try await self.request("hello")
                guard self.generation == session, !Task.isCancelled else { return }
                guard reply["protocol"].number == 1 else {
                    throw BridgeError.message("Invalid collector health response")
                }
            } catch {
                guard self.generation == session, !Task.isCancelled else { return }
                self.disconnected("Collector health check failed: \(error.localizedDescription)")
            }
        }
    }

    private func disconnected(_ message: String) {
        guard process != nil || input != nil || output != nil else { return }
        close(message)
        onDisconnect?(message)
    }

    private func close(_ message: String) {
        // Invalidate queued EOF/termination callbacks before releasing the session.
        generation = UUID()
        healthProbe?.cancel()
        healthProbe = nil
        let task = process
        process = nil
        task?.terminationHandler = nil
        output?.readabilityHandler = nil
        try? input?.close()
        input = nil
        try? output?.close()
        output = nil
        if let task, task.isRunning { task.terminate() }
        activeReports.removeAll()
        queuedReports.removeAll()
        for id in Array(pending.keys) { finish(id, result: .failure(BridgeError.message(message))) }
    }

    // Intentional shutdown must not surface a reconnect warning.
    func stop() { close("Collector stopped") }
}
