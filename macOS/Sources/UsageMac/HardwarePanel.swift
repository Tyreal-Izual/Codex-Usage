import SwiftUI

struct HardwarePanel: View {
    let model: DashboardModel
    var monitor: LocalMonitor?
    @Environment(\.scenePhase) private var phase
    @State private var settings = false
    @State private var samples = JSONValue.null
    @State private var failed = false
    @State private var expanded = true
    @State private var selected: String?
    private var l: Language { model.language }
    private var hosts: [String] { model.demo ? HardwareDemo.hosts : model.hardwareHosts }
    private var values: JSONValue { model.demo ? HardwareDemo.samples : samples }
    private var online: Int { hosts.filter { values[$0]["state"].text == "online" }.count }
    private var targets: [String: String] {
        guard expanded, !model.demo, model.canReadHistory, phase != .background else { return [:] }
        return model.hardwarePlatforms
    }

    var body: some View {
        Group {
            if hosts.isEmpty || !expanded {
                header.dashboardHeader().dashboardSurface()
            } else {
                Panel { header } content: {
                    EqualWidthCardsLayout(minimumColumnWidth: 242, maximumColumns: 3, spacing: 12) {
                        ForEach(hosts, id: \.self) { host in
                            let sample = values[host]
                            let name = model.hardwareNames[host]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                            HardwareTile(name: name.isEmpty ? host : name, sample: sample,
                                         platform: model.demo ? HardwareDemo.platform(host) : model.hardwarePlatforms[host] ?? "",
                                         unavailable: failed || (!model.demo && model.needsReconnect),
                                         language: l, monitor: monitor, host: host,
                                         presented: Binding(get: { selected == host }, set: { selected = $0 ? host : nil }))
                        }
                    }
                }
            }
        }
        .popover(isPresented: $settings) {
            HardwareConfiguration(model: model) { settings = false }
        }
        .task(id: targets) { await poll(targets) }
        .onChange(of: hosts) { if let selected, !hosts.contains(selected) { self.selected = nil } }
    }

    private var header: some View {
        HStack(spacing: 9) {
            DashboardTitle(text: l.text("SSH hardware", "SSH 硬件监控"), symbol: "server.rack")
            if !hosts.isEmpty && expanded {
                let count = "\(online)/\(hosts.count)"
                Text(l.text("\(count) online", "\(count) 台在线"))
                    .dashboardBadge(online > 0 ? DashboardTheme.good : DashboardTheme.muted)
            }
            Spacer(minLength: 3)
            if !hosts.isEmpty && expanded {
                Label(l.text("1s", "1 秒"), systemImage: "waveform.path")
                    .font(.caption).foregroundStyle(DashboardTheme.muted)
            }
            if !model.demo {
                Button { settings = true } label: {
                    Label(l.text("Configure", "配置监控"), systemImage: "slider.horizontal.3")
                }
                .buttonStyle(.plain).foregroundStyle(DashboardTheme.accent).font(.callout.weight(.medium))
            }
            if !hosts.isEmpty {
                Button { expanded.toggle() } label: {
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .frame(width: 22, height: 20).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityLabel(expanded ? l.text("Pause and collapse", "暂停并收起") : l.text("Expand and resume", "展开并恢复"))
                    .help(expanded ? l.text("Collapse to pause hardware sampling", "收起并暂停硬件采样") : l.text("Resume sampling", "恢复采样"))
            }
        }
    }

    private func poll(_ requested: [String: String]) async {
        guard !model.demo else { return }
        samples = .null
        failed = false
        guard model.canReadHistory else { return }
        repeat {
            do {
                let value = try await model.hardwareSnapshot(requested)
                guard !Task.isCancelled, targets == requested else { return }
                if samples != value { samples = value }
                failed = false
            } catch {
                guard !Task.isCancelled else { return }
                samples = .null
                failed = true
            }
            if requested.isEmpty { return }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
        } while !Task.isCancelled
    }
}
