import SwiftUI

struct OverviewSummary: View {
    let model: DashboardModel
    let book: HistoryBook
    @Binding var metric: HistoryMetric
    var monitor: LocalMonitor?
    let showDetails: (Destination) -> Void

    var body: some View {
        let dock = monitor.flatMap { $0.shouldDockCockpit ? $0 : nil }
        let layout = dock.map { AnyLayout(NeonSummaryLayout(side: $0.neon.size.side)) }
            ?? AnyLayout(EqualWidthCardsLayout(minimumColumnWidth: 388,
                                               maximumColumns: model.codexEnabled && model.claudeEnabled ? 2 : 1))
        layout {
            OverviewLimits(model: model, compact: dock != nil, showDetails: showDetails)
            if let dock {
                // The glow extends into the gutter, outside the square used for layout.
                NeonDashboardDock(monitor: dock)
                    .padding(-NeonBoard.margin)
            }
            OverviewHistory(model: model, book: book, metric: $metric)
        }
    }
}

private struct OverviewHistory: View {
    let model: DashboardModel
    let book: HistoryBook
    @Binding var metric: HistoryMetric
    @State private var manualRefresh: Task<Void, Never>?
    private var l: Language { model.language }

    var body: some View {
        let report = book.overviewReport(model)
        let status = report.flatMap { HistoryStatus.current(book.data, failed: book.failed || !model.connected,
                                                            language: l, summary: $0, names: model.hardwareNames) }
        VStack(spacing: 0) {
            OverviewHistoryHeader(language: l, metric: $metric, status: status).dashboardHeader()
            DashboardDivider()
            VStack(alignment: .leading, spacing: 8) {
                if let report {
                    HistoryCards(report: report, language: l, overview: true)
                    DashboardDivider()
                    HistoryChart(report: report, metric: $metric, language: l, remoteOnly: false, overview: true)
                } else {
                    placeholder
                }
            }
            .padding(.horizontal, 16).padding(.top, 11).padding(.bottom, 9)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(minHeight: 292, maxHeight: .infinity)
        .dashboardSurface()
        .task(id: book.queryID(model)) { await book.poll(model) }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
            book.syncTimeZone()
        }
        .onChange(of: model.manualRefreshID) { refresh() }
        .onDisappear { manualRefresh?.cancel() }
    }

    private func refresh() {
        guard model.canReadHistory else { return }
        // HistoryBook serializes reads. Keep only the latest manual request
        // waiting behind a cache lookup or a slow SSH scan.
        manualRefresh?.cancel()
        manualRefresh = Task { [book, model] in
            await book.load(model, force: true)
        }
    }

    private var placeholder: some View {
        VStack(spacing: 10) {
            if book.failed || model.needsReconnect {
                Text(l.text("Could not load usage history.", "暂时无法读取用量历史。"))
                if model.canReadHistory {
                    Button(l.text("Retry", "重试"), action: refresh)
                }
            } else {
                ProgressView().controlSize(.small)
                Text(l.text("Loading usage history…", "正在读取用量历史…"))
            }
        }
        .foregroundStyle(DashboardTheme.muted)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct OverviewHistoryHeader: View {
    let language: Language
    @Binding var metric: HistoryMetric
    let status: HistoryStatus?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(compact: false, shortBadge: false)
            row(compact: true, shortBadge: false)
            row(compact: true, shortBadge: true)
        }
    }

    private func row(compact: Bool, shortBadge: Bool) -> some View {
        HStack(spacing: compact ? 5 : 8) {
            DashboardTitle(text: Destination.history.title(language), symbol: compact ? nil : "chart.bar.xaxis")
                .fixedSize()
            Text(compact ? language.text("30d", "30天") : HistoryPeriod.month.title(language))
                .font(.caption.weight(.medium)).foregroundStyle(DashboardTheme.muted).fixedSize()
            if let status { HistoryStatusBadge(status: status, compact: shortBadge) }
            Spacer(minLength: 0)
            HistoryMetricPicker(metric: $metric, language: language, compact: compact)
        }
    }
}
