import SwiftUI

struct CostSummary {
    let requests: Int
    let unknown: Int
    let amount: Double?
    let parts: [String: Double]
    private let rows: [JSONValue]
    var priced: Int { requests - unknown }

    init(rows: [JSONValue]) {
        self.rows = rows
        requests = rows.reduce(0) { $0 + Int($1["requests"].number ?? 0) }
        unknown = rows.reduce(0) { $0 + Int($1["unknown"].number ?? 0) }
        let values = rows.compactMap { $0["cost"].number }
        amount = values.isEmpty || (requests > 0 && requests == unknown) ? nil : values.reduce(0, +)
        var sums: [String: Double] = [:]
        for row in rows {
            for (key, value) in row["costParts"].object {
                sums[key, default: 0] += value.number ?? 0
            }
        }
        parts = sums
    }

    func breakdown(_ mode: PriceMode) -> CostSummary {
        CostSummary(rows: rows.map { $0["modes"][mode.rawValue] })
    }

    static func dollars(_ amount: Double, compact: Bool = false, partial: Bool = false,
                        abbreviateAt: Double = .infinity, wholeDollars: Bool = false) -> String {
        let unit = compact ? "$" : "US$"
        if amount > 0 && amount < 0.01 { return partial ? ">" + unit + "0" : "<" + unit + "0.01" }
        let prefix = (partial ? "≥" : "") + unit
        if amount >= abbreviateAt { return prefix + MeterFormat.tokens(amount) }
        let places = wholeDollars && amount >= 100 ? 0 : 2
        let value = partial && places == 0 ? floor(amount) : amount
        return prefix + value.formatted(.number.precision(.fractionLength(places)).locale(Locale(identifier: "en_US")))
    }

    func label(compact: Bool = false) -> String {
        guard let amount else { return "—" }
        return Self.dollars(amount, compact: compact, partial: unknown > 0)
    }
}

struct CostButton: View {
    let monitor: LocalMonitor
    var source: String?
    var beforeOpen: (() -> Void)?
    @State private var presented = false

    var body: some View {
        let l = monitor.model.language
        let keys = source.map { [$0] } ?? monitor.sources
        let summary = CostSummary(rows: keys.map { monitor.data["sources"][$0] })
        let title = l.text("API equivalent", "API 等值费用")
        Button {
            if !presented { beforeOpen?() }
            presented.toggle()
        } label: {
            if source != nil {
                Text(summary.label(compact: true))
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 6) {
                    Label(title, systemImage: "banknote")
                    Spacer(minLength: 0)
                    Text(summary.label()).bold()
                    if summary.unknown > 0 {
                        Text(l.text("\(summary.unknown) unpriced", "\(summary.unknown) 笔未定价"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Image(systemName: "info.circle").foregroundStyle(MeterPalette.sky)
                }.contentShape(Rectangle())
            }
        }
        .lineLimit(1).minimumScaleFactor(0.8)
        .buttonStyle(.plain)
        .accessibilityLabel(title + " " + summary.label())
        .accessibilityHint(l.text("View today’s estimated API costs in USD", "查看今日 API 等值费用明细（美元）"))
        .popover(isPresented: $presented) {
            CostDetails(summary: summary, source: source, language: l,
                        priceDate: monitor.data["priceDate"].text, demo: monitor.model.demo)
        }
    }
}

struct CostDetails: View {
    let summary: CostSummary
    let source: String?
    let language: Language
    let priceDate: String
    let demo: Bool

    var body: some View {
        let l = language
        VStack(alignment: .leading, spacing: 11) {
            Text(l.text("Today · ", "今天 · ") + (source.map(MeterPalette.name) ?? l.text("Selected devices", "所选设备")))
                .font(.headline)
            HStack(alignment: .firstTextBaseline) {
                Text(summary.label()).font(.system(.title, design: .rounded, weight: .bold))
                Spacer()
                Text(l.text("\(summary.priced) of \(summary.requests) priced",
                            "已计价 \(summary.priced) / \(summary.requests) 笔"))
                    .font(.callout).foregroundStyle(.secondary)
            }
            if summary.priced > 0 && !summary.parts.isEmpty {
                Divider()
                part("input", l.text("Uncached input", "普通输入"), .mint)
                part("cacheRead", l.text("Cache reads", "缓存读取"), .cyan)
                part("cacheWrite", l.text("Cache writes", "缓存写入"), .purple)
                part("output", l.text("Output", "输出"), .orange)
            }
            if summary.unknown > 0 {
                Text(l.text("\(summary.unknown) requests lack a matching price and are excluded.",
                            "有 \(summary.unknown) 笔请求未匹配到单价，未计入合计。"))
                    .foregroundStyle(DashboardTheme.warning)
            }
            Divider()
            if summary.requests > 0 {
                Text(l.text("By service tier", "按加速档位")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(PriceMode.allCases) { mode in
                    let subtotal = summary.breakdown(mode)
                    if subtotal.requests > 0 {
                        HStack {
                            Text(mode.title(l))
                            Text(l.text("\(subtotal.requests) requests", "\(subtotal.requests) 笔"))
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Text(subtotal.label()).fontWeight(.semibold)
                        }
                    }
                }
                Divider()
            }
            if demo {
                Text(l.text("Demo amounts", "演示金额")).foregroundStyle(.secondary)
            } else if !priceDate.isEmpty {
                Text(l.text("USD price table · ", "美元价目表 · ") + priceDate)
            }
            Text(l.text("Estimated at the recorded model and tier. Missing prices are excluded. See Settings → Prices for rates. Actual charges depend on your plan.",
                        "按记录的模型和档位估算，未定价请求不计入。单价见「设置 → 模型价格」。实际扣款以账单为准。"))
                .foregroundStyle(.secondary)
        }
        .font(.callout).monospacedDigit().fixedSize(horizontal: false, vertical: true)
        .padding(17).frame(width: 328)
    }

    private func part(_ key: String, _ title: String, _ color: Color) -> some View {
        let amount = summary.parts[key] ?? 0
        return HStack {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(title)
            Spacer()
            Text(CostSummary.dollars(amount)).fontWeight(.medium)
        }
    }
}
