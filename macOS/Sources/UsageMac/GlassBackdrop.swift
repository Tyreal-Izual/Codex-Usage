import AppKit
import SwiftUI

/// One composited blur per window. Translucent controls above it use tint
/// and hairlines only, so they never blur scrolling text or neighbouring rows.
struct GlassBackdrop: View {
    var radius: CGFloat = 0
    var dashboard = false
    var light = false
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            if solid {
                shape.fill(light ? Color(white: 0.96) : DashboardTheme.background)
            } else {
                WindowMaterial(radius: radius, dashboard: dashboard, light: light)
                shape.fill((light ? Color.white : Color(red: 0.032, green: 0.084, blue: 0.083))
                    .opacity(contrast == .increased ? 0.82 : dashboard ? 0.57 : 0.34))
                shape.fill(LinearGradient(stops: [
                    .init(color: .white.opacity(0.072), location: 0),
                    .init(color: .mint.opacity(0.034), location: 0.23),
                    .init(color: .black.opacity(0.075), location: 0.66),
                    .init(color: .white.opacity(0.036), location: 1)
                ], startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            if radius > 0 {
                shape.strokeBorder(.linearGradient(colors: [.white.opacity(0.35), .white.opacity(0.10),
                                                              .white.opacity(0.18)], startPoint: .top,
                                                   endPoint: .bottomTrailing), lineWidth: 0.75)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct WindowMaterial: NSViewRepresentable {
    let radius: CGFloat
    let dashboard: Bool
    let light: Bool

    func makeNSView(context: Context) -> Frost {
        let view = Frost()
        view.blendingMode = .behindWindow
        view.material = dashboard ? .underWindowBackground : .popover
        view.state = .active
        view.wantsLayer = true
        view.layer?.cornerCurve = radius > 36 ? .circular : .continuous
        view.layer?.cornerRadius = radius
        view.layer?.masksToBounds = radius > 0
        return view
    }
    func updateNSView(_ nsView: Frost, context: Context) {
        let name: NSAppearance.Name = light ? .aqua : .darkAqua
        if nsView.appearance?.name != name { nsView.appearance = NSAppearance(named: name) }
        nsView.layer?.cornerRadius = radius
    }

    final class Frost: NSVisualEffectView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.isOpaque = false
            window.backgroundColor = .clear
        }
    }
}
