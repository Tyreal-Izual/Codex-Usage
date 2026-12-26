import SwiftUI

struct UsageMenu: View {
    @Bindable var monitor: LocalMonitor
    let contentHeightChanged: @MainActor (CGFloat) -> Void
    let navigate: (StatusMenuController.Destination) -> Void
    @State private var copied = false
    @State private var inspector = MenuInspector()
    private var model: DashboardModel { monitor.model }
    private var l: Language { model.language }
    var body: some View {
        let banner = model.updates.release
        let bannerHeight: CGFloat = 34
        let fixedHeight: CGFloat = 42 + 48 + 2 + (banner == nil ? 0 : bannerHeight + 1)
        VStack(spacing: 0) {
            HStack {
                Button {
                    navigate(.dashboard)
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "chart.bar.fill").foregroundStyle(DashboardTheme.accent)
                        Text(l.text("Open Usage", "打开 Usage")).fontWeight(.semibold)
                        Image(systemName: "arrow.up.right").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if monitor.uploader.enabled {
                    Button { monitor.uploader.stop() } label: {
                        Label("API", systemImage: "stop.circle.fill").foregroundStyle(.orange)
                    }
                    .help(l.text("Stop public reporting", "停止公开上报"))
                    .accessibilityLabel(l.text("Stop public reporting", "停止公开上报"))
                }
                Label(monitor.deviceLabel, systemImage: model.liveDevices == [.local] ? "desktopcomputer" : "network")
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain).padding(.horizontal, 17).frame(height: 42)
            Divider()
            if let release = banner {
                Button {
                    model.updates.openAbout = true
                    navigate(.settings)
                } label: {
                    HStack {
                        Image(systemName: "arrow.down.circle.fill").foregroundStyle(MeterPalette.mint)
                        Text(l.text("Usage \(release.version) available", "发现新版 Usage \(release.version)"))
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }.contentShape(Rectangle()).font(.callout.weight(.medium))
                }
                .buttonStyle(.plain).padding(.horizontal, 17).frame(height: bannerHeight)
                Divider()
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if model.offersReconnect || model.connecting || monitor.failed {
                        HStack {
                            Text(model.connecting ? l.text("Connecting…", "正在连接…")
                                 : model.needsReconnect ? l.text("Collector disconnected", "采集器已断开")
                                 : l.text("Collection delayed", "采集延迟"))
                            Spacer()
                            Button(l.text("Reconnect", "重新连接")) { Task { await model.reconnect() } }
                                .disabled(model.connecting)
                        }.foregroundStyle(DashboardTheme.warning)
                    }
                    if (monitor.data["skipped"].number ?? 0) > 0 {
                        Text(l.text("Some logs could not be read. Totals may be incomplete.", "部分日志读取失败，统计可能不完整。"))
                            .foregroundStyle(DashboardTheme.warning).font(.caption)
                    }
                    ActivityHero(monitor: monitor)
                    if monitor.options.showGraph {
                        Divider()
                        ActivityGraph(monitor: monitor)
                    }
                    Divider()
                    ActivitySources(monitor: monitor, inspector: inspector)
                    if monitor.options.showAgents {
                        Divider()
                        ActivityAgents(monitor: monitor, inspector: inspector)
                    }
                    if monitor.options.showTotals {
                        Divider()
                        ActivityTotals(monitor: monitor)
                    }
                    if monitor.options.showNetwork && !monitor.traffic.current.isEmpty {
                        Divider()
                        NetworkMeters(monitor: monitor)
                    }
                    if monitor.options.showSystem {
                        Divider()
                        SystemMeters(monitor: monitor)
                    }
                }.padding(17).frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) + fixedHeight } action: { height in
                    contentHeightChanged(height)
                }
            }
            Divider()
            controls
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { GlassBackdrop(radius: 17) }
        .preferredColorScheme(.dark)
        .environment(\.colorScheme, .dark)
        .environment(\.locale, l.locale)
    }

    private var controls: some View {
        HStack(spacing: 5) {
            Button { monitor.options.showMeters(!monitor.options.floating) } label: {
                Label(l.text("Floating meter", "悬浮球"), systemImage: monitor.options.floating ? "circle.inset.filled" : "circle")
                    .font(.callout.weight(.semibold))
                    .padding(.horizontal, 10).frame(height: 29)
                    .foregroundStyle(monitor.options.floating ? MeterPalette.mint : .white)
                    .background(MeterPalette.sky.opacity(0.16), in: RoundedRectangle(cornerRadius: 8))
            }.accessibilityValue(monitor.options.floating ? l.text("On", "已开启") : l.text("Off", "已关闭"))
            MeterHelp(language: l)
            Spacer(minLength: 0)
            tool("arrow.clockwise", l.text("Refresh", "刷新")) { model.refresh(force: true) }
                .disabled(!model.canRefresh)
            tool(copied ? "checkmark" : "doc.on.doc", l.text("Copy selected totals", "复制所选设备用量")) {
                let summary = "Usage · " + Date.now.formatted(date: .numeric, time: .shortened)
                    + "\n" + l.text("Output", "输出") + " \(Int(monitor.total("output")))"
                    + "\n" + l.text("Input", "输入") + " \(Int(monitor.total("inputs")))"
                    + "\n" + l.text("Requests", "请求") + " \(Int(monitor.total("requests")))"
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(summary, forType: .string)
                copied = true
                Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
            }.disabled(monitor.data == .null)
            tool("gearshape", l.text("Settings…", "设置…")) {
                navigate(.settings)
            }
            tool("power", l.text("Quit Usage", "退出 Usage")) {
                NSApp.terminate(nil)
            }.keyboardShortcut("q")
        }
        .buttonStyle(.plain).padding(.horizontal, 13).frame(height: 48)
        .background(.white.opacity(0.035))
    }

    private func tool(_ icon: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 15, weight: .medium))
                .foregroundStyle(.secondary).frame(width: 29, height: 30).contentShape(Rectangle())
        }.help(title).accessibilityLabel(title)
    }
}

private struct MeterHelp: View {
    let language: Language
    @State private var presented = false

    var body: some View {
        let title = language.text("How speed is measured", "统计说明")
        Button { presented.toggle() } label: {
            Image(systemName: "info.circle").font(.system(size: 15, weight: .medium))
                .foregroundStyle(.secondary).frame(width: 29, height: 30).contentShape(Rectangle())
        }
        .help(title).accessibilityLabel(title)
        .popover(isPresented: $presented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                Text(language.text("Combined output over 3 seconds for devices selected in Connections, including first-token latency. Hatched regions use recent responses until a request finishes. Daily totals use request end times. The dashboard keeps its original history rules.",
                                    "「连接」中所选设备最近 3 秒的合计输出速度，包含首字等待。斜纹区域为生成中的估算值，完成后校正。今天按请求结束时间统计，主窗口历史仍沿用原口径。"))
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(16).frame(width: 308)
        }
    }
}
