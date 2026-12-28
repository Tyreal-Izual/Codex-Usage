import AppKit
import SwiftUI

private struct NeonSurface: View {
    let monitor: LocalMonitor
    let history: NeonBoardHistory
    let embedded: Bool
    let allowExpansion: () -> Bool
    @State private var hovered = false
    @State private var faded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var l: Language { monitor.model.language }

    var body: some View {
        @Bindable var monitor = monitor
        let options = monitor.neon
        let scale = monitor.speedScale(for: options.source)
        let sample = monitor.model.demo
            ? NeonReading.demo(step: Int(monitor.data["timestamp"].number ?? 0), source:options.source, scale:scale)
            : NeonReading.read(monitor.data, selection:options.source, showProjects:monitor.options.showProjects,
                               available:monitor.onlineDeviceCount > 0 && monitor.sources.contains(where:{
                                   options.source == "all" || $0 == options.source || (options.source == "claude" && $0 == "desktop")
                               }), hardwareNames: monitor.model.hardwareNames)
        let dim = !embedded && options.fadeIdle && !sample.active && (!hovered || options.ignoreClicks)
        let motion = !reduceMotion && monitor.options.effects != .off
        let scope = NeonScope(source: options.source, providers: monitor.sources,
                              online: LiveDeviceStatus.contributors(devices: monitor.model.liveDevices, data: monitor.data))
        NeonBoard(value:sample, options:options, language:l, scale:scale,
                  effects:monitor.options.effects, light:monitor.neonLight, showCost:monitor.options.showCost,
                  paused: embedded && monitor.dockEffectsPaused, demo: monitor.model.demo,
                  monitor: monitor, embedded: embedded, history: history, scope: scope, allowExpansion:allowExpansion)
            .id(scope)
            .opacity(!embedded && faded ? monitor.options.fadeFraction : 1)
            .animation(motion ? .easeInOut(duration:0.28) : nil, value:faded)
            .task(id:dim) {
                if dim {
                    do { try await Task.sleep(for:.seconds(monitor.options.fadeDelay)) } catch { return }
                }
                faded = dim
            }
            .onHover { hovered = $0 }
            .contextMenu {
                Text(l.text("Neon cockpit", "霓虹坐舱"))
                Picker(l.text("Size", "大小"), selection: $monitor.neon.size) {
                    ForEach(NeonSize.allCases,id:\.self) { s in Text("\(s.rawValue) pt").tag(s) }
                }
                Picker(l.text("Source","来源"),selection:$monitor.neon.source) {
                    Text("Codex + Claude").tag("all")
                    Text("Codex").tag("codex")
                    Text("Claude").tag("claude")
                }
                Menu(l.text("Live chart range", "实时曲线范围")) {
                    Picker(l.text("Live chart range", "实时曲线范围"), selection: $monitor.neon.liveRange) {
                        ForEach(NeonLiveRange.allCases, id: \.self) { range in
                            Text(range.title(l)).tag(range)
                        }
                    }.pickerStyle(.inline)
                }
                Toggle(l.text("Auto-dock in full screen", "全屏总览自动嵌入"), isOn: $monitor.neon.autoDock)
                Toggle(l.text("Always on top","始终置顶"),isOn:$monitor.neon.alwaysOnTop)
                Divider()
                Button(l.text("Reset position","重置位置")) { monitor.resetNeonPosition() }
                Button(l.text("Hide cockpit","隐藏坐舱")) { monitor.neon.enabled = false }
            }
    }
}

struct NeonScope: Hashable {
    let source: String
    let providers: [String]
    let online: [UsageScope]
}

private final class CockpitPanel: NSPanel {
    var moved: (() -> Void)?
    private var origin: CGPoint?
    private var mouse: CGPoint?
    private var dragging = false
    private(set) var wasDrag = false
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            origin = frame.origin
            mouse = NSEvent.mouseLocation
            dragging = false
            wasDrag = false
        case .leftMouseDragged:
            if let origin, let mouse {
                let current = NSEvent.mouseLocation
                let dx = current.x - mouse.x, dy = current.y - mouse.y
                if dragging || hypot(dx,dy) > 3 {
                    dragging = true
                    wasDrag = true
                    setFrameOrigin(CGPoint(x:origin.x + dx,y:origin.y + dy))
                }
            }
        case .leftMouseUp:
            if dragging { moved?() }
            origin = nil
            mouse = nil
            dragging = false
        default: break
        }
        super.sendEvent(event)
    }
}

@MainActor
final class NeonController: NSObject {
    private unowned let monitor: LocalMonitor
    private var panel: CockpitPanel?
    // Move this same view between the two parents so the ranking, trace and
    // animations never run in a second (hidden) copy of the cockpit.
    private var surface: NSHostingView<NeonSurface>?
    private var history = NeonBoardHistory()

    private func content(embedded: Bool) -> NSHostingView<NeonSurface> {
        let root = NeonSurface(monitor: monitor, history: history, embedded: embedded) { [weak self] in
            embedded || self?.panel?.wasDrag == false
        }
        if let surface {
            if surface.rootView.embedded != embedded { surface.rootView = root }
            return surface
        }
        let view = NSHostingView(rootView: root)
        view.sizingOptions = []
        surface = view
        return view
    }

    init(monitor: LocalMonitor) {
        self.monitor = monitor
        super.init()
        NotificationCenter.default.addObserver(self, selector:#selector(screensChanged(_:)),
            name:NSApplication.didChangeScreenParametersNotification, object:nil)
    }

    func close() {
        panel?.orderOut(nil)
        panel?.contentView = nil
        surface?.removeFromSuperview()
        surface = nil
        history = NeonBoardHistory()
        panel = nil
    }

    @objc private func screensChanged(_ note: Notification) { update() }

    static func fit(center: CGPoint, side: CGFloat, screen: CGRect, avoid: CGRect?, snap: Bool) -> CGRect {
        fit(center: center, side: side, screen: screen, obstacles: avoid.map { [$0] } ?? [], snap: snap)
    }

    static func fit(center: CGPoint, side: CGFloat, screen: CGRect, obstacles: [CGRect], snap: Bool) -> CGRect {
        let usable = screen.insetBy(dx:12,dy:12)
        func clamp(_ origin: CGPoint) -> CGRect {
            var x = max(usable.minX,min(usable.maxX-side,origin.x))
            var y = max(usable.minY,min(usable.maxY-side,origin.y))
            if snap {
                if x-usable.minX < 12 { x = usable.minX }
                if y-usable.minY < 12 { y = usable.minY }
                if usable.maxX-x-side < 12 { x = usable.maxX-side }
                if usable.maxY-y-side < 12 { y = usable.maxY-side }
            }
            return CGRect(x:x,y:y,width:side,height:side)
        }
        let first = clamp(CGPoint(x:center.x-side/2,y:center.y-side/2))
        let nearby = obstacles.filter { screen.intersects($0) }
        guard nearby.contains(where: first.intersects) else { return first }
        let xs = [first.minX] + nearby.flatMap { [$0.minX - side - 12, $0.maxX + 12] }
        let ys = [first.minY] + nearby.flatMap { [$0.minY - side - 12, $0.maxY + 12] }
        let choices = xs.flatMap { x in ys.map { y in clamp(CGPoint(x: x, y: y)) } }
        func distance(_ rect: CGRect) -> CGFloat { hypot(rect.midX-center.x, rect.midY-center.y) }
        return choices.filter { frame in !nearby.contains(where: frame.intersects) }
            .min { distance($0) < distance($1) } ?? first
    }

    private func save() {
        guard let panel, let screen = panel.screen else { return }
        let id = OrbController.displayID(screen)
        let frame = Self.fit(center:CGPoint(x:panel.frame.midX,y:panel.frame.midY),
                             side:monitor.neon.size.side,screen:screen.visibleFrame,obstacles:monitor.orbFrames,snap:true)
        var updated = monitor.neon
        updated.display = id
        updated.positions[id] = CGPoint(x:frame.midX-screen.frame.minX, y:frame.midY-screen.frame.minY)
        monitor.neon = updated
        update()
    }

    func update(reset: Bool = false) {
        let options = monitor.neon
        guard options.enabled else { close(); return }
        if let dock = monitor.activeNeonDock {
            panel?.orderOut(nil)
            panel?.contentView = nil
            let view = content(embedded: true)
            if view.superview !== dock {
                view.removeFromSuperview()
                view.frame = dock.bounds
                view.autoresizingMask = [.width, .height]
                dock.addSubview(view)
            }
            return
        }
        let screens = NSScreen.screens
        let preferred = options.display.flatMap { id in screens.first { OrbController.displayID($0) == id } }
        guard let screen = (reset ? nil : preferred ?? panel?.screen) ?? NSScreen.main ?? screens.first else { return }
        let side = options.size.side
        let screenID = OrbController.displayID(screen)
        let center = options.positions[screenID].map {
            CGPoint(x:screen.frame.minX+$0.x,y:screen.frame.minY+$0.y)
        } ?? CGPoint(x:screen.visibleFrame.maxX-side/2-17, y:screen.visibleFrame.maxY-side/2-24)
        let board = Self.fit(center:center,side:side,screen:screen.visibleFrame,obstacles:monitor.orbFrames,snap:false)
        let rect = board.insetBy(dx:-NeonBoard.margin, dy:-NeonBoard.margin)
        let window: CockpitPanel
        if let panel { window = panel }
        else {
            window = CockpitPanel(contentRect:rect,styleMask:[.borderless,.nonactivatingPanel],
                                  backing:.buffered,defer:false)
            window.isReleasedWhenClosed = false
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hidesOnDeactivate = false
            window.hasShadow = false
            window.acceptsMouseMovedEvents = true
            window.moved = { [weak self] in self?.save() }
            panel = window
        }
        let view = content(embedded: false)
        if window.contentView !== view {
            view.removeFromSuperview()
            window.contentView = view
        }
        window.ignoresMouseEvents = options.ignoreClicks
        window.level = options.alwaysOnTop ? .floating : .normal
        if options.allSpaces {
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        } else if !options.autoDock {
            // A manual pop-out can appear in the current full-screen Space
            // without opting into every desktop.
            window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        } else {
            window.collectionBehavior = [.ignoresCycle]
        }
        if window.frame != rect { window.setFrame(rect,display:true) }
        if !window.isVisible {
            window.alphaValue = 0
            window.orderFrontRegardless()
        }
        if window.alphaValue != options.opacity {
            NSAnimationContext.runAnimationGroup { c in
                c.duration = monitor.options.effects == .off || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.2
                window.animator().alphaValue = options.opacity
            }
        }
    }
}
