import Foundation
import Observation

/// The automatic full scale is independent of the measured daily high.
/// Each source mix has its own deadline, based on elapsed time rather than polls.
@Observable
final class SpeedPeaks {
    private static let firstDrop: TimeInterval = 60 * 60
    private static let dropInterval: TimeInterval = 30 * 60
    private static let step = 5.0
    private static let key = "liveSpeedPeaks.v3"

    private struct Snapshot: Codable {
        let values: [String: Double]
        let deadlines: [String: Date]
        let pausedAt: Date?
    }

    private(set) var values: [String: Double]
    @ObservationIgnored private var deadlines: [String: Date] = [:]
    @ObservationIgnored private var pausedAt: Date?
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private var lastWrite = Date.distantPast
    @ObservationIgnored private var dirty = false

    init(_ saved: [String: Double] = [:], defaults: UserDefaults? = nil, automatic: Bool = true, at now: Date = .now) {
        self.defaults = defaults
        let state = defaults?.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Snapshot.self, from: $0) }
        // v2 stores only the next deadline, which could be the initial drop
        // or any later step. Preserve the scale without replaying old timers.
        let previous = defaults?.data(forKey: "liveSpeedPeaks.v2").flatMap { try? JSONDecoder().decode(Snapshot.self, from: $0) }
        let legacy = defaults?.dictionary(forKey: "liveSpeedPeaks.v1") as? [String: Double]
        let initial = state?.values ?? previous?.values ?? legacy ?? saved
        values = initial.filter { OrbSource.choices.contains($0.key) && Self.valid($0.value) }
        let reference = min(state?.pausedAt ?? now, now)
        for source in values.keys {
            // A legacy peak has no timestamp. Give it the complete grace period.
            let latest = reference.addingTimeInterval(Self.firstDrop)
            deadlines[source] = min(state?.deadlines[source] ?? latest, latest)
        }
        pausedAt = state?.pausedAt.map { min($0, now) }
        dirty = !values.isEmpty && (state?.deadlines != deadlines || state?.pausedAt != pausedAt)
        setAutomatic(automatic, at: now)
        advance(to: now)
        flush(at: now)
    }

    private static func valid(_ rate: Double) -> Bool {
        rate.isFinite && rate >= SpeedScale.minimum
    }

    subscript(_ source: String) -> Double { values[source] ?? 0 }

    func setAutomatic(_ enabled: Bool, at now: Date = .now) {
        if enabled, let pause = pausedAt {
            let elapsed = max(0, now.timeIntervalSince(pause))
            deadlines = deadlines.mapValues { $0.addingTimeInterval(elapsed) }
            pausedAt = nil
        } else if !enabled && pausedAt == nil {
            advance(to: now)
            pausedAt = now
        } else { return }
        dirty = !values.isEmpty
        flush(at: now)
    }

    /// Catch up after sleep or relaunch in one step. A decay is never a new hit.
    private func decay(_ source: String, at now: Date) -> Double {
        let current = self[source]
        guard let due = deadlines[source], current > SpeedScale.minimum else { return current }
        let elapsed = now.timeIntervalSince(due)
        if elapsed < -Self.firstDrop {
            // A backwards clock adjustment must not suspend decay indefinitely.
            deadlines[source] = now.addingTimeInterval(Self.firstDrop)
            dirty = true
        }
        guard elapsed >= 0 else { return current }
        let steps = 1 + floor(elapsed / Self.dropInterval)
        deadlines[source] = due.addingTimeInterval(steps * Self.dropInterval)
        return max(SpeedScale.minimum, current - Self.step * steps)
    }

    func advance(to now: Date = .now) {
        observe([:], at: now)
    }

    func observe(_ rates: [String: Double], at now: Date = .now) {
        guard pausedAt == nil else { return }
        var changed = false
        for choice in OrbSource.choices {
            let rate = OrbSource.ids(choice).reduce(0.0) { total, id in
                guard let value = rates[id], value.isFinite, value > 0 else { return total }
                return total + value
            }
            var limit = decay(choice, at: now)
            if Self.valid(rate), rate >= limit {
                limit = rate
                deadlines[choice] = now.addingTimeInterval(Self.firstDrop)
                dirty = true
            }
            if limit != self[choice] {
                values[choice] = limit
                changed = true
                dirty = true
            }
        }
        // Repeated equal readings extend the deadline in memory without
        // rewriting preferences or invalidating the dials on every tick.
        if changed || now.timeIntervalSince(lastWrite) >= 60 || now < lastWrite { flush(at: now) }
    }

    func reset(_ choice: String) {
        guard values.removeValue(forKey: choice) != nil else { return }
        deadlines.removeValue(forKey: choice)
        dirty = true
        flush()
    }

    func flush(at now: Date = .now) {
        guard dirty, let defaults else { return }
        let state = Snapshot(values: values, deadlines: deadlines, pausedAt: pausedAt)
        guard let data = try? JSONEncoder().encode(state) else { return }
        defaults.set(data, forKey: Self.key)
        lastWrite = now
        dirty = false
    }
}

/// The gauge, the menu and the vehicle titles share one scale.
enum SpeedScale {
    static let standard = 2_000.0
    static let minimum = 0.5
    static let segments = 36

    enum Tier: Int, CaseIterable {
        case idle, walk, bicycle, ebike, motorcycle, car, sportsCar, bulletTrain
        case raceCar, maglev, jetliner, fighter, hypersonic, rocket

        var fraction: Double {
            switch self {
            case .idle, .walk: return 0
            case .bicycle: return 0.02
            case .ebike: return 0.03
            case .motorcycle: return 0.04
            case .car: return 0.06
            case .sportsCar: return 0.08
            case .bulletTrain: return 0.12
            case .raceCar: return 0.17
            case .maglev: return 0.24
            case .jetliner: return 0.34
            case .fighter: return 0.50
            case .hypersonic: return 0.70
            case .rocket: return 1
            }
        }

        var artKey: String {
            switch self {
            case .idle, .walk: "walk"
            case .bicycle: "bicycle"
            case .ebike: "ebike"
            case .motorcycle: "motorcycle"
            case .car: "car"
            case .sportsCar: "sportsCar"
            case .bulletTrain: "bulletTrain"
            case .raceCar: "raceCar"
            case .maglev: "maglev"
            case .jetliner: "jetliner"
            case .fighter: "fighterJet"
            case .hypersonic: "hypersonic"
            case .rocket: "rocket"
            }
        }

        func previewRate(scale: Double) -> Double {
            guard self != .idle else { return 0 }
            guard self != .rocket else { return scale }
            let lower = max(0.5, fraction * scale)
            let upper = (Self(rawValue: rawValue + 1)?.fraction ?? 1) * scale
            return (lower + upper) / 2
        }

        func name(_ language: Language) -> String {
            switch self {
            case .idle: return language.text("Idle", "待机")
            case .walk: return language.text("Walking", "步行")
            case .bicycle: return language.text("Bicycle", "自行车")
            case .ebike: return language.text("E-bike", "电动车")
            case .motorcycle: return language.text("Motorcycle", "摩托车")
            case .car: return language.text("Car", "汽车")
            case .sportsCar: return language.text("Sports car", "跑车")
            case .bulletTrain: return language.text("Bullet train", "高铁")
            case .raceCar: return language.text("Race car", "赛车")
            case .maglev: return language.text("Maglev", "磁悬浮列车")
            case .jetliner: return language.text("Jetliner", "喷气客机")
            case .fighter: return language.text("Fighter jet", "战斗机")
            case .hypersonic: return language.text("Hypersonic", "高超音速飞机")
            case .rocket: return language.text("Rocket", "火箭")
            }
        }
    }

    static func tier(_ speed: Double, scale: Double) -> Tier {
        guard speed.isFinite, speed >= minimum else { return .idle }
        return Tier.allCases.last { speed >= $0.fraction * max(minimum, scale) } ?? .walk
    }

    static func format(_ speed: Double) -> String {
        guard speed.isFinite, speed > 0 else { return "0" }
        if speed < 9.95 { return String(format: "%.1f", (speed * 10).rounded() / 10) }
        if speed < 999.5 { return String(Int(speed.rounded())) }
        for (unit, suffix) in [(1e3, "k"), (1e6, "M"), (1e9, "B")] {
            let n = speed / unit
            if n < 9.995 { return String(format: "%.2f", (n * 100).rounded() / 100) + suffix }
            if n < 99.95 { return String(format: "%.1f", (n * 10).rounded() / 10) + suffix }
            if n < 999.5 || suffix == "B" { return String(format: "%.0f", n.rounded()) + suffix }
        }
        return "0"
    }
}

/// Closed-form critically damped motion. Re-targeting midway carries both
/// position and velocity into the next sweep, even on uneven sampling cadences.
struct GaugeMotion {
    private(set) var target = 0.0
    private var origin = 0.0
    private var velocity = 0.0
    private var start: TimeInterval?
    private static let damping = 11.5

    func sample(at time: TimeInterval) -> (value: Double, velocity: Double) {
        guard let start else { return (target, 0) }
        let t = max(0, time - start)
        guard t < 0.8 else { return (target, 0) }
        let w = Self.damping
        let b = velocity + w * (origin - target)
        let d = exp(-w * t)
        let offset = (origin - target + b * t) * d
        return (min(1, max(0, target + offset)), b * d - w * offset)
    }

    mutating func set(_ heat: Double, at time: TimeInterval, animated: Bool) {
        let old = sample(at: time)
        origin = animated && start != nil ? old.value : heat
        velocity = animated && start != nil ? old.velocity : 0
        target = heat
        start = time
    }
}
