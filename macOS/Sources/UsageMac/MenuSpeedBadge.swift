import AppKit

struct MenuSpeedBadge: Equatable {
    let value: String
    let steps: Int
    let showsValue: Bool

    init(speed: Double?, scale: Double, showsValue: Bool, estimated: Bool = false) {
        let rate = max(0, speed ?? 0)
        self.showsValue = showsValue
        value = showsValue ? speed.map { MeterPalette.liveSpeed($0, estimated: estimated) } ?? "—" : ""
        steps = showsValue ? Int((MeterPalette.heat(rate, scale: scale) * 32).rounded()) : 13
    }

    var label: String { showsValue ? "Usage · " + value + " tok/s" : "Usage" }

    // macOS supplies its own margins around a status item. Only reserve
    // a minimum click target in icon-only mode.
    static let diameter: CGFloat = 12
    static let lineWidth: CGFloat = 1.75
    static let iconGap: CGFloat = 2
    static let unitGap: CGFloat = 1
    private var inset: CGFloat { showsValue ? 0 : 2 }
    private static let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    private static let unitFont = NSFont.systemFont(ofSize: 9.5, weight: .medium)
    private static let unit = "tok/s"

    private static func measure(_ text: String, font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    private var valueWidth: CGFloat { Self.measure(value, font: Self.numberFont) }
    var size: NSSize {
        let base = inset * 2 + Self.diameter
        let text = Self.iconGap + valueWidth + Self.unitGap + Self.measure(Self.unit, font: Self.unitFont)
        return NSSize(width: base + (showsValue ? text : 0), height: 18)
    }

    /// Resolve ink in the drawing context of each display's menu bar. An
    /// ordinary template image would discard the colour of the active arc.
    @MainActor func image() -> NSImage {
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let icon = NSImage(size: size, flipped: false) { rect in
            let match = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .vibrantDark, .aqua, .vibrantLight])
            let dark = match == .darkAqua || match == .vibrantDark
            draw(in: rect, dark: dark, highContrast: contrast)
            return true
        }
        icon.isTemplate = false
        icon.accessibilityDescription = label
        return icon
    }

    private func draw(in rect: CGRect, dark: Bool, highContrast: Bool) {
        let primary = dark ? NSColor.white : NSColor.black.withAlphaComponent(0.87)
        let secondary = primary.withAlphaComponent(highContrast ? 0.78 : 0.57)
        let baseline = rect.height - (rect.midY + Self.numberFont.capHeight / 2 - 0.5).rounded()
        let center = NSPoint(x: inset + Self.diameter / 2,
                             y: ((showsValue ? baseline + Self.numberFont.capHeight / 2 : rect.midY) * 2).rounded() / 2)
        func stroke(_ amount: Double, _ ink: NSColor) {
            let arc = NSBezierPath()
            arc.appendArc(withCenter: center, radius: (Self.diameter - Self.lineWidth) / 2,
                          startAngle: 225, endAngle: 225 - 270 * amount, clockwise: true)
            arc.lineWidth = Self.lineWidth
            arc.lineCapStyle = .round
            ink.setStroke()
            arc.stroke()
        }
        stroke(1, primary.withAlphaComponent(highContrast ? 0.4 : 0.25))
        if steps > 0 {
            let f = Double(steps) / 32
            let mint = NSColor(srgbRed: 0.18, green: 0.83, blue: 0.75, alpha: 1)
            let ink = NSColor(dark ? MeterPalette.spectrum(f) : MeterPalette.daySpectrum(f, text: highContrast))
            stroke(f, dark && f < 0.16 ? mint : ink)
        }
        guard showsValue else { return }
        func text(_ string: String, _ x: CGFloat, _ font: NSFont, _ color: NSColor) {
            let attr = NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color])
            let y = baseline - attr.size().height + font.ascender
            attr.draw(at: NSPoint(x: x, y: y.rounded()))
        }
        let x = inset + Self.diameter + Self.iconGap
        text(value, x, Self.numberFont, steps == 0 ? secondary : primary)
        text(Self.unit, x + valueWidth + Self.unitGap, Self.unitFont, secondary)
    }
}
