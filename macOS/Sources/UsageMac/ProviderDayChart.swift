import SwiftUI

/// One slot per dated record, including a zero reading. Missing fields
/// stay blank and dates without records are never manufactured.
struct ProviderDayChart: View {
    let days: [ProviderDays.Day]
    let field: ProviderDays.Field
    let accent: Color
    let language: Language
    @Binding var selected: OccurrenceID?
    let highlighted: OccurrenceID?
    @State private var cursor: Int?

    var body: some View {
        GeometryReader { geometry in
            let plot = ProviderDayPlot(size: geometry.size, count: days.count)
            let focus = cursor ?? days.firstIndex { $0.id == (highlighted ?? selected) }
            Canvas { context, _ in
                draw(&context, plot, focus: focus)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active(let location) = phase {
                    let next = plot.index(location.x)
                    if cursor != next { cursor = next }
                } else {
                    cursor = nil
                }
            }
            .onTapGesture { point in
                if let index = plot.index(point.x) { selected = days[index].id }
            }
            .overlay(alignment: .topLeading) {
                if let cursor, days.indices.contains(cursor) {
                    let day = days[cursor]
                    VStack(alignment: .leading, spacing: 3) {
                        Text(day.title(language)).font(.caption).foregroundStyle(DashboardTheme.muted)
                        Text(day[field].display(locale: language.locale)).font(.callout.bold()).monospacedDigit()
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(DashboardTheme.panelStrong, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(DashboardTheme.line))
                    .offset(x: plot.x(cursor) > geometry.size.width / 2 ? 54 : max(0, geometry.size.width - 153))
                    .allowsHitTesting(false)
                }
            }
        }
        .onChange(of: days.count) { cursor = nil }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(field.title(language) + " · " + language.text("Daily trend", "每日趋势"))
        .accessibilityHint(language.text("Exact values are in the daily records below.", "下方的每日记录包含精确数值。"))
    }

    private func draw(_ c: inout GraphicsContext, _ plot: ProviderDayPlot, focus: Int?) {
        let values = days.map { $0[field].number }
        let maximum = values.compactMap { $0 }.max() ?? 0
        let top = ProviderDayPlot.ceiling(maximum)
        let steps = top < 2 ? 1 : 2
        func label(_ s: String) -> Text {
            Text(s).font(.system(size: 10, weight: .medium)).monospacedDigit().foregroundColor(DashboardTheme.muted)
        }
        for i in 0...steps {
            let fraction = Double(i) / Double(steps)
            let y = plot.bottom - plot.height * fraction
            c.draw(label(ProviderDays.compact(top * fraction)), at: CGPoint(x: plot.left - 8, y: y), anchor: .trailing)
            var line = Path()
            line.move(to: CGPoint(x: plot.left, y: y))
            line.addLine(to: CGPoint(x: plot.left + plot.width, y: y))
            c.stroke(line, with: .color(DashboardTheme.line), lineWidth: 0.8)
        }
        let barWidth = min(42, max(0.5, plot.step * 0.68))
        let stride = plot.labelStride
        for i in days.indices {
            let x = plot.x(i)
            if (days.count - 1 - i).isMultiple(of: stride) {
                let text = days[i].shortDate(language)
                c.draw(label(text), at: CGPoint(x: plot.labelX(i), y: plot.bottom + 14))
            }
            guard let value = values[i] else { continue }
            let h = value == 0 ? 1.5 : max(2, plot.height * value / top)
            let rect = CGRect(x: x - barWidth / 2, y: plot.bottom - h, width: barWidth, height: h)
            let isFocus = i == focus
            let opacity = isFocus || (focus == nil && value == maximum) ? 1.0 : (focus == nil ? 0.78 : 0.48)
            let path = Path(roundedRect: rect, cornerRadius: min(4, barWidth / 3, h / 2))
            let gradient = Gradient(colors: [accent.opacity(opacity), accent.opacity(opacity * 0.56)])
            c.fill(path, with: .linearGradient(gradient, startPoint: CGPoint(x: x, y: rect.minY),
                                             endPoint: CGPoint(x: x, y: plot.bottom)))
        }
    }
}

struct ProviderDayPlot {
    let size: CGSize
    let count: Int
    let left: CGFloat = 48
    var width: CGFloat { max(1, size.width - left - 2) }
    var bottom: CGFloat { max(10, size.height - 22) }
    var height: CGFloat { bottom - 8 }
    var step: CGFloat { width / CGFloat(max(1, count)) }
    func x(_ index: Int) -> CGFloat { left + (CGFloat(index) + 0.5) * step }

    // Account for the newest label moving inward on dense plots.
    func labelX(_ index: Int) -> CGFloat { min(x(index), size.width - 25) }
    var labelStride: Int {
        let inset = x(count - 1) - labelX(count - 1)
        return max(1, Int(ceil((55 + inset) / step)))
    }

    func index(_ x: CGFloat) -> Int? {
        guard count > 0, x >= left, x <= left + width else { return nil }
        return min(count - 1, Int((x - left) / step))
    }

    static func ceiling(_ peak: Double) -> Double {
        guard peak > 1 else { return 1 }
        let unit = pow(10.0, max(0, floor(log10(peak)) - 1))
        return max(peak, ceil(peak / (2 * unit)) * 2 * unit)
    }
}
