import AppKit
import ColorSync
import SwiftUI

@MainActor @Observable
final class OrbPresentation {
    var profile: OrbProfile
    var reading = OrbReadout(data: .null, enabled: [], selection: "all")
    var hovered = false
    var obscured = false
    var completion: TimeInterval?
    var record: TimeInterval?

    init(_ profile: OrbProfile) { self.profile = profile }
}

struct OrbEvents {
    var requests: Double?
    var peak: Double?
    var lastRecord: TimeInterval?

    mutating func update(_ value: OrbReadout, now: TimeInterval) -> (completion: Bool, record: Bool) {
        guard value.available else { self = Self(); return (false, false) }
        let finished = requests.map { value.requests > $0 } ?? false
        let record = finished && peak != nil && (value.peak ?? 0) > max(peak ?? 0, 10)
            && now - (lastRecord ?? 0) > 60
        requests = value.requests
        peak = value.peak
        if record { lastRecord = now }
        return (finished, record)
    }
}

private struct FloatingMeter: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let monitor: LocalMonitor
    let state: OrbPresentation

    var body: some View {
        let p = state.profile
        let d = p.diameter
        let reading = state.reading
        let light = monitor.light(p)
        let intensity: OrbEffects = state.obscured ? .off : monitor.options.effects
        let appearance = p.style + (light ? "-day" : "-night") + p.orbSource
        let named = p.showName || (state.hovered && p.orbSource != "all")
        ZStack {
            SpeedOrb(speed: reading.speed, scale: monitor.speedScale(for: p), style: p.style,
                     light: light, summary: state.hovered ? reading.summary : nil,
                     floating: true, effects: intensity, language: monitor.model.language,
                     dots: reading.lights, traffic: reading.transfer,
                     completion: state.completion, record: state.record,
                     information: reading.information, auxiliary: p.auxiliary,
                     costUnit: p.costUnit && monitor.options.showCost, available: reading.available,
                     theme: p.titles, customTitles: p.customTitles, estimated: reading.estimated)
                .id(appearance)
                .transition(.opacity)
        }
        .animation(reduceMotion || intensity == .off ? nil : .easeInOut(duration: 0.22), value: appearance)
        .frame(width: d, height: d)
        .background {
            GlassBackdrop(radius: d / 2, light: light).frame(width: d * 0.984, height: d * 0.984)
        }
        .modifier(DialHover(hovering: state.hovered, effects: intensity))
        .overlay(alignment: .center) {
            if named {
                Text(p.title).lineLimit(1).truncationMode(.middle)
                    .font(.system(size: min(12, max(8, d * 0.075)), weight: .semibold))
                    .foregroundStyle(light ? .black : .white)
                    .padding(.horizontal, 7).frame(minHeight: min(22, d * 0.155))
                    .background(light ? Color.white.opacity(0.9) : Color.black.opacity(0.76), in: Capsule())
                    .overlay { Capsule().stroke(.white.opacity(0.18), lineWidth: 0.65) }
                    .frame(maxWidth: d * 1.1)
                    .offset(y: d * 0.594)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion || intensity == .off ? nil : .easeOut(duration: 0.16), value: named)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct OrbPress {
    let start: CGPoint
    let time: TimeInterval
    let unit: Bool
    func moved(to point: CGPoint) -> Bool { hypot(point.x - start.x, point.y - start.y) > 4 }
    func toggles(at point: CGPoint, time end: TimeInterval) -> Bool {
        unit && !moved(to: point) && (0...0.5).contains(end - time)
    }
}

private final class OrbSurface: NSHostingView<FloatingMeter> {
    private var grabPoint: CGPoint?
    private var press: OrbPress?
    private var didDrag = false
    private var delayedToggle: Task<Void, Never>?
    var hoverChanged: (() -> Void)?
    private var tracking: NSTrackingArea?
    var dragging: Bool { grabPoint != nil }

    private func inside(_ point: NSPoint) -> Bool {
        let monitor = rootView.monitor
        let expands = rootView.state.hovered && monitor.options.effects != .off &&
            !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let radius = rootView.state.profile.diameter * (expands ? DialHover.magnification : 1) / 2
        return hypot(point.x - bounds.midX, point.y - bounds.midY) <= radius
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        inside(point) ? self : nil
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseMoved,
                                                        .mouseEnteredAndExited, .enabledDuringMouseDrag],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }
    private func hover(_ entered: Bool) {
        let active = (entered || dragging) && !rootView.state.profile.ignoreClicks && window?.isVisible == true
        guard rootView.state.hovered != active else { return }
        rootView.state.hovered = active
        hoverChanged?()
        window?.invalidateCursorRects(for: self)
    }
    override func resetCursorRects() {
        super.resetCursorRects()
        if rootView.state.hovered { addCursorRect(bounds, cursor: .openHand) }
    }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { hover(false) }
    override func mouseMoved(with event: NSEvent) {
        hover(inside(convert(event.locationInWindow, from: nil)))
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        delayedToggle?.cancel()
        if event.clickCount >= 2 {
            rootView.monitor.navigate?(.dashboard)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        let d = rootView.state.profile.diameter
        let p = rootView.state.profile
        let info = OrbLayout.fitsAuxiliary(d, style: p.style) &&
            (rootView.state.reading.transfer.active || p.auxiliary == .performance)
        let unitY = bounds.midY + (isFlipped ? 1 : -1) * d * OrbLayout.unitY(style: p.style, auxiliary: info)
        let onUnit = abs(point.y - unitY) <= max(10, d * 0.05) && abs(point.x - bounds.midX) <= max(22, d * 0.13)
        press = OrbPress(start: NSEvent.mouseLocation, time: event.timestamp, unit: onUnit)
        grabPoint = event.locationInWindow
        didDrag = false
        hover(true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let grabPoint, let press, let window else { return }
        let cursor = NSEvent.mouseLocation
        guard didDrag || press.moved(to: cursor) else { return }
        didDrag = true
        window.setFrameOrigin(CGPoint(x: cursor.x - grabPoint.x, y: cursor.y - grabPoint.y))
    }

    override func mouseUp(with event: NSEvent) {
        defer { press = nil; grabPoint = nil; didDrag = false; mouseMoved(with: event) }
        guard let press else { return }
        if didDrag { moved?(); return }
        guard rootView.monitor.options.showCost, press.toggles(at: NSEvent.mouseLocation, time: event.timestamp) else { return }
        let wait = max(0, NSEvent.doubleClickInterval - (event.timestamp - press.time))
        delayedToggle = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            guard let self, self.window?.isVisible == true, rootView.monitor.options.showCost else { return }
            rootView.monitor.editOrb(rootView.state.profile.id) { $0.costUnit.toggle() }
        }
    }

    var moved: (() -> Void)?
    override func rightMouseDown(with event: NSEvent) {
        delayedToggle?.cancel()
        let menu = OrbMenu(monitor: rootView.monitor, profile: rootView.state.profile)
        menu.show(at: NSEvent.mouseLocation)
        if let window { hover(inside(convert(window.mouseLocationOutsideOfEventStream, from: nil))) }
    }
}

/// A nonactivating utility surface, entirely independent of the dashboard window.
@MainActor
final class OrbController: NSObject {
    private unowned let monitor: LocalMonitor
    private var panel: NSPanel?
    private var targetOpacity = 0.0
    private var transition = 0

    private let state: OrbPresentation
    private var visibility = OrbVisibility()
    private var events = OrbEvents()

    init(monitor: LocalMonitor, profile: OrbProfile) {
        self.state = OrbPresentation(profile)
        self.monitor = monitor
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged(_:)),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    func resetBaseline() {
        events = OrbEvents()
        state.completion = nil
        state.record = nil
    }

    func configure(_ profile: OrbProfile, reset: Bool) {
        if state.profile.orbSource != profile.orbSource { resetBaseline() }
        state.profile = profile
        if profile.ignoreClicks { state.hovered = false }
        update(resetPosition: reset)
    }

    func refresh(preview: Bool = false) {
        let p = state.profile
        let reading = monitor.reading(for: p)
        if reading != state.reading { state.reading = reading }
        let now = Date.timeIntervalSinceReferenceDate
        let event = events.update(reading, now: now)
        if event.completion { state.completion = now }
        if event.record { state.record = now }
        let wake = preview || state.hovered || event.completion || !reading.lights.isEmpty ||
                   reading.speed >= 0.5 || monitor.traffic.wakes(p.auxiliary, sources: reading.sources)
        let opacity = visibility.opacity(active: wake, now: ProcessInfo.processInfo.systemUptime, profile: p)
        present(opacity: opacity * (reading.available || p.orbSource == "all" ? 1 : 0.55))
    }

    func close() {
        NotificationCenter.default.removeObserver(self)
        transition += 1
        targetOpacity = 0
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }

    private func makePanel() -> NSPanel {
        let window = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.acceptsMouseMovedEvents = true
        window.level = .floating
        window.hasShadow = false
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let view = OrbSurface(rootView: FloatingMeter(monitor: monitor, state: state))
        view.sizingOptions = []
        view.moved = { [weak self] in self?.savePosition() }
        view.hoverChanged = { [weak self] in self?.refresh(preview: true) }
        NotificationCenter.default.addObserver(self, selector: #selector(occlusionChanged(_:)),
            name: NSWindow.didChangeOcclusionStateNotification, object: window)
        window.contentView = view
        return window
    }

    static func placement(origin: CGPoint, size: CGFloat, screen: CGRect, snap: Bool) -> CGRect {
        let bounds = screen.insetBy(dx: 6, dy: 6)
        func fit(_ x: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
            if snap && x < low + 16 { return low }
            if snap && x > high - 16 { return high }
            return max(low, min(x, high))
        }
        return CGRect(x: fit(origin.x, bounds.minX, bounds.maxX - size),
                      y: fit(origin.y, bounds.minY, bounds.maxY - size), width: size, height: size)
    }

    var visibleFrame: CGRect? { panel?.frame }
    var screen: NSScreen? { panel?.screen }

    @objc private func occlusionChanged(_ notification: Notification) {
        state.obscured = !(panel?.occlusionState.contains(.visible) ?? false)
    }

    /// Transparent halos may overlap. The disc and the space for its name may not.
    static func footprint(_ frame: CGRect, profile: OrbProfile) -> CGRect {
        let d = profile.diameter
        let named = profile.showName || profile.orbSource != "all"
        let width = named ? d * 1.1 : d
        let extra = named ? d * 0.18 : 0
        return CGRect(x: frame.midX - width/2, y: frame.midY - d/2 - extra,
                      width: width, height: d + extra)
    }

    /// For a new meter try positions along occupied edges and then the nearest
    /// free corner. A drag only snaps to an aligned edge within 18 points.
    static func arrange(center: CGPoint, profile: OrbProfile, screen: CGRect,
                        occupied: [CGRect], dragging: Bool = false) -> CGRect {
        let side = OrbProfile.panelSide(profile.diameter)
        func frame(_ x: CGFloat, _ y: CGFloat) -> CGRect {
            fitted(CGPoint(x: x - side/2, y: y - side/2), profile: profile, screen: screen, snap: dragging && profile.snap)
        }
        let first = frame(center.x, center.y)
        let others = occupied.filter { screen.intersects($0) }
        guard !others.isEmpty, !dragging || profile.snap else { return first }
        let relative = footprint(.zero, profile: profile)
        func free(_ candidate: CGRect) -> Bool {
            let area = footprint(candidate, profile: profile).insetBy(dx: -6, dy: -6)
            return !others.contains(where: area.intersects)
        }
        if !dragging && free(first) { return first }
        var best = first
        var limit = dragging ? CGFloat(18) : .infinity
        func consider(_ x: CGFloat, _ y: CGFloat) {
            let slot = frame(x, y)
            let distance = hypot(slot.midX - center.x, slot.midY - center.y)
            if distance < limit && free(slot) { best = slot; limit = distance }
        }
        var xs = [center.x], ys = [center.y]
        for other in others {
            let left = other.minX - 12 - relative.maxX
            let right = other.maxX + 12 - relative.minX
            let above = other.maxY + 12 - relative.minY
            let below = other.minY - 12 - relative.maxY
            if dragging {
                let otherDiameter = other.height > other.width ? other.width / 1.1 : other.width
                let y = other.maxY - otherDiameter / 2
                consider(left, y)
                consider(right, y)
                consider(other.midX, above)
                consider(other.midX, below)
            } else {
                xs += [left, right]
                ys += [below, above]
            }
        }
        if !dragging { for x in xs { for y in ys { consider(x, y) } } }
        return best
    }

    /// Snap the visible rim, not the transparent canvas. Leave room below
    /// for a name plate, including when a filtered source is hovered.
    static func fitted(_ origin: CGPoint, profile: OrbProfile, screen: CGRect, snap: Bool) -> CGRect {
        let size = OrbProfile.panelSide(profile.diameter)
        let padding = (size - profile.diameter) / 2
        let bottom = profile.showName || profile.orbSource != "all" ? padding : 0
        var usable = screen.insetBy(dx: -padding, dy: -padding)
        usable.origin.y += bottom
        usable.size.height -= bottom
        return placement(origin: origin, size: size, screen: usable.insetBy(dx: 6, dy: 6), snap: snap)
    }

    static func displayID(_ screen: NSScreen) -> String {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return screen.localizedName
        }
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else {
            return "display-\(number.uint32Value)"
        }
        return CFUUIDCreateString(nil, uuid) as String
    }

    private func savePosition() {
        guard let panel, let screen = panel.screen else { return }
        let p = state.profile
        let frame = Self.arrange(center: CGPoint(x: panel.frame.midX, y: panel.frame.midY),
                                 profile: p, screen: screen.visibleFrame, occupied: monitor.otherDiscs(p.id), dragging: true)
        let offset = CGPoint(x: frame.minX - screen.frame.minX, y: frame.minY - screen.frame.minY)
        let display = Self.displayID(screen)
        if p.lastDisplay == display && p.positions[display] == [offset.x, offset.y] {
            update()
        } else {
            monitor.editOrb(p.id) { $0.rememberPosition(offset, on: display) }
        }
    }

    @objc private func screenChanged(_ notification: Notification) { update() }

    func update(resetPosition: Bool = false) {
        let options = state.profile
        // A newly allocated zero-frame panel has no meaningful screen yet.
        let useMain = panel == nil || resetPosition
        let reference = useMain ? NSScreen.main : panel?.screen
        let window = panel ?? makePanel()
        panel = window
        let screens = NSScreen.screens
        // Name-only positions came from older builds. Never guess between two
        // displays with the same name when no stable identifier is available.
        let ids = screens.map { screen -> String in
            let id = Self.displayID(screen)
            let name = screen.localizedName
            if options.positions[id] == nil, options.positions[name] != nil,
               screens.filter({ $0.localizedName == name }).count == 1 { return name }
            return id
        }
        let referenceID = screens.firstIndex { $0 == reference }.map { ids[$0] }
        guard let preferred = options.displayID(available: ids, main: useMain ? referenceID : nil,
                                               current: useMain ? nil : referenceID),
              let index = ids.firstIndex(of: preferred) else { return }
        let screen = screens[index]
        let size = MeterOptions.panelSide(options.diameter)
        let saved = options.positions[preferred]
        // Leave space for the largest dial, even before a position is saved.
        let inset = (MeterOptions.panelSide(240) + size) / 2
        var origin = CGPoint(x: screen.visibleFrame.maxX - inset - 20, y: screen.visibleFrame.maxY - inset - 30)
        if let saved, saved.count == 2 {
            origin = CGPoint(x: screen.frame.minX + saved[0], y: screen.frame.minY + saved[1])
        } else if !useMain {
            origin = CGPoint(x: window.frame.midX - size/2, y: window.frame.midY - size/2)
        } else {
            let center = CGPoint(x: origin.x + size/2, y: origin.y + size/2)
            origin = Self.arrange(center: center, profile: options, screen: screen.visibleFrame,
                                  occupied: monitor.otherDiscs(options.id)).origin
        }
        window.level = options.alwaysOnTop ? .floating : .normal
        window.collectionBehavior = options.allSpaces ? [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle] : [.ignoresCycle]
        window.ignoresMouseEvents = targetOpacity == 0 || options.ignoreClicks
        // Snap when a drag ends. Reapplying snap while resizing moves the centre.
        let target = Self.fitted(origin, profile: options, screen: screen.visibleFrame, snap: false)
        if window.frame != target { window.setFrame(target, display: true) }
    }

    func present(opacity target: Double) {
        guard let panel, target != targetOpacity else { return }
        let brightening = target > targetOpacity
        transition += 1
        let ticket = transition
        targetOpacity = target
        panel.ignoresMouseEvents = target == 0 || state.profile.ignoreClicks
        if target > 0 && !panel.isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
        }
        let animated = monitor.options.effects != .off && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup { animation in
            animation.duration = animated ? (brightening ? 0.16 : 0.42) : 0
            animation.timingFunction = CAMediaTimingFunction(name: brightening ? .easeOut : .easeInEaseOut)
            panel.animator().alphaValue = target
        } completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.transition == ticket, self.targetOpacity == 0 else { return }
                self.panel?.orderOut(nil)
            }
        }
    }
}
