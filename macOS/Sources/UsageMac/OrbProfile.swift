import Foundation

enum OrbStyle: String, CaseIterable {
    case led, ring, needle, liquid, reactor, minimal, vehicle, pilot

    func title(_ l: Language) -> String {
        switch self {
        case .led: l.text("LED", "LED 仪表")
        case .ring: l.text("Spectrum", "渐变圆环")
        case .needle: l.text("Needle", "指针仪表")
        case .liquid: l.text("Liquid", "能量液球")
        case .reactor: l.text("Reactor", "反应堆")
        case .minimal: l.text("Minimal", "极简圆环")
        case .vehicle: l.text("Vehicle", "动态载具")
        case .pilot: l.text("Pilot", "小飞行员")
        }
    }
}

enum OrbAuxiliary: String, CaseIterable, Codable {
    case sources, machine, performance, off
    func title(_ l: Language) -> String {
        switch self {
        case .sources: l.text("Agent traffic", "Agent 流量")
        case .machine: l.text("Mac traffic", "Mac 整机流量")
        case .performance: l.text("Performance & thinking", "性能与思考速度")
        case .off: l.text("Off", "关闭")
        }
    }
}

enum OrbSource {
    static let choices = ["all", "codex", "claude", "code", "desktop", "codex+code", "codex+desktop"]

    static func ids(_ choice: String) -> [String] {
        switch choice {
        case "codex": ["codex"]
        case "claude": ["claude", "desktop"]
        case "code": ["claude"]
        case "desktop": ["desktop"]
        case "codex+code": ["codex", "claude"]
        case "codex+desktop": ["codex", "desktop"]
        default: ["codex", "claude", "desktop"]
        }
    }

    static func title(_ choice: String) -> String {
        switch choice {
        case "all": "Codex + Claude"
        case "claude": "Claude"
        default: ids(choice).map(MeterPalette.name).joined(separator: " + ")
        }
    }

    static func selection(_ ids: Set<String>) -> String {
        choices.first { Set(Self.ids($0)) == ids } ?? "all"
    }

    /// Keep Desktop covered when splitting "all" before its first log arrives.
    /// An explicit Code-only choice must stay Code-only.
    static func split(_ choice: String, available: [String]) -> [String] {
        let selected = ids(choice)
        return selected.filter(available.contains).map { source in
            if source == "claude" && selected.contains("desktop") && !available.contains("desktop") {
                return "claude"
            }
            return selection([source])
        }
    }
}

/// Only the union of requested scopes crosses the private collector pipe.
/// Names, window positions and the number of duplicates stay in the UI.
struct OrbQuery: Equatable {
    var scopes: Set<String> = []
    var cost: Set<String> = []
    var performance: Set<String> = []

    var metrics: JSONValue {
        .object(["cost": .array(cost.sorted().map(JSONValue.string)),
                 "performance": .array(performance.sorted().map(JSONValue.string))])
    }
}

struct OrbProfile: Codable, Equatable, Identifiable {
    var id = "primary"
    var name = ""
    var visible = true
    var showName = false
    var alwaysOnTop = true
    var allSpaces = true
    var costUnit = false
    var theme = OrbTitles.vehicles.rawValue
    var customTitles: [String] = []
    var titles: OrbTitles { OrbTitles(rawValue: theme) ?? .vehicles }
    var auxiliary: OrbAuxiliary = .sources
    var title: String { name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? OrbSource.title(orbSource) : name }
    var appearance: OrbAppearance = .system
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
    var redline = SpeedScale.standard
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

    mutating func validate() {
        normalizeIdleTiming()
        name = String(name.prefix(36))
        theme = titles.rawValue
        customTitles = customTitles.prefix(14).map { String($0.prefix(24)) }
        if !OrbSource.choices.contains(orbSource) { orbSource = "all" }
        if OrbStyle(rawValue: style) == nil { style = "led" }
        diameter = min(240, max(64, diameter))
        redline = min(2000, max(50, redline))
        fadeFraction = min(0.9, max(0.1, fadeFraction))
        opacity = min(1, max(0.3, opacity))
        positions = positions.filter { $0.value.count == 2 && $0.value.allSatisfy(\.isFinite) }
    }
}

@dynamicMemberLookup
struct MeterOptions: Codable, Equatable {
    static let limit = 8
    var floating = false
    var showBarSpeed = true
    var automaticScale = true
    var effects: OrbEffects = .vivid
    var primary = OrbProfile()
    private(set) var additional: [OrbProfile] = []
    var profiles: [OrbProfile] { [primary] + additional }
    var visibleOrbs: [OrbProfile] { floating ? profiles.filter(\.visible) : [] }
    var menuStyle: String { primary.style == "ring" ? "ring" : "led" }
    var orbQuery: OrbQuery {
        var query = OrbQuery()
        for profile in visibleOrbs {
            query.scopes.insert(profile.orbSource)
            if showCost && profile.costUnit { query.cost.insert(profile.orbSource) }
            if profile.auxiliary == .performance && OrbLayout.fitsAuxiliary(profile.diameter, style: profile.style) {
                query.performance.insert(profile.orbSource)
            }
        }
        return query
    }
    subscript<T>(dynamicMember member: KeyPath<OrbProfile, T>) -> T { primary[keyPath: member] }
    subscript<T>(dynamicMember member: WritableKeyPath<OrbProfile, T>) -> T {
        get { primary[keyPath: member] }
        set { primary[keyPath: member] = newValue }
    }

    static func panelSide(_ diameter: Double) -> CGFloat { OrbProfile.panelSide(diameter) }
    func displayID(available: [String], main: String?, current: String? = nil) -> String? {
        primary.displayID(available: available, main: main, current: current)
    }
    mutating func rememberPosition(_ offset: CGPoint, on display: String) {
        primary.rememberPosition(offset, on: display)
    }
    var scaleVersion = 3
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
    var showSystem = true
    var showCost = true
    var showProjects = true

    func profile(_ id: String) -> OrbProfile? {
        id == primary.id ? primary : additional.first { $0.id == id }
    }

    mutating func replace(_ profile: OrbProfile) {
        if profile.id == primary.id { primary = profile }
        else if let i = additional.firstIndex(where: { $0.id == profile.id }) { additional[i] = profile }
        if !profiles.contains(where: \.visible) { floating = false }
    }

    mutating func showMeters(_ show: Bool) {
        if show && !profiles.contains(where: \.visible) { primary.visible = true }
        floating = show
    }

    @discardableResult
    mutating func add(copying base: OrbProfile? = nil) -> String? {
        guard profiles.count < Self.limit else { return nil }
        var copy = base ?? OrbProfile()
        copy.id = UUID().uuidString
        copy.visible = true
        copy.positions = [:]
        copy.ignoreClicks = false
        if !copy.name.isEmpty {
            let stem = String(copy.name.prefix(32))
            let names = Set(profiles.map(\.title))
            var number = 2
            while names.contains("\(stem) \(number)") { number += 1 }
            copy.name = "\(stem) \(number)"
        }
        additional.append(copy)
        floating = true
        return copy.id
    }

    mutating func remove(_ id: String) {
        guard !additional.isEmpty else { return }
        if primary.id == id { primary = additional.removeFirst() }
        else { additional.removeAll { $0.id == id } }
        if !profiles.contains(where: \.visible) { floating = false }
    }

    mutating func split(_ id: String, sources: [String]) {
        guard var base = profile(id) else { return }
        let ids = OrbSource.split(base.orbSource, available: sources)
        guard ids.count > 1, profiles.count + ids.count - 1 <= Self.limit else { return }
        base.orbSource = ids[0]
        base.name = ""
        base.showName = true
        base.visible = true
        replace(base)
        for source in ids.dropFirst() {
            base.orbSource = source
            add(copying: base)
        }
    }

    mutating func merge(into id: String) {
        guard var target = profile(id), !additional.isEmpty else { return }
        target.orbSource = "all"
        target.visible = true
        primary = target
        additional.removeAll()
    }

    /// Keep original top-level primary keys readable if a user returns to v0.3.1.
    func preferences() throws -> Data {
        let data = try JSONEncoder().encode(self)
        guard var fields = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let first = fields.removeValue(forKey: "primary") as? [String: Any] else { return data }
        fields.merge(first) { _, new in new }
        fields["orbNetwork"] = primary.auxiliary == .sources
        return try JSONSerialization.data(withJSONObject: fields)
    }

    // Migrate the original flat preferences. A malformed secondary meter
    // must not reset privacy, cost or sampling preferences on the main one.
    static func load(_ data: Data?) -> Self {
        guard let data, let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let defaults = try? JSONEncoder().encode(Self()),
              let fields = try? JSONSerialization.jsonObject(with: defaults) as? [String: Any],
              let template = fields["primary"] as? [String: Any] else { return Self() }
        let legacy = saved["primary"] as? [String: Any] ?? saved
        func decode(_ raw: [String: Any], primary: Bool = false) -> OrbProfile? {
            var merged = template
            for (key, value) in raw where template[key] != nil || key == "lastDisplay" { merged[key] = value }
            if raw["auxiliary"] == nil, raw["orbNetwork"] as? Bool == false { merged["auxiliary"] = "off" }
            if OrbAuxiliary(rawValue: merged["auxiliary"] as? String ?? "") == nil { merged["auxiliary"] = "off" }
            if OrbAppearance(rawValue: merged["appearance"] as? String ?? "") == nil { merged["appearance"] = "system" }
            var result: OrbProfile
            if primary {
                guard let profile = decodePreferences(OrbProfile.self, saved: merged, template: template) else { return nil }
                result = profile
            } else {
                // Do not create a new visible meter from a corrupt secondary record.
                guard let payload = try? JSONSerialization.data(withJSONObject: merged),
                      let profile = try? JSONDecoder().decode(OrbProfile.self, from: payload) else { return nil }
                result = profile
            }
            if raw["autoFade"] == nil && (!result.autoHide || result.hideDelay < 2) { result.autoFade = false }
            result.validate()
            return result
        }
        var overrides = saved.filter { fields[$0.key] != nil && $0.key != "primary" && $0.key != "additional" }
        if let effects = overrides["effects"], OrbEffects(rawValue: effects as? String ?? "") == nil {
            overrides["effects"] = OrbEffects.off.rawValue
        }
        guard var options = decodePreferences(Self.self, saved: overrides, template: fields) else { return Self() }
        options.primary = decode(legacy, primary: true) ?? OrbProfile()
        var seen = Set([options.primary.id])
        for item in (saved["additional"] as? [Any] ?? []).prefix(limit - 1) {
            if let raw = item as? [String: Any], let profile = decode(raw),
               !profile.id.isEmpty, seen.insert(profile.id).inserted {
                options.additional.append(profile)
            }
        }
        // Earlier builds saved the whole dial even when only unrelated options changed.
        let version = saved["scaleVersion"] as? Int ?? 1
        if version == 1 && options.redline == 200 { options.redline = SpeedScale.standard }
        if version < 3 {
            let defaults = Self()
            let oldSize = version == 1 ? 116.0 : 148.0
            if (options.diameter == oldSize || legacy["diameter"] == nil) &&
                (options.opacity == 0.96 || legacy["opacity"] == nil) {
                options.diameter = defaults.diameter
                options.opacity = defaults.opacity
            }
            options.scaleVersion = defaults.scaleVersion
        }
        if ![1, 2, 5].contains(options.minutes) { options.minutes = 2 }
        options.showMeters(options.floating)
        return options
    }
}
