import AppKit
import SwiftUI

/// SwiftUI's grouped Form supplies the document height, including section
/// padding. Only the outer scroll view determines the size of the window.
struct SettingsFormObserver: NSViewRepresentable {
    let page: SettingsPage
    let offsets: SettingsScrollOffsets

    static func fittedFrame(current: CGRect, visible: CGRect, content: CGFloat, chrome: CGFloat) -> CGRect {
        let bounds = visible.insetBy(dx: 0, dy: 10)
        let height = min(bounds.height, ceil(max(96, content) + chrome))
        let top = min(bounds.maxY, max(bounds.minY + height, current.maxY))
        return CGRect(x: current.minX, y: top - height, width: current.width, height: height)
    }

    func makeNSView(context: Context) -> Marker {
        let marker = Marker()
        marker.page = page
        marker.offsets = offsets
        return marker
    }

    func updateNSView(_ nsView: Marker, context: Context) {}

    final class Marker: NSView {
        var page: SettingsPage = .general
        weak var offsets: SettingsScrollOffsets?
        private weak var form: NSScrollView?
        private var fitTask: Task<Void, Never>?
        private var restoring = true

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            fitTask?.cancel()
            guard window != nil else { return }
            DispatchQueue.main.async { [weak self] in self?.attach() }
        }

        private func attach() {
            func firstScrollView(_ view: NSView) -> NSScrollView? {
                guard !view.isHidden else { return nil }
                if let scroll = view as? NSScrollView { return scroll }
                for child in view.subviews {
                    if let scroll = firstScrollView(child) { return scroll }
                }
                return nil
            }
            guard let window, let content = window.contentView, let scroll = firstScrollView(content),
                  let document = scroll.documentView else { return }
            form = scroll
            restoring = true
            let center = NotificationCenter.default
            scroll.contentView.postsBoundsChangedNotifications = true
            document.postsFrameChangedNotifications = true
            center.addObserver(self, selector: #selector(save), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
            center.addObserver(self, selector: #selector(scheduleFit), name: NSView.frameDidChangeNotification, object: document)
            center.addObserver(self, selector: #selector(scheduleFit), name: NSWindow.didChangeScreenNotification, object: window)
            scheduleFit()
        }

        @objc private func save() {
            guard !restoring, let form, form.window != nil else { return }
            offsets?.values[page] = max(0, form.contentView.bounds.minY + form.contentInsets.top)
        }

        @objc private func scheduleFit() {
            fitTask?.cancel()
            fitTask = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(32)) } catch { return }
                self?.fit()
            }
        }

        private func fit() {
            guard let window, let form, form.window === window, let doc = form.documentView,
                  doc.frame.height > 0, let screen = window.screen ?? NSScreen.main else { return }
            let target = SettingsFormObserver.fittedFrame(current: window.frame, visible: screen.visibleFrame,
                content: doc.frame.height, chrome: window.frame.height - window.contentLayoutRect.height)
            if abs(window.frame.height - target.height) >= 1 || abs(window.frame.maxY - target.maxY) >= 1 {
                // Background or occluded windows may not receive animation frames.
                guard window.isKeyWindow, window.occlusionState.contains(.visible),
                      !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
                    window.setFrame(target, display: true)
                    restore()
                    return
                }
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = min(0.28, max(0.16, window.animationResizeTime(target)))
                    context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    window.animator().setFrame(target, display: true)
                } completionHandler: { [weak self] in
                    Task { @MainActor in self?.restore() }
                }
            } else {
                restore()
            }
        }

        private func restore() {
            guard restoring, let form, window != nil else { return }
            let clip = form.contentView
            if let y = offsets?.values[page], y > 0 {
                clip.scroll(to: CGPoint(x: clip.bounds.minX, y: y - form.contentInsets.top))
                form.reflectScrolledClipView(clip)
            }
            restoring = false
        }
    }
}
