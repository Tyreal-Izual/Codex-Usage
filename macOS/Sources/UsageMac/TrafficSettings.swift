import SwiftUI

struct TrafficSettings: View {
    @Bindable var monitor: LocalMonitor
    private var l: Language { monitor.model.language }

    var body: some View {
        Form {
            Section(l.text("Network traffic", "网络流量")) {
                Toggle(l.text("Monitor network traffic on this Mac", "监测此 Mac 的网络流量"),
                       isOn: $monitor.options.showNetwork)
                Toggle(l.text("Sample Codex and Claude processes", "采样 Codex 和 Claude 进程流量"),
                       isOn: $monitor.options.processTraffic)
                    .disabled(!monitor.options.showNetwork)
                Toggle(l.text("Show agent traffic and wake the floating meter", "在悬浮球上显示 Agent 网速并唤醒"),
                       isOn: $monitor.options.orbNetwork)
                    .disabled(!monitor.options.agentNetworkEnabled)
            }
            if monitor.options.showNetwork {
                Section(monitor.model.demo ? l.text("This Mac · Demo", "此 Mac · 演示") : l.text("This Mac", "此 Mac")) {
                    InterfaceRates(monitor: monitor)
                }
                if monitor.options.processTraffic {
                    Section(l.text("Agents · sampled totals", "Agent · 采样期间累计")) {
                        ProcessRates(monitor: monitor)
                    }
                }
            }
            Section(l.text("How it works", "采样说明")) {
                Text(l.text("Mac rates include other apps. Interface counters are sampled about once a second while this page or the menu is open. Idle rates disappear from the menu and meter.",
                            "整机网速包含其他应用。打开本页或菜单时，每秒左右读取一次网卡计数。空闲后，菜单和悬浮球会自动隐藏网速。"))
                Text(l.text("Agent rates use nettop about every two seconds, including while waiting to wake the meter. Claude Code and Desktop share one counter. Process names can miss child tools. Totals may reset after a pause or source change. No packets or destinations are recorded.",
                            "Agent 流量来自 nettop，约每 2 秒按进程名采样，开启流量唤醒后也会在后台采样。Claude Code 和 Desktop 合并，可能遗漏子进程。采样中断或切换来源后累计值可能重置。不记录数据包内容或目标地址。"))
            }.font(.callout).foregroundStyle(.secondary)
        }
        .settingsForm()
    }
}

private struct InterfaceRates: View {
    let monitor: LocalMonitor
    var body: some View {
        let l = monitor.model.language
        let down = monitor.samples.compactMap(\.down), up = monitor.samples.compactMap(\.up)
        let limit = max(1000, down.max() ?? 0, up.max() ?? 0)
        VStack(spacing: 10) {
            HStack(spacing: 20) {
                speed(l.text("Download", "下载"), "arrow.down", monitor.samples.last?.down, .blue)
                speed(l.text("Upload", "上传"), "arrow.up", monitor.samples.last?.up, .purple)
            }
            if down.count > 1 {
                VStack(spacing: 0) {
                    MeterTrace(values: down, limit: limit, color: .blue).frame(height: 32)
                    Divider()
                    MeterTrace(values: up, limit: limit, color: .purple, mirrored: true).frame(height: 32)
                }
            } else {
                Text(l.text("Waiting for interface samples…", "等待网卡采样…"))
                    .font(.caption).foregroundStyle(.secondary).frame(height: 65)
            }
        }.padding(.vertical, 5)
    }

    private func speed(_ title: String, _ icon: String, _ rate: Double?, _ color: Color) -> some View {
        HStack {
            Label(title, systemImage: icon).font(.callout).foregroundStyle(color)
            Spacer(minLength: 4)
            Text(rate.map(TransferFormat.compact) ?? "—")
                .font(.system(.title3, design: .rounded, weight: .semibold))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        }.frame(maxWidth: .infinity)
    }
}

private struct ProcessRates: View {
    @Environment(\.colorScheme) private var colorScheme
    let monitor: LocalMonitor
    var body: some View {
        let l = monitor.model.language
        let agents = MeterAgent.allCases.filter { monitor.model.sources.contains($0.rawValue) }
        if agents.isEmpty {
            Text(l.text("Enable Codex or Claude in Data sources.", "请在「数据来源」中打开 Codex 或 Claude。"))
                .foregroundStyle(.secondary)
        } else if monitor.processSample == .null {
            Text(l.text("Waiting for process counters. Check Connections if unavailable.",
                        "等待进程计数。若持续没有数据，请检查「连接」。")).foregroundStyle(.secondary)
        } else {
            ForEach(agents) { agent in
                let stats = monitor.processSample[agent.rawValue]
                HStack {
                    Circle().fill(agent.ink(light: colorScheme == .light)).frame(width: 8, height: 8)
                    Text(agent.name).fontWeight(.medium)
                    Spacer()
                    if let down = stats["down"].number, let up = stats["up"].number {
                        direction("↓", down, stats["received"].number, .blue)
                        direction("↑", up, stats["sent"].number, .purple)
                    } else {
                        Text(l.text("No sample yet", "暂无采样")).font(.callout).foregroundStyle(.secondary)
                    }
                }
                .monospacedDigit().frame(minHeight: 34)
            }
        }
    }

    private func direction(_ arrow: String, _ rate: Double, _ bytes: Double?, _ tint: Color) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(arrow + " " + TransferFormat.compact(rate)).foregroundStyle(tint)
            if let bytes {
                Text(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .decimal))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.frame(width: 123, alignment: .trailing)
    }
}
