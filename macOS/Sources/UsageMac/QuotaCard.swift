import SwiftUI

struct QuotaCard: View {
    let monitor: LocalMonitor
    let windowID: String
    let close: () -> Void
    private var l: Language { monitor.model.language }
    private var window: QuotaWindow? { monitor.quotaWindows.first { $0.id == windowID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let w = window {
                HStack {
                    Circle().fill(MeterPalette.source(w.source)).frame(width: 8, height: 8)
                    Text(w.provider + " · " + w.period).font(.headline)
                    Spacer()
                    Text(w.percent + l.text(" used", " 已用")).fontWeight(.semibold)
                    Button(action: close) {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 15)).foregroundStyle(.secondary)
                    }.buttonStyle(.plain).accessibilityLabel(l.text("Close details", "关闭详情"))
                }
                Divider()
                detail(l.text("Resets", "重置时间"), format(w.reset))
                detail(l.text("Updated", "更新于"), format(w.observed))
                if let date = w.observed {
                    let age = LimitFormatting.age(since: date, now: .now, language: l)
                    detail(l.text("Snapshot age", "距上次更新"), age + (w.stale ? l.text(" · stale", " · 已过期") : ""))
                }
                if let elapsed = w.elapsed(at: .now) {
                    detail(l.text("Time elapsed", "时间进度"), String(format: "%.0f%%", elapsed * 100))
                }
                if !w.plan.isEmpty { detail(l.text("Plan", "套餐"), w.plan) }
                if monitor.options.showCost {
                    Divider()
                    costs(w)
                }
                if monitor.model.demo { Text(l.text("Demo data", "演示数据")).foregroundStyle(.secondary) }
            }
        }
        .font(.callout).monospacedDigit().padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { GlassBackdrop(radius: 15) }
        .environment(\.colorScheme, .dark)
        .environment(\.locale, l.locale)
        .onChange(of: window == nil) { if window == nil { close() } }
    }

    private func format(_ date: Date?) -> String {
        date?.formatted(.dateTime.weekday(.abbreviated).month().day().hour().minute().locale(l.locale)) ?? "—"
    }

    private func detail(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 2)
            Text(value).fontWeight(.medium).multilineTextAlignment(.trailing)
        }
    }

    @ViewBuilder private func costs(_ w: QuotaWindow) -> some View {
        let row = monitor.quotaBook.entry(w)
        if !monitor.allowsWindowCosts {
            Text(l.text("Include this Mac in Connections to estimate its subscription window.",
                        "在「连接」中开启本机，即可估算本机的订阅周期用量。"))
        } else if row["multipleAccounts"].flag == true {
            Text(l.text("Multiple Codex accounts detected in local logs. Window estimates are hidden.",
                        "本机日志中检测到多个 Codex 账号，已隐藏周期金额和预计额度。"))
                .font(.callout).foregroundStyle(.secondary)
        } else if w.request(at: .now) == nil {
            Text(l.text("Waiting for a current reset time and usage snapshot.", "等待有效的重置时间和用量快照。"))
        } else if row == .null {
            if monitor.quotaBook.failed {
                Text(l.text("Window data unavailable. Retrying…", "周期数据暂不可用，正在重试…"))
            } else {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(l.text("Reading this window’s usage…", "正在读取本周期用量…"))
                }
            }
        } else {
            detail(l.text("Used on this Mac", "本机本周期已用"), QuotaMoney.used(row, full: true))
            if let cap = row["cap"].number {
                detail(l.text("Estimated cap", "预计额度"), "≈" + CostSummary.dollars(cap))
                if let low = row["low"].number, let high = row["high"].number {
                    detail(l.text("Range", "估算区间"), CostSummary.dollars(low) + " – " + CostSummary.dollars(high))
                }
                if let account = row["account"].number, let share = row["coverage"].number {
                    detail(l.text("Account at capture", "快照时账户约已用"), "≈" + CostSummary.dollars(account))
                    detail(l.text("Seen on this Mac", "本机可见用量占比"), String(format: "%.0f%%", share * 100))
                }
                let count = Int(row["periods"].number ?? 1)
                let level = row["confidence"].text == "medium" && !w.stale ? l.text("Medium", "中") : l.text("Low", "低")
                let samples = count == 1 ? "1 window" : "\(count) windows"
                detail(l.text("Confidence", "可信度"), l.text("\(level) · \(samples)", "\(level) · 依据 \(count) 个周期"))
            } else {
                detail(l.text("Estimated cap", "预计额度"), l.text("Insufficient data", "样本不足"))
            }
            if let missing = row["unknown"].number, missing > 0 {
                Text(l.text("\(Int(missing)) unpriced requests excluded.", "有 \(Int(missing)) 笔请求未定价，未计入金额。"))
                    .font(.caption).foregroundStyle(.orange)
            }
            if let unfinished = row["unfinished"].number, unfinished > 0 {
                UnfinishedNotice(count: Int(unfinished), language: l)
            } else if row["incomplete"].flag == true {
                Text(l.text("Some logs were unreadable.", "部分日志未完整读取。")).font(.caption).foregroundStyle(.orange)
            }
            let scope = w.source == "claude" ? l.text("Claude Code + Desktop", "Claude Code 和 Desktop") : "Codex"
            Text(l.text("Based on \(scope) logs on this Mac and the provider’s percentage. API equivalents exclude SSH usage. Actual limits may differ.",
                        "按本机 \(scope) 日志与厂商使用百分比折算为 API 等值美元，不含 SSH 用量。实际额度以厂商为准。"))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
