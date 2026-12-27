import SwiftUI

enum HardwareRow {
    static let minimumWidth: CGFloat = 242
    static let spacing: CGFloat = 12
    static let capacity = 3

    static func columns(in width: CGFloat) -> Int {
        for count in (2...capacity).reversed() {
            if width >= CGFloat(count) * (minimumWidth + spacing) - spacing { return count }
        }
        return 1
    }

    static func cardWidth(in width: CGFloat) -> CGFloat {
        let count = CGFloat(columns(in: width))
        return max(0, (width + spacing) / count - spacing)
    }
}

struct HardwarePanel: View {
    let model: DashboardModel
    var monitor: LocalMonitor?
    @Environment(\.scenePhase) private var phase
    @State private var settings = false
    @State private var samples = JSONValue.null
    @State private var failed = false
    @State private var expanded = true
    @State private var selected: String?
    @State private var leadingHost: String?
    @State private var columns = HardwareRow.capacity
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var l: Language { model.language }
    private var hosts: [String] { model.demo ? HardwareDemo.hosts : model.hardwareHosts }
    private var scrollable: Bool { hosts.count > HardwareRow.capacity }
    private var values: JSONValue { model.demo ? HardwareDemo.samples : samples }
    private var online: Int { hosts.filter { values[$0]["state"].text == "online" }.count }
    private var targets: [String: String] {
        guard expanded, !model.demo, model.canReadHistory, phase != .background else { return [:] }
        return model.hardwarePlatforms
    }

    var body: some View {
        Group {
            if hosts.isEmpty && !settings {
                EmptyView()
            } else if hosts.isEmpty || !expanded {
                // Keep the popover anchored while changing the last enabled device.
                header.dashboardHeader().dashboardSurface()
            } else {
                Panel { header } content: {
                    if scrollable {
                        ScrollView(.horizontal) {
                            HStack(spacing: HardwareRow.spacing) {
                                ForEach(hosts, id: \.self) { host in
                                    tile(host).containerRelativeFrame(.horizontal) { width, _ in
                                        HardwareRow.cardWidth(in: width)
                                    }
                                }
                            }
                            .scrollTargetLayout()
                        }
                        .scrollPosition(id: $leadingHost, anchor: .leading)
                        .onGeometryChange(for: Int.self) { HardwareRow.columns(in: $0.size.width) } action: {
                            columns = $0
                        }
                    } else {
                        EqualWidthCardsLayout(minimumColumnWidth: HardwareRow.minimumWidth,
                                              maximumColumns: HardwareRow.capacity, spacing: HardwareRow.spacing) {
                            ForEach(hosts, id: \.self) { host in tile(host) }
                        }
                    }
                }
            }
        }
        .popover(isPresented: $settings) {
            HardwareConfiguration(model: model) { settings = false }
        }
        .task(id: targets) { await poll(targets) }
        .onChange(of: hosts) {
            if let selected, !hosts.contains(selected) { self.selected = nil }
            if !scrollable || !hosts.contains(leadingHost ?? "") { leadingHost = nil }
        }
    }

    private func tile(_ host: String) -> some View {
        let name = model.hardwareNames[host]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return HardwareTile(name: name.isEmpty ? host : name, sample: values[host],
                            platform: model.demo ? HardwareDemo.platform(host) : model.hardwarePlatforms[host] ?? "",
                            unavailable: failed || (!model.demo && model.needsReconnect),
                            language: l, monitor: monitor, host: host,
                            presented: Binding(get: { selected == host }, set: { selected = $0 ? host : nil }))
    }

    private func arrow(_ step: Int) -> some View {
        let last = max(0, hosts.count - columns)
        let start = min(last, hosts.firstIndex(of: leadingHost ?? "") ?? 0)
        let destination = start + step
        let title = step < 0 ? l.text("Previous device", "上一台设备") : l.text("Next device", "下一台设备")
        return Button {
            guard hosts.indices.contains(destination) else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { leadingHost = hosts[destination] }
        } label: {
            Image(systemName: step < 0 ? "chevron.left" : "chevron.right")
                .frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!(0...last).contains(destination))
        .accessibilityLabel(title).help(title)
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
            if scrollable && expanded {
                HStack(spacing: 2) {
                    arrow(-1)
                    arrow(1)
                }
            } else if !hosts.isEmpty && expanded {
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
