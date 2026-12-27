import SwiftUI

struct CodexLimits: View, Equatable {
    private let endpoint: JSONValue
    private let collected: Date?
    let language: Language
    var fillHeight = false
    private var rate: JSONValue { endpoint["data"] }

    init(data: JSONValue, language: Language, fillHeight: Bool = false) {
        endpoint = data["endpoints"]["rate_limit_status"]
        collected = LimitFormatting.retrievedAt(data)
        self.language = language
        self.fillHeight = fillHeight
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { timeline in
            let windows = DashboardLimitWindows(codex: rate, collected: collected)
            Panel(title: language.text("Codex Online Rate Limits", "Codex 在线额度"), source: .codex,
                  subtitle: language.text("Read-only backend endpoints", "只读后端接口"),
                  facts: facts(now: timeline.date), fillHeight: fillHeight) {
                if endpoint["ok"].flag == false {
                    Notice(text: endpoint["error"].errorText)
                }
                DetailLimitMeters(windows: windows, source: .codex, now: timeline.date,
                                  language: language, stackFooter: fillHeight)
                if rate["rate_limit"]["limit_reached"].flag == true {
                    Notice(text: language.text("Usage limit reached", "已达到用量上限"))
                }
            }
        }
    }

    private func facts(now: Date) -> [PanelFact] {
        let reached = rate["rate_limit"]["limit_reached"]
        return [
            PanelFact(id: "plan", label: language.text("Plan", "套餐"), value: rate["plan_type"].display(locale: language.locale)),
            PanelFact(id: "reached", label: language.text("Limit Reached", "达到上限"),
                      value: LimitFormatting.boolean(reached, language: language), tone: LimitFormatting.reachedTone(reached)),
            PanelFact(id: "updated", label: language.text("Updated", "更新于"),
                      value: LimitFormatting.age(since: collected, now: now, language: language),
                      help: collected.map { dateText($0, language: language) } ?? ""),
            PanelFact(id: "balance", label: language.text("Credits Balance", "积分余额"),
                      value: LimitFormatting.balance(rate["credits"]["balance"], language: language), tracksChanges: true),
            PanelFact(id: "credits", label: language.text("Has Credits", "有可用积分"),
                      value: LimitFormatting.boolean(rate["credits"]["has_credits"], language: language))
        ]
    }
}

struct ClaudeLimits: View, Equatable {
    private let rate: JSONValue
    let language: Language
    var fillHeight = false

    init(data: JSONValue, language: Language, fillHeight: Bool = false) {
        rate = data["rate_limits"]
        self.language = language
        self.fillHeight = fillHeight
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { timeline in
            let details = ClaudeLimitDetails(rate: rate, now: timeline.date)
            let windows = DashboardLimitWindows(claude: rate)
            Panel(title: language.text("Claude Code Rate Limits", "Claude Code 订阅额度"), source: .claude,
                  subtitle: language.text("Claude Code subscription usage snapshot", "Claude Code 订阅用量快照"),
                  facts: details.facts(now: timeline.date, language: language), fillHeight: fillHeight) {
                DetailLimitMeters(windows: windows, source: .claude, now: timeline.date,
                                  language: language, stackFooter: fillHeight)
                if let warning = details.manualRefreshWarning(language: language) {
                    Notice(text: warning)
                }
                if details.login == .requiresLogin {
                    Notice(text: language.text("Sign in again with: claude auth login", "请重新登录：claude auth login"))
                }
                if !details.available || details.captureReady != true {
                    Notice(text: language.text("Enable limit capture once in Terminal:", "在终端执行一次以启用限额采集："), warning: false)
                    Text(rate["install_command"].text).font(.caption.monospaced()).textSelection(.enabled)
                }
            }
        }
    }
}

private struct DetailLimitMeters: View {
    let windows: DashboardLimitWindows
    let source: MeterAgent
    let now: Date
    let language: Language
    let stackFooter: Bool

    var body: some View {
        if windows.available.isEmpty {
            Text(language.text("Limits unavailable", "暂无额度数据"))
                .font(.callout).foregroundStyle(DashboardTheme.muted)
        } else {
            EqualWidthCardsLayout(minimumColumnWidth: 300, spacing: 12) {
                ForEach(windows.available) { window in
                    LimitMeter(title: window.title(language), reading: window,
                               hint: language.text("Remaining quota", "剩余额度"),
                               now: now, language: language, stackFooter: stackFooter, source: source)
                }
            }
        }
    }
}
