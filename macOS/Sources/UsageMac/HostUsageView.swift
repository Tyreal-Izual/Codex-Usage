import SwiftUI

enum UsageScope: Hashable, Identifiable {
    case combined, local, remote(String)

    var id: String {
        switch self {
        case .combined: return "all"
        case .local: return "local"
        case .remote(let name): return "ssh:" + name
        }
    }

    static func options(hosts: [String]) -> [Self] { [.combined, .local] + hosts.map(Self.remote) }

    func title(_ language: Language) -> String {
        switch self {
        case .combined: return language.text("All hosts", "全部主机")
        case .local: return language.text("This Mac", "本机")
        case .remote(let name): return name
        }
    }

    func totalTokens(in data: JSONValue, claude: Bool = false) -> JSONValue {
        switch self {
        case .combined: return data["model_usage"]["total_tokens"]
        case .local: return claude ? data["local_usage"]["token_totals"]["total_tokens"] : data["sqlite_threads"]["selected"]["tokens_used_sum"]
        case .remote(let name): return data["hosts"][name]["totals"]["total_tokens"]
        }
    }

    func models(in data: JSONValue, claude: Bool = false) -> JSONValue {
        switch self {
        case .combined: return data["model_usage"]["models"]
        case .local: return claude ? data["local_usage"]["by_model"] : data["sqlite_threads"]["selected"]["by_model"]
        case .remote(let name): return data["hosts"][name]["models"]
        }
    }

    var remoteHost: String? {
        if case .remote(let host) = self { return host }
        return nil
    }

    func updatedMilliseconds(in data: JSONValue, claude: Bool = false) -> Double? {
        switch self {
        case .local: return (claude ? data["local_usage"]["latest_record_at_unix_ms"] : data["sqlite_threads"]["selected"]["updated_at_unix_ms"]).number
        case .combined: return data["combined_updated_at_unix_ms"].number
        case .remote(let name):
            let status = data["status"].items.first { $0["host"].text == name }
            return status?["synced_at"].number.map { $0 * 1000 }
        }
    }
}

private extension JSONValue {
    var compactTokens: String {
        let format = FloatingPointFormatStyle<Double>.number.notation(.compactName)
            .precision(.fractionLength(0...2)).locale(Locale(identifier: "en_US"))
        return number?.formatted(format) ?? "—"
    }
}

struct HostTokenSplit {
    let local: JSONValue
    let ssh: JSONValue
    let claude: Bool

    init?(_ usage: JSONValue) {
        claude = usage["source"].text == "claude_requests"
        if claude {
            guard usage["total_tokens"].number != nil else { return nil }
        } else {
            guard usage["source"].text == "local_sqlite_and_ssh",
                  usage["local_tokens"].number != nil, usage["additional_ssh_tokens"].number != nil else { return nil }
        }
        local = usage["local_tokens"]
        ssh = usage["additional_ssh_tokens"]
    }

    var compact: String { local.compactTokens + " + " + ssh.compactTokens }

    func description(_ language: Language) -> String {
        (claude ? language.text("Local Claude usage", "本机 Claude 用量") : language.text("Local thread database", "本机会话数据库")) + " " + local.display(locale: language.locale)
            + " + " + language.text("SSH additions", "SSH 新增") + " " + ssh.display(locale: language.locale)
    }
}

private struct HostHeaderUpdate: View {
    let scope: UsageScope
    let updatedAt: Double?
    let now: Date
    let language: Language

    var body: some View {
        let date = updatedAt.flatMap { $0 > 0 ? LimitFormatting.timestamp(.number($0 / 1000)) : nil }
        let label = scope.remoteHost == nil ? language.text("Updated", "更新于") : language.text("Synced", "同步于")
        let age = LimitFormatting.age(since: date, now: now, language: language)
        let full = date == nil ? label + " —" : label + " " + age + language.text(" ago", "前")
        let help = date.map { label + " " + dateText($0, language: language) } ?? full
        let fact = PanelFact(id: "updated", label: label, value: age, help: help)
        let compactAge = shortAge(since: date)
        let compactFact = PanelFact(id: fact.id, label: label, value: compactAge, help: help)
        ViewThatFits(in: .horizontal) {
            PanelFactBadge(fact: fact).equatable().fixedSize()
            PanelFactBadge(fact: compactFact).equatable().fixedSize()
            PanelFactBadge(fact: PanelFact(id: fact.id, label: "", value: compactAge, help: help)).equatable()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(full)
    }

    private func shortAge(since date: Date?) -> String {
        guard let date else { return "—" }
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return language.text("<1m", "<1分") }
        let minutes = Int(seconds / 60)
        if minutes < 60 { return String(minutes) + language.text("m", "分") }
        if minutes < 1440 { return String(minutes / 60) + language.text("h", "时") }
        return String(minutes / 1440) + language.text("d", "天")
    }
}

struct HostModelOverview: View {
    let model: DashboardModel
    let claude: Bool
    let showDetails: () -> Void
    private var language: Language { model.language }

    var body: some View {
        let localReport: Report = claude ? .claude : .local
        let hostReport: Report = claude ? .claudeHosts : .hosts
        let waiting = model.usageScope == .combined && model.reportState(hostReport).data == nil
        let scope: UsageScope = waiting ? .local : model.usageScope
        let report = scope == .local ? localReport : hostReport
        let data = model.reportState(report).data ?? .null
        let split = scope == .combined ? HostTokenSplit(data["model_usage"]) : nil
        let scopeName = scope.title(language)
        let total = scope.totalTokens(in: data, claude: claude)
        let exactTotal = scopeName + " · " + total.display(locale: language.locale) + " tokens"
        let totalHelp = [exactTotal, split?.description(language)].compactMap { $0 }.joined(separator: "\n")
        let usage = modelCard(scope: scope, data: data, waiting: waiting, total: total)
        let host = scope.remoteHost
        let hasIssue = data["status"].items.contains { !$0["error"].text.isEmpty && (host == nil || $0["host"].text == host) }

        Panel(fillHeight: true) {
            Button(action: showDetails) {
                HStack(spacing: 6) {
                    DashboardTitle(text: usage.title, source: claude ? .claude : .codex).fixedSize()
                    Group {
                        if waiting {
                            Text(language.text("Waiting for SSH", "等待 SSH")).help(usage.subtitle)
                                .font(.caption).foregroundStyle(DashboardTheme.muted).lineLimit(1)
                        } else {
                            TimelineView(.periodic(from: .now, by: 60)) { timeline in
                                HostHeaderUpdate(scope: scope, updatedAt: usage.updatedAt, now: timeline.date, language: language)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if hasIssue {
                        let hint = language.text("Partial or cached", "部分数据暂缺或来自缓存")
                        Image(systemName: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(DashboardTheme.warning)
                            .help(hint).accessibilityLabel(hint)
                    }
                    Text(split?.compact ?? scopeName)
                        .font(.subheadline.weight(.semibold)).monospacedDigit()
                        .lineLimit(1).truncationMode(.middle)
                        .fixedSize(horizontal: split != nil, vertical: true).help(totalHelp).accessibilityLabel(totalHelp)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                        .foregroundStyle(DashboardTheme.muted).accessibilityHidden(true)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(language.text("Open model details", "查看模型详情"))
            .help(totalHelp)
        } content: {
            if waiting, let error = model.reportState(hostReport).error { Notice(text: error) }
            SourceSection(report: report, model: model, fillHeight: true) { _ in usage.cardContent }
        }
    }

    private func modelCard(scope: UsageScope, data: JSONValue, waiting: Bool, total: JSONValue) -> ModelUsage {
        let items = scope.models(in: data, claude: claude)
        let subtitle: String
        if scope == .local {
            subtitle = waiting ? language.text("This Mac · waiting for SSH data", "本机 · 等待 SSH 数据")
                               : language.text("Local usage", "本机用量")
        } else {
            subtitle = language.text("Session logs across hosts", "各主机会话日志")
        }
        let title = claude ? language.text("Claude Code Models", "Claude Code 模型") : language.text("Codex Models", "Codex 模型")
        return ModelUsage(title: title, items: items.items, tokenKey: claude ? "total_tokens" : "tokens_used",
                          countKey: claude ? "requests" : "threads", language: language, subtitle: subtitle,
                          updatedAt: scope.updatedMilliseconds(in: data, claude: claude), fillHeight: true,
                          unavailable: items == .null, totalTokens: total)
    }
}

struct HostUsageHistory: View {
    let model: DashboardModel
    let claude: Bool
    private var hostReport: Report { claude ? .claudeHosts : .hosts }
    private var language: Language { model.language }

    var body: some View {
        switch model.usageScope {
        case .local:
            SourceSection(report: claude ? .claude : .local, model: model) { LocalDetails(data: $0, claude: claude, language: language) }
        case .combined:
            SourceSection(report: hostReport, model: model) { data in
                let statuses = data["status"].items
                HostHistory(claude: claude, summary: data["combined"], statuses: statuses.filter { $0["host"] == .null } + statuses.filter { $0["host"] != .null },
                            title: language.text("All hosts · session logs", "全部主机 · 会话日志"),
                            language: language, models: data["model_usage"]["models"], modelSource: HostTokenSplit(data["model_usage"])?.description(language)
                                ?? language.text("Session logs across hosts", "各主机会话日志"))
            }
        case .remote(let host):
            SourceSection(report: hostReport, model: model) { data in
                let summary = data["hosts"][host]
                HostHistory(claude: claude, summary: summary, statuses: data["status"].items.filter { $0["host"].text == host },
                            title: host, language: language, models: summary["models"],
                            modelSource: language.text("SSH session logs", "SSH 会话日志"))
            }
        }
    }
}

private struct HostHistory: View {
    let claude: Bool
    let summary: JSONValue
    let statuses: [JSONValue]
    let title: String
    let language: Language
    let models: JSONValue
    let modelSource: String

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(statuses, id: \.objectHostName) { status in
                let host = status["host"].text
                let name = host.isEmpty ? language.text("This Mac", "本机") : host
                let error = status["error"].text
                let date = LimitFormatting.timestamp(status["synced_at"])
                HStack {
                    Image(systemName: error.isEmpty ? "checkmark.circle" : "exclamationmark.triangle")
                        .accessibilityHidden(true)
                    Text(name)
                    if status["session_tokens"].number != nil {
                        Text(status["session_tokens"].display(locale: language.locale) + " tokens")
                    }
                    if let date {
                        Text(language.text("Last synced", "上次同步") + " " + dateText(date, language: language))
                    }
                    if !error.isEmpty { Text(hostError(error, language: language)) }
                }
                .font(.callout)
                .accessibilityElement(children: .combine)
            }
            if summary != .null {
                TokenSummary(title: title, totals: summary["totals"], language: language)
                if let errors = summary["errors"].number, errors > 0 {
                    Notice(text: language.text("Some usage records could not be read.", "部分用量记录未能读取。"))
                }
            } else {
                Notice(text: language.text("No session log snapshot available yet.", "暂无可用的会话日志快照。"))
            }
            if models != .null {
                ModelUsage(title: language.text("Usage by model", "按模型统计"), items: models.items,
                           tokenKey: claude ? "total_tokens" : "tokens_used", countKey: claude ? "requests" : "threads",
                           language: language, subtitle: modelSource, totalTokens: claude ? summary["totals"]["total_tokens"] : nil)
            }
            if summary != .null {
                Panel(title: language.text("Daily history", "每日记录"), symbol: "calendar",
                      subtitle: claude ? language.text("Usage grouped by request date", "按请求日期汇总用量")
                                    : language.text("Session totals grouped by session start date", "按会话开始日期汇总的会话累计量")) {
                    RecordTable(headers: [language.text("Date", "日期"), claude ? language.text("Requests", "请求") : language.text("Sessions", "会话"), "Tokens",
                                          language.text("Input", "输入"), language.text("Output", "输出")],
                                rows: rows(summary["daily"].items.reversed(), identity: "date",
                                           keys: ["date", claude ? "requests" : "sessions", "total_tokens", "input_tokens", "output_tokens"],
                                           language: language), language: language)
                }
            }
        }
    }
}

private extension JSONValue {
    var objectHostName: String { self["host"].text }
}

private func hostError(_ error: String, language: Language) -> String {
    switch error {
    case "SSH connection failed": return language.text(error, "SSH 连接失败")
    case "SSH collection failed or timed out": return language.text(error, "SSH 采集失败或超时")
    case "Python 3 unavailable": return language.text(error, "远端缺少 Python 3")
    case "Claude projects directory unavailable": return language.text(error, "找不到 Claude 会话日志目录")
    case "Some Claude usage records could not be read": return language.text(error, "部分 Claude 用量记录未能读取")
    case "Codex sessions directory unavailable": return language.text(error, "找不到 Codex 会话目录")
    case "Cannot read local Codex sessions": return language.text(error, "无法读取本机会话日志")
    case "Could not save the offline snapshot": return language.text(error, "无法保存离线快照")
    default: return language.text(error, "无法读取用量数据")
    }
}
