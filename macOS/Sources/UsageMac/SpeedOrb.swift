import AppKit
import ColorSync
import SwiftUI

enum MeterPalette {
    static let sky = Color(red: 0.35, green: 0.8, blue: 1)
    static let mint = Color(red: 0.28, green: 0.9, blue: 0.74)
    static let lilac = Color(red: 0.72, green: 0.61, blue: 1)

    static func source(_ id: String) -> Color {
        (id == "codex" ? MeterAgent.codex : .claude).ink(light: false)
    }

    static func name(_ id: String) -> String {
        switch id {
        case "codex": return "Codex"
        case "desktop": return "Claude Desktop"
        default: return "Claude Code"
        }
    }

    static func speed(_ rate: Double) -> String { SpeedScale.format(rate) }
}

struct OrbSummary: Equatable {
    let output: Double
    let agents: Int

    init(sources: [String], data: JSONValue) {
        output = sources.reduce(0) { $0 + (data[$1]["output"].number ?? 0) }
        agents = sources.reduce(0) { $0 + Int(data[$1]["recentAgents"].number ?? 0) }
    }

    var tokens: String {
        MeterFormat.tokens(output).replacingOccurrences(of: #"[.]0+(?=[kMB]$)"#,
                                                      with: "", options: .regularExpression)
    }

    func text(_ language: Language) -> String {
        let today = language.text("Today ", "今日 ")
        let count = language.text(agents == 1 ? "1 agent" : "\(agents) agents", "\(agents) 个 agent")
        return "\(today)\(tokens) · \(count)"
    }
}

struct SpeedOrb: View {
    let speed: Double
    let scale: Double
    let style: String
    var light = false
    var summary: OrbSummary?
    var hero = false
    var floating = false
    var effects: OrbEffects = .vivid
    var language: Language = .en
    var dots: [MeterAgent] = []
    var traffic = Transfer()
    var completion: TimeInterval?
    var record: TimeInterval?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var orbit = OrbitPhase()
    @State private var gauge = GaugeMotion()
    @State private var coasting = false
    @State private var strike = DigitLightning()

    private var heat: Double { MeterPalette.heat(speed, scale: scale) }
    private var color: Color {
        if heat == 0 { return Color(white: light ? 0.32 : 0.65) }
        return light ? MeterPalette.daySpectrum(heat, text: true) : MeterPalette.spectrum(heat)
    }
    private var ink: Color { light ? Color(red: 0.07, green: 0.079, blue: 0.103) : .white }
    private var shadow: Color { light ? .white : .black }
    private var animated: Bool { !reduceMotion && effects != .off }
    private var allowsLightning: Bool { floating && !hero && !reduceMotion && effects.hasLightning }
    private var moving: Bool { animated && (heat > 0 || coasting) }
    private var tier: SpeedScale.Tier { SpeedScale.tier(speed, scale: scale) }

    var body: some View {
        GeometryReader { box in
            let d = min(box.size.width, box.size.height)
            let extent = floating ? d * 1.4 : d
            ZStack {
                TimelineView(.animation(minimumInterval: effects == .soft ? 1 / 24 : 1 / 40, paused: !moving)) { timeline in
                    let t = timeline.date.timeIntervalSinceReferenceDate
                    OrbArtwork(heat: moving ? gauge.sample(at: t).value : heat, style: style,
                               effects: moving ? effects : .off, time: t, phase: orbit.phase(at: t),
                               pulseAge: t - (completion ?? 0), recordAge: t - (record ?? 0), floating: floating,
                               light: light, strike: strike)
                }
                .frame(width: extent, height: extent)
                .onChange(of: speed) { old, new in
                    guard allowsLightning else { return }
                    strike.update(from: old, to: new, scale: scale, effects: effects,
                                  now: Date.timeIntervalSinceReferenceDate)
                }
                .onChange(of: allowsLightning) {
                    if !allowsLightning { strike = DigitLightning() }
                }
                .onChange(of: heat, initial: true) { old, new in
                    let t = Date.timeIntervalSinceReferenceDate
                    orbit.setHeat(new, at: t)
                    gauge.set(new, at: t, animated: animated)
                    coasting = animated && old > 0 && new == 0
                }
                .task(id: coasting) {
                    guard coasting else { return }
                    do { try await Task.sleep(for: .milliseconds(810)) } catch { return }
                    coasting = false
                }
                if hero {
                    ZStack {
                        MeterVehicle(tier: tier, speed: speed, scale: scale, color: color, light: light,
                                     effects: animated ? effects : .off)
                            .id(tier)
                            .transition(.asymmetric(insertion: .offset(x: -d * 0.22).combined(with: .opacity),
                                                    removal: .offset(x: d * 0.26).combined(with: .opacity)))
                    }
                    .frame(width: d, height: d)
                    .animation(animated ? .easeInOut(duration: 0.28) : nil, value: tier)
                    .mask(RadialGradient(colors: [.white, .clear], center: .center,
                                         startRadius: d * 0.306, endRadius: d * 0.358))
                } else {
                    readout(d)
                }
                AgentActivityLights(sources: dots, diameter: d, light: light, animated: animated)
                    .offset(y: d * 0.374)
            }.frame(width: d, height: d)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(([MeterPalette.speed(speed) + " tok/s", summary?.text(language) ?? tier.name(language)]
                             + dots.map(\.name)).joined(separator: " · "))
    }

    private func readout(_ d: CGFloat) -> some View {
        ZStack {
            if traffic.active {
                VStack(spacing: 0) {
                    transfer(traffic.down, arrow: "↓", diameter: d)
                    transfer(traffic.up, arrow: "↑", diameter: d)
                }
                .offset(y: -d * 0.207)
                .transition(.opacity)
                .shadow(color: shadow, radius: 1.4)
            }
            RollingLabel(text: MeterPalette.speed(speed), value: speed, size: d * 0.246,
                         color: ink.opacity(speed < 0.5 ? 0.68 : 1), animated: animated)
                .frame(width: d * 0.67)
                .shadow(color: shadow.opacity(0.96), radius: d * 0.027, y: 1.2)
                .shadow(color: color.opacity(moving ? max(0, heat - 0.38) * (light ? 0.18 : 1) : 0), radius: d * 0.032)
                .offset(y: traffic.active ? d * 0.012 : -d * 0.018)
            Text("tok/s")
                .font(.system(size: max(7, d * 0.073), weight: .medium))
                .tracking(d * 0.003).foregroundStyle(ink.opacity(light ? 0.61 : 0.62))
                .shadow(color: shadow, radius: 1.6)
                .offset(y: traffic.active ? d * 0.174 : d * 0.141)
            ZStack {
                if let summary {
                    Group {
                        if d >= 110 {
                            Text(summary.text(language)).allowsTightening(true)
                        } else {
                            HStack(spacing: 2) {
                                Text(summary.tokens)
                                Image(systemName: "cpu").imageScale(.small)
                                Text(String(summary.agents))
                            }
                        }
                    }
                    .font(.system(size: max(6.5, d * 0.054), weight: .medium))
                    .monospacedDigit().foregroundStyle(ink.opacity(0.79))
                    .lineLimit(1).minimumScaleFactor(0.65)
                    .frame(width: d * 0.547)
                    .transition(.opacity)
                } else {
                    RollingLabel(text: tier.name(language).uppercased(), value: Double(tier.rawValue),
                                 size: max(7, d * 0.067), weight: .semibold, color: color,
                                 digits: false, animated: animated)
                        .frame(width: d * 0.52)
                        .transition(.opacity)
                }
            }
            .animation(animated ? .easeInOut(duration: 0.19) : nil, value: summary != nil)
            .shadow(color: shadow, radius: 1.4)
            .offset(y: summary != nil ? d * 0.278 : (traffic.active ? d * 0.264 : d * 0.236))
        }
        .animation(animated ? .smooth(duration: 0.27) : nil, value: traffic.active)
    }

    private func transfer(_ rate: Double, arrow: String, diameter d: Double) -> some View {
        let size = max(6.4, d * 0.05)
        return HStack(spacing: d * 0.01) {
            Text(arrow).font(.system(size: size, weight: .bold))
            RollingLabel(text: TransferFormat.compact(rate), value: rate, size: size, weight: .semibold,
                         color: ink, animated: animated, align: .trailing)
                .frame(width: max(32, d * 0.26))
        }
        .foregroundStyle(ink).opacity(rate >= 1 ? (light ? 0.78 : 0.88) : 0.54)
    }
}

enum TransferFormat {
    static func compact(_ rate: Double) -> String {
        if rate < 1000 { return "\(Int(max(0, rate))) B/s" }
        let amount = rate >= 1e9 ? rate / 1e9 : rate >= 1e6 ? rate / 1e6 : rate / 1e3
        return String(format: amount < 10 ? "%.2f" : amount < 100 ? "%.1f" : "%.0f", amount)
            + (rate >= 1e9 ? " GB/s" : rate >= 1e6 ? " MB/s" : " KB/s")
    }
}

private struct FloatingMeter: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let monitor: LocalMonitor

    var body: some View {
        let options = monitor.options
        let d = options.diameter
        let reading = monitor.orbReading
        let appearance = options.style + (monitor.lightDial ? "-day" : "-night")
        ZStack {
            SpeedOrb(speed: reading.speed, scale: options.redline, style: options.style,
                     light: monitor.lightDial, summary: monitor.orbHovered ? reading.summary : nil,
                     floating: true, effects: options.effects, language: monitor.model.language,
                     dots: reading.lights, traffic: reading.transfer,
                     completion: monitor.lastCompletion, record: monitor.lastRecord)
                .id(appearance)
                .transition(.opacity)
        }
            .animation(reduceMotion || options.effects == .off ? nil : .easeInOut(duration: 0.22), value: appearance)
            .frame(width: d, height: d)
            .background {
                GlassBackdrop(radius: d / 2, light: monitor.lightDial)
                    .frame(width: d * 0.984, height: d * 0.984)
            }
            .modifier(DialHover(hovering: monitor.orbHovered, effects: options.effects))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private final class OrbSurface: NSHostingView<FloatingMeter> {
    private var grabPoint: CGPoint?
    private var tracking: NSTrackingArea?
    var dragging: Bool { grabPoint != nil }

    private func inside(_ point: NSPoint) -> Bool {
        let monitor = rootView.monitor
        let expands = monitor.orbHovered && monitor.options.effects != .off &&
            !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let radius = monitor.options.diameter * (expands ? DialHover.magnification : 1) / 2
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
        let monitor = rootView.monitor
        let active = (entered || dragging) && !monitor.options.ignoreClicks && window?.isVisible == true
        guard monitor.orbHovered != active else { return }
        monitor.setOrbHovered(active)
        window?.invalidateCursorRects(for: self)
    }
    override func resetCursorRects() {
        super.resetCursorRects()
        if rootView.monitor.orbHovered { addCursorRect(bounds, cursor: .openHand) }
    }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { hover(false) }
    override func mouseMoved(with event: NSEvent) {
        hover(inside(convert(event.locationInWindow, from: nil)))
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        grabPoint = event.locationInWindow
        hover(true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let grabPoint, let window else { return }
        let cursor = window.convertPoint(toScreen: event.locationInWindow)
        window.setFrameOrigin(CGPoint(x: cursor.x - grabPoint.x, y: cursor.y - grabPoint.y))
    }

    override func mouseUp(with event: NSEvent) {
        grabPoint = nil
        moved?()
        mouseMoved(with: event)
    }

    var moved: (() -> Void)?
    override func rightMouseDown(with event: NSEvent) {
        let monitor = rootView.monitor
        let menu = NSMenu()
        let language = monitor.model.language
        for mode in OrbAppearance.allCases {
            let choice = menu.addItem(withTitle: mode.title(language), action: #selector(selectAppearance(_:)),
                                      keyEquivalent: "")
            choice.target = self
            choice.representedObject = mode.rawValue
            choice.state = mode == monitor.options.appearance ? .on : .off
        }
        menu.addItem(.separator())
        let item = menu.addItem(withTitle: language.text("Hide floating meter", "隐藏悬浮球"),
                                action: #selector(hideMeter), keyEquivalent: "")
        item.target = self
        NSMenu.popUpContextMenu(menu, with: event, for: self)
        if let window { hover(inside(convert(window.mouseLocationOutsideOfEventStream, from: nil))) }
    }
    @objc private func selectAppearance(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = OrbAppearance(rawValue: raw) else { return }
        rootView.monitor.options.appearance = mode
    }
    @objc private func hideMeter() { rootView.monitor.options.floating = false }
}

/// A nonactivating utility surface, entirely independent of the dashboard window.
@MainActor
final class OrbController: NSObject {
    private unowned let monitor: LocalMonitor
    private var panel: NSPanel?
    private var targetOpacity = 0.0
    private var transition = 0

    init(monitor: LocalMonitor) {
        self.monitor = monitor
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged(_:)),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    func close() {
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
        let view = OrbSurface(rootView: FloatingMeter(monitor: monitor))
        view.sizingOptions = []
        view.moved = { [weak self] in self?.savePosition() }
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
        let frame = Self.placement(origin: panel.frame.origin, size: panel.frame.width,
                                   screen: screen.visibleFrame, snap: monitor.options.snap)
        let offset = CGPoint(x: frame.minX - screen.frame.minX, y: frame.minY - screen.frame.minY)
        monitor.options.rememberPosition(offset, on: Self.displayID(screen))
    }

    @objc private func screenChanged(_ notification: Notification) { update() }

    func update(resetPosition: Bool = false) {
        let options = monitor.options
        guard options.floating else { close(); return }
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
        let inset = (MeterOptions.panelSide(192) + size) / 2
        var origin = CGPoint(x: screen.visibleFrame.maxX - inset - 20, y: screen.visibleFrame.maxY - inset - 30)
        if let saved, saved.count == 2 {
            origin = CGPoint(x: screen.frame.minX + saved[0], y: screen.frame.minY + saved[1])
        }
        window.ignoresMouseEvents = targetOpacity == 0 || options.ignoreClicks
        // Snap when a drag ends. Reapplying snap while resizing moves the centre.
        let target = Self.placement(origin: origin, size: size, screen: screen.visibleFrame, snap: false)
        if window.frame != target { window.setFrame(target, display: true) }
    }

    func present(opacity target: Double) {
        guard let panel, target != targetOpacity else { return }
        let brightening = target > targetOpacity
        transition += 1
        let ticket = transition
        targetOpacity = target
        panel.ignoresMouseEvents = target == 0 || monitor.options.ignoreClicks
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
