import SwiftUI

/// Distance is measured in the artwork's 100-unit coordinates. Integrating
/// from the last speed change keeps wheels, road markings and pedals in sync.
struct VehicleMotion {
    private var anchor: TimeInterval?
    private var origin = 0.0
    private var velocity = 0.0

    func distance(at time: TimeInterval) -> Double {
        origin + velocity * max(0, time - (anchor ?? time))
    }

    mutating func setSpeed(_ value: Double, at time: TimeInterval, rest: Double) {
        origin = anchor == nil || value == 0 ? rest : distance(at: time)
        anchor = time
        velocity = value
    }

    static func speed(tier: SpeedScale.Tier, rate: Double, scale: Double, range: [Double]) -> Double {
        guard tier != .idle, range.count == 2 else { return 0 }
        let next = SpeedScale.Tier(rawValue: tier.rawValue + 1)?.fraction ?? 1.4
        let amount = min(1, max(0, (rate / max(scale, SpeedScale.minimum) - tier.fraction) / (next - tier.fraction)))
        let speed = range[0] + (range[1] - range[0]) * amount
        // Project the faster tiers into the dial's limited frame rate. A
        // repeating pattern moving more than half a period per frame looks
        // as if it's going backwards (especially at 24 fps in Soft mode).
        switch tier {
        case .bulletTrain: return 84 * tanh(speed / 180)
        case .maglev: return 350 * tanh(speed / 320)
        case .bicycle, .ebike, .motorcycle, .car, .sportsCar, .raceCar: return 112 * tanh(speed / 170)
        default: return speed
        }
    }

    /// Forward intersection of the two limb circles in a y-down coordinate system.
    static func knee(hip: CGPoint, foot: CGPoint, thigh: CGFloat, shin: CGFloat) -> CGPoint {
        let dx = foot.x - hip.x, dy = foot.y - hip.y
        let length = max(0.001, hypot(dx, dy))
        let along = (thigh * thigh - shin * shin + length * length) / (2 * length)
        let bend = sqrt(max(0, thigh * thigh - along * along))
        return CGPoint(x: hip.x + (dx * along + dy * bend) / length,
                       y: hip.y + (dy * along - dx * bend) / length)
    }
}

struct MeterVehicle: View {
    let tier: SpeedScale.Tier
    let speed: Double
    let scale: Double
    let color: Color
    let light: Bool
    let effects: OrbEffects
    var paused = false
    @State private var motion = VehicleMotion()
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if let library = VehicleArtwork.shared, let model = library.models[tier.artKey] {
            let velocity = effects == .off ? 0 : VehicleMotion.speed(
                tier: tier, rate: speed, scale: scale, range: model.motion.speed)
            TimelineView(.animation(minimumInterval: effects == .soft ? 1 / 24 : 1 / 40,
                                    paused: paused || velocity == 0)) { timeline in
                let time = timeline.date.timeIntervalSinceReferenceDate
                let frame = VehicleFrame(library: library, model: model, tier: tier, color: color,
                                         light: light, contrast: contrast == .increased, effects: effects,
                                         time: velocity > 0 ? time : 0, velocity: velocity,
                                         distance: velocity > 0 ? motion.distance(at: time) : model.motion.rest)
                Canvas { context, size in
                    let unit = min(size.width, size.height) * library.fraction / 100
                    context.translateBy(x: size.width / 2, y: size.height / 2)
                    context.scaleBy(x: unit, y: unit)
                    context.translateBy(x: -50, y: -50)
                    frame.draw(context)
                }
                .shadow(color: color.opacity(velocity == 0 || light ? 0 : effects == .full ? 0.55 : 0.34), radius: 2.5)
            }
            .onChange(of: velocity, initial: true) {
                motion.setSpeed(velocity, at: Date.timeIntervalSinceReferenceDate, rest: model.motion.rest)
            }
            .accessibilityHidden(true)
        }
    }
}

private struct VehicleFrame {
    let library: VehicleArtwork
    let model: VehicleArtwork.Model
    let tier: SpeedScale.Tier
    let color: Color
    let light: Bool
    let contrast: Bool
    let effects: OrbEffects
    let time, velocity, distance: Double
    private var moving: Bool { velocity > 0 }
    private var accent: Color { light ? Color(red: 0.77, green: 0.32, blue: 0.015) : Color(red: 1, green: 0.96, blue: 0.78) }
    private var rich: Bool { moving && (effects == .vivid || effects == .full) }
    private var width: Double { contrast ? 2.3 : 1.9 }

    private func line(_ c: inout GraphicsContext, _ points: [CGPoint], _ weight: Double, _ alpha: Double = 1,
                      ink: Color? = nil) {
        var path = Path()
        path.addLines(points)
        c.stroke(path, with: .color((ink ?? color).opacity(alpha)),
                 style: StrokeStyle(lineWidth: weight, lineCap: .round, lineJoin: .round))
    }

    private func dot(_ c: inout GraphicsContext, _ p: CGPoint, radius: CGFloat, opacity: Double) {
        let rect = CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2)
        c.fill(Path(ellipseIn: rect), with: .color(accent.opacity(opacity)))
    }

    func draw(_ context: GraphicsContext) {
        var background = context
        scenery(&background)
        var body = context
        if moving {
            if let lift = model.motion.float {
                let angle = time * (tier == .rocket ? 3.45 : 2.01)
                body.translateBy(x: 50, y: 50 + lift * sin(angle))
                if tier != .rocket { body.rotate(by: .degrees(1.2 * lift * cos(angle))) }
                body.translateBy(x: -50, y: -50)
            } else if let gap = model.motion.hover {
                body.translateBy(x: 0, y: -gap * (1 + 0.6 * sin(time * 4.4)))
            }
            emissions(body)
        }
        let bounce = moving ? (model.motion.bob ?? 0) * (0.65 * sin(13 * time) + 0.35 * sin(25 * time)) : 0
        var sprung = body
        sprung.translateBy(x: 0, y: bounce)
        var rider = body
        switch model.rig {
        case .walk(let rig):
            walk(rig, in: &body)
        case .pedal(let rig):
            let angle = distance / rig.crank.radius
            let lift = moving ? cos(2 * angle) * rig.bob : 0
            rider.translateBy(x: 0, y: lift)
            pedal(rig, in: &body, angle: angle + .pi, lift: lift, far: true)
        case nil: break
        }
        for part in model.parts {
            guard let style = library.styles[part.role] else { continue }
            let layer = part.role == "rider" ? rider : (part.sprung ?? style.sprung ? sprung : body)
            drawPart(part, style: style, in: layer)
        }
        if case .pedal(let rig) = model.rig {
            let angle = distance / rig.crank.radius
            pedal(rig, in: &body, angle: angle, lift: moving ? cos(2 * angle) * rig.bob : 0, far: false)
        }
        if tier == .sportsCar {
            // Rear spoiler, sill and side vent distinguish the coupe at a 106 pt dial size.
            line(&sprung, [.init(x: 11, y: 40), .init(x: 10, y: 34), .init(x: 6, y: 33),
                           .init(x: 20, y: 33)], 1.9)
            line(&sprung, [.init(x: 39, y: 52), .init(x: 52, y: 52), .init(x: 61, y: 49)], 1.45)
            line(&sprung, [.init(x: 40, y: 49), .init(x: 45, y: 46)], 1.4, 0.95, ink: accent)
        }
    }

    private func drawPart(_ part: VehicleArtwork.Part, style: VehicleArtwork.Style, in context: GraphicsContext) {
        var c = context
        let role = part.role
        let ink = part.id == "taillight" ? Color(red: 1, green: 0.32, blue: 0.23) : style.color == "hot" ? accent : color
        var alpha = contrast ? max(0.9, style.opacity) : style.opacity
        if let spin = part.spin {
            c.translateBy(x: spin.pivot.x, y: spin.pivot.y)
            c.rotate(by: .radians((distance / spin.radius).truncatingRemainder(dividingBy: 2 * .pi)))
            c.translateBy(x: -spin.pivot.x, y: -spin.pivot.y)
            if role == "spoke" && moving {
                // Limit strobing when individual spokes would alias at the render rate.
                let frequency = velocity * spin.symmetry / (2 * .pi * spin.radius)
                let limit = effects == .soft ? 9.5 : 14.0
                let blur = min(1, max(0, (frequency - limit + 3) / 3))
                alpha *= 1 - blur
                if blur > 0 {
                    var arcs = Path()
                    for i in 0..<2 {
                        let start = 0.5 * distance / spin.radius + .pi * Double(i)
                        arcs.move(to: CGPoint(x: spin.pivot.x + spin.radius * 0.52 * cos(start),
                                              y: spin.pivot.y + spin.radius * 0.52 * sin(start)))
                        arcs.addArc(center: spin.pivot, radius: spin.radius * 0.52, startAngle: .radians(start),
                                    endAngle: .radians(start + 2.1), clockwise: false)
                    }
                    context.stroke(arcs, with: .color(color.opacity(0.77 * blur)), lineWidth: 1.2)
                }
            }
        }
        if let nozzle = part.nozzle, moving {
            let angle = atan2(nozzle.dir.y, nozzle.dir.x)
            c.translateBy(x: nozzle.at.x, y: nozzle.at.y)
            c.rotate(by: .radians(angle))
            c.scaleBy(x: 1.1 + 0.17 * sin(35 * time) + 0.09 * sin(61 * time), y: 1 + 0.1 * cos(23 * time))
            c.rotate(by: .radians(-angle))
            c.translateBy(x: -nozzle.at.x, y: -nozzle.at.y)
        }
        if let fill = style.fill {
            c.fill(part.path, with: .color((fill == "hot" ? accent : color).opacity(style.fillOpacity ?? 1)))
        } else if role == "window" || role == "body" {
            c.fill(part.path, with: .color(color.opacity(role == "window" ? 0.2 : 0.075)))
        }
        if role == "light" && rich {
            c.stroke(part.path, with: .color(ink.opacity(0.2)), style: StrokeStyle(lineWidth: 4.8, lineCap: .round))
        }
        if style.weight > 0 && alpha > 0 {
            c.stroke(part.path, with: .color(ink.opacity(alpha)),
                     style: StrokeStyle(lineWidth: width * style.weight, lineCap: .round, lineJoin: .round))
        }
    }

    private func walk(_ rig: VehicleArtwork.Walk, in c: inout GraphicsContext) {
        let cycle = (distance / rig.cycle).truncatingRemainder(dividingBy: 1)
        let floor = (model.groundY ?? 79) - 0.6
        let hip = CGPoint(x: rig.hip.x, y: tier == .idle ? floor - 0.97 * (rig.thigh + rig.shin)
            : rig.hip.y - rig.bob * cos(4 * .pi * (cycle - rig.stance / 2)))
        let shoulder = CGPoint(x: hip.x + rig.torso.x, y: hip.y + rig.torso.y)
        let head = CGPoint(x: shoulder.x + rig.head[0], y: shoulder.y + rig.head[1])
        let r = rig.head[2]
        line(&c, [hip, shoulder], width)
        c.stroke(Path(ellipseIn: CGRect(x: head.x-r, y: head.y-r, width: r*2, height: r*2)),
                 with: .color(color), lineWidth: width)
        for far in [true, false] {
            let p = (cycle + (far ? 0.5 : 0)).truncatingRemainder(dividingBy: 1)
            let a = rig.cycle * rig.stance / 2
            let swing = max(0, (p - rig.stance) / (1 - rig.stance))
            let run = p < rig.stance ? a - p * rig.cycle : a * (2 * swing * swing * (3 - 2 * swing) - 1)
            let ankle = CGPoint(x: hip.x + (tier == .idle ? (far ? -1.6 : 1.6) : run),
                                y: floor - (tier == .idle ? 0 : rig.lift * sin(.pi * swing)))
            let knee = VehicleMotion.knee(hip: hip, foot: ankle, thigh: rig.thigh, shin: rig.shin)
            let alpha = far ? 0.45 : 1.0
            line(&c, [hip, knee, ankle, .init(x: ankle.x + rig.foot, y: ankle.y)], width, alpha)
            let angle = (tier == .idle ? (far ? 4 : -4) : -rig.armSwing * cos(2 * .pi * p)) * .pi / 180
            let bend = angle + rig.elbow * (tier == .idle ? 0.5 : 1) * .pi / 180
            let elbow = CGPoint(x: shoulder.x + rig.upperArm * sin(angle), y: shoulder.y + rig.upperArm * cos(angle))
            let wrist = CGPoint(x: elbow.x + rig.forearm * sin(bend), y: elbow.y + rig.forearm * cos(bend))
            line(&c, [shoulder, elbow, wrist], width, alpha)
        }
    }

    private func pedal(_ rig: VehicleArtwork.Rider, in c: inout GraphicsContext, angle: Double, lift: Double, far: Bool) {
        let hip = CGPoint(x: rig.hip.x, y: rig.hip.y + lift)
        let pedal = CGPoint(x: rig.crank.pivot.x - rig.crank.length * sin(angle),
                            y: rig.crank.pivot.y + rig.crank.length * cos(angle))
        let knee = VehicleMotion.knee(hip: hip, foot: pedal, thigh: rig.thigh, shin: rig.shin)
        let alpha = far ? 0.48 : 1.0
        line(&c, [hip, knee, pedal], width, alpha)
        line(&c, [.init(x: pedal.x - rig.pedal/2, y: pedal.y), .init(x: pedal.x + rig.pedal/2, y: pedal.y)],
             width * 0.83, alpha)
    }

    private func scenery(_ c: inout GraphicsContext) {
        let ground = model.groundY ?? 70
        let alpha = contrast ? 0.54 : 0.32
        switch model.scenery {
        case .road, .rail, .guideway:
            let rail = model.scenery == .rail
            let road = model.scenery == .road
            let spacing = road ? 12.0 : rail ? 9.0 : 38.0
            let offset = distance.truncatingRemainder(dividingBy: spacing)
            if !road {
                line(&c, [.init(x: 0, y: ground), .init(x: 100, y: ground)], 1.2, alpha)
                line(&c, [.init(x: 0, y: ground+3), .init(x: 100, y: ground+3)], 0.9, alpha * 0.7)
            }
            for x in stride(from: -offset, through: 100.0, by: spacing) {
                if road {
                    line(&c, [.init(x: x, y: ground), .init(x: x+7, y: ground)], 1.1, alpha)
                } else if rail {
                    line(&c, [.init(x: x, y: ground), .init(x: x-2, y: ground+3)], 1.3, alpha)
                } else {
                    line(&c, [.init(x: x-4, y: ground+3), .init(x: x, y: ground+6),
                              .init(x: x, y: ground+14)], 1.9, alpha)
                }
            }
            if moving && model.scenery == .guideway {
                let x = 84 - (0.5 * distance).truncatingRemainder(dividingBy: 100)
                line(&c, [.init(x: x, y: ground-3.8), .init(x: x+13, y: ground-3.8)], 1.8, 0.8, ink: accent)
            }
        case .sky:
            for (index, cloud) in library.clouds.enumerated() {
                let x = 100 - (distance * (index == 0 ? 0.11 : 0.05) + 35 + Double(index)*44)
                    .truncatingRemainder(dividingBy: 120)
                var air = c
                air.translateBy(x: x, y: index == 0 ? 73 : 28)
                air.stroke(cloud, with: .color(color.opacity(alpha)), lineWidth: 1)
            }
        case .stratosphere:
            var horizon = Path()
            horizon.addArc(center: .init(x: 50, y: 178), radius: 108, startAngle: .degrees(-120),
                           endAngle: .degrees(-60), clockwise: false)
            c.stroke(horizon, with: .color(color.opacity(alpha)), lineWidth: 1.1)
        case .space:
            for i in 0..<18 {
                let f = Double(i)
                let x = 100 - (f * 39.1 + distance * 0.06).truncatingRemainder(dividingBy: 100)
                let y = (f * 17.63 + distance * 0.067).truncatingRemainder(dividingBy: 100)
                dot(&c, .init(x: x, y: y), radius: 0.75 + 0.25 * cos(f), opacity: 0.74)
            }
        }
        if moving && tier != .rocket {
            // Keep passing scenery away from the silhouette.
            for i in 0..<(rich ? 7 : 3) {
                let x = 112 - (Double(i) * 34.1 + distance * 0.52).truncatingRemainder(dividingBy: 120)
                let y = i.isMultiple(of: 2) ? 21.0 + Double(i) : 73.0 + Double(i)
                line(&c, [.init(x: x-9, y: y), .init(x: x, y: y)], 0.85, 0.28)
            }
        }
    }

    private func emissions(_ context: GraphicsContext) {
        for emitter in model.emitters {
            var c = context
            c.translateBy(x: emitter.at.x, y: emitter.at.y)
            switch emitter.type {
            case "trail":
                for (i, y) in (emitter.lanes ?? []).enumerated() {
                    let length = (emitter.length ?? 8) * (0.78 + 0.2 * cos(time * 15 + Double(i)*3))
                    line(&c, [.init(x: -length, y: y), .init(x: -1, y: y)], 0.9, 0.48)
                }
            case "contrail":
                var trail = Path()
                trail.move(to: .zero)
                let length = emitter.weak == true ? 20.0 : 46.0
                for i in 1...16 {
                    let t = Double(i)/16
                    trail.addLine(to: CGPoint(x: -length*t, y: sin(t * 7 + time * 5) * t * 1.2))
                }
                c.stroke(trail, with: .linearGradient(Gradient(colors: [color.opacity(0.68), .clear]),
                         startPoint: .zero, endPoint: .init(x: -length, y: 0)), lineWidth: emitter.weak == true ? 0.8 : 1.2)
            case "arc" where rich:
                var arc = Path()
                let angle = time * 8
                arc.addArc(center: .zero, radius: 7, startAngle: .radians(angle), endAngle: .radians(angle+2), clockwise: false)
                c.stroke(arc, with: .color(accent), lineWidth: 1.3)
            case "dust", "sparks", "plume", "exhaust", "afterburner":
                guard rich else { continue }
                let hot = emitter.type == "sparks" || emitter.type == "plume" || emitter.type == "afterburner"
                c.rotate(by: .radians(atan2(emitter.dir.y, emitter.dir.x)))
                for i in 0..<(effects == .full ? 9 : 5) {
                    let seed = Double(i) * 0.618
                    let age = (time * 2.5 + seed).truncatingRemainder(dividingBy: 1)
                    let x = age * (hot ? 34 : 15)
                    let y = age * sin(seed * 19) * (hot ? 6 : 3)
                    line(&c, [.init(x: x, y: y), .init(x: x + (hot ? 3 : 1), y: y)],
                         0.95, (hot ? 0.84 : 0.49) * (1-age), ink: hot ? accent : color)
                }
            default: break
            }
        }
    }
}
