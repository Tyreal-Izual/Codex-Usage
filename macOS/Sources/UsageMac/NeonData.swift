import SwiftUI

enum NeonSize: Int, Codable, CaseIterable {
    case small = 280, medium = 340, large = 420
    var side: CGFloat { CGFloat(rawValue) }
    var heroHeight: CGFloat { switch self { case .small: 68; case .medium: 80; case .large: 90 } }
    var rowHeight: CGFloat { switch self { case .small: 27; case .medium: 34; case .large: 39 } }
    var bodyHeight: CGFloat { side - padding * 2 - heroHeight - 57 }
    // Keep the trace legible and leave at least 25 pt for a compact row.
    private var rankHeight: CGFloat { bodyHeight - 39 }
    var maxRanks: Int { Int(rankHeight / 25) }
    func rankRowHeight(count: Int) -> CGFloat {
        min(rowHeight, floor(rankHeight / CGFloat(max(1, count))))
    }
    var padding: CGFloat { switch self { case .small: 14; case .medium: 16; case .large: 18 } }
    var digits: CGFloat { switch self { case .small: 34; case .medium: 40; case .large: 46 } }
}

enum NeonLiveRange: Int, CaseIterable, Codable {
    case halfMinute = 30, minute = 60, twoMinutes = 120, fiveMinutes = 300

    func title(_ l: Language) -> String {
        if self == .halfMinute { return l.text("30 s", "30 秒") }
        return l.text("\(rawValue / 60) min", "\(rawValue / 60) 分钟")
    }
}

struct NeonOptions: Equatable, Codable {
    var enabled = false
    var autoDock = true
    var size: NeonSize = .medium
    var appearance: OrbAppearance = .night
    var source = "all"
    var opacity = 1.0
    var alwaysOnTop = true
    var allSpaces = true
    var ignoreClicks = false
    var fadeIdle = false
    var performance = true
    var thinking = true
    var cost = true
    var rankCount = 3
    var returnSeconds = 5
    var liveRange: NeonLiveRange = .twoMinutes
    static let delayRange = 1...60
    // A smaller window caps the visible count without losing the larger preference.
    var visibleRanks: Int { min(size.maxRanks, max(1, rankCount)) }
    var display: String?
    var positions: [String: CGPoint] = [:]

    static func load(_ data: Data?) -> Self {
        // Preserve earlier builds' placement and ranking preferences as options are added.
        guard let data, var fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return Self() }
        let defaults = Self()
        fields["autoDock"] = fields["autoDock"] as? Bool ?? defaults.autoDock
        fields["rankCount"] = fields["rankCount"] as? Int ?? defaults.rankCount
        fields["returnSeconds"] = fields["returnSeconds"] as? Int ?? defaults.returnSeconds
        let interval = fields["liveRange"] as? Int ?? 0
        fields["liveRange"] = (NeonLiveRange(rawValue: interval) ?? defaults.liveRange).rawValue
        guard let payload = try? JSONSerialization.data(withJSONObject: fields),
              var options = try? JSONDecoder().decode(Self.self, from: payload) else { return defaults }
        options.rankCount = min(NeonSize.large.maxRanks, max(1, options.rankCount))
        options.returnSeconds = min(delayRange.upperBound, max(delayRange.lowerBound, options.returnSeconds))
        if !["all", "codex", "claude"].contains(options.source) { options.source = "all" }
        options.opacity = min(1, max(0.3, options.opacity))
        return options
    }
}

/// Keep the SSH username out of the menu, cockpit and performance card.
struct AgentDisplayName {
    let title: String
    let host: String
    let subtitleHost: String

    init(_ row: JSONValue, showProjects: Bool, hardwareNames: [String: String] = [:]) {
        let target = row["host"].text
        let alias = hardwareNames[target]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        host = target.isEmpty || alias.isEmpty ? String(target.split(separator: "@").last ?? "") : alias
        let thread = showProjects ? row["threadName"].text : ""
        if host.isEmpty {
            let project = showProjects ? row["project"].text : ""
            title = project.isEmpty ? MeterPalette.name(row["source"].text) : project
            subtitleHost = ""
        } else {
            let base = thread.isEmpty ? host : thread
            let hint = showProjects ? row["threadHint"].text : ""
            title = hint.isEmpty ? base : base + " · " + hint
            subtitleHost = thread.isEmpty ? "" : host
        }
    }
}

struct NeonAgent: Identifiable, Equatable {
    let id: String
    var parent = ""
    var source: String
    var name: String
    var model: String
    var effort: String
    var tier: String
    var phase: String
    var speed: Double
    var score: Double?
    var last: Double = 0
    var subtitleHost = ""
    var contributor: String?
    var scoreID: String { contributor ?? id }
    var children: [NeonAgent] = []
    var working: Bool { phase != "idle" || speed > 0 }
    var family: MeterAgent { source == "codex" ? .codex : .claude }
}

struct NeonReading: Equatable {
    var speed = 0.0
    var peak = 0.0
    var output = 0.0
    var cost: Double?
    var partial = false
    var thinking = 0.0
    var spend: Double?
    var generating = 0
    var tools = 0
    var rows: [NeonAgent] = []
    var tick: Double = 0
    var available = true
    var estimated = false
    var held = false
    var active: Bool { generating > 0 || tools > 0 || speed >= 0.5 }
    var score: Double? {
        top?.score
    }

    var top: NeonAgent? { Self.best(rows) }

    private static func best(_ agents: [NeonAgent]) -> NeonAgent? {
        let active = agents.filter(\.working)
        return (active.isEmpty ? agents : active).filter { $0.score != nil }.max {
            if $0.score == $1.score { return $0.id > $1.id }
            return ($0.score ?? 0) < ($1.score ?? 0)
        }
    }

    static func read(_ data: JSONValue, selection: String, showProjects: Bool, available: Bool,
                     hardwareNames: [String: String] = [:]) -> Self {
        let b = data["board"]
        guard available, b["source"].text == selection else { return Self(available: false) }
        let ids = data["sources"].object.keys.filter {
            selection == "all" || $0 == selection || (selection == "claude" && $0 == "desktop")
        }
        let costs = CostSummary(rows: ids.map { data["sources"][$0] })
        let agents = b["agents"].items.map { row -> NeonAgent in
            let source = row["source"].text
            let label = AgentDisplayName(row, showProjects: showProjects, hardwareNames: hardwareNames)
            return NeonAgent(id: row["id"].text, parent: row["parent"].text,
                             source: source, name: label.title, model: row["model"].text,
                             effort: row["effort"].text, tier: row["tier"].text, phase: row["phase"].text,
                             speed: row["speed"].number ?? 0, score: row["score"].number, last: row["last"].number ?? 0,
                             subtitleHost: label.subtitleHost)
        }
        return Self(speed: b["speed"].number ?? 0, peak: b["peak"].number ?? 0,
                    output: ids.reduce(0) { $0 + (data["sources"][$1]["output"].number ?? 0) },
                    cost: costs.amount, partial: costs.unknown > 0, thinking: b["thinking"].number ?? 0,
                    spend: b["spend"].number, generating: agents.filter { $0.phase == "generating" }.count,
                    tools: agents.filter { $0.phase == "tools" }.count, rows: groups(agents), tick: data["timestamp"].number ?? 0,
                    estimated: ids.contains { data["sources"][$0]["estimated"].flag == true },
                    held: b["held"].flag == true)
    }

    static func groups(_ items: [NeonAgent]) -> [NeonAgent] {
        var all: [String: NeonAgent] = [:]
        for item in items where !item.id.isEmpty { all[item.id] = item }
        var roots: [String: NeonAgent] = [:]
        for item in all.values {
            var root = item, visited = Set<String>()
            while let parent = all[root.parent] {
                guard visited.insert(root.id).inserted else { root = item; break }
                root = parent
            }
            var group = roots[root.id] ?? root
            if item.id != root.id {
                group.children.append(item)
                group.speed += item.speed
                if item.phase == "generating" || (item.phase == "tools" && group.phase == "idle") {
                    group.phase = item.phase
                }
                group.last = max(group.last, item.last)
            }
            roots[root.id] = group
        }
        return roots.values.map { group in
            var sorted = group
            if let root = all[group.id] {
                let winner = best([root] + group.children)
                sorted.score = winner?.score
                sorted.contributor = winner?.id
            }
            sorted.children.sort { $0.speed != $1.speed ? $0.speed > $1.speed : $0.id < $1.id }
            return sorted
        }
    }

    static func demo(step: Int, source: String, scale: Double) -> Self {
        let factor = scale / SpeedScale.standard
        let sequence = [[196,104,56,24], [286,230,72,36], [201,562,108,54], [209,717,137,96],
                        [842,380,150,59], [1300,470,325,68], [405,202,120,56], [192,91,44,16]]
        let speeds = sequence[step % sequence.count]
        let names = ["Usage", "Studio", "Research", "Build", "Playground"]
        let models = ["gpt-6.1-sol","claude-opus-5","gpt-6.1-sol","claude-sonnet-4","gpt-6.1-sol"]
        let scores: [Double?] = [1286, 1107, 962, 834, nil]
        var rows: [NeonAgent] = []
        for i in names.indices {
            let family = i % 2 == 0 ? "codex" : "claude"
            guard source == "all" || source == family else { continue }
            rows.append(NeonAgent(id: "sample-\(i)", source: family, name: names[i], model: models[i],
                                  effort: ["xhigh","high","medium","high","low"][i],
                                  tier: i == 0 ? "fast" : "", phase: i == 4 ? "idle" : i == 3 ? "tools" : "generating",
                                  speed: i == 4 ? 0 : Double(speeds[i]) * factor, score: scores[i]))
        }
        let speed = rows.reduce(0) { $0 + $1.speed }
        let share = source == "all" ? 1.0 : source == "codex" ? 0.65 : 0.35
        let peak = sequence.prefix(step % sequence.count + 1).map { frame in
            frame.enumerated().filter { i, _ in
                source == "all" || (source == "codex") == i.isMultiple(of: 2)
            }.reduce(0) { $0 + $1.element }
        }.max() ?? 0
        return Self(speed: speed, peak: max(824 * share, Double(peak)) * factor,
                    output: (186_420 + Double(step % sequence.count) * 280) * share,
                    cost: 28.64 * share, thinking: speed * 0.18, spend: speed * 0.00019,
                    generating: rows.filter { $0.phase == "generating" }.count,
                    tools: rows.filter { $0.phase == "tools" }.count, rows: rows, tick: Double(step))
    }
}

/// Keep near ties stable. An actual pass needs two consecutive ticks unless
/// the challenger is clearly faster. A new entry is not an overtake.
struct NeonRanking {
    private var order: [String] = []
    private struct Reading {
        let speed, last: Double
        func leads(_ other: Self) -> Bool {
            if speed < 0.05 && other.speed < 0.05 { return last > other.last + 1 }
            return speed > other.speed * 1.1 + 1
        }
    }
    private var previousSample: [String: Reading] = [:]
    private(set) var gains: [String: Int] = [:]
    private(set) var passed = Set<String>()
    private(set) var newLeader = false

    mutating func update(_ rows: [NeonAgent]) -> [NeonAgent] {
        let agents = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let retained = order.filter { agents[$0] != nil }
        let previous = Set(retained)
        var next = retained.compactMap { agents[$0] }
        let bySpeed = agents.values.sorted { a,b in
            if a.speed != b.speed { return a.speed > b.speed }
            if a.last != b.last { return a.last > b.last }
            return a.id < b.id
        }
        for row in bySpeed where !previous.contains(row.id) {
            let slot = next.firstIndex { $0.speed < row.speed } ?? next.endIndex
            next.insert(row, at: slot)
        }
        passed.removeAll()
        gains.removeAll()
        // Compare against the last sample, including non-adjacent groups.
        // This gives pairwise hysteresis without storing a quadratic matrix.
        let sample = agents.mapValues { Reading(speed: $0.speed, last: $0.last) }
        let baseline = Dictionary(uniqueKeysWithValues: next.enumerated().map { ($1.id, $0) })
        for i in next.indices.dropFirst() {
            var j = i
            while j > 0 {
                let a = next[j], b = next[j-1]
                let sustained: Bool
                if let first = previousSample[a.id], let second = previousSample[b.id],
                   let challenger = sample[a.id], let defender = sample[b.id] {
                    sustained = first.leads(second) && challenger.leads(defender)
                } else {
                    sustained = false
                }
                guard a.speed > 2 * b.speed + 20 || sustained else { break }
                next.swapAt(j, j-1)
                j -= 1
            }
        }
        for (index, row) in next.enumerated() {
            let rise = (baseline[row.id] ?? index) - index
            if rise > 0 && row.speed >= 0.05 {
                gains[row.id] = rise
                passed.insert(row.id)
            }
        }
        newLeader = next.first.map { passed.contains($0.id) } ?? false
        previousSample = sample
        order = next.map(\.id)
        return next
    }
}

/// Keep every ranked group scrollable. Children only expand inline if doing
/// so leaves the chosen ranking height and the live trace intact.
struct NeonList {
    let viewportRows: Int
    let children: [NeonAgent]
    let overflow: [NeonAgent]

    init(rows: [NeonAgent], expanded: String?, capacity: Int) {
        let all = expanded.flatMap { id in rows.first { $0.id == id }?.children } ?? []
        let fits = rows.count + all.count <= capacity
        children = fits ? all : []
        overflow = fits ? [] : all
        viewportRows = min(capacity, rows.count + children.count)
    }
}

/// The hosting view can lose SwiftUI state when it crosses windows. Keep
/// the sampling history with the controller, separate from transient effects.
final class NeonBoardHistory {
    private var scope: NeonScope?
    private var previous: NeonReading?
    private(set) var trace = NeonTrace()
    private(set) var ranking = NeonRanking()
    private(set) var rows: [NeonAgent] = []

    func update(_ reading: NeonReading, scope: NeonScope?, demo: Bool = false) {
        if self.scope != scope {
            self.scope = scope
            previous = nil
            ranking = NeonRanking()
            trace = NeonTrace()
        }
        // Reattaching can deliver the last observation again. It must not
        // count as a second vote for an overtake.
        guard previous != reading else { return }
        previous = reading
        if demo && reading.available && trace.points.isEmpty { trace.seedDemo(before: reading) }
        trace.append(reading)
        rows = ranking.update(reading.rows)
    }
}

/// A short in-memory strip of the displayed rate. Never interpolate across
/// sleep, an offline interval or a switch of data source.
struct NeonTrace: Equatable {
    // Changing the visible interval must not reset the ranking or lose recent history.
    static let retention = Double(NeonLiveRange.fiveMinutes.rawValue)
    private(set) var points: [CGPoint] = []

    // Only the settings sample and demo mode start with a populated chart.
    fileprivate mutating func seedDemo(before sample: NeonReading) {
        for age in (1...Int(Self.retention)).reversed() {
            let t = Double(age)
            let wave = sin(t * 0.14) * 0.18 + sin(t * 0.42) * 0.11 + cos(t * 1.5) * 0.045
            let peak = pow(max(0, sin(t * 0.19)), 8) * 0.56
            let rate = min(sample.peak, sample.speed * (0.54 + wave + peak * 0.6))
            points.append(CGPoint(x: sample.tick - t, y: rate))
        }
    }

    mutating func append(_ reading: NeonReading) {
        guard reading.available, reading.tick.isFinite, reading.speed.isFinite, reading.speed >= 0
        else { points.removeAll(); return }
        if let last = points.last {
            let gap = reading.tick - last.x
            if gap < 0 || gap > 4 { points.removeAll() }
            else if gap == 0 { points.removeLast() }
        }
        if let first = points.first, first.x < reading.tick - Self.retention {
            let cutoff = reading.tick - Self.retention
            points.removeFirst(points.prefix { $0.x < cutoff }.count)
        }
        points.append(CGPoint(x: reading.tick, y: reading.speed))
    }
}
