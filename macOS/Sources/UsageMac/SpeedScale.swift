import Foundation

/// The largest simultaneous live rate observed for each source mix. A combined
/// record is never the sum of peaks that happened at different times.
struct SpeedPeaks: Equatable {
    private(set) var values: [String: Double]

    init(_ saved: [String: Double] = [:]) {
        values = saved.filter { OrbSource.choices.contains($0.key) && Self.valid($0.value) }
    }

    private static func valid(_ rate: Double) -> Bool {
        rate.isFinite && rate >= SpeedScale.minimum
    }

    subscript(_ source: String) -> Double { values[source] ?? 0 }

    mutating func observe(_ rates: [String: Double]) {
        for choice in OrbSource.choices {
            let rate = OrbSource.ids(choice).reduce(0.0) { total, id in
                guard let value = rates[id], value.isFinite, value > 0 else { return total }
                return total + value
            }
            if Self.valid(rate), rate > self[choice] { values[choice] = rate }
        }
    }

    mutating func reset(_ choice: String) {
        values.removeValue(forKey: choice)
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
