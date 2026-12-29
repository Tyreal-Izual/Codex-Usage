import AppKit
import Observation

enum OrbAppearance: String, CaseIterable, Codable {
    case system, day, night

    func title(_ language: Language) -> String {
        switch self {
        case .system: return language.text("System", "跟随系统")
        case .day: return language.text("Day", "白天")
        case .night: return language.text("Night", "夜晚")
        }
    }

    func isLight(systemIsLight: Bool) -> Bool {
        self == .system ? systemIsLight : self == .day
    }
}

/// Settings can show interface counters even when the log reader is paused.
struct MeterDemand: Equatable {
    let activity: Bool
    let interfaces: Bool
    let processes: Bool
    let system: Bool

    init(_ options: MeterOptions, panel: Bool, networkPage: Bool, started: Bool, mock: Bool = false, board: Bool = false) {
        activity = board || mock || panel || options.floating || (started && options.showBarSpeed)
        interfaces = options.showNetwork && (panel || networkPage || options.visibleOrbs.contains { $0.auxiliary == .machine })
        processes = options.agentNetworkEnabled && (panel || networkPage || options.visibleOrbs.contains { $0.auxiliary == .sources })
        system = panel && options.showSystem
    }
}

struct Transfer: Equatable {
    var down = 0.0
    var up = 0.0
    var active: Bool { down >= 1 || up >= 1 }
    static func + (lhs: Self, rhs: Self) -> Self {
        Self(down: lhs.down + rhs.down, up: lhs.up + rhs.up)
    }
}

/// A short hold bridges the two-second process sampler. Empty rows never
/// appear on launch and cumulative byte counters cannot keep them alive.
struct TrafficVisibility {
    private var last: [String: (time: Double, rate: Transfer)] = [:]
    private(set) var current: [String: Transfer] = [:]
    private(set) var activeSources: Set<String> = []

    mutating func update(_ samples: [String: Transfer], now: Double) {
        activeSources = Set(samples.compactMap { $0.value.active ? $0.key : nil })
        for (id, value) in samples where value.active { last[id] = (now, value) }
        last = last.filter { samples[$0.key] != nil && now - $0.value.time < 2.5 }
        current = last.mapValues(\.rate)
    }

    // A rate may still be fading out on screen. Only real traffic resets an idle timer.
    func wakes(_ readout: OrbAuxiliary, sources: [String]) -> Bool {
        switch readout {
        case .machine: activeSources.contains("mac")
        case .sources: sources.contains { activeSources.contains($0 == "desktop" ? "claude" : $0) }
        case .performance, .off: false
        }
    }
}

struct OrbVisibility {
    private var lastActivity: Double?
    mutating func opacity(active: Bool, now: Double, options: MeterOptions) -> Double {
        opacity(active: active, now: now, profile: options.primary)
    }
    mutating func opacity(active: Bool, now: Double, profile options: OrbProfile) -> Double {
        if active { lastActivity = now }
        let idle = lastActivity.map { max(0, now - $0) } ?? .infinity
        if options.autoHide && idle >= options.hideDelay { return 0 }
        if options.autoFade && idle >= options.fadeDelay { return options.fadedOpacity }
        return options.opacity
    }
}

struct MacSample {
    var cpu: Double?
    var memory: Double?
    var down: Double?
    var up: Double?
    static let bytes = Double(ProcessInfo.processInfo.physicalMemory)

    static func demo(_ t: Double) -> MacSample {
        MacSample(cpu: 0.31 + 0.12 * sin(t), memory: 0.68 + 0.02 * sin(t / 7),
                  down: 76052 + 68043 * cos(t / 3), up: 18671 + 12642 * sin(t / 2))
    }
}

/// CPU deltas, physical memory in use (active, wired and compressed) and
/// non-loopback hardware interface byte counters. No packet inspection.
struct MacSampler {
    private var lastCPU: (UInt64, UInt64)?
    private var lastNetwork: [String: (UInt32, UInt32)] = [:]
    private var lastTime: TimeInterval?

    /// An interface may be recreated under the same name. Reset the
    /// baseline on a decrease instead of showing a spurious multi-GB spike.
    static func byteDelta(_ current: UInt32, previous: UInt32) -> Double {
        current >= previous ? Double(current - previous) : 0
    }

    mutating func read(system: Bool, network: Bool) -> MacSample {
        var sample = MacSample()
        if system {
            let host = mach_host_self()
            defer { mach_port_deallocate(mach_task_self_, host) }
            var cpu = host_cpu_load_info()
            var size = mach_msg_type_number_t(MemoryLayout.size(ofValue: cpu) / MemoryLayout<integer_t>.size)
            let status = withUnsafeMutablePointer(to: &cpu) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
                    host_statistics(host, HOST_CPU_LOAD_INFO, $0, &size)
                }
            }
            if status == KERN_SUCCESS {
                let ticks = cpu.cpu_ticks
                let active = UInt64(ticks.0) + UInt64(ticks.1) + UInt64(ticks.3)
                let total = active + UInt64(ticks.2)
                if let (a, t) = lastCPU, total > t, active >= a {
                    sample.cpu = min(1, Double(active - a) / Double(total - t))
                }
                lastCPU = (active, total)
            }
            var vm = vm_statistics64()
            size = mach_msg_type_number_t(MemoryLayout.size(ofValue: vm) / MemoryLayout<integer_t>.size)
            let result = withUnsafeMutablePointer(to: &vm) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
                    host_statistics64(host, HOST_VM_INFO64, $0, &size)
                }
            }
            if result == KERN_SUCCESS {
                let pages = Double(vm.active_count) + Double(vm.wire_count) + Double(vm.compressor_page_count)
                sample.memory = min(1, pages * Double(vm_kernel_page_size) / MacSample.bytes)
            }
        }
        var first: UnsafeMutablePointer<ifaddrs>?
        guard network, getifaddrs(&first) == 0, let first else { return sample }
        defer { freeifaddrs(first) }
        let now = ProcessInfo.processInfo.systemUptime
        var incoming = 0.0, outgoing = 0.0
        var current: [String: (UInt32, UInt32)] = [:]
        var matched = false
        for item in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let data = item.pointee
            guard data.ifa_addr?.pointee.sa_family == UInt8(AF_LINK), let address = data.ifa_data else { continue }
            let name = String(cString: data.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("pdp_ip") else { continue }
            let stats = address.assumingMemoryBound(to: if_data.self).pointee
            current[name] = (stats.ifi_ibytes, stats.ifi_obytes)
            if let previous = lastNetwork[name] {
                matched = true
                incoming += Self.byteDelta(stats.ifi_ibytes, previous: previous.0)
                outgoing += Self.byteDelta(stats.ifi_obytes, previous: previous.1)
            }
        }
        if let then = lastTime, matched, now > then, now - then < 8 {
            sample.down = incoming / (now - then)
            sample.up = outgoing / (now - then)
        }
        lastTime = now
        lastNetwork = current
        return sample
    }
}

@MainActor @Observable
final class LocalMonitor {
    let model: DashboardModel
    let prices: PriceBook
    let quotaBook = QuotaBook()
    let simulation = ReportSimulation()
    let uploader: ReportUploader
    private var reportingRun: String? { uploader.runID ?? simulation.runID }

    private func reportingChanged(_ previous: String?) {
        if let previous {
            let keep = demand.activity
            Task { [model] in await model.stopPreview(previous, keepLive: keep) }
        }
        updateDemand()
    }

    func setSimulation(_ enabled: Bool) {
        guard !enabled || !uploader.enabled else { return }
        let previous = simulation.runID
        simulation.setEnabled(enabled)
        reportingChanged(enabled ? nil : previous)
    }
    @ObservationIgnored private var appearanceObserver: NSKeyValueObservation?
    private var systemIsLight = false
    var lightDial: Bool { options.appearance.isLight(systemIsLight: systemIsLight) }
    var editingOrbID = ""
    var orbSettingsRequest = 0
    @ObservationIgnored var navigate: ((StatusMenuController.Destination) -> Void)?
    func light(_ profile: OrbProfile) -> Bool { profile.appearance.isLight(systemIsLight: systemIsLight) }
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var sampler = MacSampler()
    @ObservationIgnored private var lastSystemTick = -Double.infinity
    @ObservationIgnored private var orbs: [String: OrbController] = [:]
    @ObservationIgnored private var neonPanel: NeonController?
    @ObservationIgnored private(set) weak var neonDock: NSView?
    private(set) var dockEffectsPaused = false
    @ObservationIgnored var boardDetail: String?

    // A covered Space can defer SwiftUI updates. Restore the panel directly
    // when Overview leaves view, even if its slot hasn't been dismantled.
    var dashboardInFullScreen = false {
        didSet {
            if oldValue != dashboardInFullScreen, neonDock != nil { neonPanel?.update() }
        }
    }

    // Keep the user's choice independent of focus and Space notifications.
    var shouldDockCockpit: Bool { dashboardInFullScreen && neon.enabled && neon.autoDock }
    var activeNeonDock: NSView? { shouldDockCockpit ? neonDock : nil }

    func setDockEffectsPaused(_ paused: Bool, from view: NSView) {
        guard neonDock === view, dockEffectsPaused != paused else { return }
        dockEffectsPaused = paused
    }

    func attachCockpit(to view: NSView) {
        guard shouldDockCockpit, neonDock !== view else { return }
        dockEffectsPaused = false
        neonDock = view
        neonPanel?.update()
    }

    func detachCockpit(from view: NSView) {
        guard neonDock === view else { return }
        dockEffectsPaused = false
        neonDock = nil
        if shouldDockCockpit { neonPanel?.update() }
    }
    var orbFrames: [CGRect] { options.profiles.compactMap { orbs[$0.id]?.visibleFrame } }
    func otherDiscs(_ id: String) -> [CGRect] {
        options.visibleOrbs.filter { $0.id != id }.compactMap { p in
            orbs[p.id]?.visibleFrame.map { OrbController.footprint($0, profile: p) }
        }
    }

    func placeNewMeters(_ next: inout MeterOptions, beside id: String) {
        guard let anchor = orbs[id], let screen = anchor.screen, let frame = anchor.visibleFrame else { return }
        var occupied = next.visibleOrbs.compactMap { p in
            orbs[p.id]?.visibleFrame.map { OrbController.footprint($0, profile: p) }
        }
        let center = CGPoint(x: frame.midX, y: frame.midY)
        for var p in next.visibleOrbs where options.profile(p.id) == nil {
            let target = OrbController.arrange(center: center, profile: p, screen: screen.visibleFrame, occupied: occupied)
            occupied.append(OrbController.footprint(target, profile: p))
            let offset = CGPoint(x: target.minX - screen.frame.minX, y: target.minY - screen.frame.minY)
            p.rememberPosition(offset, on: OrbController.displayID(screen))
            next.replace(p)
        }
    }

    func editOrb(_ id: String, change: (inout OrbProfile) -> Void) {
        guard var profile = options.profile(id) else { return }
        change(&profile)
        options.replace(profile)
    }

    func showOrbSettings(_ id: String) {
        editingOrbID = id
        orbSettingsRequest += 1
        navigate?(.settings)
    }
    var neonLight: Bool { neon.appearance.isLight(systemIsLight: systemIsLight) }
    // A login launch hides the floating windows for this session only. Keep
    // their saved switches intact when the user edits unrelated preferences.
    @ObservationIgnored private var deferredCockpit = false
    @ObservationIgnored private var deferredMeters = false

    var neon: NeonOptions {
        didSet {
            guard neon != oldValue else { return }
            if neon.enabled { deferredCockpit = false }
            var saved = neon
            if deferredCockpit { saved.enabled = true }
            if !model.demo, saved != oldValue, let data = try? JSONEncoder().encode(saved) {
                defaults.set(data, forKey: DefaultSettings.neonKey)
            }
            guard started else { return }
            if oldValue.enabled != neon.enabled { updateDemand() }
            neonPanel?.update()
        }
    }

    func resetNeonPosition() {
        var reset = neon
        reset.display = nil
        reset.positions = [:]
        neon = reset
        neonPanel?.update(reset: true)
    }
    @ObservationIgnored private var started = false
    @ObservationIgnored private var previousRequests: Double?
    @ObservationIgnored private var sampledDevices: [UsageScope] = []
    @ObservationIgnored private var sampledSources: Set<String> = []
    private(set) var lastCompletion: TimeInterval?
    private(set) var traffic = TrafficVisibility()
    private(set) var processSample: JSONValue = .null
    @ObservationIgnored private(set) var trafficSession: UUID?
    private(set) var networkPageVisible = false
    private var demand: MeterDemand {
        MeterDemand(options, panel: panelVisible, networkPage: networkPageVisible, started: started,
                    mock: reportingRun != nil, board: neon.enabled)
    }
    private(set) var badge = MenuSpeedBadge(speed: nil, scale: SpeedScale.standard, showsValue: true)
    private(set) var samples: [MacSample] = []
    private(set) var data: JSONValue = .null
    private(set) var failed = false
    private(set) var panelVisible = false
    let speedPeaks: SpeedPeaks

    func speedScale(for source: String = "all", fixed: Double? = nil) -> Double {
        let peak = speedPeaks[source]
        return options.automaticScale && peak > 0 ? peak : (fixed ?? options.redline)
    }

    func speedScale(for profile: OrbProfile) -> Double {
        speedScale(for: profile.orbSource, fixed: profile.redline)
    }

    func resetSpeedPeak(for source: String) {
        speedPeaks.reset(source)
        updateBadge()
    }

    // Only feed accepted live readings into the scale. Historical peaks and
    // preview samples must never revive a record after the user resets it.
    private func observeSpeed() {
        guard options.automaticScale, !model.demo, onlineDeviceCount > 0, !holdingLiveReading else { return }
        let rows = data["sources"]
        speedPeaks.observe(Dictionary(uniqueKeysWithValues: sources.map { ($0, rows[$0]["speed"].number ?? 0) }))
    }

    var options: MeterOptions {
        didSet {
            guard oldValue != options else { return }
            if oldValue.automaticScale != options.automaticScale {
                speedPeaks.setAutomatic(options.automaticScale)
            }
            if options.floating { deferredMeters = false }
            var saved = options
            if deferredMeters { saved.floating = true }
            if !model.demo, saved != oldValue, let data = try? saved.preferences() {
                defaults.set(data, forKey: DefaultSettings.meterKey)
            }
            if oldValue.showSystem != options.showSystem || oldValue.showNetwork != options.showNetwork {
                samples = []
                sampler = MacSampler()
                lastSystemTick = -.infinity
            }
            if oldValue.showNetwork != options.showNetwork
                || oldValue.processTraffic != options.processTraffic {
                traffic = TrafficVisibility()
                processSample = .null
            }
            updateDemand()
            updateBadge()
            if started && (options.floating || oldValue.floating) {
                syncOrbs(previous: oldValue)
                if neon.enabled && oldValue.visibleOrbs != options.visibleOrbs { neonPanel?.update() }
            }
        }
    }

    init(model: DashboardModel, defaults override: UserDefaults? = nil) {
        let defaults = override ?? model.defaults
        self.model = model
        uploader = ReportUploader(defaults: defaults, demo: model.demo)
        prices = PriceBook(model: model, defaults: defaults)
        self.defaults = defaults
        neon = model.demo ? NeonOptions() : NeonOptions.load(defaults.data(forKey: DefaultSettings.neonKey))
        let loaded = model.demo ? MeterOptions() : MeterOptions.load(defaults.data(forKey: DefaultSettings.meterKey))
        options = loaded
        speedPeaks = model.demo ? SpeedPeaks() : SpeedPeaks(defaults: defaults, automatic: loaded.automaticScale)
        uploader.prepareCollector = { [weak model] in
            guard let model else { throw ReportingFailure.collectorDisconnected }
            if model.needsReconnect { await model.start() }
            guard model.canReadHistory else {
                throw model.needsReconnect ? ReportingFailure.collectorDisconnected : .collectorBusy
            }
        }
        uploader.demandChanged = { [weak self] previous in self?.reportingChanged(previous) }
        updateBadge()
    }

    func start(menuBarOnly: Bool = false) {
        guard !started else { return }
        if menuBarOnly {
            if options.floating {
                deferredMeters = true
                options.floating = false
            }
            if neon.enabled {
                deferredCockpit = true
                neon.enabled = false
            }
        }
        started = true
        // The dashboard forces dark mode at the window level.
        // Resolve "System" against the application, independent of the host view.
        if let app = NSApp {
            systemIsLight = app.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua
            appearanceObserver = app.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in
                    guard let self, self.started else { return }
                    self.systemIsLight = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua
                }
            }
        }
        prices.start()
        syncOrbs()
        neonPanel = NeonController(monitor: self)
        neonPanel?.update()
        updateOrb()
        updateDemand()
    }

    func stop() {
        speedPeaks.flush()
        uploader.stop()
        simulation.setEnabled(false)
        prices.stop()
        started = false
        appearanceObserver = nil
        panelVisible = false
        networkPageVisible = false
        trafficSession = nil
        ticker?.cancel()
        ticker = nil
        for orb in orbs.values { orb.close() }
        orbs.removeAll()
        neonPanel?.close()
        neonPanel = nil
        neonDock = nil
        dockEffectsPaused = false
        dashboardInFullScreen = false
    }

    func showPanel(_ visible: Bool) {
        guard panelVisible != visible else { return }
        panelVisible = visible
        if visible {
            // Don't leave an empty graph on screen while waiting for an idle
            // status-only poll to acquire the full five-minute series.
            ticker?.cancel()
            ticker = nil
        }
        updateDemand()
    }

    func showNetworkPage(_ visible: Bool) {
        guard networkPageVisible != visible else { return }
        networkPageVisible = visible
        updateDemand()
    }

    private func updateDemand() {
        let request = demand
        if !request.interfaces && !request.system {
            samples = []
            sampler = MacSampler()
            lastSystemTick = -.infinity
        } else if model.demo && samples.isEmpty {
            samples = (1...59).reversed().map { MacSample.demo(Date.now.timeIntervalSince1970 - Double($0)) }
        }
        if request.processes {
            if trafficSession == nil { trafficSession = UUID() }
        } else {
            trafficSession = nil
            processSample = .null
        }
        if !request.activity {
            data = .null
            previousRequests = nil
            for orb in orbs.values { orb.resetBaseline() }
        }
        updateTraffic()
        guard request.activity || request.interfaces else {
            ticker?.cancel()
            ticker = nil
            traffic = TrafficVisibility()
            return
        }
        guard ticker == nil else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                await self?.poll()
                let active = self?.reportingRun != nil || (self?.data["speed"].number ?? 0) > 0 || (self?.data["generating"].number ?? 0) > 0
                do { try await Task.sleep(for: .milliseconds(active ? 500 : 1000)) } catch { break }
            }
        }
    }

    var sshNameScope: String? {
        guard options.showProjects else { return nil }
        if panelVisible && options.showAgents { return "all" }
        return neon.enabled ? "board" : nil
    }

    private func poll() async {
        let selection = model.sources
        let devices = model.liveDevices
        let configuredHosts = model.sshHosts
        let previewID = reportingRun
        let board = neon.enabled ? neon.source : nil
        let query = options.orbQuery
        let request = demand
        let session = trafficSession
        let now = ProcessInfo.processInfo.systemUptime
        if (request.system || request.interfaces) && now - lastSystemTick >= 1 {
            lastSystemTick = now
            let sample = model.demo ? MacSample.demo(Date.now.timeIntervalSince1970)
                : sampler.read(system: request.system, network: request.interfaces)
            samples.append(sample)
            if samples.count > 60 { samples.removeFirst() }
        }
        do {
            let value: JSONValue
            if !request.activity && !request.processes { value = .null }
            else if model.demo { value = Self.demo(selection) }
            else {
                if simulation.enabled { simulation.refreshQuotasIfNeeded(self) }
                if uploader.runID != nil { uploader.refreshQuotasIfNeeded(self) }
                value = try await model.localActivity(traffic: request.processes, compact: !panelVisible,
                                                      trafficOnly: !request.activity, trafficSession: session, mockRun: previewID,
                                                      schedule: uploader.runID == nil ? nil : uploader.schedule, board: board,
                                                      boardDetail: board == nil ? nil : boardDetail,
                                                      sshNames: sshNameScope,
                                                      orbs: query, previewSections: uploader.enabled ? uploader.activeFields :
                                                        (simulation.enabled ? simulation.fields : []))
            }
            // The helper can start with a newer validated disk catalogue.
            // Read it without a network refresh before checking report IDs.
            if let version = value["priceVersion"].number, version != prices.catalog["version"].number {
                await prices.load()
            }
            guard !Task.isCancelled, previewID == reportingRun, selection == model.sources,
                  configuredHosts == model.sshHosts else { return }
            // A change of presentation cannot discard the all-device report.
            if previewID != nil {
                if model.demo { simulation.demoTick() }
                else if uploader.runID == previewID { uploader.consume(value["mock"], monitor: self) }
                else { simulation.consume(value["mock"], monitor: self) }
            }
            guard query == options.orbQuery,
                  board == (neon.enabled ? neon.source : nil), devices == model.liveDevices,
                  request == demand, session == trafficSession else { return }
            if sampledDevices != devices || sampledSources != selection || devices.contains(where: { device in
                guard let host = device.remoteHost else { return false }
                return !LiveDeviceStatus.hasReading(data["devices"][host]) &&
                    LiveDeviceStatus.hasReading(value["devices"][host])
            }) {
                // Adding a device's existing history isn't a new completion.
                previousRequests = nil
                lastCompletion = nil
                for orb in orbs.values { orb.resetBaseline() }
                sampledDevices = devices
                sampledSources = selection
            }
            data = request.activity ? value : .null
            if request.activity { observeSpeed() }
            processSample = request.processes ? value["traffic"] : .null
            failed = false
        } catch {
            guard query == options.orbQuery, configuredHosts == model.sshHosts,
                  board == (neon.enabled ? neon.source : nil), !Task.isCancelled, previewID == reportingRun, selection == model.sources, devices == model.liveDevices,
                  request == demand, session == trafficSession else { return }
            data = .null
            processSample = .null
            failed = !(error is CancellationError)
            if uploader.runID != nil { uploader.collectionFailed(error, connected: model.connected) }
            else if previewID != nil { simulation.interrupted() }
        }
        updateTraffic()
        updateBadge()
        updateOrb()
    }

    private func updateBadge() {
        let next = MenuSpeedBadge(speed: onlineDeviceCount == 0 ? nil : total("speed"), scale: speedScale(),
                                  showsValue: options.showBarSpeed)
        if badge != next { badge = next }
    }

    private func updateTraffic() {
        var rates: [String: Transfer] = [:]
        if demand.interfaces, let sample = samples.last {
            rates["mac"] = Transfer(down: sample.down ?? 0, up: sample.up ?? 0)
        }
        if demand.processes {
            for source in sources where source != "desktop" {
                let counters = processSample[source]
                rates[source] = Transfer(down: counters["down"].number ?? 0, up: counters["up"].number ?? 0)
            }
        }
        traffic.update(rates, now: ProcessInfo.processInfo.systemUptime)
    }

    private func syncOrbs(previous: MeterOptions? = nil) {
        let wanted = options.visibleOrbs
        let ids = Set(wanted.map(\.id))
        for id in Array(orbs.keys) where !ids.contains(id) { orbs.removeValue(forKey: id)?.close() }
        for profile in wanted {
            let old = previous?.profile(profile.id)
            let created = orbs[profile.id] == nil
            let controller = orbs[profile.id] ?? OrbController(monitor: self, profile: profile)
            orbs[profile.id] = controller
            if created || profile != old {
                let reset = profile.positions.isEmpty && old?.lastDisplay != nil
                controller.configure(profile, reset: reset)
            }
            controller.refresh(preview: previous != nil && (created || old != profile))
        }
    }

    private func updateOrb() {
        let count = total("requests")
        if let previousRequests, count > previousRequests { lastCompletion = Date.timeIntervalSinceReferenceDate }
        previousRequests = data == .null ? nil : count
        for orb in orbs.values { orb.refresh() }
    }

    func resetPosition(_ id: String? = nil) {
        let key = id ?? options.primary.id
        editOrb(key) { $0.positions = [:]; $0.lastDisplay = nil }
        orbs[key]?.update(resetPosition: true)
        orbs[key]?.refresh(preview: true)
    }

    var sources: [String] {
        var result = [String]()
        if model.codexEnabled { result.append("codex") }
        if model.claudeEnabled {
            result.append("claude")
            if data["sources"]["desktop"] != .null { result.append("desktop") }
        }
        return result
    }

    func total(_ key: String) -> Double {
        sources.reduce(0) { $0 + (data["sources"][$1][key].number ?? 0) }
    }

    var orbReading: OrbReadout { reading(for: options.primary) }

    func reading(for profile: OrbProfile) -> OrbReadout {
        OrbReadout(data: data, enabled: sources, selection: profile.orbSource,
                   rates: traffic.current, auxiliary: profile.auxiliary, online: onlineDeviceCount > 0,
                   includeCost: options.showCost && profile.costUnit)
    }

    var panelReading: OrbReadout {
        OrbReadout(data: data, enabled: sources, selection: "all", includeCost: false)
    }

    private static let demoPerformance: JSONValue = {
        func metric(_ value: Double, _ score: Double) -> JSONValue {
            .object(["value": .number(value), "score": .number(score)])
        }
        return .object(["samples": .integer(20), "score": .number(866), "calls": .integer(19),
                        "known": .integer(19), "failed": .integer(0), "fixed": .integer(0), "distinct": .integer(19),
                        "metrics": .object(["output": metric(39.45, 789), "latency": metric(6536, 765),
                                            "thinking": metric(8.66, 433), "pace": metric(2.829, 943),
                                            "duration": metric(205, 1951), "success": metric(1, 1053),
                                            "cache": metric(0.992, 1044)])])
    }()

    private static func demo(_ selection: Set<String>) -> JSONValue {
        let now = Date.now.timeIntervalSince1970
        let curve = (0..<300).map { index -> JSONValue in
            let t = floor(now) + Double(index)
            return .number(max(0, 79 + 49 * sin(t / 6) + 24 * cos(t / 2) + 13 * sin(t)))
        }
        let speed = curve.last?.number ?? 0
        var sources: [String: JSONValue] = [:], agents: [JSONValue] = []
        for (key, project, factor) in [("codex", "Codex-Usage", 0.74), ("claude", "Playground", 0.26)] where selection.contains(key) {
            sources[key] = .object(["generating": .integer(1), "recentAgents": .integer(1),
                                    "output": .number(18700 * factor), "inputs": .number(7990000 * factor),
                                    "requests": .integer(key == "codex" ? 42 : 17), "cost": .number(7.46 * factor),
                                    "modes": .object([key == "codex" ? "fast" : "standard":
                                        .object(["requests": .integer(key == "codex" ? 42 : 17), "cost": .number(7.46 * factor)])]),
                                    "costParts": .object(["input": .number(5.52 * factor), "cacheRead": .number(1.26 * factor),
                                                          "cacheWrite": .number(0.39 * factor), "output": .number(0.29 * factor)]),
                                    "thinking": .number(speed * factor * 0.2), "spend": .number(speed * factor * 0.00019),
                                    "runningScore": .integer(key == "codex" ? 866 : 925),
                                    "speed": .number(speed * factor)])
            agents.append(.object(["id": .string(key), "source": .string(key), "project": .string(project),
                                   "model": .string(key == "codex" ? "gpt-6.1-sol" : "claude-opus-5"),
                                   "effort": .string(key == "codex" ? "xhigh" : ""), "phase": .string("generating"),
                                   "performance": key == "codex" ? demoPerformance : .object(["samples": .integer(2)]),
                                   "tier": .string(key == "codex" ? "priority" : "standard"),
                                   "average": .number(41), "relative": .number(key == "codex" ? 1.12 : 0.94), "speed": .number(speed * factor)]))
        }
        return .object(["timestamp": .number(now), "sources": .object(sources), "agents": .array(agents),
                        "generating": .integer(agents.count), "tools": .integer(0), "history": .array(curve),
                        "estimatedHistory": .array(Array(repeating: JSONValue.integer(0), count: 287) + Array(curve.suffix(13))),
                        "average": .number(41), "peak": .number(163), "peakAt": .number(now - 350),
                        "traffic": .object(["codex": .object(["received": .number(202000000), "sent": .number(4680000), "down": .number(38210), "up": .number(3090)]),
                                             "claude": .object(["received": .number(3100000), "sent": .number(1040000), "down": .number(15500), "up": .number(1700)])])])
    }
}
