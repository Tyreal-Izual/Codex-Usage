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
    @Environment(\.colorScheme) private var colorScheme
    @State private var page: SettingsPage = .general
    @State private var showCockpit = false
    @State private var sshDraft = ""
    @State private var scrollOffsets = SettingsScrollOffsets()
    @State private var windowVisible = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        tabs
            .frame(width: 704)
            .frame(minHeight: 96, idealHeight: 417, maxHeight: .infinity)
            .environment(\.locale, language.locale)
            .background(SettingsWindowObserver { visible in
                windowVisible = visible
                // A retained, hidden settings scene may defer its next SwiftUI update.
                monitor.showNetworkPage(visible && page == .network)
            })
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
        case .about: AboutSettings(language: language)
        }
    }

    private var general: some View {
        Form {
            Section(language.text("General", "通用")) {
                Picker(language.text("Language", "语言"), selection: $model.language) {
                    ForEach(Language.allCases) { Text($0.label).tag($0) }
                }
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
                Text(language.text("Closing the main window keeps Usage in the menu bar.",
                                   "关闭主窗口后，Usage 仍在菜单栏运行。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.settingsForm()
    }

    private var connections: some View {
        Form {
            if (model.codexEnabled || model.claudeEnabled) && !model.demo {
                if !model.sshHosts.isEmpty { LiveDeviceSettings(monitor: monitor) }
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
                Toggle(language.text("Project folder names", "显示项目文件夹名"), isOn: $monitor.options.showProjects)
                    .disabled(!monitor.options.showAgents)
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
                orbControls
            }
        }.settingsForm()
    }

    @ViewBuilder private var orbControls: some View {
            Section {
                HStack(spacing: 20) {
                    DialPreview(options: monitor.options, language: language, light: monitor.lightDial,
                                isActive: windowVisible && page == .orb)
                        .frame(width: 112, height: 112)
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle(language.text("Show floating meter", "显示悬浮球"), isOn: $monitor.options.floating)
                            .toggleStyle(.switch)
                        Text(language.text("Hover to see today’s output and recent agents. Drag to move. Right-click to change appearance or hide.",
                                           "左侧为模拟速度。悬停查看今日输出与最近活跃的 Agent 数。拖动可移动，右键可切换外观或隐藏。"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Picker(language.text("Appearance", "外观模式"), selection: $monitor.options.appearance) {
                    ForEach(OrbAppearance.allCases, id: \.self) { mode in
                        Text(mode.title(language)).tag(mode)
                    }
                }.pickerStyle(.segmented)
            }
            Section(language.text("Idle behavior", "空闲行为")) {
                idleAction(language.text("Fade when idle", "空闲时淡出"), enabled: $monitor.options.autoFade,
                           delay: $monitor.options.fadeDelay, range: 1...monitor.options.maximumFadeDelay)
                if monitor.options.autoFade {
                    Slider(value: $monitor.options.fadeFraction, in: 0.1...0.9, step: 0.05) {
                        Text(language.text("Keep", "淡出后保留") + "  \(Int((monitor.options.fadeFraction * 100).rounded()))%")
                    }
                }
                idleAction(language.text("Hide when idle", "空闲时隐藏"), enabled: $monitor.options.autoHide,
                           delay: $monitor.options.hideDelay, range: monitor.options.minimumHideDelay...60)
                Text(idleHint).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section(language.text("Network wake-up", "流量唤醒")) {
                Toggle(language.text("Show and wake on agent traffic", "有 Agent 网络流量时唤醒并显示网速"),
                       isOn: $monitor.options.orbNetwork).disabled(!monitor.options.agentNetworkEnabled)
                Text(monitor.options.agentNetworkEnabled
                     ? language.text("Only the selected agents can wake the meter. Unrelated downloads are ignored.",
                                     "仅所选来源的 token 和启用的进程流量会唤醒悬浮球，其他应用的下载不影响它。")
                     : language.text("Enable agent sampling in Network traffic first.", "请先在「网络流量」中开启 Agent 进程采样。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(language.text("Dial and size", "表盘与尺寸")) {
                Picker(language.text("Meter source", "悬浮球来源"), selection: $monitor.options.orbSource) {
                    Text(language.text("Codex + Claude", "Codex + Claude")).tag("all")
                    Text("Codex").tag("codex")
                    Text("Claude").tag("claude")
                }
                HStack(spacing: 6) {
                    ForEach(MeterAgent.allCases) { source in
                        Circle().fill(source.ink(light: colorScheme == .light)).frame(width: 7, height: 7)
                        Text(source.name)
                    }
                    Text(language.text("· Active rates add up", "· 同时工作时速度相加"))
                }.font(.caption).foregroundStyle(.secondary)
                Picker(language.text("Dial", "表盘样式"), selection: $monitor.options.style) {
                    Text(language.text("LED", "LED 仪表")).tag("led")
                    Text(language.text("Ring", "圆环")).tag("ring")
                }.pickerStyle(.segmented)
                stepper(language.text("Full scale", "表盘量程"), value: $monitor.options.redline,
                        range: 50...2000, step: 50, display: "\(Int(monitor.options.redline)) tok/s")
                HStack {
                    Text("154 tok/s · " + SpeedScale.tier(154, scale: monitor.options.redline).name(language))
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(language.text("Use 2,000 tok/s", "恢复 2,000 tok/s")) {
                        monitor.options.redline = SpeedScale.standard
                    }.disabled(monitor.options.redline == SpeedScale.standard)
                }
                Slider(value: $monitor.options.diameter, in: 80...192, step: 4) {
                    Text(language.text("Size", "大小") + "  \(Int(monitor.options.diameter)) pt")
                }
                Slider(value: $monitor.options.opacity, in: 0.3...1, step: 0.01) {
                    Text(language.text("Opacity", "不透明度") + "  \(Int((monitor.options.opacity * 100).rounded()))%")
                }
            }
            Section {
                Toggle(language.text("Snap to screen edges", "靠近屏幕边缘时吸附"), isOn: $monitor.options.snap)
                Toggle(language.text("Click through (disables dragging)", "鼠标穿透（同时禁用拖动）"), isOn: $monitor.options.ignoreClicks)
                Button(language.text("Reset position", "重置位置")) { monitor.resetPosition() }
            }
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

    private func idleAction(_ title: String, enabled: Binding<Bool>, delay: Binding<Double>,
                            range: ClosedRange<Double>) -> some View {
        HStack(spacing: 12) {
            Text(title)
            Spacer()
            if enabled.wrappedValue {
                let seconds = Int(delay.wrappedValue)
                Text(language.text("After \(seconds) s", "\(seconds) 秒后")).monospacedDigit()
                Stepper(title, value: delay, in: range, step: 1)
                    .labelsHidden().accessibilityValue("\(seconds) s")
            }
            Toggle(title, isOn: enabled.animation(reduceMotion ? nil : .default)).labelsHidden().toggleStyle(.switch)
        }
    }

    private var idleHint: String {
        let options = monitor.options
        let faded = Int((options.fadedOpacity * 100).rounded())
        if options.autoFade && options.autoHide {
            return language.text("Both timers start together. Opacity drops to \(faded)% before the meter hides.",
                                 "两项都从空闲开始计时。悬浮球先淡至 \(faded)% 不透明度，再完全隐藏。")
        }
        if options.autoFade {
            return language.text("The meter stays visible at \(faded)% opacity until activity resumes.",
                                 "空闲时保持 \(faded)% 不透明度，有活动时恢复。")
        }
        if options.autoHide {
            return language.text("The meter hides completely until activity resumes.", "空闲后完全隐藏，有活动时重新出现。")
        }
        return language.text("The meter stays at its normal opacity.", "空闲时保持正常不透明度。")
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

private struct DialPreview: View {
    let options: MeterOptions
    let language: Language
    let light: Bool
    let isActive: Bool
    @State private var speed = 41.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let moving = isActive && !reduceMotion && options.effects != .off
        SpeedOrb(speed: speed, scale: options.redline, style: options.style, light: light, floating: true,
                 effects: moving ? options.effects : .off, language: language,
                 dots: MeterAgent.allCases.filter { options.orbSource == "all" || options.orbSource == $0.rawValue },
                 traffic: options.orbTrafficEnabled ? Transfer(down: 1670, up: 0) : Transfer())
            .opacity(options.opacity)
            .task(id: moving) {
                speed = 41
                guard moving else { return }
                let rates = [154.0, 168, 242, 496, 128, 41]
                var index = 0
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(2.2)) } catch { return }
                    speed = rates[index]
                    index = (index + 1) % rates.count
                }
            }
    }
}
