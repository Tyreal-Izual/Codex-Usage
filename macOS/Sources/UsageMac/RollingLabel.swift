import SwiftUI

/// Timing for one wheel. Ascending values enter from below. The cylindrical
/// projection compresses the glyph vertically as it turns away from the viewer.
struct WheelRoll: Equatable {
    let previous: String
    let rising: Bool
    let start: Double
    let duration: Double

    func progress(at time: Double, column: Int) -> Double {
        let delay = Double(min(4, column)) * 0.012
        let t = min(1, max(0, (time - start - delay) / duration))
        return 1 - pow(1 - t, 3) * (1 + 2 * t)
    }

    func position(_ progress: Double, incoming: Bool) -> (offset: Double, scale: Double, alpha: Double) {
        let travel = incoming ? progress - 1 : progress
        let angle = travel * .pi / 2
        let facing = max(0, cos(angle))
        return ((rising ? -1 : 1) * sin(angle) * 0.56, 0.27 + 0.73 * facing, pow(facing, 1.3))
    }
}

/// Each changed digit travels in its own masked cell. A title or a change of
/// unit/count rolls as one line so the new value always lands on the centre.
struct RollingLabel: View {
    let text: String
    let value: Double
    let size: CGFloat
    var weight: Font.Weight = .bold
    var color: Color = .white
    var digits = true
    var animated = true
    var align: Alignment = .center
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var roll: WheelRoll?

    private struct Reading: Equatable {
        let text: String
        let value: Double
    }

    var body: some View {
        let reading = Reading(text: text, value: value)
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: roll == nil)) { timeline in
            Canvas { context, bounds in
                draw(context: context, bounds: bounds, time: timeline.date.timeIntervalSinceReferenceDate)
            }
        }
        .frame(height: size * (digits ? 1.04 : 1.18))
        .clipped()
        .mask {
            LinearGradient(stops: [
                .init(color: .clear, location: 0), .init(color: .white, location: 0.14),
                .init(color: .white, location: 0.86), .init(color: .clear, location: 1)
            ], startPoint: .top, endPoint: .bottom)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text)
        .onChange(of: reading) { old, new in
            guard old.text != new.text else { return }
            guard animated, !reduceMotion, !old.text.isEmpty, !new.text.isEmpty else {
                roll = nil
                return
            }
            roll = WheelRoll(previous: old.text, rising: new.value >= old.value,
                             start: Date.timeIntervalSinceReferenceDate, duration: digits ? 0.30 : 0.35)
        }
        .task(id: roll?.start) {
            guard let roll else { return }
            do { try await Task.sleep(for: .seconds(roll.duration + 0.065)) } catch { return }
            if self.roll == roll { self.roll = nil }
        }
        .onDisappear { roll = nil }
    }

    private func draw(context: GraphicsContext, bounds: CGSize, time: TimeInterval) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        func resolve(_ s: String) -> GraphicsContext.ResolvedText {
            let font = Font.system(size: size, weight: weight)
            return context.resolve(Text(verbatim: s).font(digits ? font.monospacedDigit() : font).foregroundStyle(color))
        }
        func width(_ glyph: GraphicsContext.ResolvedText) -> CGFloat {
            glyph.measure(in: CGSize(width: 2048, height: 256)).width
        }
        func line(_ s: String, _ animation: WheelRoll? = nil, incoming: Bool = true) {
            let glyph = resolve(s)
            let w = width(glyph)
            let fit = min(1, bounds.width / max(1, w))
            let x = align == .leading ? w*fit/2 : align == .trailing ? bounds.width-w*fit/2 : bounds.width/2
            var ctx = context
            ctx.translateBy(x: x, y: bounds.height/2)
            if let animation {
                let t = animation.progress(at: time, column: 0)
                let p = animation.position(t, incoming: incoming)
                ctx.translateBy(x: 0, y: size * p.offset)
                ctx.scaleBy(x: 1, y: p.scale)
                ctx.opacity = p.alpha
            }
            ctx.scaleBy(x: fit, y: fit)
            ctx.draw(glyph, at: .zero)
        }
        guard let roll, animated, !reduceMotion, time - roll.start < roll.duration + 0.05 else {
            line(text)
            return
        }
        let old = Array(roll.previous), new = Array(text)
        guard digits, old.count == new.count,
              zip(old, new).allSatisfy({ $0 == $1 || ($0.isNumber && $1.isNumber) }) else {
            line(roll.previous, roll, incoming: false)
            line(text, roll)
            return
        }
        let glyphs = new.map { resolve(String($0)) }
        let widths = glyphs.map(width)
        let w = widths.reduce(0, +)
        let fit = min(1, bounds.width / max(1, w))
        var left: CGFloat = align == .leading ? 0 : (bounds.width - w * fit) / (align == .trailing ? 1 : 2)
        for i in new.indices {
            let slot = widths[i] * fit
            var cell = context
            cell.clip(to: Path(CGRect(x: left - 0.35, y: 0, width: slot + 0.7, height: bounds.height)))
            cell.translateBy(x: left + slot / 2, y: bounds.height / 2)
            cell.scaleBy(x: fit, y: fit)
            left += slot
            if old[i] == new[i] {
                cell.draw(glyphs[i], at: .zero)
                continue
            }
            let t = roll.progress(at: time, column: new.count - i - 1)
            for incoming in [false, true] {
                let p = roll.position(t, incoming: incoming)
                var face = cell
                face.opacity = p.alpha
                face.translateBy(x: 0, y: p.offset * size)
                face.scaleBy(x: 1, y: p.scale)
                face.draw(incoming ? glyphs[i] : resolve(String(old[i])), at: .zero)
            }
        }
    }
}
