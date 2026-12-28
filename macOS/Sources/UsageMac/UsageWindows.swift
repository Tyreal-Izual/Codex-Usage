import AppKit
import SwiftUI

/// Only the dashboard and Settings belong in the Dock. Transient menu panels,
/// floating meters and the cockpit have independent lifetimes.
@MainActor
final class UsageWindows {
    typealias Destination = StatusMenuController.Destination
    private let model: DashboardModel
    private var open: Set<Destination> = []
    private var suppressFirstDashboard = false
    var terminating = false
    var needsDock: Bool { !open.isEmpty }

    init(model: DashboardModel) {
        self.model = model
        if #unavailable(macOS 15) { suppressFirstDashboard = true }
    }

    func resolveInitialDashboard(show: Bool) {
        suppressFirstDashboard = !show
    }

    func appeared(_ destination: Destination) {
        guard !terminating, !(destination == .dashboard && suppressFirstDashboard),
              open.insert(destination).inserted else { return }
        if destination == .dashboard { model.rememberDashboard(open: true) }
    }

    func closed(_ destination: Destination) {
        guard !terminating, open.remove(destination) != nil else { return }
        if destination == .dashboard { model.rememberDashboard(open: false) }
    }

    func dismissInitialDashboard(_ window: NSWindow) {
        // Sonoma always creates the first SwiftUI Window. Suppress that presentation
        // before its first paint, then allow subsequent Open Usage requests.
        guard suppressFirstDashboard else { return }
        window.alphaValue = 0
        DispatchQueue.main.async {
            if self.suppressFirstDashboard {
                window.close()
            } else {
                self.appeared(.dashboard)
                NSApp.setActivationPolicy(.regular)
            }
            window.alphaValue = 1
            self.suppressFirstDashboard = false
        }
    }
}

struct UsageWindowLifecycle: ViewModifier {
    let windows: UsageWindows
    let destination: UsageWindows.Destination

    func body(content: Content) -> some View {
        content
            .onAppear(perform: appeared)
            .background(WindowObserver(windows: windows, destination: destination))
    }

    private func appeared() {
        windows.appeared(destination)
        if windows.needsDock && NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
            DispatchQueue.main.async { NSApp.activate() }
        }
    }

    private struct WindowObserver: NSViewRepresentable {
        let windows: UsageWindows
        let destination: UsageWindows.Destination

        func makeNSView(context: Context) -> Probe {
            let probe = Probe()
            // SwiftUI can reuse the Settings window without another onAppear.
            probe.opened = {
                windows.appeared(destination)
            }
            probe.attached = { window in
                window.isRestorable = false
                if destination == .dashboard { windows.dismissInitialDashboard(window) }
            }
            probe.closed = {
                windows.closed(destination)
                DispatchQueue.main.async {
                    if !windows.terminating && !windows.needsDock { NSApp.setActivationPolicy(.accessory) }
                }
            }
            return probe
        }
        func updateNSView(_ nsView: Probe, context: Context) {}

        final class Probe: NSView {
            var attached: ((NSWindow) -> Void)?
            var opened: (() -> Void)?
            var closed: (() -> Void)?
            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                let center = NotificationCenter.default
                center.removeObserver(self)
                guard let window else { return }
                center.addObserver(self, selector: #selector(didOpen), name: NSWindow.didBecomeKeyNotification, object: window)
                center.addObserver(self, selector: #selector(willClose), name: NSWindow.willCloseNotification, object: window)
                attached?(window)
            }
            @objc private func didOpen() { opened?() }
            @objc private func willClose() { closed?() }
            override func hitTest(_ point: NSPoint) -> NSView? { nil }
        }
    }
}
