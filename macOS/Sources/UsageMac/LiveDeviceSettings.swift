import SwiftUI

enum LiveDeviceStatus {
    static func isHeld(_ info: JSONValue) -> Bool {
        info["state"].text == "delayed" && info["held"].flag == true
    }

    static func hasReading(_ info: JSONValue) -> Bool {
        info["state"].text == "online" || isHeld(info)
    }

    static func contributors(devices: [UsageScope], data: JSONValue) -> [UsageScope] {
        guard data != .null else { return [] }
        return devices.filter { device in
            guard let host = device.remoteHost else { return device == .local }
            return hasReading(data["devices"][host])
        }
    }

    static func diagnostics(_ info: JSONValue, language l: Language) -> String {
        var lines: [String] = []
        if let ms = info["rttMs"].number {
            let rtt = ms < 1 ? "<1" : String(Int(ms.rounded()))
            let skew = info["clockOffset"].number ?? 0
            let offset = String(format: "%+.2f", skew)
            lines.append(l.text("Round trip \(rtt) ms · Clock offset \(offset) s",
                                "往返 \(rtt) ms · 时钟偏差 \(offset) 秒"))
        }
        let missing = info["missingSources"].items.map { MeterPalette.name($0.text) }.joined(separator: ", ")
        if !missing.isEmpty {
            lines.append(l.text("Log directory not detected · ", "未检测到日志目录 · ") + missing)
        }
        return lines.joined(separator: "\n")
    }

    static func reading(speed: Double, phase: String, language l: Language) -> String {
        if speed >= 0.5 { return MeterPalette.speed(speed) + " tok/s" }
        switch phase {
        case "generating": return l.text("Generating", "生成中")
        case "tools": return l.text("Using tools", "工具执行中")
        default: return l.text("Online · idle", "在线 · 空闲")
        }
    }

    static func onlineCount(devices: [UsageScope], data: JSONValue) -> Int {
        contributors(devices: devices, data: data).count
    }
}

extension LocalMonitor {
    var holdingLiveReading: Bool {
        data["devices"].object.values.contains(where: LiveDeviceStatus.isHeld)
    }

    var onlineDeviceCount: Int {
        LiveDeviceStatus.onlineCount(devices: model.liveDevices, data: data)
    }

    var deviceLabel: String {
        let l = model.language
        if model.demo { return l.text("Demo", "演示") }
        let devices = model.liveDevices
        if devices == [.local] { return l.text("This Mac", "本机") }
        if holdingLiveReading { return l.text("Sync delayed", "同步延迟") }
        let online = onlineDeviceCount
        return l.text("\(online)/\(devices.count) online", "\(online)/\(devices.count) 台在线")
    }
}

/// Selection lives only in Settings. The menu and orb consume the same summed readings.
struct LiveDeviceSettings: View {
    let monitor: LocalMonitor
    private var model: DashboardModel { monitor.model }
    private var l: Language { model.language }

    var body: some View {
        Section(l.text("Live token speed", "实时速度汇总")) {
            ForEach([UsageScope.local] + model.sshHosts.map(UsageScope.remote)) { device in
                let included = model.liveDevices.contains(device)
                HStack(spacing: 10) {
                    Image(systemName: device == .local ? "laptopcomputer" : "network")
                        .frame(width: 18).foregroundStyle(.secondary)
                    Text(device.title(l)).lineLimit(1).truncationMode(.middle).help(device.title(l))
                    Spacer(minLength: 8)
                    if included {
                        let info = device.remoteHost.map { monitor.data["devices"][$0] } ?? .null
                        let stale = ["offline", "delayed"].contains(info["state"].text)
                        HStack(spacing: 5) {
                            if stale || (info["skipped"].number ?? 0) > 0 || !info["missingSources"].items.isEmpty
                                || abs(info["clockOffset"].number ?? 0) >= 5 {
                                Image(systemName: LiveDeviceStatus.isHeld(info) ? "clock" : (stale ? "wifi.slash" : "exclamationmark.triangle"))
                                    .foregroundStyle(.orange)
                            }
                            Text(status(device))
                            if !stale, let ms = info["rttMs"].number {
                                Text(ms < 1 ? "<1 ms" : "\(Int(ms.rounded())) ms").font(.caption)
                            }
                        }
                        .font(.callout).foregroundStyle(.secondary).monospacedDigit().fixedSize()
                        .help(detail(device, info: info))
                    }
                    Toggle(device.title(l), isOn: Binding(
                        get: { model.liveDevices.contains(device) },
                        set: { model.setLiveDevice(device, enabled: $0) }
                    ))
                    .toggleStyle(.switch).labelsHidden()
                    .disabled(included && model.liveDevices.count == 1)
                    .help(included && model.liveDevices.count == 1
                          ? l.text("Keep at least one device selected", "至少保留一台设备")
                          : l.text("Include in live speed", "计入实时速度"))
                    if let host = device.remoteHost {
                        Button(role: .destructive) { model.sshHosts.removeAll { $0 == host } } label: {
                            Label(l.text("Remove SSH host", "移除 SSH 主机") + " " + host,
                                  systemImage: "minus.circle")
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help(l.text("Remove from live and history", "从实时和历史主机列表移除"))
                        .frame(width: 22)
                    } else {
                        Color.clear.frame(width: 22, height: 1)
                    }
                }
            }
            Text(l.text("The menu and floating meter add output from selected devices. Offline devices keep synced totals but contribute no speed. System and network stats stay local.",
                        "菜单栏和悬浮球合计所选设备的输出速度。离线设备保留已同步用量，不计入实时速度。系统和网络数据仅来自此 Mac。"))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func status(_ device: UsageScope) -> String {
        guard monitor.data != .null else {
            if monitor.failed || model.needsReconnect { return l.text("Unavailable", "暂不可用") }
            if model.connecting { return l.text("Connecting…", "正在连接…") }
            return l.text("Paused", "已暂停")
        }
        if let host = device.remoteHost {
            let result = monitor.data["devices"][host]
            switch result["state"].text {
            case "online":
                if result["missingSources"].items.count >= model.sources.intersection(["codex", "claude"]).count,
                   !result["missingSources"].items.isEmpty {
                    return l.text("Online · no logs", "在线 · 未检测到日志")
                }
                return LiveDeviceStatus.reading(speed: result["speed"].number ?? 0,
                                                phase: result["phase"].text, language: l)
            case "delayed":
                if LiveDeviceStatus.isHeld(result), let speed = result["speed"].number {
                    return l.text("Delayed · last ", "延迟 · 上次 ") + MeterPalette.speed(speed) + " tok/s"
                }
                return l.text("Delayed", "同步延迟")
            case "offline": return l.text("Offline · retrying", "离线 · 自动重试")
            default: return l.text("Connecting…", "正在连接…")
            }
        }
        return LiveDeviceStatus.reading(speed: monitor.data["localSpeed"].number ?? monitor.total("speed"),
                                        phase: monitor.data["localPhase"].text, language: l)
    }

    private func detail(_ device: UsageScope, info: JSONValue) -> String {
        var text = status(device)
        let diagnostic = LiveDeviceStatus.diagnostics(info, language: l)
        if !diagnostic.isEmpty { text += "\n" + diagnostic }
        if let synced = info["synced"].number {
            let time = Date(timeIntervalSince1970: synced)
                .formatted(.dateTime.month().day().hour().minute().second().locale(l.locale))
            text += "\n" + l.text("Last sync ", "上次同步 ") + time
        }
        if let skipped = info["skipped"].number, skipped > 0 {
            text += "\n" + l.text("Incomplete logs · \(Int(skipped))", "未完整读取的日志 · \(Int(skipped))")
        }
        return text
    }
}
