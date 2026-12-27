import SwiftUI

struct HistoryChart: View {
    let report: HistoryReport
    @Binding var metric: HistoryMetric
    let language: Language
    let remoteOnly: Bool
    var overview = false
    @State private var cursor: Int?
    private var l: Language { language }
    private var sources: [HistorySource] { metric == .network ? report.trafficSources : report.sources }
    private var empty: Bool {
        switch metric {
        case .output: report.total.requests == 0
        case .cost: report.total.amount == nil
        case .network: !report.days.contains { $0.traffic != nil }
        }
    }

    var body: some View {
        Group {
            if overview {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 4) {
                        legend
                        Spacer(minLength: 0)
                        if metric == .network {
                            Text(l.text("Local samples", "本机采样"))
                                .font(.caption).foregroundStyle(DashboardTheme.muted)
                                .help(l.text("This Mac only. Claude Code and Desktop share one traffic counter.",
                                             "仅含本机采样，Claude Code 和 Desktop 共用流量计数。"))
                        } else {
                            speedKey
                        }
                    }
                    .lineLimit(1).minimumScaleFactor(0.85)
                    Group {
                        if empty { emptyState } else { plot }
                    }
                    .frame(maxWidth: .infinity, minHeight: 110, idealHeight: 110, maxHeight: .infinity)
                }
            } else {
                fullChart
            }
        }
        .onChange(of: metric) { cursor = nil }
        .onChange(of: report.span) { cursor = nil }
    }

    private var fullChart: some View {
        VStack(alignment: .leading, spacing: 13) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { picker; legend; Spacer(minLength: 0); speedKey }
                VStack(alignment: .leading, spacing: 10) {
                    HStack { picker; Spacer(minLength: 0); speedKey }
                    legend
                }
            }
            if empty {
                emptyState.frame(maxWidth: .infinity, minHeight: 240)
            } else {
                plot.frame(height: 260)
            }
            if metric == .network {
                Text(l.text("Mac process samples only. Claude Code and Desktop share one traffic counter. Missing days have no samples.",
                            "仅含此 Mac 已采样的进程流量。Claude Code 和 Desktop 共用一个计数器。空白日期没有采样。"))
                    .font(.caption).foregroundStyle(DashboardTheme.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16).dashboardSurface()
    }

    private var picker: some View {
        HistoryMetricPicker(metric: $metric, language: l, remoteOnly: remoteOnly)
    }

    private func name(_ source: HistorySource) -> String {
        metric == .network && source == .claude ? "Claude" : source.title(l)
    }

    private var legend: some View {
        HStack(spacing: overview ? 10 : 11) {
            ForEach(sources) { source in
                HStack(spacing: overview ? 4 : 5) {
                    RoundedRectangle(cornerRadius: 2).fill(source.color).frame(width: overview ? 8 : 9, height: overview ? 8 : 9)
                    Text(name(source))
                }
            }
        }.font(.caption.weight(.medium)).foregroundStyle(DashboardTheme.muted).fixedSize(horizontal: !overview, vertical: true)
    }

    @ViewBuilder private var speedKey: some View {
        if metric != .network {
            HStack(spacing: 6) {
                Rectangle().fill(.white.opacity(0.75)).frame(width: 19, height: 1.5)
                    .overlay(Circle().fill(.white).frame(width: 5, height: 5))
                Text(l.text("Avg. speed (tok/s)", "平均速度 (tok/s)"))
            }.font(.caption).foregroundStyle(DashboardTheme.muted).fixedSize(horizontal: !overview, vertical: true)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 9) {
            Image(systemName: metric == .network ? "arrow.up.arrow.down" : "chart.bar").font(.title)
            Text(metric == .network ? l.text("No traffic samples for this period", "这段时间没有流量记录")
                 : metric == .cost ? l.text("No priced requests", "这段时间没有可计价的请求")
                 : l.text("No activity for these dates", "所选日期暂无用量"))
                .font(.headline)
            if metric == .network {
                SettingsLink { Text(l.text("Open network settings", "打开设置查看网络流量")) }
            }
        }.foregroundStyle(DashboardTheme.muted)
    }

    private var plot: some View {
        GeometryReader { geo in
            let graph = DailyPlot(days: report.days, sources: sources, metric: metric, language: l, size: geo.size, compact: overview)
            Canvas { context, _ in graph.draw(&context, cursor: cursor) }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point): cursor = graph.index(point.x)
                    case .ended: cursor = nil
                    }
                }
                .accessibilityLabel(metric.title(l))
                .accessibilityValue(report.days.map { day in
                    day.id + " " + (metric == .network && day.traffic == nil ? "—" : graph.format(graph.sum(day)))
                }.joined(separator: ", "))
            if let cursor, report.days.indices.contains(cursor) {
                tooltip(report.days[cursor], graph)
                    .frame(width: 206)
                    .fixedSize(horizontal: false, vertical: true)
                    .position(x: graph.x(cursor) < geo.size.width/2 ? min(geo.size.width-106, graph.x(cursor)+121)
                              : max(106, graph.x(cursor)-121), y: overview ? min(geo.size.height/2, geo.size.height - 90) : geo.size.height/2)
                    .allowsHitTesting(false)
            }
        }
    }

    private func tooltip(_ day: HistoryDay, _ graph: DailyPlot) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(day.date.formatted(.dateTime.year().month().day().weekday().locale(l.locale))).font(.headline)
            ForEach(sources) { source in
                let row = day.bySource[source]
                HStack {
                    Circle().fill(source.color).frame(width: 7, height: 7)
                    Text(name(source))
                    Spacer()
                    if metric == .network {
                        Text(day.transfer[source] == nil ? "—" : graph.format(day.value(.network, source)))
                    } else if metric == .cost {
                        Text(row?.costLabel ?? "—")
                    } else {
                        Text(Int(row?.output ?? 0).formatted(.number.locale(l.locale)))
                    }
                }
            }
            Divider()
            if metric == .network {
                if let traffic = day.traffic {
                    Text("↓ " + graph.format(traffic.down) + "   ↑ " + graph.format(traffic.up))
                } else { Text(l.text("No sample", "未采样")) }
            } else {
                HStack {
                    Text(l.text("Average speed", "平均速度"))
                    Spacer()
                    Text(day.total.speed.map { MeterPalette.speed($0) + " tok/s" } ?? "—")
                }
                Text(l.text("\(Int(day.total.requests)) requests", "\(Int(day.total.requests)) 次请求") + " · " + day.total.costLabel)
                    .foregroundStyle(.secondary)
            }
        }.font(.callout).monospacedDigit().padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(.white.opacity(0.13)))
        .shadow(color: .black.opacity(0.24), radius: 9, y: 4)
    }
}

private struct DailyPlot {
    let days: [HistoryDay]
    let sources: [HistorySource]
    let metric: HistoryMetric
    let language: Language
    let size: CGSize
    let compact: Bool
    private var left: CGFloat { metric == .network ? (compact ? 53 : 58) : (compact ? 40 : 46) }
    private var bottom: CGFloat { size.height - (compact ? 19 : 24) }
    private var top: CGFloat { compact ? 18 : 25 }
    private var span: CGFloat { bottom - top }
    private var width: CGFloat { max(1, size.width-left-(metric == .network ? 7 : (compact ? 27 : 33))) }
    private var step: CGFloat { width / CGFloat(days.count) }
    func x(_ i: Int) -> CGFloat { left + step*(CGFloat(i)+0.5) }
    func index(_ x: CGFloat) -> Int? {
        guard x >= left && x <= left+width else { return nil }
        return min(days.count-1, Int((x-left)/step))
    }
    func sum(_ day: HistoryDay) -> Double { sources.reduce(0) { $0 + day.value(metric, $1) } }
    func format(_ value: Double) -> String {
        switch metric {
        case .output: return MeterFormat.tokens(value).replacingOccurrences(of: #"[.]0+(?=[kMB])"#, with: "", options: .regularExpression)
        case .cost: return value >= 1000 ? "$" + MeterFormat.tokens(value) : value >= 10 ? "$" + String(Int(value.rounded())) : CostSummary.dollars(value, compact: true)
        case .network: return ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .file)
        }
    }
    private func scale(_ peak: Double) -> Double {
        guard peak > 0 else { return 1 }
        let order = pow(10, floor(log10(peak / 3)))
        return ([1.0, 1.5, 2, 2.5, 3, 4, 5, 7.5, 10].first { $0 * order * 3 >= peak } ?? 10) * order * 3
    }

    func draw(_ c: inout GraphicsContext, cursor: Int?) {
        let ceiling = scale(days.map(sum).max() ?? 0)
        let speedLimit = max(3, scale(days.compactMap { $0.total.speed }.max() ?? 0))
        let barWidth = max(1, min(52, step * 0.68))
        let sequence = days.indices
        func label(_ s: String) -> Text {
            Text(s).font(.system(size: compact ? 10 : 11, weight: .medium)).foregroundStyle(DashboardTheme.muted).monospacedDigit()
        }
        for n in 0...3 {
            let amount = Double(n)/3
            let y = bottom - span * amount
            var guide = Path()
            guide.move(to: .init(x: left, y: y))
            guide.addLine(to: .init(x: left+width, y: y))
            c.stroke(guide, with: .color(.white.opacity(n == 0 ? 0.25 : 0.12)), lineWidth: 0.7)
            c.draw(label(n == 0 ? "0" : format(ceiling * amount)), at: .init(x:left-6,y:y), anchor:.trailing)
            if metric != .network {
                c.draw(label(String(Int((speedLimit * amount).rounded()))), at:.init(x:left+width+7,y:y), anchor:.leading)
            }
        }
        let tick = max(1, Int(ceil(44/step)))
        var curve = Path()
        var points: [CGPoint] = []
        var previous: CGPoint?
        let cal = HistorySpan.calendar
        let inProgress = days.last.map { cal.isDateInToday($0.date) } == true
        let captionY: CGFloat = compact ? 6 : 9
        let captionEnd = left + width - (inProgress ? 76 : 0)
        if inProgress {
            let caption = language.text("In progress", "进行中")
            c.draw(label(caption), at: .init(x: left + width, y: captionY), anchor: .trailing)
        }
        var nextLabel = left
        let monthStarts = sequence.filter { $0 == 0 || cal.component(.day, from: days[$0].date) == 1 }
        for (position, start) in monthStarts.enumerated() {
            let px = left + CGFloat(start) * step
            let end = position + 1 < monthStarts.count ? left + CGFloat(monthStarts[position+1]) * step : captionEnd
            guard px >= nextLabel, end - px >= 29, captionEnd - px >= 29 else { continue }
            c.draw(label(days[start].date.formatted(.dateTime.month(.abbreviated).locale(language.locale))),
                   at: .init(x:px+2,y:captionY), anchor:.leading)
            nextLabel = px + 34
        }
        for i in sequence {
            let day = days[i], cx = x(i)
            if (days.count-1-i).isMultiple(of: tick) {
                let text = day.date.formatted(.dateTime.month(.defaultDigits).day().locale(language.locale))
                c.draw(label(text), at: .init(x: min(cx, size.width - 18), y: bottom + (compact ? 11 : 14)))
            }
            if i == 0 || cal.component(.day, from: day.date) == 1 {
                let px = cx-step/2
                if i != 0 {
                    var separator = Path()
                    separator.move(to: .init(x:px,y:top))
                    separator.addLine(to: .init(x:px,y:bottom))
                    c.stroke(separator, with:.color(.white.opacity(0.28)), style:StrokeStyle(lineWidth:0.7,dash:[3,3]))
                }
            }
            let h = span * sum(day)/ceiling
            let bounds = CGRect(x: cx-barWidth/2, y: bottom-h, width: barWidth, height: h)
            if h > 0 {
                var bars = c
                let radius = min(4,barWidth/3,h/2)
                bars.clip(to: Path(roundedRect: bounds, cornerRadius: radius))
                var y = bottom
                for source in sources {
                    let dh = span * day.value(metric,source)/ceiling
                    if dh > 0 {
                        y -= dh
                        let rect = CGRect(x: bounds.minX, y: y, width: barWidth, height: dh+0.25)
                        bars.fill(Path(rect),with:.color(source.color.opacity(cursor == nil || cursor == i ? 1 : 0.55)))
                    }
                }
                if cal.isDateInToday(day.date) {
                    var stripe = Path()
                    for x0 in stride(from: bounds.minX-h, through: bounds.maxX, by: 5) {
                        stripe.move(to: .init(x:x0,y:bottom))
                        stripe.addLine(to: .init(x:x0+h,y:bottom-h))
                    }
                    bars.stroke(stripe, with:.color(.black.opacity(0.36)),lineWidth:2)
                }
            }
            if metric != .network, let speed = day.total.speed {
                let p = CGPoint(x: cx, y: bottom - span * speed / speedLimit)
                if let prev = previous {
                    curve.addCurve(to:p, control1:.init(x:prev.x + step*0.42,y:prev.y),
                                   control2:.init(x:p.x-step*0.42,y:p.y))
                } else { curve.move(to:p) }
                points.append(p)
                previous = p
            } else { previous = nil }
        }
        if metric != .network {
            c.stroke(curve,with:.color(.white.opacity(0.83)),lineWidth: compact ? 1.35 : 1.55)
            for point in points where step >= 8 || days.count == 1 {
                let r: CGFloat = step >= 15 ? (compact ? 2.7 : 3.1) : 2.1
                let dot = Path(ellipseIn: CGRect(x: point.x-r, y: point.y-r, width: r*2, height: r*2))
                c.fill(dot, with:.color(.white))
                c.stroke(dot,with:.color(DashboardTheme.panelStrong),lineWidth:1.3)
            }
        }
        if let cursor, days.indices.contains(cursor) {
            var hair = Path()
            hair.move(to:.init(x:x(cursor),y:top))
            hair.addLine(to:.init(x:x(cursor),y:bottom))
            c.stroke(hair,with:.color(.white.opacity(0.5)),style:StrokeStyle(lineWidth:1,dash:[2,3]))
        }
    }
}
