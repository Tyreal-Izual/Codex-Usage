import AppKit
import SwiftUI

/// Keeps the status menu key while the inspector floats beside its Agent row.
/// The delay lets a pointer cross the small space between the two windows.
@MainActor @Observable
final class AgentInspector {
    private(set) var selected: String?
    private(set) var pinned = false
    @ObservationIgnored private var panel: NSPanel?
    @ObservationIgnored private var reveal = PanelReveal()
    @ObservationIgnored private var frame = CGRect.zero
    @ObservationIgnored private var offset = CGVector.zero
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var hovering: String?

    func hover(_ entered: Bool, id: String, at view: NSView?, monitor: LocalMonitor) {
        guard !pinned else { return }
        if !entered {
            if hovering == id { hovering = nil; leave() }
            return
        }
        hovering = id
        pending?.cancel()
        pending = Task { [weak self, weak view] in
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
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
        selected = nil
        pinned = false
    }

    static func frame(menu: CGRect, row: CGRect, screen: CGRect) -> CGRect {
        let bounds = screen.insetBy(dx: 8, dy: 8)
        let width = min(324, bounds.width)
        let height = min(710, bounds.height)
        let right = menu.maxX + 12
        let left = menu.minX - width - 12
        let preferred = right + width <= bounds.maxX ? right : left
        let x = max(bounds.minX, min(bounds.maxX - width, preferred))
        let y = max(bounds.minY, min(row.midY - height / 2, bounds.maxY - height))
        return CGRect(x: x, y: y, width: width, height: height).integral
    }

    private func show(_ id: String, at view: NSView?, monitor: LocalMonitor, pinned: Bool) {
        guard let view, let menu = view.window, menu.isVisible, let screen = menu.screen,
              monitor.data["agents"].items.contains(where: { $0["id"].text == id }) else { return }
        if selected == id { self.pinned = pinned; return }
        close()
        selected = id
        self.pinned = pinned
        hovering = id
        let row = menu.convertToScreen(view.convert(view.bounds, to: nil))
        let bounds = Self.frame(menu: menu.frame, row: row, screen: screen.visibleFrame)
        let window = NSPanel(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.hasShadow = true
        window.level = menu.level
        window.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        let card = PerformanceCard(monitor: monitor, agentID: id) { [weak self] in self?.close() }
            .frame(width: bounds.width, height: bounds.height)
            .onHover { [weak self] entered in
                guard let self, !self.pinned else { return }
                if entered { self.pending?.cancel() } else { self.leave() }
            }
        let content = NSHostingView(rootView: card)
        content.sizingOptions = []
        window.contentView = content
        panel = window
        window.alphaValue = 0
        menu.addChildWindow(window, ordered: .above)
        frame = bounds
        offset = CGVector(dx: bounds.midX < menu.frame.midX ? 10 : -10, dy: 0)
        reveal.move(window, to: frame, offset: offset, showing: true)
    }
}

private struct RowAnchor: NSViewRepresentable {
    let view: AnchorView
    func makeNSView(context: Context) -> AnchorView { view }
    func updateNSView(_ nsView: AnchorView, context: Context) {}
}

private final class AnchorView: NSView {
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
    let inspector: AgentInspector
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
        let project = row["project"].text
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
                    Text(monitor.options.showProjects && !project.isEmpty ? project : MeterPalette.name(source))
                        .fontWeight(.semibold)
                    let status = phase == "generating" ? l.text("Generating", "生成中")
                        : phase == "tools" ? l.text("Tools", "工具") : l.text("Idle", "空闲")
                    Text([status, row["model"].text].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption2).foregroundStyle(.secondary)
                }.lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                AgentModeBadge(effort: row["effort"].text, tier: row["tier"].text)
                Text(measure).fontWeight(.semibold).frame(width: 54, alignment: .trailing)
                    .foregroundStyle(phase == "idle" ? .secondary : .primary)
                Text(row["speed"].number.map(MeterPalette.speed) ?? "—")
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
