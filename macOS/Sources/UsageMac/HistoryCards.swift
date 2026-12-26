import SwiftUI

struct HistoryCards: View {
    let report: HistoryReport
    let language: Language

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 11) { tiles }.environment(\.historyCompact, true)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 138), spacing: 10)], spacing: 10) { tiles }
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
        HistoryTile(title: l.text("Output tokens", "输出 token"), value: MeterFormat.tokens(t.output),
                    values: values.map(\.output), note: l.text("vs prior", "比上期"), change: comparison(t.output, prev.output))
        HistoryTile(title: l.text("Input incl. cache", "输入 token（含缓存）"), value: MeterFormat.tokens(t.input),
                    values: values.map(\.input), note: l.text("Peak ", "单日最高 ") + (date ?? "—"))
        HistoryTile(title: l.text("Requests", "请求"), value: MeterFormat.tokens(t.requests),
                    values: values.map(\.requests), note: l.text("\(report.active) active days", "活跃 \(report.active) 天"))
        HistoryTile(title: l.text("Average speed", "平均速度"), value: t.speed.map(MeterPalette.speed) ?? "—",
                    unit: "tok/s", values: values.map { $0.speed ?? 0 }, note: l.text("vs prior", "比上期"),
                    change: comparison(t.speed, prev.speed))
        HistoryTile(title: l.text("Cost · API equiv.", "费用（API 等值）"), value: t.costLabel,
                    values: values.map(\.cost), note: t.unknown > 0
                        ? l.text("\(Int(t.unknown)) unpriced", "\(Int(t.unknown)) 笔未定价")
                        : l.text("USD estimate", "美元估算"))
            .help(CostSummary.dollars(t.cost) + " · " + l.text("API equivalent, not billed spend", "API 等值估算，实际费用以账单为准"))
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
    let title: String
    let value: String
    var unit: String = ""
    let values: [Double]
    let note: String
    var change: String = ""
    @Environment(\.historyCompact) private var compact

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.callout.weight(.medium)).foregroundStyle(HistoryStyle.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(value).font(.system(size: 26, weight: .bold, design: .rounded)).monospacedDigit()
                if !unit.isEmpty { Text(unit).font(.callout.weight(.medium)).foregroundStyle(.secondary) }
            }.frame(height: 32)
            MeterTrace(values: values.count == 1 ? values + values : values, color: HistoryStyle.blue)
                .frame(height: 24).padding(.vertical, 1)
            HStack(spacing: 4) {
                Text(note).foregroundStyle(HistoryStyle.secondary)
                if !change.isEmpty {
                    Text(change).foregroundStyle(change.hasPrefix("+") ? DashboardTheme.good :
                                                 change.hasPrefix("-") ? DashboardTheme.bad : HistoryStyle.secondary)
                }
            }.font(.caption.weight(.medium))
        }
        .lineLimit(1).minimumScaleFactor(0.72)
        .padding(13).frame(minWidth: compact ? 133 : nil, maxWidth: .infinity, alignment: .leading)
        .background(HistoryStyle.surface, in: RoundedRectangle(cornerRadius: 13))
        .accessibilityElement(children: .combine)
    }
}
