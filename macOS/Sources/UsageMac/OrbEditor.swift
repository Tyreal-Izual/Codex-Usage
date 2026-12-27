import SwiftUI

struct OrbEditor: View {
    @Bindable var monitor: LocalMonitor
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var editingTitles = false
    private var language: Language { monitor.model.language }
    private var l: Language { language }
    private var options: MeterOptions { monitor.options }
    private var profile: OrbProfile { options.profile(monitor.editingOrbID) ?? options.primary }
    private var binding: Binding<OrbProfile> {
        let id = profile.id
        return Binding(get: { options.profile(id) ?? options.primary }, set: { updated in
            var next = monitor.options
            if updated.visible && next.profile(id)?.visible == false { next.floating = true }
            next.replace(updated)
            monitor.options = next
        })
    }

    var body: some View {
        Section {
            management
            customization
        }
        Section {
            HStack(spacing: 16) {
                Picker(l.text("Unit", "单位"), selection: options.showCost ? binding.costUnit : .constant(false)) {
                    Text("tok/s").tag(false)
                    Text(l.text("$/s · API equivalent", "$/s · API 等值")).tag(true)
                }.disabled(!options.showCost)
                Picker(l.text("Upper readout", "上方读数"), selection: binding.auxiliary) {
                    ForEach(OrbAuxiliary.allCases, id: \.self) { mode in Text(mode.title(l)).tag(mode) }
                }
            }
            Text(readoutHint)
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Picker(l.text("Speed titles", "速度称号"), selection: binding.theme) {
                    ForEach(OrbTitles.allCases, id: \.rawValue) { theme in Text(theme.title(l)).tag(theme.rawValue) }
                }
                Button(l.text("Customize…", "自定义…")) { editingTitles = true }
                    .popover(isPresented: $editingTitles) { OrbTitleEditor(profile: binding, language: l) }
            }
            sizeControls
        }
        Section(l.text("Idle behavior", "空闲行为")) {
            idleAction(l.text("Fade when idle", "空闲时淡出"), enabled: binding.autoFade,
                       delay: binding.fadeDelay, range: 1...profile.maximumFadeDelay)
            if profile.autoFade {
                Slider(value: binding.fadeFraction, in: 0.1...0.9, step: 0.05) {
                    Text(l.text("Keep", "淡出后保留") + "  \(Int((profile.fadeFraction * 100).rounded()))%")
                }
            }
            idleAction(l.text("Hide when idle", "空闲时隐藏"), enabled: binding.autoHide,
                       delay: binding.hideDelay, range: profile.minimumHideDelay...60)
            Text(idleHint).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        Section(l.text("Window", "窗口行为")) {
            HStack {
                Toggle(l.text("Always on top", "始终置顶"), isOn: binding.alwaysOnTop)
                Spacer()
                Toggle(l.text("All Spaces", "所有桌面"), isOn: binding.allSpaces)
                Spacer()
                Toggle(l.text("Snap to edges", "靠近时吸附"), isOn: binding.snap)
            }.toggleStyle(.checkbox)
            HStack {
                Toggle(l.text("Click through (disables dragging)", "鼠标穿透（同时禁用拖动）"),
                       isOn: binding.ignoreClicks).toggleStyle(.checkbox)
                Spacer()
                Button(l.text("Reset position", "重置位置")) { monitor.resetPosition(profile.id) }
            }
        }
    }

    private var management: some View {
        HStack(spacing: 10) {
            Toggle(l.text("Enable meters", "启用悬浮球"), isOn: Binding(
                get: { options.floating }, set: { monitor.options.showMeters($0) }
            )).toggleStyle(.switch)
            Spacer()
            Picker(l.text("Edit meter", "编辑悬浮球"), selection: Binding(
                get: { profile.id }, set: { monitor.editingOrbID = $0 }
            )) {
                ForEach(Array(options.profiles.enumerated()), id: \.element.id) { i, p in
                    Text("\(i + 1) · \(p.title)").tag(p.id)
                }
            }.labelsHidden().frame(width: 199)
            Button { monitor.perform(.add, on: profile.id) } label: {
                Label(l.text("Add meter", "添加悬浮球"), systemImage: "plus")
            }.labelStyle(.iconOnly).disabled(options.profiles.count >= MeterOptions.limit)
            Menu {
                ForEach([OrbOperation.duplicate, .split, .merge, .remove], id: \.self) { operation in
                    Button(operation.title(l)) { monitor.perform(operation, on: profile.id) }
                        .disabled(!monitor.canPerform(operation, on: profile))
                }
            } label: { Image(systemName: "ellipsis.circle") }
            .fixedSize().accessibilityLabel(l.text("Manage meters", "管理悬浮球"))
        }
    }

    private var customization: some View {
        HStack(spacing: 22) {
            VStack(spacing: 3) {
                let d = min(profile.diameter, 140)
                DialPreview(profile: profile, options: options, language: l,
                            light: monitor.light(profile), active: active, scale: monitor.speedScale(for: profile))
                    .id(profile.id)
                    .frame(width: d, height: d)
                    .frame(width: 140, height: 140)
                Text(l.text("Sample data", "模拟数据")).font(.caption).foregroundStyle(.secondary)
            }.frame(width: 166)
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    TextField(l.text("Name", "名称"), text: Binding(get: { profile.name },
                        set: { binding.name.wrappedValue = String($0.prefix(36)) }),
                              prompt: Text(OrbSource.title(profile.orbSource)))
                        .textFieldStyle(.roundedBorder)
                    Toggle(l.text("Name plate", "显示名称"), isOn: binding.showName).toggleStyle(.checkbox)
                }
                HStack {
                    Picker(l.text("Source", "来源"), selection: binding.orbSource) {
                        ForEach(OrbSource.choices, id: \.self) { id in Text(OrbSource.title(id)).tag(id) }
                    }
                    if !options.additional.isEmpty {
                        Toggle(l.text("Visible", "显示此球"), isOn: binding.visible).toggleStyle(.checkbox)
                    }
                }
                Picker(l.text("Dial", "表盘样式"), selection: binding.style) {
                    ForEach(OrbStyle.allCases, id: \.rawValue) { style in Text(style.title(l)).tag(style.rawValue) }
                }
                Picker(l.text("Appearance", "外观模式"), selection: binding.appearance) {
                    ForEach(OrbAppearance.allCases, id: \.self) { mode in Text(mode.title(l)).tag(mode) }
                }.pickerStyle(.segmented)
                Text(l.text("Click the unit to switch. Double-click to open Usage. Right-click for quick controls.",
                            "单击单位切换读数，双击打开 Usage，右键可快速调整。"))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity)
        }.padding(.vertical, 6)
    }

    private var readoutHint: String {
        if !options.showCost && profile.costUnit {
            return l.text("Costs are hidden in Menu bar settings. The meter shows tok/s.",
                          "菜单栏设置已隐藏费用，悬浮球将显示 tok/s。")
        }
        if profile.auxiliary != .off && !OrbLayout.fitsAuxiliary(profile.diameter, style: profile.style) {
            let minimum = Int(OrbLayout.minimumAuxiliaryDiameter(profile.style))
            return l.text("Both lines fit at \(minimum) pt or larger.", "直径达到 \(minimum) pt 后可显示上方两行读数。")
        }
        switch profile.auxiliary {
        case .sources:
            if !options.agentNetworkEnabled {
                return l.text("Enable agent sampling in Network traffic to show transfer rates.",
                              "请在「网络流量」中开启 Agent 进程采样以显示网速。")
            }
            return l.text("Selected agents on this Mac wake the meter. Claude Code and Desktop share traffic.",
                          "仅显示所选 Agent 在本机的流量，有流量时唤醒。Claude Code 与 Desktop 共用计数。")
        case .machine:
            return options.showNetwork
                ? l.text("Any network activity on this Mac can wake the meter.", "本机任何网络活动都可以唤醒悬浮球。")
                : l.text("Enable monitoring in Network traffic first.", "请先在「网络流量」开启本机监测。")
        case .performance:
            return l.text("Highest score and measured thinking rate for this meter’s sources.",
                          "显示所选来源的最高性能分和实测思考速度。")
        case .off:
            return l.text("Only the main reading and title are displayed.", "仅显示主读数与速度称号。")
        }
    }

    private var sizeControls: some View {
        Group {
            Slider(value: Binding(get: { profile.diameter }, set: {
                binding.diameter.wrappedValue = ($0 / 4).rounded() * 4
            }), in: 64...240) {
                Text(l.text("Size", "大小") + "  \(Int(profile.diameter)) pt")
            }.accessibilityValue("\(Int(profile.diameter)) pt")
            Slider(value: Binding(get: { profile.opacity }, set: {
                binding.opacity.wrappedValue = ($0 * 100).rounded() / 100
            }), in: 0.3...1) {
                Text(l.text("Opacity", "不透明度") + "  \(Int((profile.opacity * 100).rounded()))%")
            }.accessibilityValue("\(Int((profile.opacity * 100).rounded()))%")
            SpeedScaleControls(monitor: monitor, source: profile.orbSource, fixed: binding.redline)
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
        let options = profile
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

struct SpeedScaleControls: View {
    @Bindable var monitor: LocalMonitor
    let source: String
    @Binding var fixed: Double
    private var l: Language { monitor.model.language }

    var body: some View {
        let automatic = monitor.options.automaticScale
        let peak = monitor.speedPeaks[source]
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(l.text("Full scale", "表盘量程"))
                Picker(l.text("Scale mode", "量程模式"), selection: $monitor.options.automaticScale) {
                    Text(l.text("Automatic", "自动")).tag(true)
                    Text(l.text("Fixed", "固定")).tag(false)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .accessibilityIdentifier("speed.automaticScale")
                Spacer()
                if automatic {
                    let rate = peak.formatted(.number.precision(.fractionLength(0...1)))
                    Text(l.text("Limit \(rate) tok/s", "满格 \(rate) tok/s")).monospacedDigit()
                    Button(l.text("Reset peak", "重置峰值")) { monitor.resetSpeedPeak(for: source) }
                        .disabled(peak == 0)
                        .help(l.text("Learn a new peak for \(OrbSource.title(source)) from the next live sample.",
                                     "从下一次实时采样开始，重新记录 \(OrbSource.title(source)) 的峰值。"))
                } else {
                    Button(l.text("Reset", "恢复默认")) { fixed = SpeedScale.standard }
                        .disabled(fixed == SpeedScale.standard)
                    Text("\(Int(fixed)) tok/s").monospacedDigit()
                    Stepper(l.text("Full scale", "表盘量程"), value: $fixed, in: 50...2000, step: 50)
                        .labelsHidden().accessibilityValue("\(Int(fixed)) tok/s")
                }
            }
            Text(automatic
                 ? l.text("Each source mix has its own scale. After 1 hour below full scale it drops by 5 tok/s, then by 5 every 30 minutes. Reaching it restarts the timer. Today’s measured peak stays unchanged.",
                          "各来源组合独立计时。连续 1 小时未触顶，量程下调 5 tok/s，此后每 30 分钟再降 5 tok/s。再次触顶时重新计时，不影响今日实测峰值。")
                 : l.text("Each meter has its own fixed scale. The menu bar and cockpit use the primary meter’s setting.",
                          "每个悬浮球可单独设置固定量程，菜单栏和坐舱使用主悬浮球的量程。"))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { monitor.speedPeaks.advance() }
    }
}

private struct DialPreview: View {
    let profile: OrbProfile
    let options: MeterOptions
    let language: Language
    let light: Bool
    let active: Bool
    let scale: Double
    @State private var sample = 154.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let moving = active && !reduceMotion && options.effects != .off
        let speed = sample * scale / SpeedScale.standard
        let preview = OrbPreview(profile: profile, options: options, speed: speed)
        SpeedOrb(speed: speed, scale: scale, style: profile.style, light: light, floating: true,
                 effects: moving ? options.effects : .off, language: language,
                 dots: preview.agents, traffic: preview.traffic, information: preview.information,
                 auxiliary: profile.auxiliary, costUnit: options.showCost && profile.costUnit,
                 theme: profile.titles, customTitles: profile.customTitles)
            .opacity(profile.opacity)
            .task(id: moving) {
                sample = 154
                guard moving else { return }
                let rates = [41.0, 168, 242, 496, 128, 154]
                var index = 0
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(2.2)) } catch { return }
                    sample = rates[index]
                    index = (index + 1) % rates.count
                }
            }
    }
}

struct OrbPreview {
    let agents: [MeterAgent]
    let traffic: Transfer
    let information: OrbInformation

    init(profile: OrbProfile, options: MeterOptions, speed: Double) {
        let sources = OrbSource.ids(profile.orbSource)
        agents = MeterAgent.allCases.filter { source in speed > 0 && sources.contains(where: source.contains) }
        switch profile.auxiliary {
        case .machine where options.showNetwork: traffic = Transfer(down: 62250, up: 11440)
        case .sources where options.agentNetworkEnabled && speed > 0: traffic = Transfer(down: 1670, up: 119)
        default: traffic = Transfer()
        }
        information = OrbInformation(score: speed > 0 ? 1286 : nil, thinking: speed * 0.18, spend: speed * 0.00019)
    }
}
