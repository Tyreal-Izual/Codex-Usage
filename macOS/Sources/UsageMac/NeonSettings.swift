import SwiftUI

/// Embedded sections of the Floating windows settings pane. Preview samples
/// stay inside this view, even while the real panel is open.
struct NeonSettings: View {
    @Bindable var monitor: LocalMonitor
    let active: Bool
    @State private var playing = true
    @State private var step = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var l: Language { monitor.model.language }
    private var settings: NeonOptions { monitor.neon }
    private var animating: Bool { active && playing && !reduceMotion && monitor.options.effects != .off }

    var body: some View {
        Section {
            Toggle(isOn: $monitor.neon.enabled) {
                Label(l.text("Show neon cockpit", "显示霓虹坐舱"), systemImage: "rectangle.grid.1x2")
            }.toggleStyle(.switch).accessibilityIdentifier("neon.enabled")
            HStack(spacing: 20) {
                preview
                VStack(alignment: .leading,spacing: 13) {
                    Text(l.text("Size", "尺寸")).font(.headline)
                    Picker(l.text("Size", "尺寸"),selection:$monitor.neon.size) {
                        ForEach(NeonSize.allCases,id:\.self) { s in
                            Text("\(s.rawValue) pt").tag(s)
                        }
                    }.labelsHidden().pickerStyle(.segmented)
                    Text(l.text("Appearance", "外观")).font(.headline)
                    Picker(l.text("Appearance", "外观"),selection:$monitor.neon.appearance) {
                        ForEach(OrbAppearance.allCases,id:\.self) { mode in Text(mode.title(l)).tag(mode) }
                    }.labelsHidden().pickerStyle(.segmented)
                    Picker(l.text("Sources", "来源"), selection:$monitor.neon.source) {
                        Text("Codex + Claude").tag("all")
                        Text("Codex").tag("codex")
                        Text("Claude").tag("claude")
                    }
                    HStack {
                        Text(l.text("Opacity", "不透明度"))
                        Slider(value:$monitor.neon.opacity,in:0.30...1,step:0.05)
                        Text("\(Int((settings.opacity*100).rounded()))%").monospacedDigit().frame(width:37,alignment:.trailing)
                    }
                    Text(l.text("Sample data. Drag the desktop panel to move it. Click a group to reveal subagents. Motion follows Effects.",
                                "左侧为模拟数据。拖动桌面坐舱可移动，点击分组可展开子任务。动效跟随「特效」设置。"))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    Button {
                        playing.toggle()
                    } label: {
                        Label(playing ? l.text("Pause preview", "暂停预览") : l.text("Play preview", "播放预览"),
                              systemImage:playing ? "pause.fill" : "play.fill")
                    }.disabled(reduceMotion || monitor.options.effects == .off)
                }.frame(maxWidth:.infinity,alignment:.leading)
            }.padding(.vertical, 5)
        }
        Section(l.text("Readouts", "数据显示")) {
            HStack {
                Toggle(l.text("Performance", "性能"),isOn:$monitor.neon.performance)
                Spacer()
                Toggle(l.text("Thinking speed", "思考速度"),isOn:$monitor.neon.thinking)
                Spacer()
                Toggle(l.text("API equivalent", "API 等值费用"),isOn:$monitor.neon.cost)
                    .disabled(!monitor.options.showCost)
            }.toggleStyle(.checkbox)
            Text(l.text("Uses the devices in Connections and the meter scale. Project names and costs respect Menu bar settings.",
                        "设备范围跟随「连接」，量程跟随悬浮球。项目名和费用遵循「菜单栏」的显示设置。"))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }
        Section(l.text("Window", "窗口行为")) {
            HStack {
                Toggle(l.text("Always on top", "始终置顶"),isOn:$monitor.neon.alwaysOnTop)
                Spacer()
                Toggle(l.text("All Spaces", "所有桌面"),isOn:$monitor.neon.allSpaces)
                Spacer()
                Toggle(l.text("Fade when idle", "空闲时淡出"),isOn:$monitor.neon.fadeIdle)
            }.toggleStyle(.checkbox)
            HStack {
                Toggle(l.text("Click through (disables dragging)", "鼠标穿透（同时禁用拖动）"),isOn:$monitor.neon.ignoreClicks)
                    .toggleStyle(.checkbox)
                Spacer()
                Button(l.text("Reset position", "重置位置")) { monitor.resetNeonPosition() }
            }
        }
    }

    private var preview: some View {
        let value = NeonReading.demo(step:step,source:settings.source,scale:monitor.options.redline)
        let ratio = min(1, 298 / settings.size.side)
        return NeonBoard(value:value,options:settings,language:l,scale:monitor.options.redline,
                         effects:monitor.options.effects,light:monitor.neonLight,
                         showCost:monitor.options.showCost, paused: !animating)
            .id(settings.source)
            .scaleEffect(ratio)
            .frame(width:316,height:320)
            .opacity(settings.opacity)
            .task(id:animating) {
                while animating && !Task.isCancelled {
                    do { try await Task.sleep(for:.milliseconds(1150)) } catch { return }
                    step += 1
                }
            }
    }
}
