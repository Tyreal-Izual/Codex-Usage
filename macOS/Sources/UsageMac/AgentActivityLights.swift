import SwiftUI

/// Agent lights represent products, not files or subprocesses. Both Claude
/// readers have separate token rows, but share one light and one network counter.
enum MeterAgent: String, CaseIterable, Identifiable {
    case codex, claude
    var id: String { rawValue }
    var name: String { self == .codex ? "Codex" : "Claude" }

    func contains(_ source: String) -> Bool {
        source == rawValue || (self == .claude && source == "desktop")
    }

    func ink(light: Bool) -> Color {
        switch self {
        case .codex: return light ? Color(red: 0.015, green: 0.64, blue: 0.43)
                                  : Color(red: 0.24, green: 0.88, blue: 0.63)
        case .claude: return light ? Color(red: 0.49, green: 0.28, blue: 0.80)
                                   : Color(red: 0.73, green: 0.57, blue: 1)
        }
    }

    /// A smooth peak and slow falloff. The dim end stays visible so one light
    /// cannot be mistaken for a stopped agent while the other is bright.
    func pulse(at seconds: Double) -> Double {
        let turn = seconds / 1.18 + (self == .codex ? 0 : 0.42)
        return pow((cos(turn * 2 * .pi) + 1) * 0.5, 1.35)
    }
}

struct OrbReadout {
    let sources: [String]
    let lights: [MeterAgent]
    let speed: Double
    let requests: Double
    let summary: OrbSummary?
    let transfer: Transfer

    init(data: JSONValue, enabled: [String], selection: String, rates: [String: Transfer] = [:]) {
        let rows = data["sources"]
        let families = MeterAgent.allCases.filter { family in
            (selection == "all" || selection == family.rawValue) && enabled.contains(where: family.contains)
        }
        let selected = enabled.filter { id in families.contains { $0.contains(id) } }
        sources = selected
        lights = families.filter { family in
            selected.contains { id in
                family.contains(id) && ((rows[id]["generating"].number ?? 0) > 0 || (rows[id]["speed"].number ?? 0) >= 0.5)
            }
        }
        speed = selected.reduce(0) { $0 + (rows[$1]["speed"].number ?? 0) }
        requests = selected.reduce(0) { $0 + (rows[$1]["requests"].number ?? 0) }
        summary = data == .null ? nil : OrbSummary(sources: selected, data: rows)
        transfer = families.compactMap { rates[$0.rawValue] }.reduce(Transfer(), +)
    }
}

struct AgentStatusIndicator: View {
    enum State { case running, idleParent, idleChild }
    let source: String
    let phase: String
    let isChild: Bool
    let effects: OrbEffects
    var light = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var state: State {
        if phase == "generating" || phase == "tools" { return .running }
        return isChild ? .idleChild : .idleParent
    }

    var body: some View {
        let agent: MeterAgent = source == "codex" ? .codex : .claude
        let animated = !reduceMotion && effects != .off
        Group {
            switch state {
            case .running:
                TimelineView(.animation(minimumInterval: 1 / 20, paused: !animated)) { timeline in
                    let pulse = animated ? agent.pulse(at: timeline.date.timeIntervalSinceReferenceDate) : 1
                    Circle().fill(agent.ink(light: light)).opacity(0.25 + 0.75 * pulse)
                }
            case .idleChild:
                Circle().fill(.secondary)
            case .idleParent:
                Circle().strokeBorder(.secondary, lineWidth: 1.25)
            }
        }
        .frame(width: 7, height: 7)
        .accessibilityHidden(true)
    }
}

struct AgentActivityLights: View {
    let sources: [MeterAgent]
    let diameter: CGFloat
    let light: Bool
    let animated: Bool

    var body: some View {
        if !sources.isEmpty {
            TimelineView(.animation(minimumInterval: 1 / 24, paused: !animated)) { timeline in
                let time = timeline.date.timeIntervalSinceReferenceDate
                let side = max(3.2, diameter * 0.031)
                HStack(spacing: max(3, diameter * 0.025)) {
                    ForEach(sources) { source in
                        let power = animated ? source.pulse(at: time) : 0.85
                        let color = source.ink(light: light)
                        Circle().fill(color)
                            .frame(width: side, height: side)
                            .opacity((light ? 0.45 : 0.30) + (light ? 0.55 : 0.70) * power)
                            .scaleEffect(0.9 + 0.21 * power)
                            .background {
                                Circle().fill(.radialGradient(
                                    colors: [color.opacity((light ? 0.36 : 0.83) * power),
                                             color.opacity(0.2 * power), .clear],
                                    center: .center, startRadius: 0, endRadius: side * 2.35
                                )).frame(width: side * 4.7, height: side * 4.7)
                            }
                    }
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

struct DialHover: ViewModifier {
    let hovering: Bool
    let effects: OrbEffects
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let magnification = 1.05

    func body(content: Content) -> some View {
        let animate = !reduceMotion && effects != .off
        content
            .scaleEffect(hovering && animate ? Self.magnification : 1)
            .animation(animate ? .spring(duration: 0.28, bounce: 0.18) : nil, value: hovering)
    }
}
