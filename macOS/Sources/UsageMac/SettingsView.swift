import SwiftUI

enum SettingsPage: String, CaseIterable, Identifiable {
    case general, sources, connections, panel, orb, effects, network, prices, api, about
    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .sources: "cylinder.split.1x2"
        case .connections: "network"
        case .panel: "menubar.rectangle"
        case .orb: "gauge.with.dots.needle.50percent"
        case .effects: "sparkles"
        case .network: "arrow.up.arrow.down"
        case .prices: "tag"
        case .api: "lock.shield"
        case .about: "info.circle"
        }
    }

    func title(_ language: Language) -> String {
        switch self {
        case .general: language.text("General", "通用")
        case .sources: language.text("Data sources", "数据来源")
        case .connections: language.text("Connections", "连接")
        case .panel: language.text("Menu bar", "菜单栏")
        case .orb: language.text("Floating windows", "悬浮窗")
        case .effects: language.text("Effects", "特效")
        case .network: language.text("Network traffic", "网络流量")
        case .prices: language.text("Prices", "模型价格")
        case .api: "API"
        case .about: language.text("About", "关于")
        }
    }
}

struct SettingsView: View {
    @Bindable var model: DashboardModel
    @Bindable var monitor: LocalMonitor
    private var language: Language { model.language }
    @State private var page: SettingsPage = .general
    @State private var showCockpit = false
    @State private var sshDraft = ""
    @State private var scrollOffsets = SettingsScrollOffsets()
    @State private var windowVisible = false

    var body: some View {
        tabs
            // Keep About visible alongside the longer English toolbar labels.
            .frame(width: language == .en ? 780 : 704)
            .frame(minHeight: 96, idealHeight: 417, maxHeight: .infinity)
            .environment(\.locale, language.locale)
            .onChange(of: model.updates.openAbout, initial: true) {
                guard model.updates.openAbout else { return }
                page = .about
                model.updates.openAbout = false
            }
            .background(SettingsWindowObserver { visible in
                if visible && !windowVisible { model.loginItem.refresh() }
                windowVisible = visible
                // A retained, hidden settings scene may defer its next SwiftUI update.
                monitor.showNetworkPage(visible && page == .network)
            })
            .onChange(of: monitor.orbSettingsRequest, initial: true) {
                guard monitor.orbSettingsRequest > 0 else { return }
                page = .orb
                showCockpit = false
                monitor.orbSettingsRequest = 0
            }
            .onChange(of: page) {
                monitor.showNetworkPage(windowVisible && page == .network)
            }
            .onDisappear {
                windowVisible = false
                monitor.showNetworkPage(false)
            }
    }

    // A TabView in the Settings scene lets macOS own the toolbar, selection
    // indicator, keyboard navigation and transitions between panes.
    @ViewBuilder private var tabs: some View {
        if #available(macOS 15, *) {
            TabView(selection: $page) {
                ForEach(SettingsPage.allCases) { item in
                    Tab(item.title(language), systemImage: item.symbol, value: item) {
                        detail(item)
                            .modifier(SettingsPaneReveal())
                            .background(SettingsFormObserver(page: item, offsets: scrollOffsets))
                    }
                }
            }
        } else {
            TabView(selection: $page) {
                ForEach(SettingsPage.allCases) { item in
                    detail(item)
                        .modifier(SettingsPaneReveal())
                        .background(SettingsFormObserver(page: item, offsets: scrollOffsets))
                        .tabItem { Label(item.title(language), systemImage: item.symbol) }
                        .tag(item)
                }
            }
        }
    }

    @ViewBuilder private func detail(_ item: SettingsPage) -> some View {
        switch item {
        case .general: general
        case .sources: SourceSettings(model: model)
        case .panel: livePanel
        case .orb: orb
        case .effects: EffectsSettings(monitor: monitor, isActive: windowVisible && page == .effects)
        case .network: TrafficSettings(monitor: monitor)
        case .prices: PriceSettings(book: monitor.prices)
        case .api: APISettings(monitor: monitor)
        case .connections: connections
        case .about: AboutSettings(language: language, updates: model.updates)
        }
    }

    private var general: some View {
        Form {
            Section(language.text("General", "通用")) {
                Picker(language.text("Language", "语言"), selection: $model.language) {
                    ForEach(Language.allCases) { Text($0.label).tag($0) }
                }
                Picker(language.text("On manual launch", "手动启动时"), selection: $model.dashboardLaunch) {
                    ForEach(DashboardLaunch.allCases, id: \.self) { Text($0.title(language)).tag($0) }
                }
                .disabled(model.demo)
                loginItem
                Toggle(language.text("Refresh automatically", "自动刷新"), isOn: $model.automatic)
                stepper(language.text("Refresh interval", "刷新间隔"), value: $model.interval,
                        range: 3...300, display: language.text("\(model.interval) s", "\(model.interval) 秒"))
                stepper(language.text("Daily history rows", "每日历史行数"), value: $model.days,
                        range: 1...365, display: "\(model.days)")
            }
            Section(language.text("Keyboard shortcuts", "快捷键")) {
                LabeledContent(language.text("Refresh enabled sources", "刷新已启用的数据来源"), value: "⌘R")
                LabeledContent(language.text("Open settings", "打开设置"), value: "⌘,")
                LabeledContent(language.text("Quit Usage", "退出 Usage"), value: "⌘Q")
                Text(language.text("Close both windows to keep Usage in the menu bar. Click the menu bar icon, then Open Usage to reopen the main window.",
                                   "关闭主窗口和设置后，Usage 仍在菜单栏运行。点击菜单栏图标，再点「打开 Usage」即可重新打开主窗口。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.settingsForm()
    }

    private var loginItem: some View {
        let item = model.loginItem
        return VStack(alignment: .leading, spacing: 5) {
            Toggle(language.text("Launch at login", "登录时自动启动"),
                   isOn: Binding(get: { item.enabled }, set: { item.setRegistered($0) }))
                .disabled(!item.available || item.needsApproval)
                .accessibilityIdentifier("general.launchAtLogin")
            if !model.demo && (item.failed || item.needsApproval || !item.available) {
                HStack {
                    if item.failed {
                        Text(language.text("Couldn’t change the login item. Check System Settings.",
                                           "未能更改登录项，请检查系统设置。"))
                    } else if item.needsApproval {
                        Text(language.text("Allow Usage in System Settings to start at login.",
                                           "请在系统设置中允许 Usage 登录时启动，批准前不会自动运行。"))
                    } else {
                        Text(language.text("Open the installed Usage app to manage login items.",
                                           "请打开已安装的 Usage 应用来管理登录项。"))
                    }
                    if item.available {
                        Button(language.text("Open Login Items", "打开登录项")) { item.openSettings() }
                    }
                    if item.needsApproval {
                        Button(language.text("Remove", "移除登录项")) { item.setRegistered(false) }
                    }
                }.font(.caption).foregroundStyle(.secondary)
            } else {
                Text(language.text("Starts in the menu bar without opening the main window or floating windows.",
                                   "登录 Mac 后仅在菜单栏运行，不弹出主窗口或悬浮窗。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear { item.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if windowVisible { item.refresh() }
        }
    }

    private var connections: some View {
        Form {
            if !model.demo {
                if !model.sshHosts.isEmpty {
                    LiveDeviceSettings(monitor: monitor)
                    Section(language.text("SSH hardware", "SSH 硬件监控")) {
                        HardwareOptions(model: model)
                    }
                }
                SSHHostSettings(model: model, draft: $sshDraft)
            }
            Section(language.text("Diagnostics", "诊断")) {
                HStack {
                    Button(language.text("Check setup", "检查配置")) { Task { await model.checkSetup() } }
                    Button(language.text("Reconnect collectors", "重新连接采集器")) { Task { await model.reconnect() } }
                        .disabled(model.connecting)
                }
                if !model.diagnostics.isEmpty {
                    ScrollView { Text(model.diagnostics).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(height: 140)
                }
            }
        }
        .settingsForm()
    }

    private var livePanel: some View {
        Form {
            Section(language.text("Live activity", "实时活动")) {
                Toggle(language.text("Show live tok/s in the menu bar", "菜单栏图标旁显示实时 tok/s"), isOn: $monitor.options.showBarSpeed)
                Toggle(language.text("Speed chart", "速度曲线"), isOn: $monitor.options.showGraph)
                Picker(language.text("Chart range", "曲线范围"), selection: $monitor.options.minutes) {
                    ForEach([1, 2, 5], id: \.self) { Text("\($0)" + language.text(" min", " 分钟")).tag($0) }
                }.pickerStyle(.segmented).disabled(!monitor.options.showGraph)
                Toggle(language.text("Recent agents", "最近活跃的 Agent"), isOn: $monitor.options.showAgents)
                Picker(language.text("Agent column", "Agent 指标"), selection: $monitor.options.agentColumn) {
                    Text(language.text("Score", "性能分数")).tag("score")
                    Text(language.text("Relative", "相对速度")).tag("relative")
                    Text(language.text("Average", "平均速度")).tag("avg")
                }.pickerStyle(.segmented).disabled(!monitor.options.showAgents)
                Text(language.text("Hover over an agent for performance details. Click its row to pin or dismiss the card.",
                                   "悬停在 Agent 行查看性能详情，点击固定，再次点击收起。"))
                    .font(.caption).foregroundStyle(.secondary)
                Toggle(language.text("Project folders and SSH thread names", "显示项目文件夹名和 SSH 线程名"),
                       isOn: $monitor.options.showProjects)
                    .help(language.text("Show names in the menu and cockpit. Remote thread names are read over SSH for display only.",
                                        "菜单和坐舱通过 SSH 读取远端线程名，仅用于显示。"))
                Toggle(language.text("Today and history", "今日统计和历史"), isOn: $monitor.options.showTotals)
                Toggle(language.text("API equivalent in USD", "API 等值费用（美元）"), isOn: $monitor.options.showCost)
                Text(language.text("Select an amount in Sources or Today to see pricing details.",
                                   "点击「来源」或「今天」里的金额，可查看费用明细。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(language.text("This Mac", "此 Mac")) {
                Toggle(language.text("Network and process rates", "网络和进程流量"), isOn: $monitor.options.showNetwork)
                Toggle(language.text("CPU and memory", "CPU 和内存"), isOn: $monitor.options.showSystem)
                Text(language.text("Choose live devices in Connections. CPU, memory and network usage are always local to this Mac.",
                                   "在「连接」中选择实时设备。CPU、内存和网络流量始终只统计此 Mac。"))
            }.font(.callout)
        }.settingsForm()
    }

    private var orb: some View {
        Form {
            Section {
                Picker(language.text("Floating window", "悬浮窗"), selection: $showCockpit) {
                    Label(language.text("Floating meter", "悬浮球"), systemImage: "gauge.with.dots.needle.50percent").tag(false)
                    Label(language.text("Neon cockpit", "霓虹坐舱"), systemImage: "rectangle.grid.1x2").tag(true)
                }
                .labelsHidden().pickerStyle(.segmented)
                .accessibilityIdentifier("floating.kind")
            }
            if showCockpit {
                NeonSettings(monitor: monitor, active: windowVisible && page == .orb)
            } else {
                OrbEditor(monitor: monitor, active: windowVisible && page == .orb)
            }
        }.settingsForm()
    }

    private func stepper<Value: Strideable>(_ title: String, value: Binding<Value>, range: ClosedRange<Value>,
                                            step: Value.Stride = 1, display: String) -> some View {
        LabeledContent(title) {
            Text(display).monospacedDigit()
            Stepper(title, value: value, in: range, step: step)
                .labelsHidden()
                .accessibilityValue(display)
        }
    }

}

private struct SettingsPaneReveal: ViewModifier {
    @State private var visible = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(visible || reduceMotion ? 1 : 0.3)
            .onAppear { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { visible = true } }
            .onDisappear { visible = false }
    }
}

extension View {
    func settingsForm() -> some View {
        formStyle(.grouped)
    }
}

// A native settings tab can recreate its form. Store only its vertical offset
// in the scene, without invalidating other panes on every scroll event.
final class SettingsScrollOffsets {
    var values: [SettingsPage: CGFloat] = [:]
}

// macOS can retain the Settings scene when the user closes its window.
// Stop preview playback and sampling when their host window is no longer visible.
struct SettingsWindowObserver: NSViewRepresentable {
    let onVisibilityChange: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> Observer {
        let observer = Observer()
        observer.onChange = onVisibilityChange
        return observer
    }

    func updateNSView(_ nsView: Observer, context: Context) {
        nsView.onChange = onVisibilityChange
    }

    final class Observer: NSView {
        var onChange: (@MainActor (Bool) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            guard let window else { return }
            center.addObserver(self, selector: #selector(refresh), name: NSWindow.didChangeOcclusionStateNotification, object: window)
            center.addObserver(self, selector: #selector(refresh), name: NSWindow.didBecomeKeyNotification, object: window)
            center.addObserver(self, selector: #selector(refresh), name: NSWindow.didResignKeyNotification, object: window)
            center.addObserver(self, selector: #selector(closed), name: NSWindow.willCloseNotification, object: window)
            DispatchQueue.main.async { [weak self] in self?.refresh() }
        }

        @objc private func refresh() {
            guard let window else { return }
            onChange?(window.isVisible && !window.isMiniaturized && (window.isKeyWindow || window.occlusionState.contains(.visible)))
        }

        @objc private func closed() { onChange?(false) }
    }
}

private struct SSHHostSettings: View {
    @Bindable var model: DashboardModel
    @Binding var draft: String
    private var language: Language { model.language }
    private var host: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valid: Bool {
        host.utf8.count <= 255 && host.wholeMatch(of: #/(?:[A-Za-z0-9_][A-Za-z0-9_.-]*@)?[A-Za-z0-9][A-Za-z0-9_.-]*/#) != nil
    }

    var body: some View {
        Section(language.text("SSH hosts", "SSH 主机")) {
            Picker(language.text("History scope", "历史用量范围"), selection: $model.selectedUsageScope) {
                ForEach(UsageScope.options(hosts: model.sshHosts)) { scope in
                    Text(scope.title(language)).tag(scope)
                }
            }
            HStack {
                TextField(language.text("SSH alias or user@host", "SSH 别名或 user@host"), text: $draft)
                    .onSubmit(addHost)
                Button(language.text("Add", "添加"), action: addHost)
                    .disabled(!valid || model.sshHosts.contains(host))
            }
            if !host.isEmpty && !valid {
                Text(language.text("Enter an SSH alias, hostname or user@host.", "请输入 SSH 别名、主机名或 user@host。"))
            } else {
                Text(language.text("Uses your existing SSH login and the host’s Python 3 to read usage for your enabled sources.", "使用现有 SSH 登录方式和远端 Python 3 读取已启用来源的用量。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func addHost() {
        guard valid, !model.sshHosts.contains(host) else { return }
        model.sshHosts.append(host)
        draft = ""
    }
}
