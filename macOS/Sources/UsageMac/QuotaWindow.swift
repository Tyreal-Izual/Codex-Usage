import Foundation
import Observation

/// Account percentages and Mac API equivalents have different sources and clocks.
struct QuotaWindow: Identifiable, Equatable {
    let source: String
    let seconds: Int
    let used: Double
    let reset: Date?
    let observed: Date?
    let plan: String
    let stale: Bool

    var id: String { "\(source)-\(seconds)" }
    var period: String { seconds == 18_000 ? "5h" : "7d" }
    var provider: String { source == "codex" ? "Codex" : "Claude" }
    var percent: String {
        let value = used.rounded() == used ? String(Int(used)) : String(format: "%.1f", used)
        return value + "%"
    }

    func elapsed(at date: Date) -> Double? {
        LimitFormatting.timeLeftFraction(resetAt: reset, now: date, windowSeconds: Double(seconds)).map { 1 - $0 }
    }

    func request(at now: Date) -> JSONValue? {
        guard let observed, let reset, reset > now, reset > observed,
              reset.timeIntervalSince(observed) <= Double(seconds) else { return nil }
        return .object(["source": .string(source), "seconds": .integer(seconds),
                        "used": .number(used), "reset": .number(reset.timeIntervalSince1970),
                        "at": .number(observed.timeIntervalSince1970), "plan": .string(plan)])
    }

    static func windows(codex: JSONValue, claude: JSONValue, now: Date) -> [Self] {
        var result: [Self] = []
        func add(_ raw: JSONValue, source: String, fallback: Int, observed: Date?, plan: String, stale: Bool) {
            guard let used = raw["used_percent"].number ?? raw["used_percentage"].number,
                  used.isFinite, (0...100).contains(used) else { return }
            let length = raw["limit_window_seconds"].number ?? Double(fallback)
            guard length == 18_000 || length == 604_800 else { return }
            let reset = LimitFormatting.resetAt(raw, collectedAt: observed)
            let window = Self(source: source, seconds: Int(length), used: used, reset: reset,
                              observed: observed, plan: plan, stale: stale || (reset.map { $0 <= now } ?? false))
            if !result.contains(where: { $0.id == window.id }) { result.append(window) }
        }
        let rate = codex["endpoints"]["rate_limit_status"]["data"]
        let codexWindows = LimitWindows(rate["rate_limit"])
        let date = LimitFormatting.retrievedAt(codex)
        for (window, fallback) in [(codexWindows.primary, 18_000), (codexWindows.weekly, 604_800)] {
            add(window, source: "codex", fallback: fallback, observed: date, plan: rate["plan_type"].text,
                stale: date.map { now.timeIntervalSince($0) > 900 } ?? false)
        }
        let info = ClaudeLimitDetails(rate: claude, now: now)
        let plan = claude["plan_type"].text.isEmpty ? claude["plan"].text : claude["plan_type"].text
        for (key, seconds) in [("five_hour", 18_000), ("seven_day", 604_800)] {
            add(claude[key], source: "claude", fallback: seconds, observed: info.capturedAt,
                plan: plan, stale: info.stale == true)
        }
        return result
    }
}

extension LocalMonitor {
    var quotaWindows: [QuotaWindow] {
        QuotaWindow.windows(codex: model.codexEnabled ? model.reportState(.online).data ?? .null : .null,
                            claude: model.claudeEnabled ? model.reportState(.claude).data?["rate_limits"] ?? .null : .null,
                            now: .now)
    }

    var allowsWindowCosts: Bool { options.showCost && model.liveDevices.contains(.local) }
}

@MainActor @Observable
final class QuotaBook {
    private(set) var result: JSONValue = .null
    private(set) var loading = false
    private(set) var failed = false
    private var lastQuery: [JSONValue] = []
    @ObservationIgnored private var lastRead: Date = .distantPast

    func entry(_ window: QuotaWindow, now: Date = .now) -> JSONValue {
        let row = result[window.id]
        guard let end = window.reset, end > now, let reported = row["reset"].number,
              abs(reported - end.timeIntervalSince1970) < 0.001,
              let request = window.request(at: now), lastQuery.contains(request) else { return .null }
        return row
    }

    func refresh(_ monitor: LocalMonitor, preview: Bool = false, reportInstall: String? = nil) async {
        guard !loading, preview || (monitor.panelVisible && monitor.allowsWindowCosts) else { return }
        let windows = monitor.quotaWindows
        let query = windows.compactMap { $0.request(at: .now) }
        guard !query.isEmpty, query != lastQuery || Date.now.timeIntervalSince(lastRead) >= 15 else { return }
        loading = true
        defer { loading = false }
        do {
            let value: JSONValue
            if monitor.model.demo {
                var rows: [String: JSONValue] = [:]
                for window in windows {
                    let cost: Double = switch window.id {
                    case "codex-18000": 15.32
                    case "codex-604800": 403.44
                    case "claude-18000": 2.80
                    default: 42.36
                    }
                    let cap = (cost / max(1, window.used)) * 125
                    rows[window.id] = .object([
                        "reset": .number(window.reset?.timeIntervalSince1970 ?? 0),
                        "cost": .number(cost), "cap": .number(cap), "requests": .integer(120),
                        "unknown": .integer(0), "periods": .integer(3), "confidence": .string("low"),
                        "account": .number(cost * 1.25), "coverage": .number(0.8),
                        "low": .number(cap * 0.85), "high": .number(cap * 1.18)
                    ])
                }
                value = .object(rows)
            } else {
                value = try await monitor.model.quotaUsage(query, preview: preview, reportInstall: reportInstall)
            }
            result = value
            lastQuery = query
            lastRead = .now
            failed = false
        } catch {
            failed = !(error is CancellationError)
        }
    }
}

/// Simulation and publishing use separate instances. Only the publisher
/// supplies an installation ID, and only when a read is actually due.
@MainActor
final class ReportQuotaSampler {
    private(set) var book = QuotaBook()
    private var task: Task<Void, Never>?
    private var nextRead = ContinuousClock.now

    func refresh(_ monitor: LocalMonitor, installation: () -> String? = { nil }) {
        guard !monitor.model.demo, task == nil, ContinuousClock.now >= nextRead else { return }
        nextRead = ContinuousClock.now.advanced(by: .seconds(15))
        let install = installation()
        task = Task { [weak self, weak monitor, book] in
            defer {
                if self?.book === book { self?.task = nil }
            }
            guard let monitor, !Task.isCancelled else { return }
            await book.refresh(monitor, preview: true, reportInstall: install)
        }
    }

    func reset() {
        task?.cancel()
        task = nil
        nextRead = .now
        book = QuotaBook()
    }
}

enum QuotaMoney {
    static func compact(_ n: Double) -> String {
        if n > 0 && n < 0.01 { return "<0.01" }
        if n >= 100_000 { return MeterFormat.tokens(n) }
        if n >= 100 { return n.formatted(.number.precision(.fractionLength(0)).locale(Locale(identifier: "en_US"))) }
        return String(format: "%.2f", n)
    }

    static func used(_ value: JSONValue, full: Bool = false) -> String {
        guard let amount = value["cost"].number, let requests = value["requests"].number, requests > 0,
              (value["unknown"].number ?? 0) < requests else { return "—" }
        let partial = (value["unknown"].number ?? 0) > 0 || value["incomplete"].flag == true
        return CostSummary.dollars(amount, compact: !full, partial: partial,
                                   abbreviateAt: full ? .infinity : 100_000, wholeDollars: !full)
    }

    static func cap(_ value: JSONValue) -> String {
        guard let amount = value["cap"].number else { return "—" }
        return "≈" + compact(amount)
    }
}
