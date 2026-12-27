import SwiftUI

/// The meter samples at different intervals during generation and idle time.
/// Weight the average by elapsed time, excluding any unobserved portion.
struct NeonLiveSeries {
    let samples: [CGPoint]
    let start: Double
    let duration: Double
    let average: Double?
    let peak: Double?

    init(trace: NeonTrace, range: NeonLiveRange) {
        let length = Double(range.rawValue)
        let cutoff = (trace.points.last?.x ?? 0) - length
        start = cutoff
        duration = length
        var visible = trace.points.drop(while: { $0.x < cutoff })
        if let first = visible.first, first.x > cutoff, visible.startIndex > 0 {
            // Intersect the line with the left edge of the displayed interval.
            let prior = trace.points[visible.startIndex - 1]
            let fraction = (cutoff - prior.x) / (first.x - prior.x)
            visible.insert(CGPoint(x: cutoff, y: prior.y + (first.y - prior.y) * fraction),
                           at: visible.startIndex)
        }
        samples = Array(visible)
        peak = visible.lazy.map { Double($0.y) }.max()
        guard let first = visible.first, let last = visible.last, last.x > first.x else {
            average = nil
            return
        }
        var area = 0.0
        for (a, b) in zip(visible, visible.dropFirst()) {
            area += Double(b.x - a.x) * Double(a.y + b.y) / 2
        }
        average = area / Double(last.x - first.x)
    }

    func nearest(_ fraction: Double) -> CGPoint? {
        let time = start + min(1, max(0, fraction)) * duration
        guard let first = samples.first, time >= first.x else { return nil }
        var lo = 0, hi = samples.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if samples[mid].x < time { lo = mid + 1 } else { hi = mid }
        }
        if lo > 0 && time - samples[lo - 1].x < samples[lo].x - time { return samples[lo - 1] }
        return samples[lo]
    }
}

struct NeonLiveChart: View, Equatable {
    let trace: NeonTrace
    let range: NeonLiveRange
    let ink: NeonInk
    let language: Language
    let paused: Bool

    var body: some View {
        LivePlot(series: NeonLiveSeries(trace: trace, range: range), range: range,
                 ink: ink, l: language, paused: paused)
    }
}

private struct LivePlot: View {
    let series: NeonLiveSeries
    let range: NeonLiveRange
    let ink: NeonInk
    let l: Language
    let paused: Bool
    @State private var cursor: Double?

    private func speed(_ rate: Double?) -> String { rate.map(MeterPalette.speed) ?? "—" }

    var body: some View {
        let focus = cursor.flatMap(series.nearest)
        VStack(spacing: 3) {
            HStack(spacing: 5) {
                Circle().fill(ink.accent).frame(width: 5, height: 5)
                Text(l.text("Live", "实时")).foregroundStyle(ink.primary)
                Text(range.title(l))
                Spacer(minLength: 3)
                if let focus {
                    let age = Int((series.start + series.duration - focus.x).rounded())
                    Text(l.text("\(age)s ago", "\(age) 秒前"))
                    Text(speed(focus.y)).foregroundStyle(ink.primary)
                } else {
                    Text(l.text("Avg", "均值"))
                    Text(speed(series.average)).foregroundStyle(ink.primary)
                    Text(l.text("Max", "最高")).padding(.leading, 2)
                    Text(speed(series.peak)).foregroundStyle(ink.accent)
                }
                Text("tok/s")
            }
            .font(.system(size: 9, weight: .semibold, design: .monospaced))
            .foregroundStyle(ink.secondary).lineLimit(1).minimumScaleFactor(0.8)
            GeometryReader { geometry in
                Canvas { context, size in
                    draw(&context, size: size, focus: focus)
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    guard !paused, case .active(let point) = phase else { cursor = nil; return }
                    cursor = (point.x - 4) / max(1, geometry.size.width - 8)
                }
            }
        }
        .onChange(of: paused) { cursor = nil }
        .onChange(of: range) { cursor = nil }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(l.text("Live output speed", "实时输出速度") + " · " + range.title(l))
        .accessibilityValue(l.text("Average \(speed(series.average)), maximum \(speed(series.peak)) tokens per second",
                                   "每秒平均 \(speed(series.average))，最高 \(speed(series.peak)) 个 token"))
    }

    private func draw(_ c: inout GraphicsContext, size: CGSize, focus: CGPoint?) {
        guard let last = series.samples.last, size.width > 8, size.height > 8 else { return }
        let plot = CGRect(origin: .zero, size: size).insetBy(dx: 4, dy: 4)
        let ceiling = max(10, series.peak ?? 0)
        func position(_ p: CGPoint) -> CGPoint {
            CGPoint(x: plot.minX + (p.x - series.start) / series.duration * plot.width,
                    y: plot.maxY - p.y / ceiling * plot.height)
        }
        var guides = Path()
        for i in 0...4 {
            let x = plot.minX + plot.width * CGFloat(i) / 4
            guides.move(to: CGPoint(x: x, y: plot.minY))
            guides.addLine(to: CGPoint(x: x, y: plot.maxY))
        }
        c.stroke(guides, with: .color(ink.secondary.opacity(0.18)), lineWidth: 0.5)
        if let avg = series.average {
            let y = plot.maxY - avg / ceiling * plot.height
            var rule = Path()
            rule.move(to: CGPoint(x: plot.minX, y: y))
            rule.addLine(to: CGPoint(x: plot.maxX, y: y))
            c.stroke(rule, with: .color(ink.secondary.opacity(0.48)), style: StrokeStyle(lineWidth: 0.7, dash: [3, 3]))
        }
        var path = Path()
        path.addLines(series.samples.map(position))
        var area = path
        area.addLine(to: CGPoint(x: plot.maxX, y: plot.maxY))
        area.addLine(to: CGPoint(x: position(series.samples[0]).x, y: plot.maxY))
        area.closeSubpath()
        let colors = Gradient(colors: [ink.accent.opacity(0.32), ink.accent.opacity(0.025)])
        c.fill(area, with: .linearGradient(colors, startPoint: .zero, endPoint: CGPoint(x: 0, y: plot.maxY)))
        c.stroke(path, with: .color(ink.accent), style: StrokeStyle(lineWidth: 1.35, lineJoin: .round))
        let tip = position(focus ?? last)
        if focus != nil {
            var marker = Path()
            marker.move(to: CGPoint(x: tip.x, y: plot.minY))
            marker.addLine(to: CGPoint(x: tip.x, y: plot.maxY))
            c.stroke(marker, with: .color(ink.primary.opacity(0.75)), lineWidth: 1)
        }
        let dot = CGRect(x: tip.x - 2.5, y: tip.y - 2.5, width: 5, height: 5)
        c.fill(Path(ellipseIn: dot.insetBy(dx: -2, dy: -2)), with: .color(ink.accent.opacity(0.2)))
        c.fill(Path(ellipseIn: dot), with: .color(focus == nil ? ink.accent : ink.primary))
    }
}
