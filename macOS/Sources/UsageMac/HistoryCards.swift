import SwiftUI

struct HistoryCards: View {
    let report: HistoryReport
    let language: Language
    var overview = false

    var body: some View {
        if overview {
            HStack(spacing: 0) { tiles }.padding(.horizontal, -6)
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 11) { tiles }.environment(\.historyCompact, true)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 138), spacing: 10)], spacing: 10) { tiles }
            }
        }
    }

    @ViewBuilder private var separator: some View {
        if overview {
            Rectangle().fill(.white.opacity(0.08)).frame(width: 0.6, height: 58)
                .accessibilityHidden(true)
        }
    }

    private func comparison(_ value: Double?, _ old: Double?) -> String {
        guard let value, let old, old > 0 else { return "—" }
        let percent = (value/old-1)*100
        return abs(percent) < 0.5 ? "0%" : String(format: "%+.0f%%", percent)
    }

    @ViewBuilder private var tiles: some View {
        let l = language
        let t = report.total, prev = report.previous
        let values = report.days.map(\.total)
        let peak = report.days.max { $0.total.input < $1.total.input }
        let date = t.input > 0 ? peak?.date.formatted(.dateTime.month(.defaultDigits).day().locale(l.locale)) : nil
        let cost = t.amount.map { CostSummary.dollars($0, compact: true, partial: t.unknown > 0,
                                                    abbreviateAt: overview ? 1_000 : 10_000) } ?? "—"
        let fullCost = t.amount.map { CostSummary.dollars($0, partial: t.unknown > 0) } ?? "—"
        HistoryTile(overview: overview, title: overview ? l.text("Output", "输出") : l.text("Output tokens", "输出 token"),
                    value: MeterFormat.tokens(t.output), values: values.map(\.output),
                    note: l.text("vs prior", "比上期"), change: comparison(t.output, prev.output))
        separator
        HistoryTile(overview: overview, title: overview ? l.text("Input + cache", "含缓存输入") : l.text("Input incl. cache", "输入 token（含缓存）"),
                    value: MeterFormat.tokens(t.input), values: values.map(\.input),
                    note: l.text("Peak ", overview ? "峰值 " : "单日最高 ") + (date ?? "—"))
            .help(l.text("Input tokens including cache", "输入 token（含缓存）"))
        separator
        HistoryTile(overview: overview, title: l.text("Requests", "请求"), value: MeterFormat.tokens(t.requests),
                    values: values.map(\.requests), note: l.text("\(report.active) active days", "活跃 \(report.active) 天"))
        separator
        HistoryTile(overview: overview, title: l.text(overview ? "Avg. speed" : "Average speed", "平均速度"),
                    value: t.speed.map(MeterPalette.speed) ?? "—", unit: "tok/s", values: values.map { $0.speed ?? 0 },
                    note: l.text("vs prior", "比上期"), change: comparison(t.speed, prev.speed))
        separator
        HistoryTile(overview: overview, title: overview ? l.text("API equiv.", "API 等值") : l.text("Cost · API equiv.", "费用（API 等值）"),
                    value: cost, values: values.map(\.cost), note: t.unknown > 0
                        ? l.text("\(Int(t.unknown)) unpriced", "\(Int(t.unknown)) 笔未定价")
                        : l.text(overview ? "USD est." : "USD estimate", "美元估算"))
            .help(fullCost + " · " + l.text("API equivalent estimate", "API 等值估算，实际费用以账单为准"))
    }
}

private struct CompactKey: EnvironmentKey { static let defaultValue = false }
private extension EnvironmentValues {
    var historyCompact: Bool {
        get { self[CompactKey.self] }
        set { self[CompactKey.self] = newValue }
    }
}

private struct HistoryTile: View {
    let overview: Bool
    let title: String
    let value: String
    var unit: String = ""
    let values: [Double]
    let note: String
    var change: String = ""
    @Environment(\.historyCompact) private var compact

    var body: some View {
        VStack(alignment: .leading, spacing: overview ? 3 : 7) {
            Text(title).font((overview ? Font.caption : .callout).weight(.medium)).foregroundStyle(DashboardTheme.muted)
            HStack(alignment: .firstTextBaseline, spacing: overview ? 2 : 4) {
                Text(value).font(.system(size: overview ? 17 : 26, weight: .bold, design: .rounded)).monospacedDigit()
                if !unit.isEmpty { Text(unit).font(overview ? .system(size: 9, weight: .medium) : .callout.weight(.medium)).foregroundStyle(.secondary) }
            }.frame(height: overview ? 20 : 32)
            MeterTrace(values: values.count == 1 ? values + values : values, color: DashboardTheme.accent)
                .frame(height: overview ? 14 : 24).padding(.vertical, 1)
            HStack(spacing: overview ? 3 : 4) {
                Text(note).foregroundStyle(DashboardTheme.muted)
                if !change.isEmpty {
                    Text(change).foregroundStyle(change.hasPrefix("+") ? DashboardTheme.good :
                                                 change.hasPrefix("-") ? DashboardTheme.bad : DashboardTheme.muted)
                }
            }.font(overview ? .system(size: 9.5, weight: .medium) : .caption.weight(.medium))
        }
        .lineLimit(1).minimumScaleFactor(0.72)
        .padding(.horizontal, overview ? 7 : 13).padding(.vertical, overview ? 0 : 13)
        .frame(minWidth: compact ? 133 : nil, maxWidth: .infinity, alignment: .leading)
        .background {
            if !overview { Color.clear.dashboardSurface() }
        }
        .accessibilityElement(children: .combine)
    }
}
