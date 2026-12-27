import SwiftUI

/// Resolve the number and unit together, including the current rolling digit width.
struct NeonSpeedBounds: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct NeonVehiclePlacement: Equatable {
    let backdrop: Bool
    let center: CGPoint
    let side: CGFloat

    init(area: CGSize, readout: CGRect) {
        let gap = max(0, area.width - readout.maxX)
        // Keep a legible silhouette. The dial artwork uses only the inner 72% of its canvas.
        backdrop = gap < 0.74 * area.height
        if backdrop {
            // Leave the nose visible above the unit and keep the status line clear.
            center = CGPoint(x: area.width - area.height * 0.60, y: area.height * 0.36)
            side = area.height * 1.76
        } else {
            center = CGPoint(x: area.width - gap / 2, y: readout.midY)
            side = min(gap, area.height) * 1.22
        }
    }
}

struct NeonVehicle: View {
    let tier: SpeedScale.Tier
    let speed: Double
    let scale: Double
    let ink: NeonInk
    let motion: OrbEffects
    let placement: NeonVehiclePlacement
    var paused = false

    private var opacity: Double {
        if placement.backdrop { return ink.contrast ? 0.08 : ink.light ? 0.16 : 0.23 }
        return tier == .idle ? 0.5 : 1
    }

    var body: some View {
        ZStack {
            MeterVehicle(tier: tier, speed: speed, scale: scale, color: ink.accent,
                         light: ink.light, effects: motion, paused: paused)
                .id(tier)
                .transition(.asymmetric(insertion: .offset(x: -7).combined(with: .opacity),
                                         removal: .offset(x: 7).combined(with: .opacity)))
        }
        .animation(paused || motion == .off ? nil : .easeInOut(duration: 0.2), value: tier)
        .frame(width: placement.side, height: placement.side)
        .opacity(opacity)
        .position(placement.center)
        .animation(paused || motion == .off ? nil : .easeInOut(duration: 0.24), value: placement)
    }
}
