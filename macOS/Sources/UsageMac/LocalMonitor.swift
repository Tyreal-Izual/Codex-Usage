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

struct MeterOptions: Codable, Equatable {
    var floating = false
    var appearance: OrbAppearance = .system
    var showBarSpeed = true
    var autoFade = true { didSet { normalizeIdleTiming() } }
    var fadeDelay = 2.0
    var fadeFraction = 0.35
    var autoHide = true { didSet { normalizeIdleTiming() } }
    var hideDelay = 4.0
    var fadedOpacity: Double { opacity * fadeFraction }
    var maximumFadeDelay: Double { autoHide ? max(1, hideDelay - 1) : 59 }
    var minimumHideDelay: Double { autoFade ? fadeDelay + 1 : 1 }

    private mutating func normalizeIdleTiming() {
        hideDelay = min(60, max(autoHide && autoFade ? 2 : 1, hideDelay.rounded()))
        fadeDelay = min(autoFade ? maximumFadeDelay : 59, max(1, fadeDelay.rounded()))
    }
    var orbNetwork = true
    var effects: OrbEffects = .vivid
    var diameter = 140.0 {
        didSet {
            // Offsets include the halo. Keep the centre fixed as the slider moves.
            let shift = (Self.panelSide(oldValue) - Self.panelSide(diameter)) / 2
            guard shift != 0 else { return }
            positions = positions.mapValues { point in
                point.count == 2 ? [point[0] + shift, point[1] + shift] : point
            }
        }
    }
    static func panelSide(_ diameter: Double) -> CGFloat { ceil(diameter * 1.4) }
    var opacity = 1.0
    var ignoreClicks = false
    var snap = true
    var style = "led"
    var orbSource = "all"
    var scaleVersion = 3
    var redline = SpeedScale.standard
    var minutes = 2
    var showGraph = true
    var showAgents = true
    var showScore = true
    var relativePerformance = true
    var agentColumn: String {
        get { showScore ? "score" : relativePerformance ? "relative" : "avg" }
        set {
            showScore = newValue == "score"
            if !showScore { relativePerformance = newValue == "relative" }
        }
    }
    var showTotals = true
    var showNetwork = true
    var processTraffic = true
    var agentNetworkEnabled: Bool { showNetwork && processTraffic }
    var orbTrafficEnabled: Bool { agentNetworkEnabled && orbNetwork }
    var showSystem = true
    var showCost = true
    var showProjects = true
    var positions: [String: [Double]] = [:]
    var lastDisplay: String?

    mutating func rememberPosition(_ offset: CGPoint, on display: String) {
        positions[display] = [offset.x, offset.y]
        lastDisplay = display
    }

    func displayID(available: [String], main: String?, current: String? = nil) -> String? {
        if let lastDisplay, available.contains(lastDisplay) { return lastDisplay }
        if let current, available.contains(current) { return current }
        if let main, available.contains(main), positions[main] != nil { return main }
        return available.first { positions[$0] != nil } ?? main ?? available.first
    }

    // Merge missing fields with their defaults so a new control never resets
    // an older installation's saved dial, position or privacy preferences.
    static func load(_ data: Data?) -> Self {
        guard let data,
              let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let encoded = try? JSONEncoder().encode(Self()),
              var fields = try? JSONSerialization.jsonObject(with: encoded) as? [String: Any] else { return Self() }
        fields.merge(saved) { _, saved in saved }
        guard let merged = try? JSONSerialization.data(withJSONObject: fields),
              var options = try? JSONDecoder().decode(Self.self, from: merged) else { return Self() }
        // Earlier builds saved the whole dial even when only unrelated options changed.
        let version = saved["scaleVersion"] as? Int ?? 1
        if version == 1 && options.redline == 200 { options.redline = SpeedScale.standard }
        if version < 3 {
            let defaults = Self()
            let oldSize = version == 1 ? 116.0 : 148.0
            if (options.diameter == oldSize || saved["diameter"] == nil) &&
                (options.opacity == 0.96 || saved["opacity"] == nil) {
                options.diameter = defaults.diameter
                options.opacity = defaults.opacity
            }
            options.scaleVersion = defaults.scaleVersion
        }
        options.redline = min(2000, max(50, options.redline))
        // Preserve always-on meters and the existing one-second hide option.
        if saved["autoFade"] == nil && (!options.autoHide || options.hideDelay < 2) {
            options.autoFade = false
        }
        options.normalizeIdleTiming()
        options.fadeFraction = min(0.9, max(0.1, options.fadeFraction))
        options.diameter = min(192, max(80, options.diameter))
        options.opacity = min(1, max(0.3, options.opacity))
        // The chart uses this value as the suffix length of an array.
        if ![1, 2, 5].contains(options.minutes) { options.minutes = 2 }
        if !["all", "codex", "claude"].contains(options.orbSource) { options.orbSource = "all" }
        if !["led", "ring"].contains(options.style) { options.style = "led" }
        return options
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
        interfaces = options.showNetwork && (panel || networkPage)
        processes = (interfaces && options.processTraffic) || (options.floating && options.orbTrafficEnabled)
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
}

struct OrbVisibility {
    private var lastActivity: Double?
    mutating func opacity(active: Bool, now: Double, options: MeterOptions) -> Double {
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
    private(set) var orbHovered = false
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var sampler = MacSampler()
    @ObservationIgnored private var lastSystemTick = -Double.infinity
    @ObservationIgnored private var orb: OrbController?
    @ObservationIgnored private var neonPanel: NeonController?
    @ObservationIgnored var boardDetail: String?
    var orbFrame: CGRect? { orb?.visibleFrame }
    var neonLight: Bool { neon.appearance.isLight(systemIsLight: systemIsLight) }
    private static let neonKey = "neonCockpit.v1"
    var neon: NeonOptions {
        didSet {
            guard neon != oldValue else { return }
            if !model.demo { defaults.set(try? JSONEncoder().encode(neon), forKey: Self.neonKey) }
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
    @ObservationIgnored private var orbVisibility = OrbVisibility()
    @ObservationIgnored private var previousRequests: Double?
    @ObservationIgnored private var previousPeak: Double?
    @ObservationIgnored private var sampledDevices: [UsageScope] = []
    private(set) var lastCompletion: TimeInterval?
    private(set) var lastRecord: TimeInterval?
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
    private static let key = "localMeter.v1"

    var options: MeterOptions {
        didSet {
            guard oldValue != options else { return }
            if !model.demo { defaults.set(try? JSONEncoder().encode(options), forKey: Self.key) }
            if oldValue.showSystem != options.showSystem || oldValue.showNetwork != options.showNetwork {
                samples = []
                sampler = MacSampler()
                lastSystemTick = -.infinity
            }
            if oldValue.showNetwork != options.showNetwork || oldValue.orbNetwork != options.orbNetwork
                || oldValue.processTraffic != options.processTraffic {
                traffic = TrafficVisibility()
                processSample = .null
            }
            let changedSource = options.orbSource != oldValue.orbSource
            if changedSource || options.floating != oldValue.floating {
                previousRequests = nil
                orbVisibility = OrbVisibility()
            }
            if !options.floating || options.ignoreClicks { orbHovered = false }
            updateDemand()
            updateBadge()
            if options.floating || oldValue.floating {
                let reset = options.positions.isEmpty && options.lastDisplay == nil &&
                    (!oldValue.positions.isEmpty || oldValue.lastDisplay != nil)
                orb?.update(resetPosition: reset)
                if neon.enabled && (oldValue.floating != options.floating || oldValue.positions != options.positions ||
                                     oldValue.diameter != options.diameter || reset) {
                    neonPanel?.update()
                }
                updateOrb(preview: !oldValue.floating || changedSource || oldValue.appearance != options.appearance
                          || reset)
            }
        }
    }

    init(model: DashboardModel, defaults: UserDefaults = .standard) {
        self.model = model
        uploader = ReportUploader(defaults: defaults, demo: model.demo)
        prices = PriceBook(model: model, defaults: defaults)
        self.defaults = defaults
        neon = model.demo ? NeonOptions() : NeonOptions.load(defaults.data(forKey: Self.neonKey))
        options = model.demo ? MeterOptions() : MeterOptions.load(defaults.data(forKey: Self.key))
        uploader.demandChanged = { [weak self] previous in self?.reportingChanged(previous) }
        updateBadge()
    }

    func start() {
        guard !started else { return }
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
        orb = OrbController(monitor: self)
        orb?.update()
        neonPanel = NeonController(monitor: self)
        neonPanel?.update()
        updateOrb()
        updateDemand()
    }

    func stop() {
        uploader.stop()
        simulation.setEnabled(false)
        prices.stop()
        started = false
        appearanceObserver = nil
        orbHovered = false
        panelVisible = false
        networkPageVisible = false
        trafficSession = nil
        ticker?.cancel()
        ticker = nil
        orb?.close()
        orb = nil
        neonPanel?.close()
        neonPanel = nil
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
            previousPeak = nil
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

    private func poll() async {
        let selection = model.sources
        let devices = model.liveDevices
        let configuredHosts = model.sshHosts
        let previewID = reportingRun
        let board = neon.enabled ? neon.source : nil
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
                value = try await model.localActivity(traffic: request.processes, compact: !panelVisible,
                                                      trafficOnly: !request.activity, trafficSession: session, mockRun: previewID,
                                                      schedule: uploader.runID == nil ? nil : uploader.schedule, board: board,
                                                      boardDetail: board == nil ? nil : boardDetail)
            }
            guard !Task.isCancelled, previewID == reportingRun, selection == model.sources,
                  configuredHosts == model.sshHosts else { return }
            // A change of presentation cannot discard the all-device report.
            if previewID != nil {
                if model.demo { simulation.demoTick() }
                else if uploader.runID == previewID { uploader.consume(value["mock"]) }
                else { simulation.consume(value["mock"]) }
            }
            guard board == (neon.enabled ? neon.source : nil), devices == model.liveDevices,
                  request == demand, session == trafficSession else { return }
            if sampledDevices != devices || devices.contains(where: { device in
                guard let host = device.remoteHost else { return false }
                return data["devices"][host]["state"].text != "online" &&
                    value["devices"][host]["state"].text == "online"
            }) {
                // Adding a device's existing history isn't a new completion.
                previousRequests = nil
                previousPeak = nil
                sampledDevices = devices
            }
            data = request.activity ? value : .null
            processSample = request.processes ? value["traffic"] : .null
            failed = false
        } catch {
            guard board == (neon.enabled ? neon.source : nil), !Task.isCancelled, previewID == reportingRun, selection == model.sources, devices == model.liveDevices,
                  request == demand, session == trafficSession else { return }
            data = .null
            processSample = .null
            failed = !(error is CancellationError)
            if uploader.runID != nil { uploader.stop(error: .connection) }
            else if previewID != nil { simulation.interrupted() }
        }
        updateTraffic()
        updateBadge()
        updateOrb()
    }

    private func updateBadge() {
        let next = MenuSpeedBadge(speed: onlineDeviceCount == 0 ? nil : total("speed"), scale: options.redline,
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

    func setOrbHovered(_ hovered: Bool) {
        guard orbHovered != hovered else { return }
        orbHovered = hovered
        // Wake immediately on entry and start a fresh idle interval on exit.
        updateOrb(preview: true)
    }

    private func updateOrb(preview: Bool = false) {
        guard options.floating else { return }
        let now = Date.timeIntervalSinceReferenceDate
        let reading = orbReading
        let requests = reading.requests
        let peak = data["peak"].number
        let completed = previousRequests.map { requests > $0 } ?? false
        if completed { lastCompletion = now }
        if let peak, let previousPeak, peak > max(previousPeak, 10), options.orbSource == "all",
           now - (lastRecord ?? 0) > 60, completed { lastRecord = now }
        previousRequests = data == .null ? nil : requests
        previousPeak = peak
        let networkActive = options.orbTrafficEnabled &&
            !traffic.activeSources.isDisjoint(with: reading.sources)
        let active = preview || orbHovered || completed || !reading.lights.isEmpty || reading.speed >= 0.5 || networkActive
        let opacity = orbVisibility.opacity(active: active, now: ProcessInfo.processInfo.systemUptime, options: options)
        orb?.present(opacity: opacity)
    }

    func resetPosition() {
        var reset = options
        reset.positions = [:]
        reset.lastDisplay = nil
        if reset != options {
            options = reset
        } else {
            // Even an unmoved orb can be reset to the focused display.
            orb?.update(resetPosition: true)
            updateOrb(preview: true)
        }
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

    var orbReading: OrbReadout {
        OrbReadout(data: data, enabled: sources, selection: options.orbSource,
                   rates: options.orbTrafficEnabled ? traffic.current : [:])
    }

    var panelReading: OrbReadout {
        OrbReadout(data: data, enabled: sources, selection: "all")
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
