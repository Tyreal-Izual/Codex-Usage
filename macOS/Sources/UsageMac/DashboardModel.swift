import Foundation
import Observation

enum Language: String, CaseIterable, Identifiable {
    case en, zh
    var id: String { rawValue }
    var label: String { self == .zh ? "中文" : "English" }
    var locale: Locale { Locale(identifier: self == .zh ? "zh_CN" : "en_GB") }
    func text(_ english: String, _ chinese: String) -> String { self == .zh ? chinese : english }
}

enum Report: String, CaseIterable, Identifiable {
    case hosts = "host-usage", local = "local-usage", claude = "claude-usage", online = "online-usage"
    case claudeHosts = "claude-host-usage"
    case resets, isambard = "isambard-status", api = "api-usage", radar
    var id: String { rawValue }
    var source: String {
        switch self {
        case .local, .hosts, .online, .resets, .api: return "codex"
        case .claude, .claudeHosts: return "claude"
        case .isambard: return "isambard"
        case .radar: return "radar"
        }
    }
}

enum Destination: String, CaseIterable, Identifiable {
    case overview, history, codex, claude, radar, isambard, api
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .overview: return "square.grid.2x2"
        case .history: return "clock.arrow.circlepath"
        case .codex: return "terminal"
        case .claude: return "sparkle"
        case .radar: return "chart.bar.xaxis"
        case .isambard: return "server.rack"
        case .api: return "network"
        }
    }
    func title(_ language: Language) -> String {
        switch self {
        case .overview: return language.text("Overview", "总览")
        case .history: return language.text("Usage history", "用量历史")
        case .codex: return "Codex"
        case .claude: return "Claude Code"
        case .radar: return "Codex Radar"
        case .isambard: return "Isambard"
        case .api: return language.text("Admin API", "管理 API")
        }
    }
}

@MainActor @Observable
final class ReportState {
    fileprivate(set) var data: JSONValue?
    fileprivate(set) var error: String?
}

@MainActor @Observable
final class DashboardModel {
    var dashboardLaunch: DashboardLaunch { didSet { save(dashboardLaunch.rawValue, "dashboardLaunch") } }
    // Read once. Editing the launch preference must not open or close a live window.
    let opensDashboardAtLaunch: Bool
    let loginItem: LoginItem
    func rememberDashboard(open: Bool) { save(open, "dashboardWasOpen") }

    var language: Language { didSet { save(language.rawValue, "language") } }
    var days: Int { didSet { if days != oldValue { save(days, "days"); historyChanged() } } }
    var interval: Int { didSet { if interval != oldValue { save(interval, "interval"); restartPolling() } } }
    var automatic: Bool { didSet { if automatic != oldValue { save(automatic, "automatic"); restartPolling() } } }
    var sources: Set<String> {
        didSet {
            guard oldValue != sources else { return }
            save(sources.sorted(), "sources")
            let changed = sources.symmetricDifference(oldValue)
            configurationChanged(affecting: Set(Report.allCases.filter { changed.contains($0.source) }))
        }
    }
    var selectedUsageScope: UsageScope = .combined {
        didSet { if selectedUsageScope != oldValue { save(selectedUsageScope.id, "codexUsageScope") } }
    }
    var usageScope: UsageScope { sshHosts.isEmpty ? .local : selectedUsageScope }

    // Live devices are independent of the dashboard's single history scope.
    // UsageScope.id namespaces SSH aliases such as "local" and "all".
    private(set) var excludedLiveDevices: Set<String> = [] {
        didSet { save(excludedLiveDevices.sorted(), "excludedLiveDevices") }
    }
    var liveDevices: [UsageScope] {
        ([UsageScope.local] + sshHosts.map(UsageScope.remote)).filter { !excludedLiveDevices.contains($0.id) }
    }

    func setLiveDevice(_ device: UsageScope, enabled: Bool) {
        guard device == .local || device.remoteHost.map(sshHosts.contains) == true else { return }
        if enabled { excludedLiveDevices.remove(device.id) }
        else if liveDevices.count > 1 { excludedLiveDevices.insert(device.id) }
    }

    private func repairLiveDevices() {
        let available = Set(([UsageScope.local] + sshHosts.map(UsageScope.remote)).map(\.id))
        var excluded = excludedLiveDevices.intersection(available)
        if excluded == available { excluded.remove(UsageScope.local.id) }
        if excluded != excludedLiveDevices { excludedLiveDevices = excluded }
    }

    var sshHosts: [String] {
        didSet {
            guard oldValue != sshHosts else { return }
            if case .remote(let name) = selectedUsageScope, !sshHosts.contains(name) {
                selectedUsageScope = .combined
            }
            save(sshHosts, "sshHosts")
            hardwareOrder = Self.reconcileHardwareOrder(hardwareOrder, hosts: sshHosts)
            hardwarePlatforms = hardwarePlatforms.filter { sshHosts.contains($0.key) }
            hardwareNames = hardwareNames.filter { sshHosts.contains($0.key) }
            repairLiveDevices()
            configurationChanged(affecting: [.hosts, .claudeHosts])
        }
    }
    var hardwarePlatforms: [String: String] = [:] {
        didSet { save(hardwarePlatforms, "sshHardwarePlatforms") }
    }
    var hardwareNames: [String: String] = [:] {
        didSet { save(hardwareNames, "sshHardwareNames") }
    }
    // The display order must not reconfigure SSH or invalidate history queries.
    private(set) var hardwareOrder: [String] = [] {
        didSet { if oldValue != hardwareOrder { save(hardwareOrder, "sshHardwareOrder") } }
    }
    var hardwareHosts: [String] {
        hardwareOrder.filter { hardwarePlatforms[$0] != nil }
    }
    private static func reconcileHardwareOrder(_ saved: [String], hosts: [String]) -> [String] {
        var remaining = Set(hosts)
        return (saved + hosts).filter { remaining.remove($0) != nil }
    }
    func moveHardwareHost(_ host: String, to destination: Int) {
        guard let index = hardwareOrder.firstIndex(of: host), hardwareOrder.indices.contains(destination),
              index != destination else { return }
        var next = hardwareOrder
        next.remove(at: index)
        next.insert(host, at: destination)
        hardwareOrder = next
    }
    @ObservationIgnored private let reportStates = Dictionary(uniqueKeysWithValues: Report.allCases.map { ($0, ReportState()) })
    private(set) var loadedReports: Set<Report> = []
    var hasReports: Bool { !loadedReports.isEmpty }
    func reportState(_ report: Report) -> ReportState { reportStates[report]! }
    // Full snapshots stay available for export and callers; views observe one source instead.
    var reports: [Report: JSONValue] {
        get { reportStates.compactMapValues(\.data) }
        set { for report in Report.allCases { storeReport(newValue[report], for: report) } }
    }
    private func storeReport(_ data: JSONValue?, for report: Report) {
        let state = reportState(report)
        guard state.data != data else { return }
        let wasLoaded = state.data != nil
        state.data = data
        if !wasLoaded && data != nil { loadedReports.insert(report) }
        else if wasLoaded && data == nil { loadedReports.remove(report) }
    }
    var errors: [Report: String] { reportStates.compactMapValues(\.error) }
    private var deferredReports: Set<Report>?
    var pending: Set<Report> = []
    var updated: [Report: Date] = [:]
    var connectionError: String?
    var connected = false
    var connecting = false
    var adminEnabled = false
    var diagnostics = ""
    private(set) var collectionIsSlow = false
    private(set) var manualRefreshID = 0
    let demo: Bool
    let updates: UpdateController
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored private let client: any CollectorConnection
    @ObservationIgnored private var tasks: [Report: Task<Void, Never>] = [:]
    @ObservationIgnored private var requestIDs: [Report: UUID] = [:]
    @ObservationIgnored private var reconnectDeadlines: [Report: SuspendingClock.Instant] = [:]
    @ObservationIgnored private var timedOutReports: Set<Report> = []
    @ObservationIgnored private var scheduledDeadline: SuspendingClock.Instant?
    @ObservationIgnored private var slowCollectionCheck: Task<Void, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var historyRefresh: Task<Void, Never>?
    @ObservationIgnored private var revision = UUID()
    @ObservationIgnored private var connectionID = UUID()
    private static let historyReports: Set<Report> = [.local, .hosts, .claude, .claudeHosts, .api]
    private let reconnectDelay: Duration

    init(defaults: UserDefaults = .standard, demo: Bool = ProcessInfo.processInfo.arguments.contains("--demo"),
         client: (any CollectorConnection)? = nil, reconnectDelay: Duration = .seconds(12)) {
        self.defaults = defaults
        self.demo = demo
        if !demo { DefaultSettings.prepare(defaults) }
        loginItem = LoginItem(defaults: defaults, demo: demo, service: demo ? nil : LoginItem.mainApp)
        let launch = DashboardLaunch(rawValue: defaults.string(forKey: "dashboardLaunch") ?? "")
            ?? DefaultSettings.dashboardLaunch
        dashboardLaunch = launch
        opensDashboardAtLaunch = demo || launch == .open ||
            (launch == .remember && defaults.bool(forKey: "dashboardWasOpen"))
        updates = UpdateController(defaults: defaults, demo: demo, target: UpdateController.installedBundle)
        self.client = client ?? CollectorClient()
        self.reconnectDelay = reconnectDelay
        language = Language(rawValue: defaults.string(forKey: "language") ?? "") ?? DefaultSettings.language
        days = min(365, max(1, defaults.object(forKey: "days") as? Int ?? DefaultSettings.days))
        interval = min(300, max(3, defaults.object(forKey: "interval") as? Int ?? DefaultSettings.interval))
        automatic = defaults.object(forKey: "automatic") as? Bool ?? DefaultSettings.automatic
        sshHosts = demo ? [] : (defaults.stringArray(forKey: "sshHosts") ?? [])
        sources = defaults.stringArray(forKey: "sources").map(Set.init) ?? DefaultSettings.sources
        if !demo {
            hardwareOrder = Self.reconcileHardwareOrder(defaults.stringArray(forKey: "sshHardwareOrder") ?? [], hosts: sshHosts)
            let savedPlatforms = defaults.dictionary(forKey: "sshHardwarePlatforms") as? [String: String] ?? [:]
            hardwarePlatforms = savedPlatforms.filter { sshHosts.contains($0.key) && ["linux", "windows"].contains($0.value) }
            let savedNames = defaults.dictionary(forKey: "sshHardwareNames") as? [String: String] ?? [:]
            hardwareNames = savedNames.filter { sshHosts.contains($0.key) }
            excludedLiveDevices = Set(defaults.stringArray(forKey: "excludedLiveDevices") ?? [])
            repairLiveDevices()
        }
        if !demo, let saved = defaults.string(forKey: "codexUsageScope") {
            if let scope = UsageScope.options(hosts: sshHosts).first(where: { $0.id == saved }) {
                selectedUsageScope = scope
            } else {
                defaults.set(UsageScope.combined.id, forKey: "codexUsageScope")
            }
        }
        self.client.onDisconnect = { [weak self] message in
            self?.stop()
            self?.connectionError = message
        }
    }

    // An independent helper slot, deliberately excluded from the dashboard and its exports.
    func priceTable(refresh: Bool, force: Bool) async throws -> JSONValue {
        guard connected, !demo, !connecting else { throw CancellationError() }
        return try await client.request("report", values: [
            "report": .string("mac-prices"), "refresh": .bool(refresh), "force": .bool(force)
        ])
    }

    var canReadHistory: Bool { connected && !connecting && deferredReports == nil }

    func hardwareSnapshot(_ targets: [String: String]) async throws -> JSONValue {
        guard canReadHistory, !demo else { throw CancellationError() }
        return try await client.request("hardware", values: [
            "targets": .object(targets.mapValues(JSONValue.string))
        ])
    }

    func dailyHistory(first: String, scope: UsageScope, force: Bool, cached: Bool = false,
                      rebuild: Bool = false, timeZone: String = TimeZone.autoupdatingCurrent.identifier) async throws -> JSONValue {
        guard canReadHistory, !demo else { throw CancellationError() }
        return try await client.request("report", values: [
            "report": .string("mac-history"), "first": .string(first), "scope": .string(scope.id),
            "force": .bool(force), "cached": .bool(cached), "rebuild": .bool(rebuild),
            "timeZone": .string(timeZone)
        ])
    }

    func quotaUsage(_ windows: [JSONValue], preview: Bool = false, reportInstall: String? = nil) async throws -> JSONValue {
        guard connected, !demo, !connecting, preview || liveDevices.contains(.local) else { throw CancellationError() }
        return try await client.request("report", values: [
            "report": .string("mac-quota"), "windows": .array(windows), "quotaPreview": .bool(preview),
            "quotaInstall": reportInstall.map(JSONValue.string) ?? .null
        ])
    }

    func stopPreview(_ runID: String, keepLive: Bool) async {
        guard connected, !demo else { return }
        let keep = keepLive ? liveDevices.compactMap(\.remoteHost) : []
        _ = try? await client.request("stop-preview", values: [
            "mock_run": .string(runID), "live_hosts": .array(keep.map(JSONValue.string))
        ])
    }

    func localActivity(traffic: Bool, compact: Bool, trafficOnly: Bool = false,
                       trafficSession: UUID? = nil, mockRun: String? = nil,
                       schedule: ReportSchedule? = nil, board: String? = nil,
                       boardDetail: String? = nil, sshNames: String? = nil, orbs: OrbQuery = OrbQuery(),
                       previewSections: Set<PreviewField> = []) async throws -> JSONValue {
        guard connected, !demo, !connecting, deferredReports == nil else { throw CancellationError() }
        return try await client.request("report", values: [
            "report": .string("mac-live"), "codex": .bool(codexEnabled),
            "board": board.map(JSONValue.string) ?? .null,
            "boardDetail": boardDetail.map(JSONValue.string) ?? .null,
            "sshNames": trafficOnly ? .null : sshNames.map(JSONValue.string) ?? .null,
            "orbScopes": .array(orbs.scopes.sorted().map(JSONValue.string)), "orbMetrics": orbs.metrics,
            "live_hosts": .array(trafficOnly ? [] : liveDevices.compactMap(\.remoteHost).map(JSONValue.string)),
            "live_local": .bool(liveDevices.contains(.local)),
            "claude": .bool(claudeEnabled), "traffic": .bool(traffic), "compact": .bool(compact),
            "includeModels": .bool(false),
            "trafficOnly": .bool(trafficOnly), "mock_run": mockRun.map(JSONValue.string) ?? .null,
            "previewSections": .array(previewSections.map(\.rawValue).sorted().map(JSONValue.string)),
            "reportInterval": .integer(schedule?.interval ?? 5),
            "reportMaxModels": .integer(schedule?.maxModels ?? 16),
            "reportHeartbeat": .integer(schedule?.heartbeat ?? 50),
            "trafficSession": trafficSession.map { .string($0.uuidString) } ?? .null
        ])
    }

    var canRefresh: Bool { connected && !connecting && deferredReports == nil && pending.isEmpty && !demo }
    var needsReconnect: Bool { !connected && !connecting && !demo }
    var offersReconnect: Bool { !demo && !connecting && (needsReconnect || collectionIsSlow) }

    var isambardEnabled: Bool {
        get { sources.contains("isambard") }
        set { setSource("isambard", enabled: newValue) }
    }
    var radarEnabled: Bool {
        get { sources.contains("radar") }
        set { setSource("radar", enabled: newValue) }
    }
    var codexEnabled: Bool {
        get { sources.contains("codex") }
        set { setSource("codex", enabled: newValue) }
    }
    var claudeEnabled: Bool {
        get { sources.contains("claude") }
        set { setSource("claude", enabled: newValue) }
    }
    private func setSource(_ source: String, enabled: Bool) {
        if enabled { sources.insert(source) } else { sources.remove(source) }
    }
    private func save(_ value: Any, _ key: String) { if !demo { defaults.set(value, forKey: key) } }
    private func configurationChanged(affecting reports: Set<Report>) {
        guard !demo else { return }
        for report in reports {
            storeReport(nil, for: report)
            reportState(report).error = nil
            updated.removeValue(forKey: report)
        }
        // Startup already reconciles changes made during its handshake.
        guard connected, !connecting else { return }
        let current = beginConfiguration(refreshing: reports)
        Task { [weak self] in await self?.configure(current) }
    }

    private func beginConfiguration(refreshing reports: Set<Report>) -> UUID {
        revision = UUID()
        // Invalidate old replies synchronously. Keep completed, unaffected reports.
        deferredReports = (deferredReports ?? []).union(reports).union(pending)
        cancelReports(pending.union(reports))
        return revision
    }

    private func cancelReports(_ reports: Set<Report>) {
        for report in reports {
            requestIDs.removeValue(forKey: report)
            tasks.removeValue(forKey: report)?.cancel()
            pending.remove(report)
            reconnectDeadlines.removeValue(forKey: report)
            timedOutReports.remove(report)
        }
        updateSlowCollection()
    }

    private func updateSlowCollection() {
        let clock = SuspendingClock()
        let earliest = reconnectDeadlines.values.min()
        collectionIsSlow = !timedOutReports.isEmpty || earliest.map { $0 <= clock.now } == true
        let next = collectionIsSlow ? nil : earliest
        guard scheduledDeadline != next else { return }
        scheduledDeadline = next
        slowCollectionCheck?.cancel()
        slowCollectionCheck = nil
        guard let deadline = next else { return }
        slowCollectionCheck = Task { [weak self] in
            do { try await clock.sleep(until: deadline) }
            catch { return }
            guard let self, !Task.isCancelled else { return }
            self.updateSlowCollection()
        }
    }

    private func historyChanged() {
        historyRefresh?.cancel()
        historyRefresh = nil
        guard connected && !demo else { return }
        cancelReports(Self.historyReports)
        historyRefresh = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(300)) }
            catch { return }
            guard let self, !Task.isCancelled else { return }
            self.historyRefresh = nil
            self.refresh(reports: Self.historyReports)
        }
    }

    private func restartPolling() {
        timer?.cancel()
        timer = nil
        guard connected && !connecting && automatic && !demo else { return }
        let delay = Duration.seconds(interval)
        timer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: delay) }
                catch { return }
                guard let self, self.connected, !Task.isCancelled else { return }
                self.refresh()
            }
        }
    }

    func start() async {
        guard !connected && !connecting else { return }
        if demo {
            reports = DemoData.reports
            sources = ["codex", "claude", "radar", "isambard"]
            updated = Dictionary(uniqueKeysWithValues: reports.keys.map { ($0, Date()) })
            connected = true
            return
        }
        let session = UUID()
        connectionID = session
        connecting = true
        defer {
            if connectionID == session {
                connecting = false
                restartPolling()
            }
        }
        do {
            try client.start()
            let hello = try await client.request("hello", values: [:])
            guard connectionID == session else { return }
            try Task.checkCancellation()
            guard hello["protocol"].number == 1 else { throw BridgeError.message("Unsupported collector protocol") }
            adminEnabled = hello["admin_enabled"].flag == true
            if defaults.stringArray(forKey: "sources") == nil {
                // An empty list is a valid user choice, but the collector always
                // detects public sources even if neither local client is installed.
                let detected = hello["detected_sources"].items
                guard !detected.isEmpty, detected.allSatisfy({ !$0.text.isEmpty }) else {
                    throw BridgeError.message("Invalid collector source detection")
                }
                let initial = DefaultSettings.sources.intersection(detected.map(\.text))
                // didSet skips unchanged values when both local clients were found.
                if initial == sources { save(initial.sorted(), "sources") }
                else { sources = initial }
            }
            connected = true
            connectionError = nil
            let current = beginConfiguration(refreshing: Set(Report.allCases))
            await configure(current)
            guard connectionID == session, connected else { return }
            try Task.checkCancellation()
        } catch {
            guard connectionID == session else { return }
            stop()
            connectionError = error is CancellationError ? nil : error.localizedDescription
        }
    }

    private func configure(_ current: UUID) async {
        // Multiple edits in one main-actor turn only send the last configuration.
        guard revision == current else { return }
        do {
            while true {
                let selection = sources
                let hosts = sshHosts
                _ = try await client.request("configure", values: [
                    "sources": .array(selection.sorted().map(JSONValue.string)),
                    "ssh_hosts": .array(hosts.map(JSONValue.string))
                ])
                guard revision == current else { return }
                // Startup suppresses configurationChanged(); reconcile edits made while awaiting the reply.
                guard selection == sources, hosts == sshHosts else { continue }
                connectionError = nil
                let requested = deferredReports ?? []
                deferredReports = nil
                refresh(reports: requested)
                return
            }
        } catch {
            guard revision == current else { return }
            // A rejected configuration must never poll the previous host list.
            stop()
            connectionError = error.localizedDescription
        }
    }

    func refresh(force: Bool = false, reports requested: Set<Report> = Set(Report.allCases)) {
        guard connected, !demo else { return }
        if deferredReports != nil {
            deferredReports?.formUnion(requested)
            return
        }
        if force { manualRefreshID &+= 1 }
        if requested.isSuperset(of: Self.historyReports) {
            historyRefresh?.cancel()
            historyRefresh = nil
        }
        let current = revision
        let requestedDays = days
        for report in Report.allCases where requested.contains(report) && sources.contains(report.source) && !pending.contains(report) {
            if report == .api && !adminEnabled || (report == .hosts || report == .claudeHosts) && sshHosts.isEmpty { continue }
            let requestID = UUID()
            requestIDs[report] = requestID
            reconnectDeadlines[report] = SuspendingClock().now.advanced(by: reconnectDelay)
            pending.insert(report)
            tasks[report] = Task { [weak self] in
                guard let self else { return }
                defer {
                    if self.revision == current && self.requestIDs[report] == requestID {
                        self.pending.remove(report)
                        self.tasks.removeValue(forKey: report)
                        self.requestIDs.removeValue(forKey: report)
                        self.reconnectDeadlines.removeValue(forKey: report)
                        self.updateSlowCollection()
                    }
                }
                do {
                    let value = try await self.client.request(report == .radar ? "radar" : "report", values: [
                        "report": .string(report.rawValue), "days": .integer(requestedDays),
                        "top": .integer(20), "force": .bool(force)
                    ])
                    guard self.revision == current, self.requestIDs[report] == requestID, !Task.isCancelled else { return }
                    self.timedOutReports.remove(report)
                    let data = report == .radar ? value : value["data"]
                    let message = collectionError(data: data, envelope: value)
                    if data["ok"].flag != false || self.reportState(report).data == nil {
                        self.storeReport(data, for: report)
                    }
                    let error = message.isEmpty ? nil : message
                    let state = self.reportState(report)
                    if state.error != error { state.error = error }
                    if data["ok"].flag != false { self.updated[report] = Date() }
                } catch is CancellationError { }
                catch {
                    guard self.revision == current, self.requestIDs[report] == requestID else { return }
                    if case BridgeError.reportTimeout = error { self.timedOutReports.insert(report) }
                    self.reportState(report).error = error.localizedDescription
                }
            }
        }
        updateSlowCollection()
    }

    func checkSetup() async {
        guard !demo else { diagnostics = "Demo data — no local account files are read."; return }
        do { diagnostics = try prettyJSON(await client.request("check", values: [:])) }
        catch { diagnostics = error.localizedDescription }
    }

    func exportData() throws -> Data {
        let formatter = ISO8601DateFormatter()
        let snapshot = JSONValue.object([
            "exported_at": .string(formatter.string(from: Date())),
            "sources": .array(sources.sorted().map(JSONValue.string)),
            "reports": .object(Dictionary(uniqueKeysWithValues: reports.filter { sources.contains($0.key.source) }.map { ($0.key.rawValue, $0.value) })),
            "errors": .object(Dictionary(uniqueKeysWithValues: errors.filter { sources.contains($0.key.source) }.map { ($0.key.rawValue, .string($0.value)) })),
            "updated_at": .object(Dictionary(uniqueKeysWithValues: updated.filter { sources.contains($0.key.source) }.map {
                ($0.key.rawValue, .string(formatter.string(from: $0.value)))
            }))
        ])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(snapshot)
    }

    func stop() {
        connectionID = UUID()
        revision = UUID()
        deferredReports = nil
        timer?.cancel()
        timer = nil
        historyRefresh?.cancel()
        historyRefresh = nil
        cancelReports(Set(Report.allCases))
        client.stop()
        connected = false
        connecting = false
    }
    func reconnect() async {
        guard !connecting else { return }
        stop()
        await start()
    }
}

func collectionError(data: JSONValue, envelope: JSONValue) -> String {
    var messages = envelope["errors"].items.map { $0["message"].errorText }
    messages.append(data["error"].errorText)
    let sqliteError = data["sqlite_threads"]["selected"]["error"].errorText
    if !sqliteError.isEmpty { messages.append("SQLite: " + sqliteError) }
    for (name, endpoint) in data["endpoints"].object.sorted(by: { $0.key < $1.key }) where endpoint["ok"].flag == false {
        messages.append(name + ": " + endpoint["error"].errorText)
    }
    for key in ["usage", "costs"] where data[key]["ok"].flag == false {
        messages.append(key + ": " + data[key]["error"].errorText)
    }
    let unique = messages.filter { !$0.isEmpty }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
    return unique.isEmpty && envelope["ok"].flag == false ? "Source unavailable" : unique.joined(separator: "\n")
}

func prettyJSON(_ value: JSONValue) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return String(decoding: try encoder.encode(value), as: UTF8.self)
}
