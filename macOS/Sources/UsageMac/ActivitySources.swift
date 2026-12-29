import SwiftUI

private enum SourceColumns {
    static let cost: CGFloat = 68
    static let output: CGFloat = 66
    static let speed: CGFloat = 42
    static let spacing: CGFloat = 6
}

struct ActivitySources: View {
    let monitor: LocalMonitor
    let inspector: MenuInspector
    private var lang: Language { monitor.model.language }
    private var windows: [QuotaWindow] { monitor.quotaWindows }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: SourceColumns.spacing) {
                Text(lang.text("Sources", "来源")).fontWeight(.semibold)
                Spacer(minLength: 0)
                if monitor.options.showCost {
                    Text(lang.text("Cost today", "今日费用")).frame(width: SourceColumns.cost, alignment: .trailing)
                }
                Text(lang.text("Output today", "今日输出")).frame(width: SourceColumns.output, alignment: .trailing)
                Text("tok/s").frame(width: SourceColumns.speed, alignment: .trailing)
            }
            .font(.callout.weight(.medium)).lineLimit(1).minimumScaleFactor(0.79).foregroundStyle(.secondary)
            if monitor.sources.isEmpty {
                Text(lang.text("Enable Codex or Claude in Settings.", "请在设置中启用 Codex 或 Claude。"))
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(monitor.sources, id: \.self) { source in
                let provider = source == "desktop" ? "claude" : source
                let limits = windows.filter { $0.source == provider }
                // Code and Desktop share a single set of local Claude limits.
                let showBars = source != "claude" || !monitor.sources.contains("desktop")
                SourceGroup(monitor: monitor, inspector: inspector, source: source,
                            windows: limits, showBars: showBars)
            }
        }
        .monospacedDigit()
        .task(id: monitor.panelVisible && monitor.allowsWindowCosts ? windows : []) {
            while !Task.isCancelled && monitor.panelVisible && monitor.allowsWindowCosts {
                await monitor.quotaBook.refresh(monitor)
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
        .onChange(of: monitor.panelVisible) { if !monitor.panelVisible { inspector.close() } }
        .onChange(of: windows.map(\.id)) {
            if let id = inspector.selected, id.hasPrefix("quota-"), !windows.contains(where: { $0.inspectorID == id }) {
                inspector.close()
            }
        }
        .onDisappear { inspector.close() }
    }
}

private extension QuotaWindow {
    var inspectorID: String { "quota-" + id }
}

private struct SourceGroup: View {
    let monitor: LocalMonitor
    let inspector: MenuInspector
    let source: String
    let windows: [QuotaWindow]
    let showBars: Bool
    @State private var anchor = AnchorView()
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var preferred: QuotaWindow? { windows.last }
    private var value: JSONValue { monitor.data["sources"][source] }

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: SourceColumns.spacing) {
                HStack(spacing: 8) {
                    Circle().fill(MeterPalette.source(source)).frame(width: 8, height: 8)
                    Text(MeterPalette.name(source)).fontWeight(.semibold)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    if let preferred { inspector.toggle(preferred.inspectorID, at: anchor, monitor: monitor) }
                }
                if monitor.options.showCost {
                    Group {
                        if (value["requests"].number ?? 0) > 0 {
                            CostButton(monitor: monitor, source: source, beforeOpen: { inspector.close() })
                        } else {
                            Text("—").font(.caption).foregroundStyle(.tertiary)
                        }
                    }.frame(width: SourceColumns.cost, alignment: .trailing)
                }
                Text(value["output"].number.map(MeterFormat.tokens) ?? "—")
                    .foregroundStyle(.secondary).frame(width: SourceColumns.output, alignment: .trailing)
                Text(monitor.onlineDeviceCount == 0 ? "—" : value["speed"].number.map { MeterPalette.liveSpeed($0, estimated: value["estimated"].flag == true) } ?? "—")
                    .fontWeight(.semibold).frame(width: SourceColumns.speed, alignment: .trailing)
            }
            .frame(height: 22).lineLimit(1).minimumScaleFactor(0.78)
            .contentShape(Rectangle())
            .background(RowAnchor(view: anchor))
            .onHover { inside in
                if let preferred { inspector.hover(inside, id: preferred.inspectorID, at: anchor, monitor: monitor) }
            }
            if showBars {
                ForEach(windows) { window in
                    QuotaLine(monitor: monitor, inspector: inspector, window: window)
                }
            }
        }
        .padding(.vertical, 3).padding(.horizontal, 7)
        .background(.white.opacity(highlighted ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 9))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovering)
        .padding(.horizontal, -7)
    }

    private var highlighted: Bool {
        (hovering && preferred != nil) || (showBars && windows.contains { inspector.selected == $0.inspectorID })
    }
}

private struct QuotaLine: View {
    let monitor: LocalMonitor
    let inspector: MenuInspector
    let window: QuotaWindow
    @State private var anchor = AnchorView()
    private var l: Language { monitor.model.language }

    private var bar: some View {
        let marker = window.elapsed(at: Date.now)
        let style = DashboardProgressStyle(color: MeterPalette.source(window.source),
                                           height: 4, markerFraction: marker)
        return ProgressView(value: window.used / 100.0)
            .progressViewStyle(style)
            .frame(minWidth: 33, maxWidth: .infinity)
    }

    private var amounts: some View {
        let entry = monitor.quotaBook.entry(window)
        let loading = entry == .null && monitor.quotaBook.loading
        return HStack(spacing: 3) {
            Text(loading ? "…" : QuotaMoney.used(entry)).frame(width: 65, alignment: .trailing)
            Text("/").foregroundStyle(.secondary).frame(width: 7)
            Text(loading ? "…" : QuotaMoney.cap(entry)).foregroundStyle(.secondary)
                .frame(width: 50, alignment: .leading)
        }.font(.caption.weight(.semibold)).fixedSize(horizontal: true, vertical: false)
    }

    private var resetText: String {
        guard let reset = window.reset, reset > Date.now else { return "—" }
        return LimitFormatting.resetWeekday(reset, language: l)
    }

    private var quotaContent: some View {
        HStack(spacing: 6) {
            Text(window.period).foregroundStyle(.secondary).frame(width: 19, alignment: .leading)
            bar
            HStack(spacing: 2) {
                if window.stale { Image(systemName: "clock").font(.system(size: 9)).foregroundStyle(.orange) }
                Text(window.percent).fontWeight(.semibold)
            }.frame(width: 43, alignment: .trailing)
            if monitor.allowsWindowCosts { amounts }
            Text(resetText).foregroundStyle(.secondary).frame(width: 28, alignment: .trailing)
        }
        .font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.75)
        .padding(.leading, 16).frame(height: 20)
        .contentShape(Rectangle())
    }

    private var quotaButton: some View {
        Button(action: toggleDetails) { quotaContent }
            .buttonStyle(.plain)
            .background(RowAnchor(view: anchor))
            .onHover(perform: hoverDetails)
    }

    private func toggleDetails() {
        inspector.toggle(window.inspectorID, at: anchor, monitor: monitor)
    }

    private func hoverDetails(_ inside: Bool) {
        inspector.hover(inside, id: window.inspectorID, at: anchor, monitor: monitor)
    }

    var body: some View {
        let used: String = l.text(" used", " 已用")
        let label: String = "\(window.provider) \(window.period) \(window.percent)\(used)"
        let hint: String = l.text("Show subscription window details", "查看周期用量和额度估算")
        return quotaButton
            .accessibilityIdentifier("quota.\(window.id)")
            .accessibilityLabel(Text(verbatim: label))
            .accessibilityHint(Text(verbatim: hint))
    }
}
