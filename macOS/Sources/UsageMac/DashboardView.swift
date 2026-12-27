import SwiftUI
import UniformTypeIdentifiers

struct DashboardView: View {
    @Bindable var model: DashboardModel
    var monitor: LocalMonitor?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selection: Destination? = .overview
    @State private var history = HistoryBook()
    @State private var overviewHistory = HistoryBook()
    @State private var initialLimitsPositionPending = true
    @State private var exporting = false
    @State private var exportDocument: SnapshotDocument?
    @State private var exportError: String?
    private var language: Language { model.language }
    private let codexLimitsID = "codex-limits"
    private var hasCodexLimits: Bool {
        [.overview, .codex].contains(selection ?? .overview)
            && model.sources.contains("codex") && model.loadedReports.contains(.online)
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section(language.text("Usage", "用量")) {
                    ForEach([Destination.overview, .codex, .claude, .history]) { destination in
                        Label(destination.title(language), systemImage: destination.symbol).tag(destination)
                    }
                }
                Section(language.text("Sources", "数据来源")) {
                    ForEach([Destination.radar, .isambard]) { destination in
                        Label(destination.title(language), systemImage: destination.symbol).tag(destination)
                    }
                    if model.adminEnabled {
                        Label(Destination.api.title(language), systemImage: Destination.api.symbol).tag(Destination.api)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(DashboardTheme.background.opacity(0.24))
            .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 260)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    Label(model.demo ? language.text("Demo data", "演示数据") : ((model.codexEnabled || model.claudeEnabled) && !model.sshHosts.isEmpty
                        ? language.text("This Mac and SSH hosts", "此 Mac 和 SSH 主机") : language.text("On this Mac", "此 Mac 上的数据")), systemImage: "desktopcomputer")
                        .font(.caption).foregroundStyle(DashboardTheme.muted)
                    SettingsLink { Label(language.text("Settings", "设置"), systemImage: "gearshape") }
                }.frame(maxWidth: .infinity, alignment: .leading).padding().background(DashboardTheme.background.opacity(0.24))
            }
        } detail: {
            if selection == .history {
                UsageHistoryPage(model: model, book: history)
            } else {
                dashboardDetail
            }
        }
        .frame(minWidth: 760, minHeight: 560)
        .background { GlassBackdrop(dashboard: true).ignoresSafeArea() }
        .background {
            if let monitor {
                NeonDashboardWindow { monitor.dashboardInFullScreen = $0 }
            }
        }
        .fileExporter(isPresented: $exporting, document: exportDocument, contentTypes: [.json],
                      defaultFilename: "usage-\(Date().formatted(.iso8601.year().month().day().dateSeparator(.dash)))") { result in
            exportDocument = nil
            if case .failure(let error) = result { exportError = error.localizedDescription }
        } onCancellation: {
            exportDocument = nil
        }
        .alert(language.text("Export failed", "导出失败"), isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button(language.text("OK", "好")) { exportError = nil }
        } message: { Text(exportError ?? "") }
    }

    private var dashboardDetail: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    DashboardHeading(model: model, destination: selection ?? .overview)
                    if let error = model.connectionError {
                        Panel(title: language.text("Connection needs attention", "采集连接需要处理")) {
                            Notice(text: error)
                            Button(language.text("Reconnect", "重新连接")) { Task { await model.reconnect() } }
                                .disabled(model.connecting)
                        }
                    }
                    if model.connecting {
                        ProgressView(language.text("Starting collectors…", "正在启动采集器…")).padding()
                    }
                    content
                }
                .padding(.horizontal, 24).padding(.vertical, 20)
                .padding(.bottom, hasCodexLimits ? 64 : 0)
                .frame(maxWidth: 1300, alignment: .leading).frame(maxWidth: .infinity)
            }
            .id(selection ?? .overview)
            .overlay(alignment: .bottomTrailing) {
                if hasCodexLimits {
                    Button {
                        initialLimitsPositionPending = false
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                            proxy.scrollTo(codexLimitsID, anchor: .top)
                        }
                    } label: {
                        Label(language.text("Back to limits", "回到额度"), systemImage: "arrow.up.to.line")
                    }
                    .buttonStyle(LimitsNavigationButtonStyle())
                    .help(language.text("Align Codex limits with the top of the page", "将 Codex 额度对齐到页面顶部"))
                    .padding(20)
                }
            }
            .task(id: hasCodexLimits && !model.connecting) {
                guard initialLimitsPositionPending, hasCodexLimits, !model.connecting else { return }
                // Let the newly loaded panel enter the scroll layout before positioning it.
                await Task.yield()
                guard !Task.isCancelled, initialLimitsPositionPending else { return }
                initialLimitsPositionPending = false
                proxy.scrollTo(codexLimitsID, anchor: .top)
            }
            .onChange(of: selection) { initialLimitsPositionPending = false }
            .onChange(of: model.sources) {
                if !model.sources.contains("codex") { initialLimitsPositionPending = false }
            }
        }
        .background(DashboardTheme.background.opacity(0.24))
        .navigationTitle((selection ?? .overview).title(language))
        .toolbar {
            if selection == .codex || selection == .claude {
                ToolbarItem(placement: .navigation) {
                    BackToOverviewButton(language: language) { selection = .overview }
                }
            }
            if (selection ?? .overview) == .overview, let monitor, monitor.neon.enabled,
               monitor.dashboardInFullScreen, model.codexEnabled || model.claudeEnabled {
                ToolbarItem(placement: .primaryAction) {
                    CockpitPlacementButton(monitor: monitor)
                }
            }
            DashboardToolbar(model: model) {
                do { exportDocument = SnapshotDocument(data: try model.exportData()); exporting = true }
                catch { exportError = error.localizedDescription }
            }
        }
    }

    @ViewBuilder private var content: some View {
        let destination = selection ?? .overview
        if destination != .overview && !model.sources.contains(destination == .api ? "codex" : destination.rawValue) {
            ContentUnavailableView {
                Label(language.text("Source is disabled", "来源已关闭"), systemImage: "pause.circle")
            } description: { Text(language.text("Enable it in Settings to collect and display data.", "在设置中启用后即可采集和显示数据。")) }
            actions: { SettingsLink { Text(language.text("Open Settings", "打开设置")) } }
        } else {
            switch destination {
            case .history:
                EmptyView() // Owns its own controls and scroll position in the split view.
            case .overview:
                overview
            case .codex:
                SourceSection(report: .online, model: model) { CodexLimits(data: $0, language: language).equatable() }
                    .id(codexLimitsID)
                HostUsageHistory(model: model, claude: false)
                SourceSection(report: .resets, model: model) { ResetCredits(data: $0, language: language).equatable() }
                SourceSection(report: .online, model: model) { ProfileStatistics(data: $0, language: language) }
            case .claude:
                SourceSection(report: .claude, model: model) {
                    ClaudeLimits(data: $0, language: language).equatable()
                }
                HostUsageHistory(model: model, claude: true)
            case .radar:
                SourceSection(report: .radar, model: model) { RadarView(snapshot: $0, language: language) }
            case .isambard:
                SourceSection(report: .isambard, model: model) { IsambardView(data: $0, language: language).equatable() }
            case .api:
                SourceSection(report: .api, model: model) { AdminView(data: $0, language: language) }
            }
        }
    }

    private var overview: some View {
        VStack(spacing: 14) {
            if model.sources.isEmpty && model.sshHosts.isEmpty {
                ContentUnavailableView(language.text("Choose a source", "请选择数据来源"), systemImage: "slider.horizontal.3",
                                       description: Text(language.text("Enable Codex, Claude or public sources in Settings.", "在设置中启用 Codex、Claude 或公共数据来源。")))
            }
            if model.codexEnabled || model.claudeEnabled {
                OverviewSummary(model: model, book: history.matchesOverview ? history : overviewHistory,
                                metric: $overviewHistory.metric, monitor: monitor) {
                    selection = $0
                }
                    .id(codexLimitsID)
            }
            if model.demo || !model.sshHosts.isEmpty {
                HardwarePanel(model: model, monitor: monitor)
            }
            SourceSection(report: .isambard, model: model) { IsambardView(data: $0, language: language, maintenance: false).equatable() }
            EqualWidthCardsLayout(minimumColumnWidth: 400) {
                if model.sources.contains("claude") {
                    HostModelOverview(model: model, claude: true) { selection = .claude }
                }
                if model.sources.contains("codex") {
                    HostModelOverview(model: model, claude: false) { selection = .codex }
                }
            }
            SourceSection(report: .resets, model: model) { ResetCredits(data: $0, language: language).equatable() }
            SourceSection(report: .radar, model: model) { RadarView(snapshot: $0, language: language) }
        }
    }
}

struct CockpitPlacementButton: View {
    let monitor: LocalMonitor

    var body: some View {
        let l = monitor.model.language
        let automatic = monitor.neon.autoDock
        let title = automatic ? l.text("Float cockpit", "悬浮坐舱") : l.text("Dock cockpit", "嵌回总览")
        Button { monitor.neon.autoDock.toggle() } label: {
            Label(title, systemImage: automatic ? "arrow.up.right.square" : "rectangle.split.3x1")
        }
        .labelStyle(.titleAndIcon)
        .accessibilityIdentifier("dashboard.cockpitPlacement")
        .help(automatic ? l.text("Keep the cockpit floating, even in full screen", "全屏时也让坐舱保持独立悬浮")
                        : l.text("Restore automatic docking in full-screen Overview", "恢复在全屏总览中自动嵌入"))
    }
}

struct BackToOverviewButton: View {
    let language: Language
    let action: () -> Void

    var body: some View {
        let title = language.text("Back to overview", "返回总览")
        Button(action: action) {
            Label(title, systemImage: "chevron.backward")
        }
        .labelStyle(.titleAndIcon)
        .keyboardShortcut("[", modifiers: .command)
        .accessibilityIdentifier("dashboard.backToOverview")
        .help(title)
    }
}

private struct DashboardHeading: View {
    let model: DashboardModel
    let destination: Destination
    private var language: Language { model.language }
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(destination.title(language)).font(.largeTitle.weight(.semibold))
            HStack(spacing: 8) {
                if model.demo { Text(language.text("Preview with sample data", "使用样例数据预览")) }
                else if let updated = model.updated.values.max() {
                    Text(language.text("Updated", "更新于"))
                    Text(updated, style: .time)
                } else { Text(language.text("Your limits, tokens and sessions in one place.", "集中查看额度、token 与会话。")) }
                if !model.pending.isEmpty { Text("· \(model.pending.count) " + language.text("loading", "项加载中")) }
            }.font(.subheadline).foregroundStyle(DashboardTheme.muted)
        }
    }
}

private struct DashboardToolbar: ToolbarContent {
    let model: DashboardModel
    let onExport: () -> Void
    private var language: Language { model.language }
    var body: some ToolbarContent {
        ToolbarItemGroup {
            if model.offersReconnect {
                Button { Task { await model.reconnect() } } label: {
                    Label(language.text("Reconnect", "重新连接"), systemImage: "arrow.triangle.2.circlepath")
                }.disabled(model.connecting)
            }
            let refreshing = !model.pending.isEmpty
            Button { model.refresh(force: true) } label: {
                Label {
                    Text(language.text("Refresh", "刷新"))
                } icon: {
                    Image(systemName: "arrow.clockwise")
                        .opacity(refreshing ? 0 : 1)
                        .frame(width: 18, height: 18)
                        .overlay {
                            if refreshing {
                                ProgressView().controlSize(.small)
                            }
                        }
                }
            }
            .help(refreshing ? language.text("Refreshing sources", "正在刷新来源") : language.text("Refresh", "刷新"))
            .accessibilityLabel(refreshing ? language.text("Refreshing sources", "正在刷新来源") : language.text("Refresh", "刷新"))
            .keyboardShortcut("r").disabled(!model.canRefresh)
            Button(action: onExport) {
                Label(language.text("Export JSON", "导出 JSON"), systemImage: "square.and.arrow.up")
            }.disabled(!model.hasReports)
        }
    }
}

private struct LimitsNavigationButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 12).padding(.vertical, 8)
            .foregroundStyle(DashboardTheme.background)
            .background(DashboardTheme.accent.opacity(configuration.isPressed ? 0.8 : 1), in: Capsule())
            .contentShape(Capsule())
            .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
    }
}

struct SnapshotDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
