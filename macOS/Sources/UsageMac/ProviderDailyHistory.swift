import SwiftUI

/// Daily rows belong to the selected dashboard report. Codex groups whole
/// sessions by their start day, while Claude groups individual requests.
struct ProviderDays {
    enum Field: String, CaseIterable {
        case total = "total_tokens", input = "input_tokens", output = "output_tokens"
        case sessions, requests
        case cache = "cache_read_input_tokens", writes = "cache_creation_input_tokens"
        case reasoning = "reasoning_output_tokens"

        func title(_ l: Language) -> String {
            switch self {
            case .total: l.text("Total tokens", "总 token")
            case .input: l.text("Input", "输入")
            case .output: l.text("Output", "输出")
            case .sessions: l.text("Sessions", "会话")
            case .requests: l.text("Requests", "请求")
            case .cache: l.text("Cache read", "缓存读取")
            case .writes: l.text("Cache write", "缓存写入")
            case .reasoning: l.text("Reasoning", "推理输出")
            }
        }
    }

    struct Day: Identifiable {
        let id: OccurrenceID
        let date: Date?
        let raw: JSONValue

        subscript(_ field: Field) -> JSONValue {
            let key = field == .cache && raw[field.rawValue] == .null ? "cached_input_tokens" : field.rawValue
            let value = raw[key]
            guard let n = value.number, n.isFinite, n >= 0 else { return .null }
            return value
        }

        func title(_ l: Language) -> String {
            guard date != nil else { return l.text("Unknown date", "日期未知") }
            return id.key
        }

        func shortDate(_ l: Language) -> String {
            date?.formatted(.dateTime.day().month(.abbreviated).locale(l.locale)) ?? title(l)
        }
    }

    static let pageSize = 7
    let rows: [Day]
    let dated: [Day]
    let metrics: [Field]
    let fields: [Field]

    init(_ items: [JSONValue], claude: Bool) {
        let calendar = HistorySpan.calendar
        let all = identifiedValues(items, key: { $0["date"].text }).map { item in
            let key = item.id.key
            let parts = key.split(separator: "-").compactMap { Int($0) }
            let date = parts.count == 3 && key.count == 10
                ? calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) : nil
            return Day(id: item.id, date: date.flatMap { HistorySpan.key($0) == key ? $0 : nil }, raw: item.value)
        }
        dated = all.filter { $0.date != nil }.sorted { $0.id.key < $1.id.key }
        rows = Array(dated.reversed()) + all.filter { $0.date == nil }
        let sessionsOnly = all.contains { $0[.sessions] != .null } && !all.contains { $0[.requests] != .null }
        let count: Field = claude && !sessionsOnly ? .requests : .sessions
        metrics = [.total, .input, .output, count]
        let breakdown: [Field] = [.sessions, .requests, .input, .cache, claude ? .writes : .reasoning, .output, .total]
        fields = breakdown.filter { field in
            field == count || [.input, .output, .total].contains(field) || all.contains { $0[field] != .null }
        }
    }

    func page(containing id: OccurrenceID?) -> Range<Int> {
        let index = id.flatMap { key in rows.firstIndex { $0.id == key } } ?? 0
        let start = index / Self.pageSize * Self.pageSize
        return start..<min(rows.count, start + Self.pageSize)
    }

    func columns(fitting capacity: Int) -> [Field] {
        var result = fields
        for optional in [Field.reasoning, .writes, .cache, .sessions] where result.count > capacity {
            if !metrics.contains(optional) { result.removeAll { $0 == optional } }
        }
        return result
    }

    struct Summary {
        let total: Double?
        let average: Double?
        let peak: Day?
        let count: Int
    }

    func summary(_ field: Field) -> Summary {
        let valid = dated.compactMap { row in row[field].number.map { (row, $0) } }
        let sum = valid.reduce(0.0) { $0 + $1.1 }
        return Summary(total: valid.isEmpty ? nil : sum,
                       average: valid.isEmpty ? nil : sum / Double(valid.count),
                       peak: valid.max { $0.1 < $1.1 }?.0, count: valid.count)
    }

    static func compact(_ n: Double?) -> String {
        guard let n, n.isFinite else { return "—" }
        return n.formatted(.number.notation(.compactName).precision(.fractionLength(0...2))
            .locale(Locale(identifier: "en_US")))
    }
}

struct ProviderDailyHistory: View, Equatable {
    let items: [JSONValue]
    let claude: Bool
    let language: Language

    var body: some View {
        DailyPanel(days: ProviderDays(items, claude: claude), source: claude ? .claude : .codex, l: language)
    }
}

private struct DailyPanel: View {
    typealias Field = ProviderDays.Field
    let days: ProviderDays
    let source: MeterAgent
    let l: Language
    @State private var metric: Field = .total
    @State private var selected: OccurrenceID?
    @State private var hovered: OccurrenceID?
    @State private var capacity = 4
    private var accent: Color { source.ink(light: false) }
    private var field: Field { days.metrics.contains(metric) ? metric : .total }
    private var subtitle: String {
        source == .codex ? l.text("By session start", "按会话开始日") : l.text("By request date", "按请求日期")
    }

    var body: some View {
        let summary = days.summary(field)
        let range = days.page(containing: selected)
        let columns = days.columns(fitting: capacity)
        Panel {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { heading; Spacer(minLength: 0); picker.fixedSize() }
                VStack(alignment: .leading, spacing: 9) { heading; picker }
            }
        } content: {
            if days.rows.isEmpty {
                Text(l.text("No daily records yet", "暂无每日记录"))
                    .foregroundStyle(DashboardTheme.muted).padding(.vertical, 10)
            } else {
                if summary.count > 0 {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 20) {
                            overview(summary).frame(width: 181)
                            chart.frame(minWidth: 345)
                        }
                        VStack(spacing: 10) { compactOverview(summary); chart }
                    }
                }
                VStack(spacing: 0) {
                    columnTitles(columns)
                    ForEach(days.rows[range]) { day in
                        DashboardDivider()
                        row(day, columns: columns, peak: summary.peak?[field].number ?? 0)
                    }
                }
                .dashboardTile()
                .onGeometryChange(for: Int.self) { size in
                    min(7, max(4, Int((size.size.width - 119) / 114)))
                } action: { capacity = $0 }
                if days.rows.count > ProviderDays.pageSize { pagination(range) }
            }
        }
        .onChange(of: field) { hovered = nil }
    }

    private var heading: some View {
        HStack(spacing: 10) {
            DashboardTitle(text: l.text("Daily history", "每日记录"), source: source)
            Text(subtitle).font(.caption).foregroundStyle(DashboardTheme.muted)
        }.fixedSize()
    }

    private var picker: some View {
        Picker(l.text("Daily metric", "每日指标"), selection: Binding(get: { field }, set: { metric = $0 })) {
            ForEach(days.metrics, id: \.self) { value in Text(value.title(l)).tag(value) }
        }
        .labelsHidden().pickerStyle(.segmented)
        .accessibilityIdentifier("daily.metric")
    }

    private var chart: some View {
        ProviderDayChart(days: days.dated, field: field, accent: accent, language: l,
                         selected: $selected, highlighted: hovered)
            .frame(height: 126)
    }

    private func overview(_ summary: ProviderDays.Summary) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(field.title(l) + " · " + dayCount(summary.count)).font(.callout.weight(.medium))
                .foregroundStyle(DashboardTheme.muted)
            Text(ProviderDays.compact(summary.total))
                .font(.system(size: 27, weight: .bold, design: .rounded)).foregroundStyle(accent)
                .help(JSONValue.number(summary.total ?? 0).display(locale: l.locale))
            DashboardDivider()
            stat(l.text("Daily avg.", "日均"), summary.average)
            stat(l.text("Peak", "最高") + " · " + (summary.peak?.shortDate(l) ?? "—"), summary.peak?[field].number)
        }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
    }

    private func dayCount(_ n: Int) -> String {
        l.text(n == 1 ? "1 day" : "\(n) days", "\(n) 天")
    }

    private func stat(_ label: String, _ value: Double?) -> some View {
        HStack(spacing: 6) {
            Text(label).foregroundStyle(DashboardTheme.muted)
            Spacer(minLength: 0)
            Text(ProviderDays.compact(value)).fontWeight(.semibold)
        }.font(.callout)
    }

    private func compactOverview(_ summary: ProviderDays.Summary) -> some View {
        HStack(spacing: 10) {
            Text(ProviderDays.compact(summary.total)).font(.title2.bold()).foregroundStyle(accent)
            Text(dayCount(summary.count)).foregroundStyle(DashboardTheme.muted)
            Spacer(minLength: 2)
            Text(l.text("Avg", "日均") + " " + ProviderDays.compact(summary.average))
            Text(l.text("Peak", "最高") + " " + ProviderDays.compact(summary.peak?[field].number))
        }.font(.callout).lineLimit(1).minimumScaleFactor(0.75).monospacedDigit()
    }

    private func columnTitles(_ columns: [Field]) -> some View {
        HStack(spacing: 6) {
            Text(l.text("Date", "日期")).frame(width: 92, alignment: .leading)
            ForEach(columns, id: \.self) { key in
                Text(key.title(l)).frame(maxWidth: .infinity, alignment: .trailing)
                    .foregroundStyle(key == field ? accent : DashboardTheme.muted)
            }
        }.font(.caption.weight(.semibold)).foregroundStyle(DashboardTheme.muted)
            .lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal, 12).frame(height: 30)
    }

    private func row(_ day: ProviderDays.Day, columns: [Field], peak: Double) -> some View {
        let active = day.id == (hovered ?? selected)
        return HStack(spacing: 6) {
            Text(day.title(l)).fontWeight(.medium).frame(width: 92, alignment: .leading)
            ForEach(columns, id: \.self) { key in
                let value = day[key]
                let exact = value.display(locale: l.locale)
                ViewThatFits(in: .horizontal) {
                    Text(exact).fixedSize()
                    Text(ProviderDays.compact(value.number)).minimumScaleFactor(0.7)
                }
                .fontWeight(field == key ? .bold : .regular)
                .foregroundStyle(field == key ? accent : DashboardTheme.ink)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .help(exact)
                .accessibilityLabel(key.title(l) + " " + exact)
                .background(alignment: .trailing) {
                    if key == field, let amount = value.number, peak > 0 {
                        GeometryReader { g in
                            RoundedRectangle(cornerRadius: 4).fill(accent.opacity(0.12))
                                .frame(width: g.size.width * min(1, amount / peak))
                                .frame(maxWidth: .infinity, alignment: .trailing)
                        }.padding(.vertical, -4).padding(.horizontal, -3)
                    }
                }
            }
        }
        .font(.callout).monospacedDigit().lineLimit(1).textSelection(.enabled)
        .padding(.horizontal, 12).frame(height: 33)
        .background(active ? accent.opacity(0.09) : .clear)
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { hovered = day.id } else if hovered == day.id { hovered = nil }
        }
        .help(([day.title(l)] + days.fields.map { $0.title(l) + " " + day[$0].display(locale: l.locale) }).joined(separator: "\n"))
    }

    private func pagination(_ range: Range<Int>) -> some View {
        HStack(spacing: 10) {
            Menu {
                ForEach(Array(stride(from: 0, to: days.rows.count, by: ProviderDays.pageSize)), id: \.self) { start in
                    let first = days.rows[start]
                    let last = days.rows[min(start + ProviderDays.pageSize, days.rows.count) - 1]
                    Button(first.id == last.id ? first.title(l) : first.title(l) + " – " + last.title(l)) {
                        selected = first.id
                    }
                }
            } label: {
                Text("\(range.lowerBound + 1)–\(range.upperBound) / \(days.rows.count)").monospacedDigit()
            }
            .menuStyle(.borderlessButton).fixedSize()
            .accessibilityLabel(l.text("Jump to dates", "跳到指定日期"))
            Spacer()
            Button(l.text("Newer", "较新"), systemImage: "chevron.left") {
                selected = days.rows[max(0, range.lowerBound - ProviderDays.pageSize)].id
            }.disabled(range.lowerBound == 0).opacity(range.lowerBound == 0 ? 0.4 : 1)
            Button {
                if range.upperBound < days.rows.count { selected = days.rows[range.upperBound].id }
            } label: {
                HStack(spacing: 4) { Text(l.text("Older", "较早")); Image(systemName: "chevron.right") }
            }.disabled(range.upperBound == days.rows.count).opacity(range.upperBound == days.rows.count ? 0.4 : 1)
        }
        .font(.callout).tint(accent)
        .buttonStyle(.borderless)
    }
}
