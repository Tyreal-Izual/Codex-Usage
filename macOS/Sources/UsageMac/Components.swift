import SwiftUI

struct Panel<Header: View, Content: View>: View {
    var fillHeight = false
    @ViewBuilder var header: Header
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.dashboardHeader()
            DashboardDivider()
            VStack(alignment: .leading, spacing: 12) { content }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: fillHeight ? .infinity : nil, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: fillHeight ? .infinity : nil, alignment: .topLeading)
        .dashboardSurface()
    }
}

extension Panel where Header == EquatableView<PanelHeader> {
    init(title: String, symbol: String? = nil, source: MeterAgent? = nil, subtitle: String = "", facts: [PanelFact] = [], fillHeight: Bool = false,
         @ViewBuilder content: () -> Content) {
        self.init(fillHeight: fillHeight, header: {
            PanelHeader(title: title, subtitle: subtitle, facts: facts, symbol: symbol, source: source).equatable()
        }, content: content)
    }
}

struct Metric: View {
    let title: String
    let value: String
    var detail: String = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(DashboardTheme.muted)
            Text(value).font(.system(.title2, design: .rounded, weight: .semibold)).monospacedDigit()
            if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(DashboardTheme.muted) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct Notice: View {
    let text: String
    var warning = true
    var body: some View {
        Label(text, systemImage: warning ? "exclamationmark.triangle" : "info.circle")
            .font(.callout).foregroundStyle(warning ? DashboardTheme.warning : DashboardTheme.muted)
            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct LimitMeter: View {
    let title: String
    let reading: DashboardLimitWindows.Reading
    let hint: String
    let now: Date
    let language: Language
    var stackFooter = false
    let source: MeterAgent
    var overview = false
    var condensed = false

    private var remaining: Double? {
        reading.used.flatMap { $0.isFinite ? min(100, max(0, 100 - $0)) : nil }
    }
    private var tint: Color {
        if let used = reading.used, used >= 75 {
            return used >= 90 ? DashboardTheme.bad : DashboardTheme.warning
        }
        return source.ink(light: false)
    }
    private var timeLeft: Double? {
        guard remaining != nil else { return nil }
        return LimitFormatting.timeLeftFraction(resetAt: reading.resetAt, now: now, windowSeconds: reading.seconds)
    }
    private var paceHelp: String {
        language.text("The white line shows how much quota would remain at a steady pace. A longer bar means slower usage. A shorter bar means faster usage.",
                      "白线表示均匀使用时应剩的额度。彩条超过白线，说明用得偏慢。没到白线，说明用得偏快。")
    }

    var body: some View {
        if overview {
            meter
        } else {
            meter
                .padding(.horizontal, 16).padding(.vertical, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .dashboardTile()
        }
    }

    private var meter: some View {
        VStack(alignment: .leading, spacing: condensed ? 7 : 10) {
            if condensed {
                condensedHeader
            } else {
                LimitHeader(title: title, remaining: remaining, language: language).equatable()
            }
            ProgressView(value: remaining ?? 0, total: 100)
                .progressViewStyle(DashboardProgressStyle(color: tint, height: condensed ? 6 : 8, markerFraction: timeLeft))
                .accessibilityLabel(title)
                .accessibilityValue(remaining.map { String(format: "%.1f%%", $0) + language.text(" left", " 剩余") }
                                    ?? language.text("Unavailable", "暂无数据"))
                .help(timeLeft == nil ? hint : paceHelp)
            if condensed {
                EmptyView()
            } else if overview {
                overviewFooter
            } else if stackFooter {
                stackedFooter
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        hintLabel.fixedSize()
                        Spacer(minLength: 0)
                        resetLabel.fixedSize()
                    }
                    stackedFooter
                }
            }
        }
    }

    private var condensedHeader: some View {
        let period = LimitFormatting.duration(reading.seconds, language: language, compact: true)
        return ViewThatFits(in: .horizontal) {
            condensedReadings(period: title, showSuffix: true)
            condensedReadings(period: period, showSuffix: false)
        }
    }

    private func condensedReadings(period: String, showSuffix: Bool) -> some View {
        let duration = LimitFormatting.duration(reading.resetAt?.timeIntervalSince(now), language: language, compact: true)
        let percent = remaining.map { String(format: "%.1f%%", $0) } ?? "—"
        return HStack(spacing: 6) {
            Text(period).font(.subheadline.weight(.bold)).foregroundStyle(DashboardTheme.ink).fixedSize()
            Spacer(minLength: 0)
            if let timeLeft {
                let time = String(format: "%.1f%%", timeLeft * 100)
                Label(time, systemImage: "clock")
                    .help(language.text("Time left ", "时间剩余 ") + time)
                    .accessibilityLabel(language.text("Time left ", "时间剩余 ") + time)
            }
            Label(duration, systemImage: "arrow.clockwise")
                .help(resetHelp)
                .accessibilityLabel(language.text("Resets in ", "距重置 ") + duration)
            Spacer(minLength: 0)
            Text(percent)
                .font(.system(.headline, design: .rounded, weight: .bold))
                .fixedSize().foregroundStyle(DashboardTheme.ink)
                .highlightChanges(value: remaining == nil ? nil : percent)
                .accessibilityLabel(percent + language.text(" left", " 剩余"))
            if showSuffix { Text(language.text("left", "剩余")).fixedSize().accessibilityHidden(true) }
        }
        .font(.caption.weight(.medium)).foregroundStyle(DashboardTheme.muted)
        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.78)
    }

    private var overviewFooter: some View {
        let duration = LimitFormatting.duration(reading.resetAt?.timeIntervalSince(now), language: language, compact: true)
        let reset = language.text("Resets in ", "距重置 ") + duration
        return HStack(spacing: 8) {
            if let timeLeft {
                let percent = String(format: "%.1f%%", timeLeft * 100)
                ViewThatFits(in: .horizontal) {
                    hintLabel.fixedSize()
                    Label(percent, systemImage: "clock").fixedSize()
                }
                .foregroundStyle(DashboardTheme.muted)
                .accessibilityLabel(language.text("Time left ", "时间剩余 ") + percent)
                .help(language.text("Time left ", "时间剩余 ") + percent + "\n" + paceHelp)
            }
            Spacer(minLength: 0)
            ViewThatFits(in: .horizontal) {
                Text(reset).fixedSize()
                Label(duration, systemImage: "arrow.clockwise")
            }
            .fontWeight(.semibold)
            .accessibilityLabel(reset)
            .help(resetHelp)
        }
        .font(.caption).monospacedDigit()
    }

    @ViewBuilder private var hintLabel: some View {
        if let timeLeft {
            let percent = String(format: "%.1f%%", timeLeft * 100)
            Label(language.text("Time left ", "时间剩余 ") + percent, systemImage: "clock")
                .font(.caption).monospacedDigit().foregroundStyle(DashboardTheme.muted)
                .help(paceHelp).accessibilityHint(paceHelp)
        } else {
            Text(hint).font(.caption).foregroundStyle(DashboardTheme.muted)
        }
    }
    private var stackedFooter: some View {
        VStack(alignment: .leading, spacing: 6) {
            hintLabel.fixedSize(horizontal: false, vertical: true)
            resetLabel
        }
    }
    private var resetHelp: String {
        reading.resetAt.map { dateText($0, language: language) } ?? language.text("Reset time unavailable", "重置时间未知")
    }
    private var resetLabel: some View {
        Text(language.text("Resets In ", "距重置 ") + LimitFormatting.duration(reading.resetAt?.timeIntervalSince(now), language: language))
            .font(.subheadline.weight(.semibold)).monospacedDigit()
            .help(resetHelp)
    }
}

/// Clock ticks move the marker without changing the quota highlight.
private struct LimitHeader: View, Equatable {
    let title: String
    let remaining: Double?
    let language: Language

    var body: some View {
        HStack {
            Text(title).font(.subheadline.weight(.bold))
            Spacer()
            Text(remaining.map { String(format: "%.1f%%", $0) } ?? "—")
                .font(.system(.title3, design: .rounded, weight: .bold)).monospacedDigit()
                .highlightChanges(value: remaining.map { String(format: "%.1f", $0) })
            if remaining != nil {
                Text(language.text("left", "剩余")).font(.caption).foregroundStyle(DashboardTheme.muted)
            }
        }
    }
}

struct TabularRow: Identifiable {
    let id: OccurrenceID
    let cells: [String]
}

struct TableHeading: Identifiable {
    let id: Int
    let title: String
}

struct RecordTable: View {
    let headers: [String]
    let rows: [TabularRow]
    let language: Language
    var body: some View {
        if rows.isEmpty {
            Text(language.text("No records yet", "暂无记录")).foregroundStyle(DashboardTheme.muted).padding(.vertical, 8)
        } else {
            Table(rows) {
                TableColumnForEach(headers.enumerated().map { TableHeading(id: $0.offset, title: $0.element) }) { heading in
                    TableColumn(heading.title) { (row: TabularRow) in
                        Text(row.cells.indices.contains(heading.id) ? row.cells[heading.id] : "—")
                            .monospacedDigit().textSelection(.enabled)
                            .help(row.cells.indices.contains(heading.id) ? row.cells[heading.id] : "")
                    }.width(min: 90, ideal: heading.id == 0 ? 180 : 120)
                }
            }
            .tableStyle(.inset)
            .scrollContentBackground(.hidden)
            .background(DashboardTheme.field)
            .frame(height: min(360, CGFloat(rows.count) * 28 + 36))
        }
    }
}

func rows(_ items: [JSONValue], identity: String, keys: [String], language: Language) -> [TabularRow] {
    identifiedValues(items, key: { $0[identity].display }).map { entry in
        TabularRow(id: entry.id, cells: keys.map { path in
            path.split(separator: ".").reduce(entry.value) { $0[String($1)] }.display(locale: language.locale)
        })
    }
}

func arrayRows(_ items: [JSONValue], language: Language) -> [TabularRow] {
    identifiedValues(items, key: { $0.items.map(\.display).joined(separator: "|") }).map { entry in
        TabularRow(id: entry.id, cells: entry.value.items.map { $0.display(locale: language.locale) })
    }
}

func dateText(_ date: Date, language: Language) -> String {
    date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened)
        .locale(language.locale))
}

func localDate(_ value: JSONValue, language: Language) -> String {
    LimitFormatting.timestamp(value).map { dateText($0, language: language) } ?? value.display(locale: language.locale)
}

struct SourceSection<Content: View>: View {
    let report: Report
    let model: DashboardModel
    var fillHeight = false
    @ViewBuilder let content: (JSONValue) -> Content
    var body: some View {
        if model.sources.contains(report.source) {
            VStack(alignment: .leading, spacing: 12) {
                if let error = model.reportState(report).error { Notice(text: error) }
                if let data = model.reportState(report).data {
                    content(data)
                } else if model.pending.contains(report) {
                    HStack { ProgressView().controlSize(.small); Text(model.language.text("Loading…", "正在加载…")) }
                        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: fillHeight ? .infinity : nil, alignment: .topLeading)
        }
    }
}
