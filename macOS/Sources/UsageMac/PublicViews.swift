import SwiftUI

struct RadarView: View {
    let snapshot: JSONValue
    let language: Language
    var body: some View {
        let preview = snapshot["data"]["preview"]
        let points = preview["points"].items + snapshot["data"]["points"].items
        let families = Dictionary(grouping: points) { $0["model"].text }
        let models = points.reduce(into: [String]()) { names, point in
            let name = point["model"].text
            if !names.contains(name) { names.append(name) }
        }
        let hasPersistent = points.contains { $0["effort"].text == "persistent" }
        let efforts = (hasPersistent ? ["persistent"] : []) + ["ultra", "max", "xhigh", "high", "medium", "low"]
        let columns = Array(repeating: GridItem(.flexible(minimum: 105), spacing: 10), count: efforts.count)
        Panel(title: language.text("Degradation radar", "降智雷达"), subtitle: language.text("Scores out of 150 · sync every 4 hours", "满分 150 · 每 4 小时同步")) {
            if snapshot["stale"].flag == true {
                Notice(text: language.text("Showing the last successful snapshot. A retry is scheduled.", "正在显示上次成功的快照，稍后会自动重试。"))
            }
            if snapshot["cache_warning"] != .null { Notice(text: snapshot["cache_warning"].display) }
            if points.isEmpty {
                Text(snapshot["last_error"] == .null
                     ? language.text("Waiting for the first benchmark snapshot…", "正在等待首次评测快照…")
                     : language.text("Benchmark data is temporarily unavailable.", "评测数据暂时不可用。"))
                    .foregroundStyle(DashboardTheme.muted)
            }
            if !points.isEmpty {
                // One shared scroller keeps all model rows aligned on narrow windows.
                ScrollView(.horizontal) {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(models, id: \.self) { model in
                            let family = families[model] ?? []
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 10) {
                                    Text(model).font(.subheadline.weight(.bold))
                                    if preview["points"].items.first?["model"].text == model {
                                        Text(language.text("Provisional · ", "预评 · ") + localDate(preview["observed_at"], language: language))
                                            .font(.caption).foregroundStyle(DashboardTheme.muted)
                                    }
                                }
                                LazyVGrid(columns: columns, spacing: 10) {
                                    ForEach(efforts, id: \.self) { effort in
                                        if let point = family.first(where: { $0["effort"].text == effort }) {
                                            RadarScoreCard(point: point, language: language).equatable()
                                        } else {
                                            Color.clear.accessibilityHidden(true)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .containerRelativeFrame(.horizontal) { width, _ in max(width, CGFloat(efforts.count * 115 - 10)) }
                    .padding(.bottom, 4)
                }
            }
            DashboardDivider()
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(language.text("Synced: ", "同步于：") + localDate(snapshot["fetched_at"], language: language))
                    Text(language.text("Published round: ", "正式榜测试时段：") + localDate(snapshot["data"]["source_started_at"], language: language) + " – " + localDate(snapshot["data"]["source_updated_at"], language: language))
                    Text(language.text("Next check: ", "下次检查：") + localDate(snapshot["next_attempt_at"], language: language))
                }.font(.caption).foregroundStyle(DashboardTheme.muted)
                Spacer()
                Link(language.text("Source ↗", "来源 ↗"), destination: URL(string: "https://codexradar.com/#stationmaster-round")!)
            }
        }
    }
}

private struct RadarScoreCard: View, Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.point == rhs.point && lhs.language == rhs.language
    }
    let point: JSONValue
    let language: Language
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    private var model: String { point["model"].text }
    private var color: Color { DashboardTheme.radarColor(model) }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(point["effort"].display).font(.caption.weight(.semibold)).foregroundStyle(DashboardTheme.muted)
            Text(point["score"].number.map { String(format: "%.2f", $0) } ?? "—")
                .font(.system(.title3, design: .rounded, weight: .semibold)).monospacedDigit()
                .foregroundStyle(color)
                .highlightChanges(value: point["score"].number.map { String(format: "%.2f", $0) })
            ProgressView(value: point["score"].number ?? 0, total: 150)
                .progressViewStyle(DashboardProgressStyle(color: color, height: 6, divisions: 3))
        }
        .padding(.horizontal, 12).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 9)
                .fill(LinearGradient(colors: [.white.opacity(0.035), .clear], startPoint: .topLeading, endPoint: .bottomTrailing))
        }
        .background(DashboardTheme.field, in: RoundedRectangle(cornerRadius: 9))
        .overlay {
            (hovered ? color : DashboardTheme.line)
                .overlay(alignment: .top) { color.frame(height: 10) }
                .mask { RoundedRectangle(cornerRadius: 9).strokeBorder(lineWidth: 1) }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: hovered)
                .allowsHitTesting(false)
        }
        .contentShape(RoundedRectangle(cornerRadius: 9))
        .onHover { hovered = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(model) \(point["effort"].display)")
        .accessibilityValue(point["score"].number.map { String(format: "%.2f / 150", $0) } ?? language.text("Not tested", "未测"))
    }
}

struct IsambardView: View, Equatable {
    private let data: JSONValue
    let language: Language
    var maintenance = true

    init(data: JSONValue, language: Language, maintenance: Bool = true) {
        self.data = .object(["status": data["status"], "warning": data["warning"]])
        self.language = language
        self.maintenance = maintenance
    }
    var body: some View {
        let updatedAt = localDate(data["status"]["fetched_at"], language: language)
        Panel {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(language.text("Isambard Status", "Isambard 服务状态"))
                        .font(.headline.weight(.bold)).accessibilityAddTraits(.isHeader)
                    if !maintenance {
                        MaintenanceLink(status: data["status"], language: language)
                    }
                }
                .fixedSize()
                Spacer(minLength: 8)
                Text(updatedAt).font(.caption).foregroundStyle(DashboardTheme.muted)
                    .lineLimit(1).minimumScaleFactor(0.85).help(updatedAt)
            }
        } content: {
            if data["warning"] != .null { Notice(text: data["warning"].display) }
            EqualWidthCardsLayout(minimumColumnWidth: 250, maximumColumns: 3, spacing: 12) {
                ForEach(identifiedValues(data["status"]["statuses"].items, key: { $0.statusIdentity })) { entry in
                    ServiceStatusCard(status: entry.value, language: language).equatable()
                }
            }
            if maintenance {
                DashboardDivider()
                Text(language.text("Planned maintenance", "计划维护")).font(.headline)
                MaintenanceSchedule(status: data["status"], language: language)
            }
        }
    }
}

private struct MaintenanceLink: View {
    let status: JSONValue
    let language: Language
    @State private var showingSchedule = false

    var body: some View {
        let title = language.text("Planned maintenance", "计划维护")
        Button {
            showingSchedule = true
        } label: {
            HStack(spacing: 5) {
                Text(title)
                if case let .array(rows) = status["maintenance_rows"] { Text("(\(rows.count))") }
                Image(systemName: "arrow.right").accessibilityHidden(true)
            }
        }
        .buttonStyle(.link).foregroundStyle(DashboardTheme.accent).fontWeight(.semibold)
        .sheet(isPresented: $showingSchedule) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(title).font(.headline)
                    Spacer()
                    Button(language.text("Done", "完成")) { showingSchedule = false }
                        .keyboardShortcut(.cancelAction)
                }
                DashboardDivider()
                ScrollView {
                    MaintenanceSchedule(status: status, language: language)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(20).frame(width: 540, height: 360)
            .background(DashboardTheme.panel)
        }
    }
}

private struct MaintenanceSchedule: View {
    let status: JSONValue
    let language: Language

    var body: some View {
        if case let .array(items) = status["maintenance_rows"] {
            if items.isEmpty {
                Text(language.text("No planned maintenance is listed.", "当前没有列出的维护计划。"))
                    .foregroundStyle(DashboardTheme.muted)
            } else {
                let headers = status["maintenance_headers"].items
                let rows = arrayRows(items, language: language)
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(rows) { row in
                        Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 6) {
                            ForEach(row.cells.indices, id: \.self) { column in
                                GridRow {
                                    Text(headers.indices.contains(column) ? headers[column].display(locale: language.locale) : "")
                                        .fontWeight(.semibold).foregroundStyle(DashboardTheme.muted)
                                    Text(row.cells[column]).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        if row.id != rows.last?.id { DashboardDivider() }
                    }
                }
                .textSelection(.enabled)
            }
        } else {
            Text(language.text("Maintenance schedule unavailable.", "暂时无法获取维护计划。"))
                .foregroundStyle(DashboardTheme.muted)
        }
    }
}

extension JSONValue {
    // Status text can change independently of the service's identity.
    var statusIdentity: String { self["title"].text.components(separatedBy: ":").first ?? self["title"].text }
}

struct AdminView: View {
    let data: JSONValue
    let language: Language
    var body: some View {
        VStack(spacing: 14) {
            Panel(title: language.text("Organization usage", "组织用量")) {
                if data["usage"]["error"] != .null { Notice(text: data["usage"]["error"].errorText) }
                if data["usage"]["has_more"].flag == true { Notice(text: language.text("More records exist beyond the collection limit.", "仍有记录超出本次采集上限。")) }
                RecordTable(headers: [language.text("Date", "日期"), language.text("Model", "模型"), language.text("Requests", "请求"), "Tokens"],
                            rows: rows(data["usage"]["rows"].items, identity: "start_time", keys: ["start_time_local", "model", "num_model_requests", "total_tokens"], language: language), language: language)
            }
            Panel(title: language.text("Organization costs", "组织费用")) {
                if data["costs"]["error"] != .null { Notice(text: data["costs"]["error"].errorText) }
                RecordTable(headers: [language.text("Date", "日期"), language.text("Item", "项目"), language.text("Amount", "金额"), language.text("Currency", "币种")],
                            rows: rows(data["costs"]["rows"].items, identity: "start_time", keys: ["start_time_local", "line_item", "amount", "currency"], language: language), language: language)
            }
        }
    }
}
