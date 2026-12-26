import SwiftUI

enum OrbEffects: String, Codable, CaseIterable {
    case off, soft, vivid, full
    var hasLightning: Bool { self == .vivid || self == .full }
    func title(_ l: Language) -> String {
        switch self {
        case .off: return l.text("Off", "关闭")
        case .soft: return l.text("Soft", "柔和")
        case .vivid: return l.text("Vivid", "灵动")
        case .full: return l.text("Max", "全开")
        }
    }
}

/// Trigger on the displayed rate, independently of the damped gauge position.
/// Closely spaced changes need a smaller jump, but each strike gets time to fade.
struct DigitLightning {
    static let duration = 0.48
    private var previousChange: TimeInterval?
    private var start: TimeInterval?
    private(set) var strength = 0.0
    private(set) var rising = true
    private(set) var seed = 0.0
    private(set) var edge = 0.2

    mutating func update(from old: Double, to new: Double, scale: Double, effects: OrbEffects, now: TimeInterval) {
        guard effects.hasLightning, old.isFinite, new.isFinite, new >= 0.5 else {
            self = Self()
            return
        }
        let display = SpeedScale.format(new), previous = SpeedScale.format(old)
        guard display != previous else { return }
        let rapid = previousChange.map { (0...0.7).contains(now - $0) } ?? false
        previousChange = now
        let delta = abs(new - old)
        let threshold = min(18, max(6, min(scale * 0.075, max(old, new) * 0.18)))
        guard delta >= threshold * (rapid ? 0.5 : 1) else { return }
        if let start, now - start < (effects == .full ? Self.duration : 0.72) { return }
        start = now
        strength = min(1, 0.55 + 0.09 * delta / threshold)
        rising = new > old
        seed = (seed + 2.39996).truncatingRemainder(dividingBy: 2 * .pi)
        edge = min(0.285, max(0.14, Double(max(display.count, previous.count)) * 0.072))
    }

    func progress(at time: TimeInterval) -> Double? {
        guard let start, time >= start, time < start + Self.duration else { return nil }
        return (time - start) / Self.duration
    }
}

// Use a continuous clock for the travelling light. Changing the rate must
// change the velocity without teleporting the head to another point on the dial.
struct OrbitPhase {
    private var anchor = 0.0
    private var turns = 0.0
    private var velocity = 0.0
    func phase(at time: Double) -> Double {
        (turns + (time - anchor) * velocity).truncatingRemainder(dividingBy: 1)
    }
    mutating func setHeat(_ heat: Double, at time: Double) {
        turns = phase(at: time)
        anchor = time
        velocity = heat > 0 ? 0.16 + 1.17 * heat * heat : 0
    }
}

extension MeterPalette {
    static func heat(_ speed: Double, scale: Double) -> Double {
        speed < SpeedScale.minimum ? 0 : min(1, pow(speed / max(SpeedScale.minimum, scale), 0.6))
    }

    static func daySpectrum(_ position: Double, text: Bool = false) -> Color {
        let stops = [(0.015, 0.72, 0.55), (0.02, 0.65, 0.71), (0.13, 0.44, 0.85),
                     (0.56, 0.30, 0.80), (0.88, 0.20, 0.41), (0.96, 0.46, 0.045)]
        return interpolate(position, stops: stops, brightness: text ? 0.66 : 1)
    }

    // A smooth turquoise → blue → violet → pink → amber ramp.
    static func spectrum(_ position: Double) -> Color {
        let stops = [(0.15, 0.95, 0.74), (0.17, 0.85, 1.0), (0.35, 0.55, 1.0),
                     (0.80, 0.48, 1.0), (1.0, 0.35, 0.56), (1.0, 0.68, 0.19)]
        return interpolate(position, stops: stops, brightness: 1)
    }

    private static func interpolate(_ position: Double, stops: [(Double, Double, Double)], brightness: Double) -> Color {
        let x = min(1, max(0, position)) * Double(stops.count - 1)
        let i = min(Int(x), stops.count - 2)
        let a = stops[i], b = stops[i+1], t = x - Double(i)
        return Color(.sRGB, red: (a.0 + (b.0 - a.0) * t) * brightness,
                     green: (a.1 + (b.1 - a.1) * t) * brightness, blue: (a.2 + (b.2 - a.2) * t) * brightness)
    }
}

/// Coordinates are fractions of the disc diameter. The transparent margin in
/// the floating panel holds the halo, particle trails and response wave.
struct OrbArtwork: View, Animatable {
    var heat: Double
    let style: String
    let effects: OrbEffects
    let time: Double
    let phase: Double
    let pulseAge: Double
    let recordAge: Double
    let floating: Bool
    let light: Bool
    var strike = DigitLightning()
    var sweepAge = Double.infinity
    var tierAge = Double.infinity
    var sideReadout = false
    var celebrating = false

    var animatableData: Double {
        get { heat }
        set { heat = newValue }
    }

    private static let start = 0.75 * Double.pi
    private static let sweep = 1.5 * Double.pi
    private static let count = Double(SpeedScale.segments)
    private static let spectrum = (0..<SpeedScale.segments).map { MeterPalette.spectrum(Double($0) / (count - 1)) }

    private static let dayLEDs = (0..<SpeedScale.segments).map { MeterPalette.daySpectrum(Double($0) / (count - 1)) }
    private var track: Color { light ? .black.opacity(0.082) : .white.opacity(0.068) }
    private var specular: Color { light ? Color(red: 1.0, green: 0.68, blue: 0.11) : .white }

    var body: some View {
        Canvas { context, size in
            let diameter = min(size.width, size.height) / (floating ? 1.4 : 1)
            context.translateBy(x: size.width / 2, y: size.height / 2)
            context.scaleBy(x: diameter, y: diameter)
            draw(&context)
        }
        .accessibilityHidden(true)
    }

    private func point(_ angle: Double, _ radius: Double) -> CGPoint {
        CGPoint(x: radius * cos(angle), y: radius * sin(angle))
    }

    private func disk(_ center: CGPoint, _ r: Double) -> Path {
        Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: 2*r, height: 2*r))
    }

    private func glow(_ ctx: inout GraphicsContext, _ center: CGPoint, _ radius: Double,
                      _ color: Color, _ alpha: Double, from: Double = 0) {
        guard alpha > 0 else { return }
        ctx.fill(disk(center, radius), with: .radialGradient(
            Gradient(colors: [color.opacity(min(1, alpha)), color.opacity(0.34 * alpha), .clear]),
            center: center, startRadius: from, endRadius: radius))
    }

    private func arc(_ radius: Double, _ start: Double, _ end: Double) -> Path {
        var p = Path()
        p.addArc(center: .zero, radius: radius, startAngle: .radians(start), endAngle: .radians(end), clockwise: false)
        return p
    }

    private func draw(_ ctx: inout GraphicsContext) {
        let peakSweep = effects.hasLightning && (0..<0.5).contains(recordAge)
        let h = max(0, min(1, heat)) * (peakSweep ? 1 - pow(1 - 2 * recordAge, 3) : 1)
        let moving = effects != .off && h > 0
        let tint = h > 0 ? (light ? MeterPalette.daySpectrum(h) : MeterPalette.spectrum(h)) : Color.gray
        let breath = moving ? 0.92 + 0.08 * sin(phase * 2 * .pi) : 1
        let wave = effects != .off && pulseAge >= 0 && pulseAge < 0.74
        let promotion = effects.hasLightning && (0..<0.4).contains(tierAge) ? 0.55 * (1 - tierAge / 0.4) : 0
        let flash = max(promotion, wave ? pow(1 - pulseAge / 0.74, 2) : 0)
        if light && floating {
            glow(&ctx, CGPoint(x: 0, y: 0.04), 0.65, .black, 0.16, from: 0.44)
        }
        if floating && effects != .off {
            glow(&ctx, .zero, 0.682, tint, ((light ? 0.32 : 0.5) * h + 0.31 * flash) * breath, from: 0.469)
            if wave {
                let t = pulseAge / 0.74
                ctx.stroke(disk(.zero, 0.49 + 0.194 * (1 - pow(1 - t, 2))),
                           with: .color(tint.opacity(0.84 * (1 - t))), lineWidth: 0.016 * (1 - t))
            }
        }

        let rim = disk(.zero, 0.492)
        var backing = ctx
        backing.opacity = floating ? 0.94 : 0.95
        let bodyColors: [Color] = light
            ? [.white, Color(red: 0.977, green: 0.986, blue: 0.993), Color(red: 0.90, green: 0.92, blue: 0.955)]
            : [Color(red: 0.078, green: 0.085, blue: 0.108), Color(red: 0.013, green: 0.017, blue: 0.026), .black]
        backing.fill(rim, with: .linearGradient(Gradient(colors: bodyColors),
                                              startPoint: CGPoint(x: -0.14, y: -0.49), endPoint: CGPoint(x: 0.1, y: 0.52)))
        let rimColors: [Color] = light
            ? [.white, .white.opacity(0.86), .white.opacity(0.3), .black.opacity(0.045)]
            : [.white.opacity(0.32), tint.opacity(0.13), .white.opacity(0.04), .black.opacity(0.66)]
        ctx.stroke(rim, with: .linearGradient(Gradient(colors: rimColors),
                                             startPoint: CGPoint(x: -0.31, y: -0.39),
                                             endPoint: CGPoint(x: 0.28, y: 0.42)), lineWidth: light ? 0.009 : 0.005)
        if light {
            ctx.stroke(disk(.zero, 0.497), with: .color(.black.opacity(0.095)), lineWidth: 0.003)
        }
        glow(&ctx, CGPoint(x: -0.165, y: -0.245), 0.235, .white, light ? 0.53 : 0.095)
        if h > 0 {
            if moving && floating && style == "led" {
                silk(&ctx, tint, h)
            } else {
                glow(&ctx, .zero, 0.45, tint, 0.045 + 0.07 * breath * h)
            }
        }
        if floating && style == "pilot" && !celebrating { pilot(&ctx, h, tint) }
        if floating && !["led", "ring", "vehicle", "pilot"].contains(style) {
            switch style {
            case "needle": needle(&ctx, h, tint)
            case "liquid": liquid(&ctx, h, tint)
            case "reactor": reactor(&ctx, h, tint)
            default: minimal(&ctx, h, tint)
            }
            if moving && effects.hasLightning {
                if style != "minimal", let p = strike.progress(at: time) { digitArcs(&ctx, progress: p) }
                if (0..<0.95).contains(recordAge) { recordBurst(&ctx) }
            }
            return
        }
        let lit = h * Self.count
        let lead = max(0.5, lit - 0.5)
        let head = Self.start + Self.sweep * (style == "ring" ? h : lead / Self.count)
        if style == "ring" {
            let stroke = StrokeStyle(lineWidth: 0.035, lineCap: .round)
            ctx.stroke(arc(0.418, Self.start, Self.start + Self.sweep),
                       with: .color(track), style: stroke)
            if h > 0 {
                let path = arc(0.418, Self.start, head)
                if effects != .off {
                    ctx.stroke(path, with: .color(tint.opacity(0.12)), style: StrokeStyle(lineWidth: 0.074, lineCap: .round))
                }
                let base = light ? MeterPalette.daySpectrum(0) : MeterPalette.mint
                let mid = light ? MeterPalette.daySpectrum(0.25) : MeterPalette.sky
                ctx.stroke(path, with: .conicGradient(Gradient(colors: [base, mid, tint, tint, base]), center: .zero, angle: .radians(Self.start)), style: stroke)
            }
        } else {
            segments(&ctx, heat: h, flash: flash)
        }
        if h > 0 {
            let tip = point(head, style == "ring" ? 0.418 : 0.41)
            if effects != .off {
                glow(&ctx, tip, 0.075 + 0.028 * h, tint, 0.62 * min(1, lit))
                glow(&ctx, tip, 0.057, light ? tint : .white, 0.49 * min(1, lit))
                if h > 0.5 && effects != .soft {
                    var flare = ctx
                    flare.translateBy(x: tip.x, y: tip.y)
                    flare.rotate(by: .radians(head))
                    let power = min(1, (h - 0.5) * 2.6) * breath
                    for length in [0.054, 0.094] {
                        let path = Path(ellipseIn: CGRect(x: -length, y: -0.0027, width: length * 2, height: 0.0054))
                        flare.fill(path, with: .linearGradient(Gradient(colors: [.clear, (light ? tint : .white).opacity(power), .clear]),
                                   startPoint: CGPoint(x: -length, y: 0), endPoint: CGPoint(x: length, y: 0)))
                        flare.rotate(by: .degrees(90))
                    }
                }
            }
            if style == "ring" { ctx.fill(disk(tip, 0.0145), with: .color(light ? tint : .white)) }
        }
        if moving {
            var fx = ctx
            fx.blendMode = light ? .normal : .plusLighter
            comet(&fx, h, tint)
            if floating && effects.hasLightning {
                if h > 0.56 {
                    var twin = fx
                    twin.opacity = 0.54
                    twin.rotate(by: .degrees(180))
                    comet(&twin, h, tint)
                }
                particles(&fx, h, tint, head)
                if let progress = strike.progress(at: time) {
                    digitArcs(&ctx, progress: progress)
                } else if h > 0.84 {
                    lightning(&fx, h, tint)
                }
                if recordAge >= 0 && recordAge < 0.95 { recordBurst(&fx) }
            }
        }
    }

    private func segments(_ ctx: inout GraphicsContext, heat: Double, flash: Double) {
        let step = Self.sweep / Self.count
        let ink = Path(roundedRect: CGRect(x: 0.3875, y: -0.0185, width: 0.045, height: 0.037),
                       cornerRadius: 0.008)
        let lit = heat * Self.count
        let tipColor = Color(red: 1, green: 0.974, blue: 0.81)
        for i in 0..<SpeedScale.segments {
            let delta = lit - Double(i)
            let strength = min(1, max(0, delta))
            var led = ctx
            led.rotate(by: .radians(Self.start + (Double(i) + 0.5) * step))
            led.fill(ink, with: .color(track))
            if heat == 0 && (0..<1).contains(sweepAge) {
                let delta = (sweepAge * 1.3 - 0.15) - Double(i) / Self.count
                led.fill(ink, with: .color((light ? Color.blue : .cyan).opacity(0.21 * exp(-delta * delta * 110))))
            }
            guard strength > 0 else { continue }
            let tint = light ? Self.dayLEDs[i] : Self.spectrum[i]
            if effects != .off {
                glow(&led, CGPoint(x: 0.41, y: 0), 0.068, tint, strength * (0.24 + heat * 0.17))
            }
            let flicker = heat > 0.84 && effects != .off ? 0.91 + 0.09 * sin(19 * time + Double(i) * 1.9) : 1
            led.fill(ink, with: .color(tint.opacity(strength * flicker)))
            // Crossfade the pale tip across cell boundaries rather than jumping a full cell.
            let head = max(0, 1 - abs(delta - 1))
            led.fill(ink, with: .color((light ? tint : tipColor).opacity(min(1, 1.25 * head))))
            if effects != .off {
                let age = (Double(i) / 16 - phase * 3 + 3).truncatingRemainder(dividingBy: 1)
                let pulse = pow(1 - age, 8) * (0.24 + 0.48 * heat)
                led.fill(ink, with: .color(.white.opacity(min(1, strength * (pulse + 0.46 * flash) * (light ? 0.53 : 1)))))
            }
        }
        for threshold in [0.047, 0.32, 0.55, 0.84] {
            ctx.fill(disk(point(Self.start + threshold * Self.sweep, 0.461), 0.006),
                     with: .color((light ? Color.black : Color.white).opacity(heat >= threshold ? 0.54 : 0.18)))
        }
    }

    /// Soft specular folds move diagonally across the glass. Each band has a
    /// narrow lit edge and a broader, darker falloff, warped along its length.
    private func silk(_ ctx: inout GraphicsContext, _ tint: Color, _ heat: Double) {
        var field = ctx
        field.clip(to: disk(.zero, 0.472))
        let clock = phase * 2 * Double.pi
        field.rotate(by: .degrees(-37 + sin(clock) * 4))
        field.blendMode = light ? .normal : .plusLighter
        let intensity = effects == .soft ? 0.58 : effects == .full ? 1.2 : 1.0
        let edge = MeterPalette.spectrum(min(1, heat + 0.065))
        for i in -2...2 {
            let k = Double(i)
            let t = clock + k * 1.56
            let y = k * 0.185 + 0.056 * sin(t)
            let lean = 0.085 * sin(t + 0.72)
            let focus = 0.34 * cos(t)
            let width = 0.045 + 0.023 * (1 + sin(t))
            var band = field
            band.translateBy(x: 0, y: y)
            band.rotate(by: .radians(lean))
            let power = (0.32 + 0.25 * (1 + sin(t + 0.6))) * intensity
            // Feathered ribbon with a moving caustic. The ends fan outward.
            for j in 0..<2 {
                var glint = band
                glint.translateBy(x: j == 0 ? focus : -focus, y: j == 0 ? 0 : -width * 0.84)
                glint.scaleBy(x: 0.48, y: j == 0 ? width : width * 0.39)
                let color: Color
                let alpha: Double
                if light {
                    // The pearl surface needs moving shadows as well as highlights.
                    // Alternate cool folds with much thinner, heat-coloured reflections.
                    color = j == 0 ? Color(red: 0.29, green: 0.32, blue: 0.45) : tint
                    alpha = power * (j == 0 ? 0.35 : 0.22)
                } else {
                    color = j == 0 ? edge : tint
                    alpha = power * (j == 0 ? 0.94 : 0.42)
                }
                let gradient = Gradient(stops: [
                    .init(color: color.opacity(alpha), location: 0),
                    .init(color: color.opacity(alpha * 0.82), location: 0.26),
                    .init(color: color.opacity(alpha * 0.2), location: 0.67),
                    .init(color: .clear, location: 1)
                ])
                glint.fill(disk(.zero, 1), with: .radialGradient(gradient, center: .zero, startRadius: 0, endRadius: 1))
            }
            var streak = band
            streak.translateBy(x: focus * 0.72, y: width * 0.33)
            streak.scaleBy(x: 0.39, y: 0.009 + 0.006 * cos(t))
            glow(&streak, .zero, 1, .white, (light ? 0.96 : 0.25) * power)
        }
        // Preserve contrast directly behind the rolling digits.
        var shade = ctx
        shade.scaleBy(x: 1, y: 0.67)
        glow(&shade, .zero, 0.45, light ? .white : .black, light ? 0.72 : 0.78, from: 0.11)
    }

    private func comet(_ ctx: inout GraphicsContext, _ heat: Double, _ tint: Color) {
        let angle = phase * 2 * Double.pi
        let head = point(angle, 0.475)
        let step = 0.047 + 0.062 * heat
        for i in 0..<15 {
            let start = angle - Double(i) * step
            let f = 1 - Double(i) / 15
            ctx.stroke(arc(0.475, start - step - 0.002, start), with: .color(tint.opacity(f * f * 0.82)),
                       lineWidth: 0.0018 + (0.0025 + heat * 0.005) * f)
        }
        glow(&ctx, head, 0.032 + 0.025 * heat, tint, 0.72)
        ctx.fill(disk(head, 0.005 + 0.006 * heat), with: .color(light ? tint : .white))
    }

    private func particles(_ ctx: inout GraphicsContext, _ h: Double, _ tint: Color, _ head: Double) {
        guard h > 0.4 else { return }
        let count = effects == .full ? 44 : 24
        for i in 0..<count {
            let seed = Double(i)
            let age = (time / (0.58 + 0.23 * (1 + sin(seed * 8.3))) + seed * 0.618)
                .truncatingRemainder(dividingBy: 1)
            let lift = h > 0.8 && i % 3 == 0
            let start = lift ? 4.71 + 1.03 * sin(seed * 3.7) : (i % 2 == 0 ? head : Self.start + seed * 2.4)
            let origin = point(start, 0.453)
            let travel = (1 - exp(-1.2 * age)) * (0.18 + 0.08 * sin(seed * 7))
            let vector = point(start + 0.51 + sin(seed * 13) * 0.32, travel)
            let x = origin.x + (lift ? 0.035 * sin(8 * age + seed) : vector.x)
            let y = origin.y + (lift ? -0.19 * age : vector.y + 0.024 * age * age)
            let center = CGPoint(x: x, y: y)
            let opacity = sin(age * .pi) * min(1, (h - 0.4) * 3.8)
            let ink: Color = lift ? .orange : tint
            glow(&ctx, center, 0.021, ink, opacity * 0.6)
            if !lift {
                var trail = Path()
                trail.move(to: CGPoint(x: x - vector.x * 0.13, y: y - vector.y * 0.13))
                trail.addLine(to: center)
                ctx.stroke(trail, with: .color(ink.opacity(opacity * 0.68)), lineWidth: 0.0038)
            }
            ctx.fill(disk(center, (light ? 1.2 : 1.0) * (0.004 + 0.003 * sin(seed * 2))), with: .color(ink.opacity(opacity)))
        }
    }

    /// Leave a clear strip through the centre for the rate and traffic labels.
    private func digitArcs(_ ctx: inout GraphicsContext, progress: Double) {
        let side = strike.rising ? 1.0 : -1.0
        let full = effects == .full
        let ink = light ? Color(red: 0.12, green: 0.32, blue: 0.88) : Color(red: 0.22, green: 0.76, blue: 1)
        let core = light ? Color(red: 0.06, green: 0.18, blue: 0.63) : Color.white
        let energy = strike.strength * (full ? 1 : 0.88)
        for channel in 0..<(full ? 3 : 2) {
            let t = progress - Double(channel) * 0.085
            guard t > 0 else { continue }
            let power = energy * min(1, t * 12) * (1 - progress * progress) * (channel == 0 ? 1 : channel == 1 ? 0.84 : 0.62)
            let seed = strike.seed + Double(channel) * 2.7
            var arc = ctx
            arc.scaleBy(x: channel == 0 ? side : -side, y: channel == 1 ? -1 : 1)
            let root = CGPoint(x: strike.edge, y: -0.092)
            let tip = point(-0.92 + 0.24 * sin(seed), 0.412)
            let elbow = CGPoint(x: 0.288 + 0.035 * cos(seed), y: -0.204)
            // Jitter perpendicular to each leg. The seed stays fixed for a
            // strike, with just a small travelling ripple as the arc decays.
            func leg(_ a: CGPoint, _ b: CGPoint, key: Double, width: Double) -> [CGPoint] {
                let dx = b.x - a.x, dy = b.y - a.y
                let amplitude = width / max(0.01, hypot(dx, dy))
                var points = [a]
                for i in 1..<7 {
                    let k = Double(i)
                    let u = (k + 0.32 * sin(seed * 3 + k * 7 + key)) / 7
                    let phase = seed * 5 + k * k * 1.88 + key
                    let bend = amplitude * sin(.pi * u) * (sin(phase) + 0.24 * sin(t * 18 + phase * 2))
                    points.append(CGPoint(x: a.x + dx * u - dy * bend, y: a.y + dy * u + dx * bend))
                }
                points.append(b)
                return points
            }
            let base = leg(root, elbow, key: 2, width: 0.028)
            let crown = leg(elbow, tip, key: 5, width: 0.033)
            var trunk = Path(), forks = Path()
            trunk.addLines(base + crown.dropFirst())
            forks.addLines(leg(base[5], point(-0.26 + 0.09 * cos(seed), 0.396), key: 8, width: 0.019))
            if full || channel == 0 {
                let forkAngle = tip.x > 0.24 ? -1.15 : -0.62
                let fork = leg(crown[3], point(forkAngle, 0.386), key: 12, width: 0.015)
                forks.move(to: fork[0])
                forks.addLines(fork)
            }
            let reach = min(1, t * 5.5)
            let main = trunk.trimmedPath(from: 0, to: reach)
            let branch = forks.trimmedPath(from: 0, to: max(0, min(1, 4 * (t - 0.10))))
            func stroke(_ path: Path, _ color: Color, _ width: Double, _ opacity: Double) {
                arc.stroke(path, with: .color(color.opacity(power * opacity)),
                           style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
            }
            glow(&arc, root, 0.085, ink, 0.64 * power)
            glow(&arc, tip, 0.082, ink, 0.83 * power * reach)
            stroke(main, ink, 0.043, 0.10)
            stroke(main, ink, 0.016, 0.53)
            stroke(branch, ink, 0.010, 0.34)
            stroke(branch, core, 0.003, 0.86)
            stroke(main, core, 0.006, 1)
        }
    }

    private func lightning(_ ctx: inout GraphicsContext, _ heat: Double, _ tint: Color) {
        // A short discharge outside the readout, with a repeatable bolt per cycle.
        let cycle = time * (effects == .full ? 2.8 : 1.85)
        let age = cycle - floor(cycle)
        guard age < 0.36 else { return }
        let seed = floor(cycle).truncatingRemainder(dividingBy: 997)
        let angle = Self.start + Self.sweep * heat * (0.51 + 0.43 * sin(seed * 4.41))
        var bolt = Path()
        bolt.move(to: point(angle, 0.431))
        for i in 1...10 {
            let t = Double(i) / 10
            let offset = sin(seed * 13 + 41 * t + floor(age * 10)) * 0.029 * sin(.pi * t)
            bolt.addLine(to: point(angle + 0.32 * t, 0.431 + 0.158 * t + offset))
        }
        let power = sin(.pi * age / 0.36) * min(1, (heat - 0.84) * 10)
        ctx.stroke(bolt, with: .color(tint.opacity(power * 0.3)), lineWidth: 0.019)
        ctx.stroke(bolt, with: .color(specular.opacity(power * 0.85)), lineWidth: 0.004)
    }

    private func recordBurst(_ ctx: inout GraphicsContext) {
        let t = recordAge / 0.95
        for i in 0..<24 {
            let a = Double(i) * .pi / 12
            var ray = Path()
            ray.move(to: point(a, 0.49 + t * 0.17))
            ray.addLine(to: point(a, 0.49 + t * 0.17 + 0.084 * sin(t * .pi)))
            ctx.stroke(ray, with: .color((light ? specular : .yellow).opacity(0.85 * (1 - t))), lineWidth: 0.007)
        }
    }
}

private extension OrbArtwork {
    var dialInk: Color { light ? .black : .white }
    var clock: Double { effects == .off ? 0 : time }

    func stroke(_ c: inout GraphicsContext, _ r: Double, _ a: Double, _ b: Double, _ color: Color, _ w: Double) {
        c.stroke(arc(r, a, b), with: .color(color), style: StrokeStyle(lineWidth: w, lineCap: .round))
    }

    func needle(_ c: inout GraphicsContext, _ h: Double, _ tint: Color) {
        let zero = Self.start, sweep = Self.sweep
        let red = Color(red: 1, green: 0.27, blue: 0.19)
        stroke(&c, 0.455, zero, zero + sweep, track, 0.009)
        stroke(&c, 0.455, zero + sweep * 0.77, zero + sweep, red.opacity(0.68), 0.014)
        for i in 0...60 {
            let f = Double(i) / 60
            let major = i.isMultiple(of: 5)
            let length = major ? 0.066 : 0.028
            let a = zero + sweep * f
            var line = Path()
            line.move(to: point(a, 0.435))
            line.addLine(to: point(a, 0.435 - length))
            let ink = f >= 0.77 ? red : f <= h && h > 0 ? tint : dialInk.opacity(major ? 0.67 : 0.27)
            c.stroke(line, with: .color(ink), lineWidth: major ? 0.012 : 0.005)
            if major {
                c.fill(disk(point(a, 0.348), 0.007), with: .color(ink))
            }
        }
        if h > 0 { stroke(&c, 0.318, zero, zero + sweep * h, tint.opacity(0.72), 0.008) }
        let angle = zero + sweep * h
        var pointer = c
        pointer.rotate(by: .radians(angle))
        let hot = h >= 0.77 ? red : tint
        if effects != .off { glow(&pointer, CGPoint(x: 0.387, y: 0), 0.116, hot, 0.72) }
        var hand = Path()
        hand.move(to: CGPoint(x: 0.25, y: -0.027))
        hand.addLine(to: CGPoint(x: 0.47, y: 0))
        hand.addLine(to: CGPoint(x: 0.25, y: 0.027))
        hand.closeSubpath()
        pointer.fill(hand, with: .linearGradient(Gradient(colors: [hot, .white, hot]),
                         startPoint: CGPoint(x: 0, y: -0.019), endPoint: CGPoint(x: 0, y: 0.01)))
        let hub = disk(.zero, 0.296)
        c.fill(hub, with: .linearGradient(Gradient(colors: light ? [.white, Color(white: 0.89)] :
                        [Color(white: 0.16), Color(white: 0.035)]),
                        startPoint: CGPoint(x: 0, y: -0.3), endPoint: CGPoint(x: 0, y: 0.28)))
        c.stroke(hub, with: .color(dialInk.opacity(0.25)), lineWidth: 0.007)
        for i in -2...2 {
            let center = CGPoint(x: Double(i) * 0.048, y: 0.321)
            let lit = h > 0.68 + Double(i + 2) * 0.07
            c.fill(disk(center, 0.012), with: .color(lit ? (i > 0 ? red : tint) : track))
        }
    }

    func liquid(_ c: inout GraphicsContext, _ h: Double, _ tint: Color) {
        var water = c
        let wall = disk(.zero, 0.454)
        water.clip(to: wall)
        let level = 0.396 - h * 0.807
        let amplitude = effects == .off ? 0 : (0.012 + h * 0.024)
        let t = clock
        for layer in 0...1 {
            let sign = layer == 0 ? -1.0 : 1.0
            var surface = Path()
            for i in 0...60 {
                let x = Double(i) / 60 - 0.5
                let wave = sin(x * 9.2 + sign * t * 2.7) + 0.39 * sin(x * 14.1 - sign * t * 4.1)
                let p = CGPoint(x: x, y: level + sign * 0.014 + amplitude * wave)
                if i == 0 { surface.move(to: p) } else { surface.addLine(to: p) }
            }
            var body = surface
            body.addLine(to: CGPoint(x: 0.5, y: 0.5))
            body.addLine(to: CGPoint(x: -0.5, y: 0.5))
            body.closeSubpath()
            let top = tint.opacity(layer == 0 ? 0.36 : light ? 0.53 : 0.68)
            let bottom = light ? tint.opacity(0.14) : Color(red: 0.03, green: 0.06, blue: 0.18)
            water.fill(body, with: .linearGradient(Gradient(colors: [top, bottom]),
                              startPoint: CGPoint(x: 0, y: level), endPoint: CGPoint(x: 0, y: 0.51)))
            water.stroke(surface, with: .color((light ? tint : Color.white).opacity(layer == 0 ? 0.38 : 0.74)),
                         lineWidth: layer == 0 ? 0.005 : 0.009)
        }
        if effects.hasLightning && h > 0 {
            for i in 0..<(effects == .full ? 32 : 18) {
                let k = Double(i)
                let age = (t * (0.22 + 0.12 * h + 0.08 * cos(k)) + k * 0.618).truncatingRemainder(dividingBy: 1)
                let pos = CGPoint(x: sin(k * 13) * 0.423 + 0.012 * sin(age * 14 + k),
                                  y: 0.47 - age * (0.435 - level))
                guard abs(pos.x) > 0.25 || pos.y > 0.32 || pos.y < -0.28 else { continue }
                water.stroke(disk(pos, 0.005 + 0.006 * abs(sin(3 * k))),
                             with: .color(Color.white.opacity(0.6 * sin(age * .pi))), lineWidth: 0.004)
            }
        }
        c.stroke(wall, with: .color(dialInk.opacity(0.17)), lineWidth: 0.009)
        stroke(&c, 0.427, 3.54, 4.13, .white.opacity(light ? 0.97 : 0.49), 0.014)
        stroke(&c, 0.466, 1.02, 2.12, tint.opacity(0.57), 0.012)
    }

    func reactor(_ c: inout GraphicsContext, _ h: Double, _ tint: Color) {
        let turn = effects == .off ? 0 : phase * .pi * 2
        let inner = light ? MeterPalette.daySpectrum(0.32) : MeterPalette.sky
        if effects != .off { glow(&c, .zero, 0.449, tint, h * 0.46, from: 0.277) }
        for band in 0...2 {
            let n = [6, 12, 32][band]
            let r = 0.306 + Double(band) * 0.059
            let theta = [turn, -turn, 0][band] + Self.start
            let step = 2 * Double.pi / Double(n)
            for i in 0..<n {
                let a = theta + Double(i) * step
                let gap = step * (band == 2 ? 0.28 : 0.17)
                let fill = band == 2 ? Double(i) / Double(n) < h : h > 0
                let color = band == 1 ? inner : tint
                let opacity = band == 1 ? 0.4 + h * 0.4 : 0.92
                stroke(&c, r, a, a + step - gap, fill ? color.opacity(opacity) : track, band == 1 ? 0.033 : 0.014)
                if band == 0 {
                    let center = point(a, r)
                    c.fill(disk(center, 0.014), with: .color(fill ? dialInk : track))
                    if fill && effects != .off { glow(&c, center, 0.043, tint, 0.8) }
                }
            }
        }
        c.stroke(disk(.zero, 0.46), with: .color(dialInk.opacity(0.13)), lineWidth: 0.005)
    }

    // An original miniature pressure helmet drawn on the dial's clock.
    // The visor and neck share one transform, with a small trailing antenna.
    func pilot(_ context: inout GraphicsContext, _ h: Double, _ tint: Color) {
        var c = context
        let t = effects == .off ? 0 : phase * 2 * .pi
        let size = sideReadout ? 0.71 : 1.0
        c.translateBy(x: sideReadout ? -0.163 : 0, y: -0.19 + 0.011 * sin(t * 3))
        c.scaleBy(x: size, y: size)
        c.rotate(by: .radians(0.075 * sin(t * 2)))
        let shell = Color(red: 0.85, green: 0.91, blue: 1)
        let base = Color(red: 0.035, green: 0.07, blue: 0.13)
        let led = h > 0 ? MeterPalette.spectrum(h) : MeterPalette.sky
        let antenna = CGPoint(x: 0.056 + 0.02 * sin(t * 3 - 0.6), y: -0.132)
        var post = Path()
        post.move(to: CGPoint(x: 0.03, y: -0.073))
        post.addLine(to: antenna)
        c.stroke(post, with: .color(dialInk.opacity(0.72)), lineWidth: 0.011)
        c.fill(disk(antenna, 0.019), with: .color(led))
        if h > 0 { glow(&c, antenna, 0.041, led, 0.72) }
        for sign in [-1.0, 1.0] {
            let ear = CGPoint(x: sign * 0.126, y: 0.012)
            c.fill(disk(ear, 0.043), with: .color(base))
            c.fill(disk(ear, 0.033), with: .color(led))
        }
        let helmet = Path(roundedRect: CGRect(x: -0.138, y: -0.088, width: 0.276, height: 0.20), cornerRadius: 0.085)
        c.fill(helmet, with: .linearGradient(Gradient(colors: [.white, shell, tint]),
            startPoint: CGPoint(x: 0, y: -0.088), endPoint: CGPoint(x: 0, y: 0.135)))
        c.stroke(helmet, with: .color(base.opacity(0.52)), lineWidth: 0.006)
        let visor = Path(roundedRect: CGRect(x: -0.115, y: -0.056, width: 0.23, height: 0.135), cornerRadius: 0.058)
        c.fill(visor, with: .color(base))
        let blink = pow(max(0.0, cos(t - 1.3)), 62)
        for sign in [-1.0, 1.0] {
            let x = sign * 0.05 + sin(t) * 0.01
            let height = h > 0 ? 0.052 - 0.042 * blink : 0.01
            let eye = Path(roundedRect: CGRect(x: x - 0.014, y: -height/2, width: 0.028, height: height), cornerRadius: 0.013)
            c.fill(eye, with: .color(led))
            glow(&c, .init(x: x, y: 0), 0.042, led, 0.38)
        }
        var smile = Path()
        smile.move(to: CGPoint(x: -0.018, y: 0.038))
        smile.addQuadCurve(to: CGPoint(x: 0.018, y: 0.038), control: CGPoint(x: 0, y: 0.049 + h * 0.016))
        c.stroke(smile, with: .color(led), style: StrokeStyle(lineWidth: 0.008, lineCap: .round))
    }

    func minimal(_ c: inout GraphicsContext, _ h: Double, _ tint: Color) {
        let end = Self.start + Self.sweep * h
        stroke(&c, 0.425, Self.start, Self.start + Self.sweep, track, 0.017)
        if h > 0 {
            stroke(&c, 0.425, Self.start, end, tint, 0.017)
            c.fill(disk(point(end, 0.425), 0.022), with: .color(tint))
        }
    }
}
