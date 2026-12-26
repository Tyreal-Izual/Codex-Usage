import AppKit
import SwiftUI

/// Short, reversible window transitions. Moving the native window carries
/// its backdrop, corners and shadow together without stretching the text.
@MainActor
final class PanelReveal {
    private var running: Task<Void, Never>?
    private(set) var progress = 0.0

    func cancel() {
        running?.cancel()
        running = nil
    }

    func move(_ panel: NSPanel, to frame: CGRect, offset: CGVector,
              showing: Bool, completion: @escaping () -> Void = {}) {
        cancel()
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let from = progress
        let target = showing ? 1.0 : 0.0
        let duration = (reduced ? 0.09 : showing ? 0.235 : 0.15) * abs(target - from)
        func apply(_ amount: Double) {
            progress = amount
            let distance = reduced ? 0 : 1 - amount
            let point = CGPoint(x: frame.minX + offset.dx * distance, y: frame.minY + offset.dy * distance)
            if panel.frame.origin != point { panel.setFrameOrigin(point) }
            panel.alphaValue = amount
        }
        panel.ignoresMouseEvents = !showing
        apply(from)
        if showing {
            if panel.canBecomeKey { panel.makeKeyAndOrderFront(nil) }
            else { panel.orderFront(nil) }
            panel.invalidateShadow()
        }
        guard duration > 0 else { apply(target); completion(); return }
        let start = ProcessInfo.processInfo.systemUptime
        running = Task {
            while !Task.isCancelled {
                let elapsed = ProcessInfo.processInfo.systemUptime - start
                let t = min(1, elapsed / duration)
                let eased = showing ? 1 - pow(1 - t, 3) : t * t * (2 - t)
                apply(from + (target - from) * eased)
                if t >= 1 {
                    running = nil
                    completion()
                    return
                }
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            }
        }
    }
}

private final class StatusPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    var dismiss: (() -> Void)?
    override func cancelOperation(_ sender: Any?) { dismiss?() }
}

@MainActor
final class StatusMenuController: NSObject, NSWindowDelegate {
    enum Destination { case dashboard, settings }

    private let monitor: LocalMonitor
    private var item: NSStatusItem?
    private var panel: StatusPanel?
    private var destination: ((Destination) -> Void)?
    private var reveal = PanelReveal()
    private var restingFrame = CGRect.zero
    private var maximumFrame = CGRect.zero
    private var measuredHeight: CGFloat?
    private var fitTask: Task<Void, Never>?
    private var expanded = false

    init(monitor: LocalMonitor) {
        self.monitor = monitor
        super.init()
    }

    func install(navigate: @escaping (Destination) -> Void) {
        destination = navigate
        monitor.navigate = { [weak self] target in
            self?.dismiss()
            NSApp.activate()
            self?.destination?(target)
        }
        guard item == nil else { return }
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item = status
        let button = status.button
        button?.target = self
        button?.action = #selector(toggle(_:))
        button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        button?.imageScaling = .scaleNone
        button?.imagePosition = .imageOnly
        observeBadge()
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged(_:)),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    func stop() {
        fitTask?.cancel()
        NotificationCenter.default.removeObserver(self)
        reveal.cancel()
        panel?.delegate = nil
        panel?.orderOut(nil)
        panel = nil
        destination = nil
        monitor.navigate = nil
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
    }

    private func observeBadge() {
        guard item != nil else { return }
        let badge = withObservationTracking {
            monitor.badge
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeBadge() }
        }
        render(badge)
    }

    private func render(_ badge: MenuSpeedBadge) {
        guard let item, let button = item.button else { return }
        let image = badge.image()
        if item.length != image.size.width { item.length = image.size.width }
        button.image = image
        button.highlight(expanded)
        button.setAccessibilityLabel(badge.label)
        button.setAccessibilityValue(badge.showsValue ? badge.value + " tok/s" : nil)
    }

    static func frame(anchor: CGRect, visible: CGRect) -> CGRect {
        let bounds = visible.insetBy(dx: 8, dy: 8)
        let top = min(bounds.maxY, anchor.minY - 5)
        let width = min(366, bounds.width)
        let height = min(860, max(1, top - bounds.minY))
        let x = min(bounds.maxX - width, max(bounds.minX, anchor.midX - width / 2))
        return CGRect(x: x.rounded(), y: top - height, width: width, height: height)
    }

    @objc private func screenChanged(_ notification: Notification) { dismiss() }

    @objc private func toggle(_ button: NSStatusBarButton) {
        if expanded { dismiss(); return }
        guard let window = button.window, let screen = window.screen else { return }
        let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        maximumFrame = Self.frame(anchor: anchor, visible: screen.visibleFrame)
        if panel == nil { measuredHeight = nil }
        restingFrame = Self.fittedFrame(maximumFrame, height: measuredHeight)
        let panel = self.panel ?? createPanel()
        self.panel = panel
        expanded = true
        button.highlight(true)
        monitor.showPanel(true)
        reveal.move(panel, to: restingFrame, offset: CGVector(dx: 0, dy: 12), showing: true) { [weak self] in
            self?.fitContent()
        }
        // NSStatusBarButton clears its pressed state when mouse tracking ends.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.expanded else { return }
            self.item?.button?.highlight(true)
        }
    }

    static func fittedFrame(_ limit: CGRect, height: CGFloat?) -> CGRect {
        let fitted = min(limit.height, max(1, height ?? limit.height))
        return CGRect(x: limit.minX, y: limit.maxY - fitted, width: limit.width, height: fitted)
    }

    private func fitContent() {
        guard expanded, reveal.progress == 1, let panel else { return }
        let target = Self.fittedFrame(maximumFrame, height: measuredHeight)
        guard target != restingFrame else { return }
        restingFrame = target
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(target, display: true)
        }
    }

    private func createPanel() -> StatusPanel {
        let window = StatusPanel(contentRect: restingFrame, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.animationBehavior = .none
        window.level = .popUpMenu
        window.collectionBehavior = [.transient, .moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        window.dismiss = { [weak self] in self?.dismiss() }
        let menu = UsageMenu(monitor: monitor, contentHeightChanged: { [weak self, weak window] height in
            guard let self, let window, self.panel === window else { return }
            self.measuredHeight = height
            self.fitTask?.cancel()
            self.fitTask = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(70)) } catch { return }
                self?.fitContent()
            }
        }) { [weak self] target in
            self?.dismiss()
            NSApp.activate()
            self?.destination?(target)
        }
        let content = NSHostingView(rootView: menu)
        content.sizingOptions = []
        window.contentView = content
        return window
    }

    private func dismiss() {
        guard expanded, let panel else { return }
        fitTask?.cancel()
        expanded = false
        item?.button?.highlight(false)
        reveal.move(panel, to: restingFrame, offset: CGVector(dx: 0, dy: 12), showing: false) { [weak self] in
            guard let self, !self.expanded else { return }
            self.monitor.showPanel(false)
            panel.delegate = nil
            panel.orderOut(nil)
            panel.contentView = nil
            self.panel = nil
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        // The help popover and the agent inspector are part of this menu.
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel, !panel.isKeyWindow else { return }
            if let key = NSApp.keyWindow, key.parent == panel || key == panel.attachedSheet { return }
            self.dismiss()
        }
    }
}

/// Bind to the dashboard scene's actions so the independent panel can
/// re-open the original window and settings even after the window is closed.
struct StatusMenuRoutes: ViewModifier {
    let controller: StatusMenuController
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    func body(content: Content) -> some View {
        content.onAppear { [openWindow, openSettings] in
            controller.install { target in
                switch target {
                case .dashboard: openWindow(id: "dashboard")
                case .settings: openSettings()
                }
            }
        }
    }
}
