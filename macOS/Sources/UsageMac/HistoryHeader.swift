import SwiftUI

/// Keep the count visible while retaining device names, coverage and timestamps
/// in a selectable disclosure. History connectivity is independent of live SSH.
struct HistoryStatus {
    let symbol: String
    let title: String
    let details: String
    var short: String = ""
    var tint: Color = DashboardTheme.warning

    static func current(_ data: JSONValue, failed: Bool, language l: Language,
                        summary: HistoryReport? = nil, names: [String: String] = [:]) -> Self? {
        func display(_ host: String) -> String {
            let alias = names[host]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return alias.isEmpty ? host : alias
        }
        let devices = data["devices"].object
        let missing = devices.keys.filter { devices[$0]?["state"].text == "missing" }.sorted()
        let cached = devices.keys.filter { devices[$0]?["state"].text == "cached" }.sorted()
        let offline = missing.count + cached.count
        var lines = [String]()
        if failed {
            lines.append(l.text("Refresh failed. Showing the last snapshot.", "刷新失败，显示上次读取的数据。"))
        } else if data["offlineSnapshot"].flag == true {
            lines.append(l.text("Device offline. Showing the last saved totals.", "设备离线，显示上次保存的汇总。"))
        } else if data["cached"].flag == true {
            lines.append(l.text("Showing saved totals while checking the logs…", "正在核对会话日志，暂时显示上次汇总…"))
        }
        if offline > 0 {
            if !missing.isEmpty {
                lines.append(l.text("Unavailable", "暂无数据") + " · " + missing.map(display).joined(separator: ", "))
            }
            if !cached.isEmpty {
                let previous = cached.map { host in
                    let stamp = devices[host]?["synced"].number.map { dateText(Date(timeIntervalSince1970: $0), language: l) }
                    return display(host) + (stamp.map { " (\($0))" } ?? "")
                }
                lines.append(l.text("Using last sync", "使用上次同步数据") + " · " + previous.joined(separator: ", "))
            }
            if devices.values.contains(where: { $0["partial"].flag == true }) {
                lines.append(l.text("Some earlier dates were not synced.", "部分较早日期尚未同步。"))
            }
            return Self(symbol: "wifi.slash", title: l.text("\(offline) offline", "\(offline) 台离线"),
                        details: lines.joined(separator: "\n"), short: String(offline))
        }
        if !lines.isEmpty {
            if failed || data["offlineSnapshot"].flag == true {
                return Self(symbol: "clock.arrow.circlepath", title: l.text("Saved data", "已存数据"), details: lines[0])
            }
            return Self(symbol: "arrow.triangle.2.circlepath", title: l.text("Checking", "核对中"),
                        details: lines[0], tint: DashboardTheme.muted)
        }
        // The full page retains its inline recovery and rebuild controls.
        guard let summary else { return nil }
        if (data["skipped"].number ?? 0) > 0 || data["trafficError"].flag == true ||
            devices.values.contains(where: { $0["partial"].flag == true }) {
            return Self(symbol: "exclamationmark.triangle", title: l.text("Partial", "数据不全"),
                        details: l.text("Some records are missing. See Usage history for details.", "部分记录缺失，详情请查看「用量历史」。"))
        }
        if data["cacheError"].flag == true {
            return Self(symbol: "exclamationmark.triangle", title: l.text("Not saved", "未保存"),
                        details: l.text("Could not save usage history.", "未能保存用量历史。"))
        }
        if !summary.retainedDays.isEmpty {
            let count = summary.retainedDays.count
            return Self(symbol: "clock.arrow.circlepath", title: l.text("Saved data", "已存数据"),
                        details: l.text("Using saved totals for \(count) days", "有 \(count) 天沿用已保存的汇总"))
        }
        if summary.total.unfinished > 0 {
            let count = Int(summary.total.unfinished)
            return Self(symbol: "clock", title: l.text("Pending", "未完成"),
                        details: l.text("Excluded \(count) unfinished Claude responses", "未计入 \(count) 条未结束的 Claude 回复"),
                        tint: DashboardTheme.muted)
        }
        return nil
    }
}

struct HistoryStatusBadge: View {
    let status: HistoryStatus
    var compact = false
    @State private var showing = false

    var body: some View {
        Button { showing.toggle() } label: {
            HStack(spacing: 4) {
                Image(systemName: status.symbol)
                let text = compact ? status.short : status.title
                if !text.isEmpty { Text(text) }
            }
            .dashboardBadge(status.tint).fixedSize()
        }
        .buttonStyle(.plain)
        .help(status.details)
        .accessibilityLabel(status.title)
        .accessibilityValue(status.details)
        .popover(isPresented: $showing) {
            VStack(alignment: .leading, spacing: 9) {
                Label(status.title, systemImage: status.symbol).foregroundStyle(status.tint).font(.headline)
                let description = Text(status.details).font(.callout).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                ViewThatFits(in: .vertical) {
                    description
                    ScrollView { description }.frame(height: 220)
                }.frame(maxHeight: 220)
            }
            .padding(15).frame(width: 316).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct HistoryMetricPicker: View {
    @Binding var metric: HistoryMetric
    let language: Language
    var compact = false
    var remoteOnly = false

    var body: some View {
        HStack(spacing: 1) {
            ForEach(HistoryMetric.allCases.filter { !remoteOnly || $0 != .network }) { option in
                let selected = option == metric
                Button { metric = option } label: {
                    Text(compact && option == .output ? language.text("Output", "输出") : option.title(language))
                        .font((compact ? Font.caption : .subheadline).weight(.semibold))
                        .foregroundStyle(selected ? DashboardTheme.background : DashboardTheme.muted)
                        .padding(.horizontal, compact ? 6 : 9).frame(height: 22)
                        .background(selected ? DashboardTheme.accent : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(option.title(language))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2).background(.white.opacity(0.075), in: RoundedRectangle(cornerRadius: 8))
        .fixedSize()
    }
}
