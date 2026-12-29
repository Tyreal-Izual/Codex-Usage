import AppKit
import SwiftUI

/// Keeps the status menu key while the inspector floats beside a quota or agent row.
/// The delay lets a pointer cross the small space between the two windows.
@MainActor @Observable
final class MenuInspector {
    private(set) var selected: String?
    private(set) var pinned = false
    @ObservationIgnored private var panel: NSPanel?
    @ObservationIgnored private var reveal = PanelReveal()
    @ObservationIgnored private var frame = CGRect.zero
    @ObservationIgnored private var offset = CGVector.zero
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var hovering: String?
    @ObservationIgnored private weak var cockpitMonitor: LocalMonitor?

    @ObservationIgnored private var hoveredAnchor: ObjectIdentifier?

    func hover(_ entered: Bool, id: String, at view: NSView?, monitor: LocalMonitor) {
        guard !pinned else { return }
        if !entered {
            if hovering == id && hoveredAnchor == view.map(ObjectIdentifier.init) { hovering = nil; leave() }
            return
        }
        hovering = id
        hoveredAnchor = view.map(ObjectIdentifier.init)
        pending?.cancel()
        pending = Task { [weak self, weak view] in
            let delay = id.hasPrefix("quota-") ? 520 : id.hasPrefix("neon-") ? 350 : 180
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            self?.show(id, at: view, monitor: monitor, pinned: false)
        }
    }

    func toggle(_ id: String, at view: NSView?, monitor: LocalMonitor) {
        pending?.cancel()
        if selected == id && pinned { close() }
        else { show(id, at: view, monitor: monitor, pinned: true) }
    }

    private func leave() {
        pending?.cancel()
        pending = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(310)) } catch { return }
            self?.close()
        }
    }

    func close() {
        if let monitor = cockpitMonitor, let id = monitor.boardDetail, selected == "neon-" + id {
            monitor.boardDetail = nil
        }
        cockpitMonitor = nil
        pending?.cancel()
        pending = nil
        if let panel {
            panel.parent?.removeChildWindow(panel)
            reveal.move(panel, to: frame, offset: offset, showing: false) {
                panel.orderOut(nil)
                panel.contentView = nil
            }
            reveal = PanelReveal()
        }
        panel = nil
        hovering = nil
        hoveredAnchor = nil
        selected = nil
        pinned = false
    }

    static func frame(menu: CGRect, row: CGRect, screen: CGRect, height requested: CGFloat = 710) -> CGRect {
        let bounds = screen.insetBy(dx: 8, dy: 8)
        let width = min(324, bounds.width)
        let height = min(requested, bounds.height)
        let right = menu.maxX + 12
        let left = menu.minX - width - 12
        let preferred = right + width <= bounds.maxX ? right : left
        let x = max(bounds.minX, min(bounds.maxX - width, preferred))
        let y = max(bounds.minY, min(row.midY - height / 2, bounds.maxY - height))
        return CGRect(x: x, y: y, width: width, height: height).integral
    }

    private func show(_ id: String, at view: NSView?, monitor: LocalMonitor, pinned: Bool) {
        let cockpit = id.hasPrefix("neon-")
        guard let view, let menu = view.window, menu.isVisible, let screen = menu.screen,
              (cockpit ? monitor.neon.enabled : monitor.panelVisible), !view.visibleRect.isEmpty else { return }
        let quotaID = String(id.dropFirst("quota-".count))
        let quota = id.hasPrefix("quota-")
        if quota {
            guard monitor.quotaWindows.contains(where: { $0.id == quotaID }) else { return }
        } else if cockpit {
            guard monitor.data["board"]["agents"].items.contains(where: { "neon-" + $0["id"].text == id }) else { return }
        } else {
            guard monitor.data["agents"].items.contains(where: { $0["id"].text == id }) else { return }
        }
        if selected == id {
            self.pinned = pinned
            hovering = id
            hoveredAnchor = ObjectIdentifier(view)
            return
        }
        close()
        if cockpit {
            cockpitMonitor = monitor
            monitor.boardDetail = String(id.dropFirst("neon-".count))
        }
        selected = id
        self.pinned = pinned
        hovering = id
        hoveredAnchor = ObjectIdentifier(view)
        let row = menu.convertToScreen(view.convert(view.bounds, to: nil))
        let dock = cockpit ? monitor.activeNeonDock : nil
        let anchor = dock.map { menu.convertToScreen($0.convert($0.bounds, to: nil)) } ?? menu.frame
        let bounds = Self.frame(menu: anchor, row: row, screen: screen.visibleFrame, height: quota ? 286 : 710)
        let window = NSPanel(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.hasShadow = true
        window.level = menu.level
        window.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        let card = Group {
            if quota {
                QuotaCard(monitor: monitor, windowID: quotaID, close: { [weak self] in self?.close() })
                    .frame(width: bounds.width)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak self, weak window, weak view] height in
                        guard let self, let window, self.panel === window, let view,
                              let parent = view.window, let display = parent.screen else { return }
                        let target = Self.frame(menu: parent.frame, row: parent.convertToScreen(view.convert(view.bounds, to: nil)),
                                                screen: display.visibleFrame, height: ceil(height))
                        guard self.frame != target else { return }
                        self.frame = target
                        window.setFrame(target, display: true)
                        if window.isVisible, self.reveal.progress < 1 {
                            self.reveal.move(window, to: target, offset: self.offset, showing: true)
                        }
                    }
            } else {
                PerformanceCard(monitor: monitor, agentID: id) { [weak self] in self?.close() }
                    .frame(width: bounds.width, height: bounds.height)
            }
        }
            .onHover { [weak self] entered in
                guard let self, !self.pinned else { return }
                if entered { self.pending?.cancel() } else { self.leave() }
            }
        let content = NSHostingView(rootView: card)
        content.sizingOptions = []
        window.contentView = content
        var initial = bounds
        if quota {
            let height = ceil(content.fittingSize.height)
            if height > 0 {
                initial = Self.frame(menu: menu.frame, row: row, screen: screen.visibleFrame, height: height)
                window.setFrame(initial, display: false)
            }
        }
        panel = window
        window.alphaValue = 0
        menu.addChildWindow(window, ordered: .above)
        frame = initial
        offset = CGVector(dx: bounds.midX < menu.frame.midX ? 10 : -10, dy: 0)
        reveal.move(window, to: frame, offset: offset, showing: true) { [weak self, weak window] in
            guard let self, let window, self.panel === window else { return }
            window.setFrame(self.frame, display: true)
        }
    }
}

struct RowAnchor: NSViewRepresentable {
    let view: AnchorView
    func makeNSView(context: Context) -> AnchorView { view }
    func updateNSView(_ nsView: AnchorView, context: Context) {}
}

final class AnchorView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Only explicit speed tiers may light the badge. Reasoning effort (even
/// "ultra" or "xhigh") and the measured output rate are independent signals.
enum AgentAcceleration: String {
    case fast = "Fast"
    case superfast = "Superfast"

    init?(tier: String) {
        let token = tier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "_", with: "").replacingOccurrences(of: "-", with: "")
        switch token {
        case "priority", "fast", "highspeed": self = .fast
        case "superfast", "ultrafast": self = .superfast
        default: return nil
        }
    }

    var detail: String { self == .superfast ? "Superfast / Ultrafast" : "Fast" }
}

struct AccelerationSymbol: View {
    let mode: AgentAcceleration

    var body: some View {
        HStack(spacing: -1.5) {
            Image(systemName: "bolt.fill")
            if mode == .superfast { Image(systemName: "bolt.fill") }
        }
        .font(.system(size: 10, weight: .bold))
        .foregroundStyle(Color(red: 1, green: 0.71, blue: 0.11))
        .fixedSize()
        .help(mode.detail)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(mode.rawValue)
    }
}

struct AgentModeBadge: View {
    let effort: String
    let tier: String

    var body: some View {
        let acceleration = AgentAcceleration(tier: tier)
        if !effort.isEmpty || acceleration != nil {
            HStack(spacing: 3) {
                if !effort.isEmpty {
                    Image(systemName: "cellularbars").accessibilityHidden(true)
                    Text(effort).lineLimit(1).frame(maxWidth: 54, alignment: .leading).fixedSize()
                }
                if let acceleration { AccelerationSymbol(mode: acceleration) }
            }
            .font(.caption2.weight(.semibold))
            .padding(.vertical, 3).padding(.horizontal, 6)
            .background(.white.opacity(0.09), in: Capsule())
            .fixedSize()
            .accessibilityElement(children: .combine)
        }
    }
}

struct AgentActivityRow: View {
    let monitor: LocalMonitor
    let inspector: MenuInspector
    let row: JSONValue
    @State private var anchor = AnchorView()
    private var l: Language { monitor.model.language }
    private var id: String { row["id"].text }

    private var measure: String {
        if monitor.options.showScore {
            guard let score = row["performance"]["score"].number else { return "—" }
            return Int(score.rounded()).formatted(.number.locale(Locale(identifier: "en_US")))
        }
        if monitor.options.relativePerformance {
            return row["relative"].number.map { String(format: "%.0f%%", $0 * 100) } ?? "—"
        }
        return row["average"].number.map(MeterPalette.speed) ?? "—"
    }

    var body: some View {
        let phase = row["phase"].text
        let isChild = row["child"].flag == true
        let source = row["source"].text
        let label = AgentDisplayName(row, showProjects: monitor.options.showProjects,
                                     hardwareNames: monitor.model.hardwareNames)
        let active = inspector.selected == id
        Button {
            inspector.toggle(id, at: anchor, monitor: monitor)
        } label: {
            HStack(spacing: 6) {
                if isChild {
                    Image(systemName: "arrow.turn.down.right").font(.caption2).foregroundStyle(.tertiary)
                }
                AgentStatusIndicator(source: source, phase: phase, isChild: isChild, effects: monitor.options.effects)
                VStack(alignment: .leading, spacing: 2) {
                    Text(label.title).fontWeight(.semibold).help(label.title)
                    let status = phase == "generating" ? l.text("Generating", "生成中")
                        : phase == "tools" ? l.text("Tools", "工具") : l.text("Idle", "空闲")
                    Text([status, label.host.isEmpty ? "" : MeterPalette.name(source), row["model"].text, label.subtitleHost]
                        .filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption2).foregroundStyle(.secondary)
                }.lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                AgentModeBadge(effort: row["effort"].text, tier: row["tier"].text)
                Text(measure).fontWeight(.semibold).frame(width: 54, alignment: .trailing)
                    .foregroundStyle(phase == "idle" ? .secondary : .primary)
                Text(row["speed"].number.map { MeterPalette.liveSpeed($0, estimated: row["estimated"].flag == true) } ?? "—")
                    .fontWeight(.semibold).frame(width: 54, alignment: .trailing)
            }
            .lineLimit(1).minimumScaleFactor(0.74)
            .padding(.vertical, 4).padding(.horizontal, 6)
            .background(.white.opacity(active ? 0.095 : 0), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(RowAnchor(view: anchor))
        .padding(.horizontal, -6)
        .onHover { entered in inspector.hover(entered, id: id, at: anchor, monitor: monitor) }
        .accessibilityHint(l.text("Show performance details", "查看性能详情"))
    }
}
