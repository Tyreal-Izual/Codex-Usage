import SwiftUI

struct ActivityHero: View {
    @State private var hovering = false
    let monitor: LocalMonitor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        let data = monitor.data
        let reading = monitor.panelReading
        let speed = reading.speed
        let lang = monitor.model.language
        let running = data["generating"].number ?? 0
        let color = MeterPalette.spectrum(MeterPalette.heat(speed, scale: monitor.options.redline))
        let tier = SpeedScale.tier(speed, scale: monitor.options.redline)
        let animated = !reduceMotion && monitor.options.effects != .off
        let value = data == .null ? "—" : MeterPalette.speed(speed)
        let tools = data["tools"].number ?? 0
        HStack(spacing: 20) {
            SpeedOrb(speed: speed, scale: monitor.options.redline, style: monitor.options.style,
                     light: monitor.lightDial, hero: true, effects: monitor.options.effects,
                     language: lang, dots: reading.lights, completion: monitor.lastCompletion)
                .frame(width: 106, height: 106)
                .contentShape(Circle())
                .onHover { hovering = $0 }
                .modifier(DialHover(hovering: hovering, effects: monitor.options.effects))
                .shadow(color: Color.black.opacity(0.35), radius: 7, y: 4)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .center, spacing: 6) {
                    RollingLabel(text: value, value: speed, size: 43, animated: animated, align: .leading)
                        .frame(width: min(136, CGFloat(value.count) * 28 + 1))
                        .animation(animated ? .smooth(duration: 0.25) : nil, value: value.count)
                    Text("tok/s").font(.headline).foregroundStyle(.secondary).offset(y: 9)
                }
                RollingLabel(text: status(lang, speed, running, tools), value: Double(tier.rawValue),
                             size: 14, weight: .semibold, color: speed >= 0.5 ? color : .gray,
                             digits: false, animated: animated, align: .leading)
                Text(lang.text("Generating \(Int(running))  ·  Tools \(Int(tools))", "生成中 \(Int(running))  ·  工具 \(Int(tools))"))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    private func status(_ l: Language, _ rate: Double, _ running: Double, _ tools: Double) -> String {
        if monitor.sources.isEmpty { return l.text("Sources off", "来源已关闭") }
        if monitor.data == .null { return monitor.failed || monitor.model.needsReconnect ?
            l.text("Unavailable", "暂不可用") : l.text("Reading logs…", "正在读取日志…") }
        if rate == 0 {
            if running > 0 { return l.text("Generating", "生成中") }
            return tools > 0 ? l.text("Using tools", "工具执行中") : l.text("Idle", "待机")
        }
        return SpeedScale.tier(rate, scale: monitor.options.redline).name(l)
    }
}

struct ActivitySources: View {
    let monitor: LocalMonitor
    private var model: DashboardModel { monitor.model }
    private var lang: Language { model.language }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text(lang.text("Sources", "来源")).fontWeight(.semibold)
                Spacer()
                Text(lang.text("Output today", "今日输出"))
                Text("tok/s").frame(width: 54, alignment: .trailing)
            }.foregroundStyle(.secondary)
            if monitor.sources.isEmpty {
                Text(lang.text("Enable Codex or Claude in Settings.", "请在设置中启用 Codex 或 Claude。"))
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(monitor.sources, id: \.self) { source in
                let value = monitor.data["sources"][source]
                let tint = MeterPalette.source(source)
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Circle().fill(tint).frame(width: 8, height: 8)
                        Text(MeterPalette.name(source)).fontWeight(.semibold)
                        Spacer()
                        if monitor.options.showCost, (value["requests"].number ?? 0) > 0 {
                            CostButton(monitor: monitor, source: source)
                        }
                        Text(value["output"].number.map(MeterFormat.tokens) ?? "—")
                            .foregroundStyle(.secondary)
                        Text(value["speed"].number.map(MeterPalette.speed) ?? "—")
                            .fontWeight(.semibold).frame(width: 54, alignment: .trailing)
                    }
                    if source == "codex" {
                        let report = model.reportState(.online).data ?? .null
                        let windows = LimitWindows(report["endpoints"]["rate_limit_status"]["data"]["rate_limit"])
                        let date = LimitFormatting.retrievedAt(report)
                        limit(windows.primary, weekly: false, date: date, tint: tint)
                        limit(windows.weekly, weekly: true, date: date, tint: tint)
                    } else if source == "claude" {
                        let rate = model.reportState(.claude).data?["rate_limits"] ?? .null
                        let info = ClaudeLimitDetails(rate: rate, now: Date.now)
                        limit(rate["five_hour"], weekly: false, date: info.capturedAt, tint: tint, stale: info.stale == true)
                        limit(rate["seven_day"], weekly: true, date: info.capturedAt, tint: tint, stale: info.stale == true)
                    }
                }
            }
        }.monospacedDigit()
    }

    @ViewBuilder private func limit(_ window: JSONValue, weekly: Bool, date: Date?, tint: Color,
                                    stale: Bool = false) -> some View {
        if let used = window["used_percent"].number ?? window["used_percentage"].number {
            let remaining = max(0, min(100, 100 - used))
            let reset = LimitFormatting.resetAt(window, collectedAt: date)
            let duration = weekly ? LimitFormatting.sevenDays : LimitFormatting.fiveHours
            let marker = LimitFormatting.timeLeftFraction(resetAt: reset, now: .now, windowSeconds: duration)
            HStack(spacing: 9) {
                Text(weekly ? "7d" : "5h").frame(width: 19, alignment: .leading)
                ProgressView(value: remaining, total: 100)
                    .progressViewStyle(DashboardProgressStyle(color: tint, height: 5, markerFraction: marker))
                    .frame(height: 9)
                Text(String(format: "%.0f%%", remaining) + lang.text(" left", " 剩余"))
                    .foregroundStyle(.primary)
                if stale { Image(systemName: "clock.badge.exclamationmark").help(lang.text("Stale snapshot", "快照已过期")) }
                if let reset {
                    let weekday = LimitFormatting.resetWeekday(reset, language: lang)
                    Text(weekday)
                        .fixedSize().frame(minWidth: 26, alignment: .trailing)
                        .accessibilityLabel(lang.text("Resets \(weekday)", "\(weekday)重置"))
                }
            }
            .font(.caption.weight(.medium)).foregroundStyle(.secondary)
            .padding(.leading, 16)
        }
    }
}

struct ActivityAgents: View {
    let monitor: LocalMonitor
    @State private var inspector = AgentInspector()

    var body: some View {
        let l = monitor.model.language
        let rows = monitor.data["agents"].items.filter { monitor.sources.contains($0["source"].text) }
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Agent").fontWeight(.semibold)
                Spacer()
                Text(monitor.options.showScore ? l.text("Score", "性能")
                     : monitor.options.relativePerformance ? l.text("Relative", "相对速度") : l.text("Avg", "均速"))
                    .help(l.text("Hover for performance details or click to pin.", "悬停查看性能详情，点击固定。"))
                Text("tok/s").frame(width: 54, alignment: .trailing)
            }.foregroundStyle(.secondary).padding(.bottom, 3)
            if rows.isEmpty {
                Text(l.text("No activity in the last 10 minutes", "最近 10 分钟暂无活动"))
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(identifiedValues(rows, key: { $0["id"].text })) { item in
                AgentActivityRow(monitor: monitor, inspector: inspector, row: item.value)
            }
        }.monospacedDigit()
        .onChange(of: monitor.panelVisible) { if !monitor.panelVisible { inspector.close() } }
        .onDisappear { inspector.close() }
    }
}

struct ActivityTotals: View {
    let monitor: LocalMonitor
    @State private var history = false
    private var l: Language { monitor.model.language }
    var body: some View {
        let data = monitor.data
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text(l.text("Today", "今天")).fontWeight(.semibold)
                Spacer()
                Button { history.toggle() } label: {
                    Label(history ? l.text("Summary", "返回统计") : l.text("History", "历史"),
                          systemImage: history ? "arrow.uturn.backward" : "clock.arrow.circlepath")
                }.buttonStyle(.plain).foregroundStyle(MeterPalette.sky)
                    .disabled(monitor.sources.isEmpty)
            }
            if history && !monitor.sources.isEmpty {
                ActivityHistory(model: monitor.model)
            } else {
                HStack {
                    metric(l.text("Output", "输出"), data == .null ? "—" : MeterFormat.tokens(monitor.total("output")))
                    metric(l.text("Input incl. cache", "输入（含缓存）"), data == .null ? "—" : MeterFormat.tokens(monitor.total("inputs")))
                }
                HStack {
                    metric(l.text("Requests", "请求"), data == .null ? "—" : String(Int(monitor.total("requests"))))
                    metric(l.text("Average speed", "平均速度"), data["average"].number.map { MeterPalette.speed($0) + " tok/s" } ?? "—")
                }
                HStack {
                    Label(l.text("Peak today", "今日峰值"), systemImage: "flag.checkered")
                    Spacer()
                    if let peak = data["peak"].number, peak > 0, let time = data["peakAt"].number {
                        Text(MeterPalette.speed(peak) + " tok/s").foregroundStyle(MeterPalette.sky).bold()
                        Text(Date(timeIntervalSince1970: time), style: .time).foregroundStyle(.secondary)
                    } else { Text("—") }
                }
                if monitor.options.showCost {
                    CostButton(monitor: monitor)
                }
            }
        }.monospacedDigit()
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            Text(value).font(.system(.title2, design: .rounded, weight: .bold)).lineLimit(1).minimumScaleFactor(0.75)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ActivityHistory: View {
    let model: DashboardModel
    @State private var claude = false
    var body: some View {
        let l = model.language
        let useClaude = model.claudeEnabled && (claude || !model.codexEnabled)
        let data = model.reportState(useClaude ? .claude : .local).data ?? .null
        let items = data[useClaude ? "local_usage" : "sessions"]["daily_usage"].items
        let maxValue = max(1, items.compactMap { $0["total_tokens"].number }.max() ?? 1)
        VStack(alignment: .leading, spacing: 9) {
            if model.claudeEnabled && model.codexEnabled {
                Picker(l.text("Source", "来源"), selection: $claude) {
                    Text("Codex").tag(false)
                    Text("Claude").tag(true)
                }.pickerStyle(.segmented)
            }
            Text(l.text("Local dashboard history · total tokens", "本机主窗口历史 · 总 token"))
                .font(.caption).foregroundStyle(.secondary)
            if items.isEmpty { Text(l.text("No history", "暂无历史")).foregroundStyle(.secondary) }
            ForEach(identifiedValues(Array(items.suffix(14).reversed()), key: { $0["date"].text })) { item in
                let n = item.value["total_tokens"].number ?? 0
                HStack {
                    Text(item.value["date"].text)
                    ProgressView(value: n, total: maxValue).progressViewStyle(.linear)
                    Text(MeterFormat.tokens(n)).frame(width: 65, alignment: .trailing)
                }.font(.caption.monospacedDigit())
            }
        }
    }
}
