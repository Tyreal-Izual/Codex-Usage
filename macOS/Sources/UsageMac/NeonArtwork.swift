import SwiftUI

struct NeonInk: Equatable {
    let light: Bool
    let contrast: Bool
    let heat: Double
    var primary: Color { light ? Color(red: 0.06, green: 0.08, blue: 0.16) : Color(red: 0.95, green: 0.97, blue: 1) }
    var secondary: Color { primary.opacity(contrast ? 0.96 : 0.72) }
    var dim: Color { primary.opacity(contrast ? 0.85 : 0.50) }
    var track: Color { primary.opacity(contrast ? 0.21 : 0.105) }
    var gold: Color { light ? Color(red: 0.6, green: 0.33, blue: 0.01) : Color(red: 1, green: 0.84, blue: 0.39) }
    var accent: Color { ramp(max(0.06, heat)) }
    var score: Color { light ? Color(red: 0.15, green: 0.25, blue: 0.48) : Color(red: 0.81, green: 0.90, blue: 1) }
    func ramp(_ value: Double) -> Color {
        light ? MeterPalette.daySpectrum(value, text: true) : MeterPalette.spectrum(value)
    }
}


/// A sample changes the target velocity, never the position. Integrate the
/// short velocity ramp so even a second update mid-ramp is continuous.
struct NeonClock {
    private var anchor = 0.0, base = 0.0, start = 0.0, target = 0.0
    private let ramp = 0.36

    func turns(_ time: Double) -> Double {
        let dt = max(0, time - anchor)
        let t = min(dt, ramp)
        return base + target * dt + (start - target) * t * (1 - t / (2 * ramp))
    }

    mutating func set(_ speed: Double, time: Double) {
        base = turns(time).truncatingRemainder(dividingBy: 1)
        let fraction = min(1, max(0, (time - anchor) / ramp))
        start = speed == 0 ? 0 : start + (target - start) * fraction
        target = speed
        anchor = time
    }
}

/// Arc length, including the bends, keeps the lights moving at the same
/// speed along all four edges. Negative turns wrap the tail past the seam.
struct NeonTrack {
    let rect: CGRect
    let radius: CGFloat = 21
    var edge: Path { Path(roundedRect: rect, cornerRadius: radius, style: .circular) }

    func point(_ turn: Double) -> CGPoint {
        let leg = (turn - floor(turn)) * 4
        let straight = rect.width - 2 * radius
        let distance = (leg - floor(leg)) * (straight + radius * .pi / 2)
        let angle = max(0, distance - straight) / radius
        let x = radius + min(distance, straight) + radius * sin(angle)
        let y = radius * (1 - cos(angle))
        switch Int(leg) % 4 {
        case 0: return CGPoint(x: rect.minX + x, y: rect.minY + y)
        case 1: return CGPoint(x: rect.maxX - y, y: rect.minY + x)
        case 2: return CGPoint(x: rect.maxX - x, y: rect.maxY - y)
        default: return CGPoint(x: rect.minX + y, y: rect.maxY - x)
        }
    }
}

/// The grid and blurred rim only change with the reading or appearance.
private struct NeonDeck: View, Equatable {
    let ink: NeonInk
    let lit: Bool
    let margin: CGFloat

    var body: some View {
        Canvas { c, size in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: margin, dy: margin)
            let edge = NeonTrack(rect: rect).edge
            let deck = ink.light ? Color(red: 0.952, green: 0.967, blue: 1) : Color(red: 0.025, green: 0.035, blue: 0.074)
            let tint = ink.accent
            c.fill(edge, with: .color(deck))
            if !ink.contrast {
                var inside = c
                inside.clip(to: edge)
                inside.fill(edge, with: .radialGradient(Gradient(colors: [tint.opacity(0.055 + ink.heat * (ink.light ? 0.12 : 0.24)), tint.opacity(0)]),
                    center: CGPoint(x: rect.maxX - rect.width * 0.14, y: rect.minY),
                    startRadius: 0, endRadius: rect.width * 0.62))
                var grid = Path()
                for p in stride(from: 0.0, to: rect.width, by: 22.0) {
                    grid.move(to: .init(x: rect.minX + p, y: rect.minY))
                    grid.addLine(to: .init(x: rect.minX + p, y: rect.maxY))
                    grid.move(to: .init(x: rect.minX, y: rect.minY + p))
                    grid.addLine(to: .init(x: rect.maxX, y: rect.minY + p))
                }
                inside.stroke(grid, with: .color(ink.score.opacity(0.06)), lineWidth: 0.65)
                if lit {
                    var halo = c
                    halo.addFilter(.blur(radius: 6))
                    halo.stroke(edge, with: .color(tint.opacity((ink.light ? 0.12 : 0.23) + ink.heat * (ink.light ? 0.15 : 0.38))), lineWidth: 5)
                }
            }
            c.stroke(edge, with: .color(tint.opacity(ink.contrast ? 1 : 0.45 + ink.heat * 0.35)), lineWidth: 1.5)
        }
    }
}

struct NeonArtwork: View {
    let ink: NeonInk
    let effects: OrbEffects
    let active: Bool
    let burst: TimeInterval
    let leader: TimeInterval
    let record: TimeInterval
    let margin: CGFloat
    var paused = false
    @State private var clock = NeonClock()
    @State private var boost = false

    private var moving: Bool { active && effects != .off && !ink.contrast }
    private var velocity: Double { moving ? (boost ? 1.65 : 1) / (7 - 5.4 * ink.heat) : 0 }
    private var fps: Double { effects == .soft ? 20 : effects == .full || ink.heat > 0.68 ? 60 : 30 }

    var body: some View {
        ZStack {
            NeonDeck(ink: ink, lit: effects != .off, margin: margin).equatable()
            if moving {
                TimelineView(.animation(minimumInterval: 1 / fps, paused: paused)) { timeline in
                    let time = timeline.date.timeIntervalSinceReferenceDate
                    Canvas { c, size in
                        let rect = CGRect(origin: .zero, size: size).insetBy(dx: margin, dy: margin)
                        paint(&c, track: NeonTrack(rect: rect), time: time)
                    }
                }
            }
        }
        .onChange(of: velocity, initial: true) { clock.set(velocity, time: Date.timeIntervalSinceReferenceDate) }
        .task(id: leader) {
            boost = moving && effects.hasLightning && leader > 0
            guard boost else { return }
            do { try await Task.sleep(for: .milliseconds(1550)) } catch { return }
            boost = false
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func paint(_ c: inout GraphicsContext, track: NeonTrack, time: Double) {
        let turn = clock.turns(time)
        let edge = track.edge
        let rect = track.rect
        let win = effects.hasLightning && (0..<1.8).contains(time - leader)
        let tube = win ? ink.gold : ink.accent
        let pulse = 0.16 + 0.12 * sin(turn * .pi * 4)
        let highlight = win ? min(1, (1.8 - (time - leader)) * 2) : pulse
        c.stroke(edge, with: .color(tube.opacity(highlight)), lineWidth: 1.65)
        // Additional lights fade in at fixed offsets. A change in the
        // number of lights never relocates the ones already on the track.
        comet(&c, track, turn, tube)
        guard effects.hasLightning else { return }
        for (offset, threshold) in [(0.5, 0.12), (0.25, 0.36), (0.75, 0.60)] where ink.heat > threshold {
            var satellite = c
            satellite.opacity = min(1, (ink.heat - threshold) / 0.12)
            comet(&satellite, track, turn + offset, tube)
        }
        var inside = c
        inside.clip(to: edge)
        if ink.heat > 0.2 { starfield(&inside, rect, turn) }
        let origin = CGPoint(x: rect.minX + rect.width * 0.25, y: rect.minY + rect.height * 0.15)
        let pass = leader >= burst && win
        let start = pass ? CGPoint(x: rect.minX + 30, y: rect.minY + rect.height * 0.43) : origin
        let age = time - max(burst, leader)
        if (0..<0.57).contains(age) { flash(&inside, start, age / 0.57, tube, pass) }
        let wave = time - max(record, leader)
        if (0..<1.05).contains(wave) {
            let p = wave / 1.05
            let r = rect.width * (0.04 + p * (2 - p) * 0.96)
            let center = leader >= record ? CGPoint(x: rect.minX + 30, y: rect.minY + rect.height * 0.43) : origin
            let ring = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
            inside.stroke(ring, with: .color(ink.gold.opacity((1 - p) * 0.34)), lineWidth: 1.3)
        }
    }

    private func starfield(_ c: inout GraphicsContext, _ rect: CGRect, _ turn: Double) {
        let n = Int((18 + 68 * ink.heat) * (effects == .full ? 1.45 : 1))
        let origin = CGPoint(x: rect.midX, y: rect.minY + rect.height * 0.31)
        let radius = rect.width * 0.86
        let tint = ink.accent
        for i in 0..<n {
            let f = Double(i)
            let angle = 2.399963 * f
            let phase = turn * 3 + f * 0.317
            let p = phase - floor(phase)
            let dist = radius * pow(p, 2.4)
            let dx = cos(angle), dy = sin(angle)
            func point(_ d: Double) -> CGPoint { CGPoint(x: origin.x + dx * d, y: origin.y + dy * d) }
            var star = Path()
            star.move(to: point(dist))
            star.addLine(to: point(dist * (1 + 0.26 * ink.heat) + 1.8))
            c.stroke(star, with: .color(tint.opacity((ink.light ? 0.09 : 0.15) * p)), lineWidth: 0.8)
        }
    }

    private func comet(_ c: inout GraphicsContext, _ track: NeonTrack, _ turn: Double, _ tint: Color) {
        let length = 0.042 + 0.054 * ink.heat
        let start = track.point(turn - length)
        let tip = track.point(turn)
        var tail = Path()
        tail.move(to: start)
        for i in 1...24 { tail.addLine(to: track.point(turn - length * (1 - Double(i) / 24))) }
        let gradient = Gradient(colors: [tint.opacity(0), tint.opacity(0.64), tint, .white])
        c.stroke(tail, with: .linearGradient(gradient, startPoint: start, endPoint: tip),
                 style: StrokeStyle(lineWidth: 2.45, lineCap: .round))
        let bloom = Path(ellipseIn: CGRect(x: tip.x - 13, y: tip.y - 13, width: 26, height: 26))
        c.fill(bloom, with: .radialGradient(Gradient(colors: [.white, tint.opacity(ink.light ? 0.42 : 0.65), tint.opacity(0)]),
                                          center: tip, startRadius: 0, endRadius: 13))
        c.fill(Path(ellipseIn: CGRect(x: tip.x - 2, y: tip.y - 2, width: 4, height: 4)), with: .color(.white))
    }

    private func flash(_ c: inout GraphicsContext, _ o: CGPoint, _ p: Double, _ color: Color, _ leader: Bool) {
        var bolt = Path()
        for i in 0...14 {
            let v = Double(i)
            let jitter = sin(v * 85 + floor(p*10)*19) * 8
            let pt = leader ? CGPoint(x:o.x+cos(v)*11+jitter, y:o.y-62+v*11)
                            : CGPoint(x:o.x-72+v*11, y:o.y+sin(v)*10+jitter)
            if i == 0 { bolt.move(to:pt) } else { bolt.addLine(to:pt) }
        }
        let flash = max(0,1-2*p)
        c.stroke(bolt,with:.color(color.opacity(flash*0.36)),lineWidth:5)
        c.stroke(bolt,with:.color(.white.opacity(flash)),lineWidth:1.2)
        var sparks = Path()
        for i in 0..<(leader ? 58 : 25) {
            let f = Double(i)
            let angle = 2.399963*f
            let d = (18 + 2.2 * f) * sqrt(p)
            let a = CGPoint(x:o.x + cos(angle)*d,y:o.y + sin(angle)*d - p*26 + p*p*16)
            sparks.move(to:a)
            sparks.addLine(to:.init(x:a.x+2*cos(angle),y:a.y+2*sin(angle)))
        }
        c.stroke(sparks,with:.color(color.opacity(1-p)),lineWidth:1.2)
    }
}
