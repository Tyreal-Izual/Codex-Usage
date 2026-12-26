import SwiftUI

struct MeterTrace: View {
    let values: [Double]
    var limit: Double? = nil
    var color: Color = MeterPalette.sky
    var mirrored = false
    var grid = false
    var estimates: [Double] = []

    var body: some View {
        Canvas { context, size in
            let top = max(0.001, limit ?? values.max() ?? 1)
            let baseline = mirrored ? 0.0 : size.height
            if grid {
                for row in [0.0, 0.5, 1.0] {
                    var guide = Path()
                    guide.move(to: CGPoint(x: 0, y: row * size.height))
                    guide.addLine(to: CGPoint(x: size.width, y: row * size.height))
                    context.stroke(guide, with: .color(.white.opacity(0.19)),
                                   style: StrokeStyle(lineWidth: 0.75, dash: row < 1 ? [1.5, 3] : []))
                }
            }
            guard values.count > 1 else { return }
            var line = Path()
            for (i, value) in values.enumerated() {
                let height = min(1, max(0, value / top)) * size.height
                let point = CGPoint(x: size.width * Double(i) / Double(values.count - 1),
                                    y: mirrored ? height : baseline - height)
                if i == 0 { line.move(to: point) } else { line.addLine(to: point) }
            }
            var area = line
            area.addLine(to: CGPoint(x: size.width, y: baseline))
            area.addLine(to: CGPoint(x: 0, y: baseline))
            area.closeSubpath()
            let gradient = Gradient(colors: [color.opacity(0.32), color.opacity(0.025)])
            context.fill(area, with: .linearGradient(gradient, startPoint: CGPoint(x: 0, y: size.height - baseline),
                                                    endPoint: CGPoint(x: 0, y: baseline)))
            guard grid, estimates.count == values.count else {
                context.stroke(line, with: .color(color), lineWidth: 1.2)
                return
            }
            let dx = size.width / Double(values.count - 1)
            var measured = Path(), predicted = Path(), band = Path()
            func at(_ i: Int, base: Bool = false) -> CGPoint {
                let y = values[i] - (base ? estimates[i] : 0)
                return CGPoint(x: Double(i) * dx, y: size.height * (1 - max(0, min(1, y / top))))
            }
            for i in 1..<values.count {
                if estimates[i] > 0 || estimates[i-1] > 0 {
                    predicted.move(to: at(i-1))
                    predicted.addLine(to: at(i))
                    band.move(to: at(i-1))
                    band.addLine(to: at(i))
                    band.addLine(to: at(i, base: true))
                    band.addLine(to: at(i-1, base: true))
                    band.closeSubpath()
                } else {
                    measured.move(to: at(i-1))
                    measured.addLine(to: at(i))
                }
            }
            if !band.isEmpty {
                var stripe = context
                stripe.clip(to: band)
                var hatch = Path()
                for x in stride(from: 0.0, through: size.width + size.height, by: 6) {
                    hatch.move(to: CGPoint(x: x, y: 0))
                    hatch.addLine(to: CGPoint(x: x - size.height, y: size.height))
                }
                stripe.stroke(hatch, with: .color(color.opacity(0.45)), lineWidth: 0.75)
                context.stroke(predicted, with: .color(color), style: StrokeStyle(lineWidth: 1.45, dash: [4, 2]))
            }
            context.stroke(measured, with: .color(color), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            let end = at(values.count - 1)
            for radius: CGFloat in [5, 2.7] {
                let rect = CGRect(x: end.x - radius, y: end.y - radius, width: 2 * radius, height: 2 * radius)
                context.fill(Path(ellipseIn: rect), with: .color(color.opacity(radius > 3 ? 0.25 : 1)))
            }
        }.accessibilityHidden(true)
    }
}

/// The crosshair and dot use the same sample coordinates as MeterTrace.
struct ChartFocus {
    let index: Int
    let x: CGFloat

    init?(hover: CGFloat, width: CGFloat, count: Int) {
        guard width.isFinite, width > 0, hover.isFinite, count > 0 else { return nil }
        let last = CGFloat(count - 1)
        index = Int((min(1, max(0, hover / width)) * last).rounded())
        x = width * CGFloat(index) / max(1, last)
    }
}

struct ActivityGraph: View {
    @Bindable var monitor: LocalMonitor
    @State private var hover: CGFloat?
    var body: some View {
        let language = monitor.model.language
        let points = monitor.data["history"].items.suffix(monitor.options.minutes * 60).map { $0.number ?? 0 }
        let estimates = monitor.data["estimatedHistory"].items.suffix(points.count).map { $0.number ?? 0 }
        let highest = points.max() ?? 0
        let scale = max(10, ceil(highest / 10) * 10)
        VStack(spacing: 16) {
            HStack {
                Text(language.text("Live", "实时")).fontWeight(.semibold)
                if estimates.contains(where: { $0 > 0 }) {
                    HStack(spacing: 4) {
                        Path { p in
                            p.move(to: CGPoint(x: 0, y: 1))
                            p.addLine(to: CGPoint(x: 15, y: 1))
                        }.stroke(style: StrokeStyle(lineWidth: 1.3, dash: [3, 2])).frame(width: 15, height: 2)
                        Text(language.text("Estimated", "估算中")).font(.caption.weight(.semibold))
                    }.foregroundStyle(.secondary)
                }
                Spacer()
                Picker(language.text("Time range", "时间范围"), selection: $monitor.options.minutes) {
                    ForEach([1, 2, 5], id: \.self) { Text("\($0)" + language.text(" min", " 分")).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).frame(width: 152)
            }
            HStack(spacing: 10) {
                GeometryReader { geo in
                    MeterTrace(values: points, limit: scale, color: DashboardTheme.accent, grid: true, estimates: estimates)
                        .overlay(alignment: .topLeading) {
                            if let hover, let focus = ChartFocus(hover: hover, width: geo.size.width, count: points.count) {
                                let value = points[focus.index]
                                let time = floor(monitor.data["timestamp"].number ?? 0) - Double(points.count - focus.index)
                                let date = Date(timeIntervalSince1970: time)
                                let y = geo.size.height * (1 - value / scale)
                                let margin = min(74, geo.size.width / 2)
                                ZStack(alignment: .topLeading) {
                                    Rectangle().fill(.white.opacity(0.36)).frame(width: 1, height: geo.size.height)
                                        .position(x: focus.x, y: geo.size.height / 2)
                                    Circle().fill(MeterPalette.mint).frame(width: 7, height: 7)
                                        .position(x: focus.x, y: y)
                                    Text(date.formatted(.dateTime.hour().minute().second().locale(language.locale)) + "   " + MeterPalette.speed(value) + " tok/s")
                                        .font(.caption.weight(.semibold)).monospacedDigit()
                                        .lineLimit(1).minimumScaleFactor(0.8)
                                        .padding(.horizontal, 7).padding(.vertical, 4)
                                        .background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 6))
                                        .frame(width: margin * 2)
                                        .position(x: min(geo.size.width - margin, max(margin, focus.x)),
                                                  y: y < 28 ? geo.size.height - 12 : 12)
                                }
                                .frame(width: geo.size.width, height: geo.size.height)
                                .allowsHitTesting(false)
                            }
                        }
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            if case .active(let p) = phase { hover = p.x } else { hover = nil }
                        }
                }
                VStack(alignment: .trailing) {
                    Text(MeterPalette.speed(scale))
                    Spacer()
                    Text(MeterPalette.speed(scale / 2))
                    Spacer()
                    Text("0")
                }.font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
            .frame(height: 88)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(language.text("Peak in range", "区间峰值") + " \(MeterPalette.speed(highest)) tok/s")
        }
    }
}

enum MeterFormat {
    static func tokens(_ total: Double) -> String {
        for (divisor, unit) in [(1e9, "B"), (1e6, "M"), (1e3, "k")] where total >= divisor {
            return String(format: total >= divisor * 10 ? "%.1f" : "%.2f", total / divisor) + unit
        }
        return String(Int(total))
    }

}

struct SystemMeters: View {
    let monitor: LocalMonitor
    var body: some View {
        let language = monitor.model.language
        let memory = monitor.samples.last?.memory
        let size = MacSample.bytes / 1_073_741_824
        VStack(alignment: .leading, spacing: 13) {
            Text(language.text("System usage", "系统使用率")).fontWeight(.semibold)
            HStack(spacing: 22) {
                metric("CPU", \.cpu, MeterPalette.sky,
                       "\(ProcessInfo.processInfo.activeProcessorCount)" + language.text(" logical cores", " 个逻辑处理器"))
                metric(language.text("Memory", "内存"), \.memory, MeterPalette.lilac,
                       memory.map { String(format: "%.1f / %.1f GB", $0 * size, size) } ?? "—")
            }
        }
    }

    private func metric(_ title: String, _ key: KeyPath<MacSample, Double?>, _ color: Color, _ detail: String) -> some View {
        let values = monitor.samples.compactMap { $0[keyPath: key] }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).foregroundStyle(.secondary)
                Spacer()
                Text(values.last.map { String(format: "%.0f%%", $0 * 100) } ?? "—")
                    .font(.system(.title3, design: .rounded, weight: .bold))
            }
            MeterTrace(values: values,
                       limit: 1, color: color).frame(height: 33)
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct NetworkMeters: View {
    let monitor: LocalMonitor
    var body: some View {
        let language = monitor.model.language
        let samples = monitor.samples
        let down = samples.compactMap(\.down), up = samples.compactMap(\.up)
        let limit = max(1000, down.max() ?? 0, up.max() ?? 0)
        VStack(spacing: 10) {
            HStack {
                Text(language.text("Network", "网络流量")).fontWeight(.semibold)
                Spacer()
                if let mac = monitor.traffic.current["mac"] { rates(mac) }
            }
            if monitor.traffic.current["mac"] != nil, down.count >= 2 {
                VStack(spacing: 0) {
                    MeterTrace(values: down, limit: limit, color: MeterPalette.sky).frame(height: 25)
                    Divider()
                    MeterTrace(values: up, limit: limit, color: MeterPalette.lilac, mirrored: true).frame(height: 25)
                }
            }
            ForEach(monitor.sources.filter { monitor.traffic.current[$0] != nil }, id: \.self) { source in
                let stats = monitor.processSample[source]
                HStack {
                    Circle().fill(MeterPalette.source(source)).frame(width: 7, height: 7)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(source == "codex" ? "Codex" : "Claude")
                        if let received = stats["received"].number, let sent = stats["sent"].number {
                            Text("↓ " + MeterFormat.tokens(received) + "B   ↑ " + MeterFormat.tokens(sent) + "B")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if let rate = monitor.traffic.current[source] { rates(rate) }
                }
            }
            Text(language.text("Mac network · only active processes shown.",
                               "本机网速 · 仅显示当前有流量的进程，累计量按采样估算。"))
                .font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func rates(_ rate: Transfer) -> some View {
        HStack(spacing: 10) {
            if rate.down >= 1 {
                Text("↓ " + TransferFormat.compact(rate.down)).foregroundStyle(MeterPalette.sky)
            }
            if rate.up >= 1 {
                Text("↑ " + TransferFormat.compact(rate.up)).foregroundStyle(MeterPalette.lilac)
            }
        }.font(.callout.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.8)
    }
}
