import AppKit
import SwiftUI

/// Observe the dashboard's window, not whichever panel currently has keyboard
/// focus. Only the Overview page supplies a slot for the cockpit.
struct NeonDashboardWindow: NSViewRepresentable {
    let onChange: @MainActor (Bool) -> Void

    struct Visibility {
        var fullScreen: Bool
        var visible: Bool
        var onActiveSpace: Bool
        var appActive: Bool
        var displayCount: Int

        var shouldEmbed: Bool {
            // The frontmost app can be on another display while Overview
            // remains in full view on its own display.
            fullScreen && visible && onActiveSpace && (appActive || displayCount > 1)
        }

        @MainActor static func read(_ window: NSWindow) -> Self {
            Self(fullScreen: window.styleMask.contains(.fullScreen),
                 visible: !NSApp.isHidden && window.isVisible && !window.isMiniaturized
                     && window.occlusionState.contains(.visible),
                 onActiveSpace: window.isOnActiveSpace,
                 appActive: NSApp.isActive, displayCount: NSScreen.screens.count)
        }
    }

    func makeNSView(context: Context) -> Probe {
        let view = Probe()
        view.changed = onChange
        return view
    }

    func updateNSView(_ nsView: Probe, context: Context) {
        nsView.changed = onChange
    }

    static func dismantleNSView(_ nsView: Probe, coordinator: ()) {
        nsView.changed = nil
        nsView.stop()
    }

    final class Probe: NSView {
        var changed: (@MainActor (Bool) -> Void)?
        var visibility: @MainActor (NSWindow) -> Visibility = { Visibility.read($0) }
        private var last: Bool?
        private var pending: Task<Void, Never>?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard let window else { return }
            let center = NotificationCenter.default
            for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification,
                         NSWindow.didMiniaturizeNotification, NSWindow.didChangeScreenNotification,
                         NSWindow.didDeminiaturizeNotification, NSWindow.didChangeOcclusionStateNotification,
                         NSWindow.didBecomeMainNotification, NSWindow.willCloseNotification] {
                center.addObserver(self, selector: #selector(event(_:)), name: name, object: window)
            }
            for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
                         NSApplication.didHideNotification, NSApplication.didUnhideNotification,
                         NSApplication.didChangeScreenParametersNotification] {
                center.addObserver(self, selector: #selector(event(_:)), name: name, object: NSApp)
            }
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(event(_:)),
                name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
            scheduleRefresh()
        }

        func stop() {
            pending?.cancel()
            pending = nil
            NotificationCenter.default.removeObserver(self)
            NSWorkspace.shared.notificationCenter.removeObserver(self)
            last = nil
        }

        @objc private func event(_ note: Notification) {
            switch note.name {
            case NSWindow.willCloseNotification, NSWindow.didExitFullScreenNotification,
                 NSWindow.didMiniaturizeNotification, NSApplication.didHideNotification:
                pending?.cancel()
                publish(false)
            default:
                scheduleRefresh()
            }
        }

        private func scheduleRefresh() {
            pending?.cancel()
            pending = Task { @MainActor [weak self] in
                guard let self, !Task.isCancelled, let window else { return }
                let state = visibility(window)
                if last == true, state.displayCount > 1, state.fullScreen, !state.shouldEmbed {
                    // Spaces may briefly report occlusion during a focus change.
                    // Recheck before detaching to avoid a one-frame floating panel.
                    do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                    guard self.window === window, !Task.isCancelled else { return }
                    publish(visibility(window).shouldEmbed)
                } else {
                    publish(state.shouldEmbed)
                }
            }
        }

        private func publish(_ value: Bool) {
            guard last != value else { return }
            last = value
            changed?(value)
        }
    }
}

/// The controller owns the hosting view in both modes. A late removal from
/// a previous dashboard cannot detach a newer dock.
struct NeonDashboardDock: NSViewRepresentable {
    let monitor: LocalMonitor

    func makeNSView(context: Context) -> Slot {
        let slot = Slot()
        slot.monitor = monitor
        return slot
    }

    func updateNSView(_ slot: Slot, context: Context) {}

    static func dismantleNSView(_ slot: Slot, coordinator: ()) {
        slot.monitor?.detachCockpit(from: slot)
        slot.monitor = nil
    }

    final class Slot: NSView {
        weak var monitor: LocalMonitor?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in
                guard let self, let monitor = self.monitor else { return }
                if self.window != nil { monitor.attachCockpit(to: self) }
                else { monitor.detachCockpit(from: self) }
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard frame.insetBy(dx: NeonBoard.margin, dy: NeonBoard.margin).contains(point) else { return nil }
            return super.hitTest(point)
        }
    }
}

/// Preserve half the row for history at normal full-screen widths. On a
/// smaller display, move history below the pair before either side clips.
struct NeonSummaryLayout: Layout {
    let side: CGFloat
    private static let gap: CGFloat = 16
    private static let minLimits: CGFloat = 248
    private static let minHistory: CGFloat = 388

    struct Columns {
        let limits: CGFloat
        let history: CGFloat
        let stacked: Bool
        let single: Bool
    }

    func columns(width: CGFloat) -> Columns {
        let remaining = width - side - Self.gap
        if remaining >= Self.minLimits + Self.minHistory + Self.gap {
            let left = min(remaining - Self.gap - Self.minHistory, max(Self.minLimits, floor(width / 4)))
            return Columns(limits: left, history: remaining - Self.gap - left, stacked: false, single: false)
        }
        let single = remaining < Self.minLimits
        return Columns(limits: single ? width : remaining, history: width, stacked: true, single: single)
    }

    private func frames(_ width: CGFloat, _ views: Subviews) -> [CGRect] {
        guard views.count == 3 else { return [] }
        let plan = columns(width: width)
        let limits = views[0].sizeThatFits(.init(width: plan.limits, height: nil)).height
        let history = views[2].sizeThatFits(.init(width: plan.history, height: nil)).height
        let top = plan.single ? limits : max(limits, side, plan.stacked ? 0 : history)
        let boardX = plan.single ? (width - side) / 2 : plan.limits + Self.gap
        let boardY = plan.single ? top + Self.gap : (top - side) / 2
        let bottom = plan.single ? boardY + side : top
        return [
            CGRect(x: 0, y: 0, width: plan.limits, height: top),
            CGRect(x: boardX, y: boardY, width: side, height: side),
            CGRect(x: plan.stacked ? 0 : width - plan.history, y: plan.stacked ? bottom + Self.gap : 0,
                   width: plan.history, height: plan.stacked ? history : top)
        ]
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? max(0, $0) : nil } ?? 1200
        return CGSize(width: width, height: frames(width, subviews).last?.maxY ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, frames(bounds.width, subviews)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }
}
