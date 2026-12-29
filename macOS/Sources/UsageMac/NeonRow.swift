import SwiftUI

struct NeonPass {
    let places: Int
    let start: TimeInterval
}

/// Four monospaced digits, shared by the cockpit readout and its ranking.
enum NeonRankFormat {
    static let width: CGFloat = 30
    static let speedWidth: CGFloat = 38  // Reserve the estimate sign without shifting the columns.

    static func number(_ value: Double?) -> String {
        guard let value, value.isFinite, value >= 0 else { return "—" }
        if value.rounded() < 10_000 { return String(Int(value.rounded())) }
        for (unit, suffix) in [(1e3, "k"), (1e6, "M"), (1e9, "B"), (1e12, "T")] {
            let scaled = value / unit
            if scaled < 9.95 {
                return String(format: "%.1f", scaled).replacingOccurrences(of: ".0", with: "") + suffix
            }
            if scaled < 999.5 { return String(Int(scaled.rounded())) + suffix }
        }
        return "1P+"
    }

    static func speed(_ rate: Double, idle: String = "—", estimated: Bool = false) -> String {
        guard rate.isFinite, rate >= 0 else { return "—" }
        if rate == 0 { return idle }
        return (estimated ? "≈" : "") + (rate < 9.95 ? MeterPalette.speed(rate) : number(rate))
    }

    static func fullSpeed(_ rate: Double, _ language: Language) -> String {
        rate.formatted(.number.grouping(.never).precision(.fractionLength(0...2)).locale(language.locale)) + " tok/s"
    }
}

struct NeonRow: View {
    let row: NeonAgent
    let rank: Int?
    let share: Double
    let ink: NeonInk
    let effects: OrbEffects
    let showPerformance: Bool
    let compact: Bool
    let leader: Bool
    let expanded: Bool
    let pass: NeonPass?
    let language: Language
    @State private var hovered = false
    private var passed: Bool { motion && pass != nil }
    private var tint: Color { row.family.ink(light: ink.light) }
    private var motion: Bool { effects != .off }
    private var height: CGFloat { compact ? 24 : 32 }

    var body: some View {
        HStack(spacing: 6) {
            if let rank {
                Text(String(rank)).font(.system(size:12,weight:.bold,design:.monospaced))
                    .foregroundStyle(leader ? ink.gold : ink.dim)
                    .contentTransition(.numericText(value:Double(rank))).frame(width:17)
            } else {
                Image(systemName:"arrow.turn.down.right").font(.caption2).foregroundStyle(ink.dim).frame(width:26)
            }
            AgentStatusIndicator(source:row.source,phase:row.phase,isChild:rank == nil,effects:effects,light:ink.light)
                .frame(width:10)
            agentInfo.offset(y: compact ? -1 : 0)
            if showPerformance {
                Text(NeonRankFormat.number(row.score))
                    .font(.system(size: 11, weight:.semibold, design:.monospaced))
                    .contentTransition(.numericText(value: row.score ?? 0))
                    .foregroundStyle(row.working ? ink.score : ink.dim)
                    .minimumScaleFactor(0.7).frame(width: NeonRankFormat.width, alignment: .trailing)
            }
            Text(NeonRankFormat.speed(row.speed, estimated: row.estimated))
                .font(.system(size:12,weight:.bold,design:.monospaced))
                .contentTransition(.numericText(value:row.speed))
                .foregroundStyle(row.speed > 0 ? (passed ? ink.gold : ink.primary) : ink.dim)
                .minimumScaleFactor(0.78).frame(width: NeonRankFormat.speedWidth, alignment: .trailing)
        }
        .frame(height:height)
        .padding(.horizontal,5)
        .background {
            let base = ink.light ? Color(red: 0.94, green: 0.96, blue: 1) : Color(red: 0.065, green: 0.08, blue: 0.14)
            let fill = passed ? base : hovered ? ink.track : leader ? ink.accent.opacity(0.11) : Color.clear
            RoundedRectangle(cornerRadius:7).fill(fill)
                .overlay {
                    if leader || passed {
                        RoundedRectangle(cornerRadius:7)
                            .stroke(LinearGradient(colors:[ink.gold.opacity(0.53), tint.opacity(0.22),ink.accent.opacity(0.45)],
                                                   startPoint:.leading,endPoint:.trailing),lineWidth:0.85)
                    }
                }
        }
        .overlay(alignment:.bottomLeading) { underline }
        .overlay {
            if passed, let passTime = pass?.start {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
                    let age = max(0, timeline.date.timeIntervalSinceReferenceDate - passTime)
                    let position = 1 - pow(1 - min(1, age / 0.68), 2)
                    GeometryReader { g in
                        LinearGradient(colors: [.clear, tint.opacity(0.36), .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: g.size.width * 0.43)
                            .offset(x: g.size.width * (1.43 * position - 0.43))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .help([row.name, row.subtitleHost, MeterPalette.name(row.source), row.model, row.effort, row.tier,
               showPerformance ? row.score.map { "PERF " + String(format: "%.0f", $0.rounded()) } ?? "" : "",
               NeonRankFormat.fullSpeed(row.speed, language),
               row.estimated ? language.text("Includes an in-flight estimate", "含正在生成的估速")
                             : language.text("Measured over three seconds", "近三秒实测"),
               row.children.isEmpty ? "" : language.text("Group total including subagents", "组内合计，含子任务"),
               row.children.isEmpty ? "" : expanded ? language.text("Collapse subagents", "收起子任务") : language.text("Click to show subagents","点击展开子任务")].filter { !$0.isEmpty }.joined(separator:" · "))
    }

    private var agentInfo: some View {
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 3) {
                    Text(row.name).truncationMode(.middle).minimumScaleFactor(0.85)
                    if !row.children.isEmpty {
                        Text((expanded ? "−" : "+") + String(row.children.count)).foregroundStyle(tint).font(.caption2).fixedSize()
                    }
                    if passed, let pass {
                        Text("▲\(pass.places)").font(.system(size: 9, weight: .bold, design: .rounded))
                            .foregroundStyle(tint).fixedSize()
                            .transition(.scale.combined(with: .opacity))
                    }
                }.font(.system(size: compact ? 10 : rank == nil ? 11 : 12, weight: .semibold))
                if compact {
                    HStack(spacing: 3) {
                        Text(row.subtitleHost.isEmpty ? row.model : row.subtitleHost)
                            .font(.system(size: 8, weight: .medium)).foregroundStyle(ink.secondary)
                            .minimumScaleFactor(0.82).truncationMode(.middle)
                        Spacer(minLength: 0)
                        badge
                    }
                } else if !row.model.isEmpty || !row.subtitleHost.isEmpty {
                    Text([row.model, row.subtitleHost].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.system(size: 9, weight: .medium)).foregroundStyle(ink.secondary)
                        .minimumScaleFactor(0.82).truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !compact { badge }
        }
    }

    @ViewBuilder private var badge: some View {
        if !row.effort.isEmpty || AgentAcceleration(tier: row.tier) != nil {
            HStack(spacing: compact ? 2 : 3) {
                if !row.effort.isEmpty {
                    if !compact {
                        Image(systemName: "cellularbars").font(.system(size: 9, weight: .bold))
                    }
                    Text(row.effort).font(.system(size: compact ? 8 : 9, weight: .semibold))
                        .lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: 56)
                }
                if let fast = AgentAcceleration(tier: row.tier) { AccelerationSymbol(mode: fast) }
            }
            .padding(.vertical, compact ? 0 : 2).padding(.horizontal, compact ? 3 : 5)
            .foregroundStyle(ink.secondary)
            .background(ink.track, in: Capsule()).fixedSize()
        }
    }

    private var underline: some View {
        GeometryReader { g in
            let indent: CGFloat = rank == nil ? 48 : 39
            let w = max(0, g.size.width - indent - 5) * share
            Capsule().fill(LinearGradient(colors:[tint.opacity(0.27),tint],startPoint:.leading,endPoint:.trailing))
                .overlay {
                    if effects.hasLightning && row.phase == "generating" && w > 14 {
                        TimelineView(.animation(minimumInterval:1.0/30)) { time in
                            let phase = (time.date.timeIntervalSinceReferenceDate/1.85).truncatingRemainder(dividingBy:1)
                            Canvas { c, size in
                                let x = (size.width + 24) * phase - 12
                                let light = Gradient(colors: [.clear, .white.opacity(0.95), .clear])
                                c.fill(Path(CGRect(origin: .zero, size: size)),
                                       with: .linearGradient(light, startPoint: CGPoint(x: x - 12, y: 0),
                                                             endPoint: CGPoint(x: x + 12, y: 0)))
                            }
                        }.clipShape(Capsule())
                    }
                }
                .frame(width: w, height: compact ? 1.2 : 1.8)
                .shadow(color:tint.opacity(0.64),radius:motion ? 2.5 : 0)
                .offset(x: indent, y: g.size.height - (compact ? 1.2 : 1.8))
                .animation(motion ? .easeOut(duration:0.48) : nil,value:share)
        }.allowsHitTesting(false)
    }
}
