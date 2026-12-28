import SwiftUI
import UniformTypeIdentifiers

enum HistorySource: String, CaseIterable, Identifiable {
    case all, codex, claude, desktop
    var id: Self { self }
    func title(_ l: Language) -> String {
        switch self {
        case .all: l.text("All sources", "全部来源")
        case .codex: "Codex"
        case .claude: "Claude Code"
        case .desktop: "Claude Desktop"
        }
    }
    var color: Color {
        switch self {
        case .all: DashboardTheme.accent
        case .codex: MeterAgent.codex.ink(light: false)
        case .claude: MeterAgent.claude.ink(light: false)
        case .desktop: MeterPalette.sky
        }
    }
    var trafficSource: HistorySource { self == .desktop ? .claude : self }
}

enum HistoryPeriod: String, CaseIterable, Identifiable {
    case today, yesterday, week, month, quarter, thisMonth, lastMonth, custom
    var id: Self { self }
    func title(_ l: Language) -> String {
        switch self {
        case .today: l.text("Today", "今天")
        case .yesterday: l.text("Yesterday", "昨天")
        case .week: l.text("7 days", "7 天")
        case .month: l.text("30 days", "30 天")
        case .quarter: l.text("90 days", "90 天")
        case .thisMonth: l.text("This month", "本月")
        case .lastMonth: l.text("Last month", "上月")
        case .custom: l.text("Custom", "自定义")
        }
    }
}

enum HistoryMetric: String, CaseIterable, Identifiable {
    case output, cost, network
    var id: Self { self }
    func title(_ l: Language) -> String {
        switch self {
        case .output: l.text("Daily output", "每日输出")
        case .cost: l.text("Cost", "费用")
        case .network: l.text("Network", "网络流量")
        }
    }
}

struct HistorySpan: Equatable {
    static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .autoupdatingCurrent
        return c
    }
    static func shifted(_ date: Date, _ days: Int) -> Date {
        calendar.date(byAdding: .day, value: days, to: date) ?? date
    }
    static func key(_ date: Date) -> String {
        let d = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", d.year!, d.month!, d.day!)
    }

    let first, last, prior: Date
    let days: Int
    init(_ period: HistoryPeriod, today: Date, start: Date, end: Date) {
        let cal = Self.calendar
        let day = cal.startOfDay(for: today)
        let beginning = cal.dateInterval(of: .month, for: day)!.start
        switch period {
        case .lastMonth:
            first = cal.date(byAdding: .month, value: -1, to: beginning)!
            last = Self.shifted(beginning, -1)
        case .thisMonth: first = beginning; last = day
        case .yesterday: first = Self.shifted(day, -1); last = first
        case .custom:
            last = min(day, cal.startOfDay(for: end))
            first = min(last, max(Self.shifted(last, -364), cal.startOfDay(for: start)))
        default:
            let length = period == .quarter ? 90 : period == .month ? 30 : period == .week ? 7 : 1
            first = Self.shifted(day, 1-length)
            last = day
        }
        days = (cal.dateComponents([.day], from: first, to: last).day ?? 0) + 1
        prior = Self.shifted(first, -days)
    }
    func title(_ l: Language) -> String {
        let from = first.formatted(.dateTime.year().month().day().locale(l.locale))
        let to = last.formatted(.dateTime.year().month().day().locale(l.locale))
        return days == 1 ? from : "\(from) – \(to)  ·  \(days)" + l.text(" days", " 天")
    }
}

struct HistoryTotals {
    var output = 0.0, input = 0.0, requests = 0.0, cost = 0.0, unknown = 0.0
    var timedOutput = 0.0, seconds = 0.0, unfinished = 0.0
    var speed: Double? { seconds > 0 ? timedOutput / seconds : nil }
    var amount: Double? { requests > unknown ? cost : nil }
    var costLabel: String {
        guard let amount else { return "—" }
        return CostSummary.dollars(amount, compact: true, partial: unknown > 0, abbreviateAt: 10_000)
    }
    static func + (a: Self, b: Self) -> Self {
        Self(output: a.output+b.output, input: a.input+b.input, requests: a.requests+b.requests,
             cost: a.cost+b.cost, unknown: a.unknown+b.unknown, timedOutput: a.timedOutput+b.timedOutput,
             seconds: a.seconds+b.seconds, unfinished: a.unfinished+b.unfinished)
    }
}

struct HistoryModelKey: Hashable {
    enum ReviewPeriod: String {
        case before, free

        func title(_ l: Language) -> String {
            switch self {
            case .before: l.text("Before Oct 6, 2026 · UTC", "2026-10-06 前 · UTC")
            case .free: l.text("From Oct 6, 2026 · UTC", "2026-10-06 起 · UTC")
            }
        }
    }

    let source: HistorySource
    let name: String
    let reviewPeriod: ReviewPeriod?
}

struct HistoryDay: Identifiable {
    let date: Date
    let id: String
    var bySource: [HistorySource: HistoryTotals] = [:]
    var transfer: [HistorySource: Transfer] = [:]
    var total: HistoryTotals { bySource.values.reduce(HistoryTotals(), +) }
    var traffic: Transfer? { transfer.isEmpty ? nil : transfer.values.reduce(Transfer(), +) }
    func value(_ metric: HistoryMetric, _ source: HistorySource) -> Double {
        switch metric {
        case .output: bySource[source]?.output ?? 0
        case .cost: bySource[source]?.cost ?? 0
        case .network: (transfer[source]?.up ?? 0) + (transfer[source]?.down ?? 0)
        }
    }
}

struct HistoryReport {
    let span: HistorySpan
    let sources: [HistorySource]
    let days: [HistoryDay]
    let total, previous: HistoryTotals
    let models: [(key: HistoryModelKey, value: HistoryTotals)]
    private(set) var modelProviders: [String: String] = [:]
    let trafficStart: String?
    let scopeID: String
    let excludedCount: Int
    let cachedCount: Int
    let retainedDays: Set<String>
    var active: Int { days.filter { $0.total.requests > 0 }.count }
    var trafficSources: [HistorySource] {
        [.codex, .claude].filter { source in sources.contains { $0.trafficSource == source } }
    }
    init(data: JSONValue, span: HistorySpan, sources: [HistorySource], scopeID: String = "local") {
        self.scopeID = scopeID
        let devices = data["devices"].object.values
        excludedCount = devices.filter { $0["state"].text == "missing" }.count
        cachedCount = devices.filter { $0["state"].text == "cached" }.count
        self.span = span
        self.sources = sources
        let first = HistorySpan.key(span.first), last = HistorySpan.key(span.last)
        retainedDays = Set(data["retainedDays"].items.map(\.text).filter { $0 >= first && $0 <= last })
        let before = HistorySpan.key(span.prior)
        var current: [String: [HistorySource: HistoryTotals]] = [:]
        var prev = HistoryTotals()
        var grouped: [HistoryModelKey: HistoryTotals] = [:]
        var modelOutput: [HistorySource: [String: Double]] = [:]
        for row in data["rows"].items {
            let date = row["day"].text
            guard date >= before, date <= last, let source = HistorySource(rawValue: row["source"].text),
                  sources.contains(source) else { continue }
            let value = HistoryTotals(output: row["output"].number ?? 0, input: row["inputs"].number ?? 0,
                                      requests: row["requests"].number ?? 0, cost: row["cost"].number ?? 0,
                                      unknown: row["unknown"].number ?? 0, timedOutput: row["timedOutput"].number ?? 0,
                                      seconds: row["seconds"].number ?? 0, unfinished: row["unfinished"].number ?? 0)
            if date < first { prev = prev + value; continue }
            current[date, default: [:]][source] = (current[date]?[source] ?? HistoryTotals()) + value
            let key = HistoryModelKey(source: source, name: row["model"].text,
                                      reviewPeriod: .init(rawValue: row["reviewPeriod"].text))
            let provider = row["provider"].text
            if !provider.isEmpty { modelProviders[key.name] = provider }
            modelOutput[source, default: [:]][key.name, default: 0] += value.output
            grouped[key] = (grouped[key] ?? HistoryTotals()) + value
        }
        let families = Set(sources.map(\.trafficSource))
        let traffic = scopeID.hasPrefix("ssh:") ? [:] : data["traffic"].object
        trafficStart = traffic.keys.filter { day in
            families.contains { traffic[day]?[$0.rawValue].items.count == 2 }
        }.min()
        days = (0..<span.days).map { i in
            let date = HistorySpan.shifted(span.first, i), id = HistorySpan.key(date)
            var day = HistoryDay(date: date, id: id, bySource: current[id] ?? [:])
            for source in families {
                let pair = traffic[id]?[source.rawValue].items ?? []
                if pair.count == 2 {
                    day.transfer[source] = Transfer(down: pair[0].number ?? 0, up: pair[1].number ?? 0)
                }
            }
            return day
        }
        total = days.map(\.total).reduce(HistoryTotals(), +)
        previous = prev
        // Keep both review periods together at the model's original output rank.
        func sortKey(_ key: HistoryModelKey) -> (Double, String, String, String) {
            (-(modelOutput[key.source]?[key.name] ?? 0), key.source.rawValue, key.name, key.reviewPeriod?.rawValue ?? "")
        }
        models = grouped.sorted { sortKey($0.key) < sortKey($1.key) }
    }

    // Export a consistent filtered daily table. A blank is distinct from a measured zero.
    func csv() -> Data {
        let header = ["date","sources","output_tokens","input_tokens_including_cache","requests",
                      "average_tok_s","api_equivalent_usd","unpriced_requests","received_bytes","sent_bytes",
                      "device_scope","offline_excluded","offline_cached","traffic_scope","unfinished_requests","retained_day"]
        var lines = [header.joined(separator: ",")]
        let names = sources.map(\.rawValue).joined(separator: "+")
        for day in days {
            let t = day.total
            let fields = [day.id, names, String(Int(t.output)), String(Int(t.input)), String(Int(t.requests)),
                          t.speed.map { String(format: "%.4f", $0) } ?? "",
                          t.amount.map { String(format: "%.8f", $0) } ?? "", String(Int(t.unknown)),
                          day.traffic.map { String(Int($0.down)) } ?? "",
                          day.traffic.map { String(Int($0.up)) } ?? "", scopeID,
                          String(excludedCount), String(cachedCount), day.traffic == nil ? "" : "local",
                          String(Int(t.unfinished)), retainedDays.contains(day.id) ? "1" : "0"]
            lines.append(fields.joined(separator: ","))
        }
        return Data((lines.joined(separator: "\r\n") + "\r\n").utf8)
    }
}

struct HistoryCSV: FileDocument {
    static let readableContentTypes: [UTType] = [.commaSeparatedText]
    let data: Data
    init(_ report: HistoryReport) { data = report.csv() }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
