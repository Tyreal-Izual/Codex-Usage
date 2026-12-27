import SwiftUI

enum HardwareFormat {
    static func reading(_ value: JSONValue, _ unit: String = "", scale: Double = 1, decimals: Int = 0) -> String {
        guard let n = value.number, n.isFinite, n >= 0 else { return "—" }
        return String(format: "%.*f", decimals, n / scale) + unit
    }

    static func memory(_ used: JSONValue, _ total: JSONValue, scale: Double) -> String {
        guard let size = total.number, size > 0, used.number != nil else { return "—" }
        return reading(used, scale: scale, decimals: 1) + "/" + reading(total, " GiB", scale: scale, decimals: 1)
    }

    static func fraction(_ used: JSONValue, _ total: JSONValue = .integer(100)) -> Double? {
        guard let n = used.number, let size = total.number, n.isFinite, size.isFinite, n >= 0, size > 0 else { return nil }
        return min(1, n / size)
    }

    static func gpuTitle(_ gpu: JSONValue) -> String {
        let name = gpu["name"].text.replacingOccurrences(of: "NVIDIA GeForce ", with: "")
        return name.isEmpty ? "GPU" : name
    }
}

struct HardwareTile: View {
    let name: String
    let sample: JSONValue
    let platform: String
    let unavailable: Bool
    let language: Language
    let monitor: LocalMonitor?
    let host: String
    @Binding var presented: Bool
    private var l: Language { language }
    private var state: String { unavailable ? "unavailable" : sample["state"].text }
    private var online: Bool { state == "online" }
    private var gpu: JSONValue { sample["gpus"].items.first ?? .null }
    private var status: (String, Color) {
        switch state {
        case "online": (l.text("Online", "在线"), DashboardTheme.good)
        case "offline": (l.text("Offline", "离线"), DashboardTheme.bad)
        case "delayed": (l.text("Delayed", "延迟"), DashboardTheme.warning)
        case "unavailable": (l.text("Unavailable", "不可用"), DashboardTheme.warning)
        default: (l.text("Connecting", "连接中"), DashboardTheme.muted)
        }
    }

    var body: some View {
        Button { presented.toggle() } label: {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 6) {
                    Circle().fill(status.1).frame(width: 7, height: 7)
                    Text(name).font(.headline).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 2)
                    Text(status.0).font(.caption.weight(.medium)).foregroundStyle(status.1)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(DashboardTheme.muted)
                }
                if online {
                    summary
                } else {
                    waiting
                }
            }
            .padding(13)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .dashboardTile()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .monospacedDigit()
        .help(l.text("Show hardware details for \(name)", "查看 \(name) 的硬件详情"))
        .popover(isPresented: $presented) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(name).font(.headline).lineLimit(1).truncationMode(.middle)
                    Text(platform == "windows" ? "Windows" : "Linux").foregroundStyle(.secondary)
                    Spacer()
                    Button { presented = false } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel(l.text("Close", "关闭"))
                }
                if online {
                    HardwareDetails(sample: sample, language: l)
                } else {
                    waiting
                }
            }.padding(16).frame(width: 364).environment(\.locale, l.locale)
        }
    }

    private var summary: some View {
        VStack(spacing: 7) {
            HStack(spacing: 7) {
                if gpu != .null {
                    Text(HardwareFormat.gpuTitle(gpu)).fontWeight(.semibold)
                    if sample["gpus"].items.count > 1 { Text("+\(sample["gpus"].items.count-1)") }
                    Spacer(minLength: 2)
                    Text(HardwareFormat.reading(gpu["temp_C"], "°C"))
                    Text(HardwareFormat.reading(gpu["power_W"], " W"))
                } else {
                    Text(sample["model"].text.isEmpty ? "CPU" : sample["model"].text)
                    Spacer(minLength: 2)
                    Text(HardwareFormat.reading(sample["temp"], "°C"))
                }
            }.font(.callout).foregroundStyle(DashboardTheme.muted).lineLimit(1).padding(.bottom, 2)
            if gpu != .null {
                row("GPU", gpu["util_pct"], color: DashboardTheme.accent)
                row("VRAM", gpu["memory_used_MiB"], total: gpu["memory_total_MiB"], scale: 1024, color: MeterPalette.lilac)
            }
            row("CPU", sample["cpu"], color: MeterPalette.sky)
            row("RAM", sample["used"], total: sample["total"], scale: 1_073_741_824, color: DashboardTheme.modelColors[4])
            DashboardDivider()
            HStack(spacing: 6) {
                Text("↓ " + HardwareFormat.rate(sample["rx"]))
                Text("↑ " + HardwareFormat.rate(sample["tx"]))
                Spacer(minLength: 2)
                HardwareTokenRate(monitor: monitor, host: host)
            }.font(.caption).foregroundStyle(DashboardTheme.muted).lineLimit(1).minimumScaleFactor(0.78)
        }
    }

    private func row(_ label: String, _ used: JSONValue, total: JSONValue = .integer(100),
                     scale: Double? = nil, color: Color) -> some View {
        let fraction = HardwareFormat.fraction(used, total)
        let value = scale.map { HardwareFormat.memory(used, total, scale: $0) } ??
            HardwareFormat.reading(used, "%", decimals: 1)
        return HStack(spacing: 7) {
            Text(label).frame(width: 33, alignment: .leading).foregroundStyle(DashboardTheme.muted)
            ProgressView(value: fraction ?? 0).progressViewStyle(DashboardProgressStyle(color: color, height: 5))
                .accessibilityHidden(true)
            Text(value).frame(width: 86, alignment: .trailing).lineLimit(1).minimumScaleFactor(0.75)
        }.font(.caption.weight(.medium))
    }

    private var waiting: some View {
        VStack(spacing: 7) {
            Image(systemName: state == "offline" ? "wifi.slash" : "clock.arrow.circlepath")
                .font(.title2).foregroundStyle(status.1)
            Text(message).font(.callout.weight(.medium))
            if let delay = sample["retry"].number, state == "offline" {
                Text(l.text("Retry in \(Int(delay))s", "\(Int(delay)) 秒后重试")).font(.caption).foregroundStyle(DashboardTheme.muted)
            }
        }.multilineTextAlignment(.center).frame(maxWidth: .infinity, minHeight: 96, maxHeight: .infinity)
    }

    private var message: String {
        if state == "unavailable" { return l.text("Collector unavailable", "采集器不可用") }
        if state == "delayed" { return l.text("Waiting for a fresh sample", "等待新读数") }
        guard state == "offline" else { return l.text("Waiting for first sample", "等待首次采样") }
        switch sample["reason"].text {
        case "timeout": return l.text("Connection timed out", "连接超时")
        case "invalid": return l.text("Invalid hardware data", "硬件数据无效")
        default: return l.text("SSH or collector unavailable", "SSH 或采集器不可用")
        }
    }
}

/// Observe fast token changes only in the footer. Hardware never changes meter demand.
private struct HardwareTokenRate: View {
    let monitor: LocalMonitor?
    let host: String

    var body: some View {
        let info = monitor?.data["devices"][host] ?? .null
        if monitor?.model.demo == true {
            Text(host == HardwareDemo.hosts.first ? "114 tok/s" : "40 tok/s").foregroundStyle(DashboardTheme.accent)
        } else if LiveDeviceStatus.hasReading(info), let speed = info["speed"].number,
                  monitor?.model.liveDevices.contains(.remote(host)) == true {
            let held = LiveDeviceStatus.isHeld(info)
            Text((held ? "≈" : "") + MeterPalette.speed(speed) + " tok/s")
                .foregroundStyle(held ? DashboardTheme.warning : DashboardTheme.accent)
        }
    }
}
