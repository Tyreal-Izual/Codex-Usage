import SwiftUI

@MainActor @Observable
final class HistoryBook {
    var scope: UsageScope = .combined
    var period = HistoryPeriod.month
    var source = HistorySource.all
    var metric = HistoryMetric.output
    var customStart = HistorySpan.shifted(Date.now, -29)
    var customEnd = Date.now
    var today = Date.now
    private(set) var data: JSONValue = .null
    private(set) var loading = false
    private(set) var failed = false
    private(set) var collected: Set<String> = []
    private var loadedScope: UsageScope?
    private var loadedHosts: [String] = []
    private(set) var timeZoneID = TimeZone.autoupdatingCurrent.identifier
    private var calendarRevision = UUID()
    @ObservationIgnored private var inFlight: Task<Void, Never>?

    var span: HistorySpan { HistorySpan(period, today: today, start: customStart, end: customEnd) }
    var updated: Date? { data["updated"].number.map(Date.init(timeIntervalSince1970:)) }

    static func hosts(_ model: DashboardModel) -> [String] {
        model.demo ? ["Lab Machine", "Windows PC"] : model.sshHosts
    }

    static func sources(_ model: DashboardModel) -> [HistorySource] {
        (model.codexEnabled ? [HistorySource.codex] : []) + (model.claudeEnabled ? [.claude, .desktop] : [])
    }

    // Filtering the full page by source doesn't change what the helper collected.
    var matchesOverview: Bool { scope == .combined && period == .month }

    func overviewReport(_ model: DashboardModel) -> HistoryReport? {
        let providers = model.sources.intersection(["codex", "claude"])
        let hosts = Self.hosts(model)
        guard matchesOverview, !providers.isEmpty, covers(providers, hosts: hosts) else { return nil }
        return HistoryReport(data: data, span: span, sources: Self.sources(model),
                             scopeID: hosts.isEmpty ? "local" : scope.id)
    }

    func queryID(_ model: DashboardModel) -> String {
        let providers = model.sources.intersection(["codex", "claude"])
        return [scope.id, timeZoneID, Self.hosts(model).joined(separator: ","), providers.sorted().joined(),
                String(model.canReadHistory), HistorySpan.key(span.prior)].joined(separator: "|")
    }

    func poll(_ model: DashboardModel) async {
        today = .now
        await load(model)
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
            syncTimeZone()
            today = .now
            if model.automatic { await load(model) }
        }
    }

    func reconcile(hosts: [String]) {
        if let host = scope.remoteHost, !hosts.contains(host) { scope = .combined }
    }

    /// A date picker selects civil dates. Preserve those dates when midnight
    /// moves, and retire any cached or in-flight report on the previous calendar.
    func syncTimeZone(_ zone: TimeZone = .autoupdatingCurrent) {
        guard zone.identifier != timeZoneID else { return }
        var old = Calendar(identifier: .gregorian)
        old.timeZone = TimeZone(identifier: timeZoneID) ?? .current
        var new = old
        new.timeZone = zone
        func move(_ date: Date) -> Date {
            new.date(from: old.dateComponents([.year, .month, .day], from: date)) ?? date
        }
        customStart = move(customStart)
        customEnd = move(customEnd)
        today = .now
        timeZoneID = zone.identifier
        calendarRevision = UUID()
        data = .null
        failed = false
    }

    func covers(_ providers: Set<String>, hosts: [String]? = nil) -> Bool {
        timeZoneID == TimeZone.autoupdatingCurrent.identifier &&
            loadedScope == scope && (hosts == nil || loadedHosts == hosts) &&
            collected == providers && data != .null && data["fromDate"].text <= HistorySpan.key(span.prior)
            && data["through"].text >= HistorySpan.key(span.last)
    }

    func load(_ model: DashboardModel, force: Bool = false, rebuild: Bool = false) async {
        syncTimeZone()
        let calendar = calendarRevision
        let zone = timeZoneID
        let initialScope = scope
        while let inFlight { await inFlight.value }
        guard calendar == calendarRevision, zone == TimeZone.autoupdatingCurrent.identifier else { return }
        guard !rebuild || initialScope == scope else { return }
        guard !Task.isCancelled, model.canReadHistory else { return }
        let sources = model.sources.intersection(["codex", "claude"])
        guard !sources.isEmpty else { return }
        let hosts = Self.hosts(model)
        reconcile(hosts: hosts)
        let requested = scope
        func matches() -> Bool {
            calendar == calendarRevision && zone == TimeZone.autoupdatingCurrent.identifier &&
                requested == scope && Self.hosts(model) == hosts &&
                model.sources.intersection(["codex", "claude"]) == sources
        }
        func publish(_ value: JSONValue) {
            data = value
            collected = sources
            loadedHosts = hosts
            loadedScope = requested
        }
        if !force && !failed && covers(sources, hosts: hosts) && data["cached"].flag != true &&
            (updated?.timeIntervalSinceNow ?? -1000) > -60 { return }
        if collected != sources || loadedHosts != hosts || loadedScope != requested { data = .null }
        loading = true
        failed = false
        let start = HistorySpan.key(min(span.prior, HistorySpan.shifted(today, -59)))
        let task = Task { @MainActor in
            defer { loading = false; inFlight = nil }
            do {
                let value: JSONValue
                if model.demo {
                    value = Self.sample(today: today, since: min(span.prior, HistorySpan.shifted(today, -179)), scope: requested)
                } else {
                    if data == .null, !force,
                       let previous = try? await model.dailyHistory(first: start, scope: requested, force: false,
                                                                    cached: true, timeZone: zone),
                       previous["cached"].flag == true, matches() {
                        publish(previous)
                    }
                    guard matches() else { return }
                    value = try await model.dailyHistory(first: start, scope: requested, force: force,
                                                         rebuild: rebuild, timeZone: zone)
                }
                guard matches() else { return }
                publish(value)
            } catch {
                if matches() { failed = true }
            }
        }
        inFlight = task
        await task.value
    }

    static func sample(today: Date, since: Date, scope: UsageScope = .combined) -> JSONValue {
        let devices: [String] = ["Lab Machine", "Windows PC"]
        let selected = scope == .combined ? devices : scope.remoteHost.map { [$0] } ?? []
        let states = Dictionary(uniqueKeysWithValues: selected.map {
            ($0, JSONValue.object(["state": .string("online"), "synced": .number(Date.now.timeIntervalSince1970)]))
        })
        let cal = HistorySpan.calendar
        let count = cal.dateComponents([.day], from: cal.startOfDay(for: since), to: cal.startOfDay(for: today)).day ?? 29
        var rows: [JSONValue] = []
        var traffic: [String: JSONValue] = [:]
        for i in 0...max(1, count) {
            let key = HistorySpan.key(HistorySpan.shifted(today, -i))
            let t = Double(i)
            let wave = 0.52 + 0.34 * sin(t * 1.46) + 0.14 * cos(t * 2.18)
            let gain = (i == 6 || i == 8) ? 2.2 : (i < 18 ? 1.0 : 0.53)
            if i % 31 == 28 { continue }
            var transfers: [String: JSONValue] = [:]
            for (j, source) in [HistorySource.codex, .claude, .desktop].enumerated() {
                let scale = [0.83, 0.21, 0.31][j]
                let prominence = (i == 6 || i == 8) ? 1 : max(0.04, wave)
                let all = floor((1_100_000 * prominence * scale + Double((i + j * 7) % 4) * 23000) * gain)
                let local = floor(all * (0.44 + 0.12 * sin(t)))
                let lab = floor((all - local) * (0.48 + 0.2 * cos(t)))
                let output: Double = switch scope {
                case .combined: all
                case .local: local
                case .remote(let name): name == devices[0] ? lab : all - local - lab
                }
                let speed = 37 + sin(t * 0.8) * 9 + (i % 23 == 22 ? 57.0 : 0) + Double(j) * 4
                let name = ["gpt-6.1-sol", "claude-sonnet-4", "claude-opus-5"][j]
                let req = max(1, floor(output / 355))
                rows.append(.object(["day": .string(key), "source": .string(source.rawValue),
                                     "model": .string(name), "output": .number(output),
                                     "inputs": .number(floor(output * (730 + 180 * cos(t)))),
                                     "requests": .number(req), "cost": .number(output * 0.00023),
                                     "unknown": .integer(0), "timedOutput": .number(output),
                                     "seconds": .number(output / speed)]))
                if scope.remoteHost == nil && i <= 15 && source != .desktop {
                    transfers[source.rawValue] = .array([.number(output * 840), .number(output * 78)])
                }
            }
            if !transfers.isEmpty { traffic[key] = .object(transfers) }
        }
        return .object(["fromDate": .string(HistorySpan.key(since)), "through": .string(HistorySpan.key(today)),
                        "rows": .array(rows), "updated": .number(Date.now.timeIntervalSince1970), "traffic": .object(traffic), "devices": .object(states)])
    }
}
