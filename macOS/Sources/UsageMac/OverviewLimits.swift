import SwiftUI

struct OverviewLimits: View {
    let model: DashboardModel
    var compact = false
    let showDetails: (Destination) -> Void

    var body: some View {
        let layout = compact ? AnyLayout(VStackLayout(spacing: 14))
                             : AnyLayout(EqualWidthCardsLayout(minimumColumnWidth: 360, spacing: 18))
        layout {
            if model.codexEnabled {
                OverviewLimitCard(model: model, source: .codex, compact: compact) { showDetails(.codex) }
            }
            if model.claudeEnabled {
                OverviewLimitCard(model: model, source: .claude, compact: compact) { showDetails(.claude) }
            }
        }
    }
}

private struct OverviewLimitCard: View {
    let model: DashboardModel
    let source: MeterAgent
    let compact: Bool
    let showDetails: () -> Void
    private var language: Language { model.language }
    private var report: Report { source == .codex ? .online : .claude }
    private var name: String { MeterPalette.name(source.rawValue) }
    private var tint: Color { source.ink(light: false) }

    var body: some View {
        let state = model.reportState(report)
        let data = state.data
        let error = state.error
        let loading = data == nil && model.pending.contains(report)
        TimelineView(.periodic(from: .now, by: 30)) { timeline in
            let info = OverviewLimitInfo(source: source, data: data, error: error,
                                         now: timeline.date, language: language)
            Panel(fillHeight: true) {
                Button(action: showDetails) {
                    header(info, now: timeline.date)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(info.staleMessage ?? language.text("View \(name) limits and account details", "查看 \(name) 额度和账户详情"))
                .accessibilityHint(language.text("Show limit details", "查看额度详情"))
            } content: {
                if loading {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(language.text("Loading…", "正在加载…"))
                    }
                } else if info.windows.isEmpty {
                    Notice(text: info.notice ?? language.text("Limits unavailable", "暂无额度数据"),
                           warning: info.notice != nil)
                } else {
                    let vertical = compact && info.windows.count > 1
                    let layout = vertical ? AnyLayout(VStackLayout(spacing: 13))
                                          : AnyLayout(EqualWidthCardsLayout(minimumColumnWidth: 146, spacing: 22))
                    layout {
                        ForEach(info.windows) { window in
                            LimitMeter(title: window.title(language), reading: window,
                                       hint: language.text("Remaining quota", "剩余额度"),
                                       now: timeline.date, language: language, source: source,
                                       overview: true, condensed: vertical)
                        }
                    }
                    .frame(maxHeight: compact ? .infinity : nil)
                    if let notice = info.notice { Notice(text: notice) }
                }
            }
        }
    }

    private func header(_ info: OverviewLimitInfo, now: Date) -> some View {
        ViewThatFits(in: .horizontal) {
            heading(info, now: now, short: false)
            heading(info, now: now, short: true)
            heading(info, now: now, short: true, omitAge: true)
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
    }

    private func heading(_ info: OverviewLimitInfo, now: Date, short: Bool, omitAge: Bool = false) -> some View {
        HStack(spacing: compact || short ? 5 : 8) {
            DashboardTitle(text: omitAge ? source.name : name, source: source).fixedSize()
            if !info.plan.isEmpty {
                Text(info.plan).lineLimit(1).dashboardBadge(tint).help(info.plan)
            }
            if let stale = info.staleMessage {
                Label(language.text("Stale", "快照过期"), systemImage: "clock.badge.exclamationmark")
                    .dashboardBadge(DashboardTheme.warning).fixedSize()
                    .help(stale)
            }
            if let balance = info.balance {
                let full = language.text("\(balance) credits", "余额 \(balance)")
                Group {
                    if short { Label(balance, systemImage: "creditcard") }
                    else { Text(full) }
                }
                .lineLimit(1).minimumScaleFactor(0.82).fontWeight(.medium).monospacedDigit()
                .layoutPriority(1)
                .help(full).accessibilityLabel(full).highlightChanges(value: balance)
            }
            Spacer(minLength: 0)
            if !omitAge, let updated = info.updated {
                let age = LimitFormatting.age(since: updated, now: now, language: language)
                let relative = language.text("\(age) ago", "\(age)前")
                let brief = LimitFormatting.duration(max(1, now.timeIntervalSince(updated)), language: language, compact: true)
                Text(short ? brief : relative)
                    .fixedSize().font(.caption.weight(.medium)).foregroundStyle(DashboardTheme.muted).monospacedDigit()
                    .help(dateText(updated, language: language)).accessibilityLabel(relative)
            }
            Image(systemName: "chevron.right").fontWeight(.semibold)
                .foregroundStyle(DashboardTheme.muted).accessibilityHidden(true)
        }
    }
}

struct OverviewLimitInfo {
    let windows: [DashboardLimitWindows.Reading]
    let plan: String
    let updated: Date?
    let balance: String?
    let notice: String?
    private(set) var staleMessage: String?

    init(source: MeterAgent, data: JSONValue?, error: String?, now: Date, language: Language) {
        let report = data ?? .null
        let reached = language.text("Usage limit reached", "已达到用量上限")
        switch source {
        case .codex:
            let endpoint = report["endpoints"]["rate_limit_status"]
            let rate = endpoint["data"]
            updated = LimitFormatting.retrievedAt(report)
            windows = DashboardLimitWindows(codex: rate, collected: updated).available
            plan = rate["plan_type"].text
            let credits = LimitFormatting.balance(rate["credits"]["balance"], language: language)
            balance = credits == "—" ? nil : credits
            if rate["rate_limit"]["limit_reached"].flag == true {
                notice = reached
            } else if endpoint["ok"].flag == false {
                notice = endpoint["error"].errorText.isEmpty ? language.text("Limits unavailable", "额度暂不可用") : endpoint["error"].errorText
            } else {
                notice = error
            }
        case .claude:
            let rate = report["rate_limits"]
            let details = ClaudeLimitDetails(rate: rate, now: now)
            updated = details.capturedAt
            windows = DashboardLimitWindows(claude: rate).available
            plan = rate["plan_type"].text.isEmpty ? rate["plan"].text : rate["plan_type"].text
            balance = nil
            if details.stale == true {
                staleMessage = language.text("This snapshot is stale.", "快照已过期。")
            }
            if details.login == .requiresLogin {
                notice = language.text("Sign in to Claude Code again.", "请重新登录 Claude Code。")
            } else if rate["limit_reached"].flag == true {
                notice = reached
            } else if let error {
                notice = error
            } else if let message = details.manualRefreshWarning(language: language) {
                notice = message
            } else if data != nil && (!details.available || details.captureReady != true) {
                notice = language.text("Open Claude Code details to set up limit capture.", "打开 Claude Code 详情，设置额度采集。")
            } else {
                notice = nil
            }
        }
    }
}
