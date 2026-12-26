import SwiftUI
import UniformTypeIdentifiers

enum HistoryStyle {
    static let blue = Color(red: 0.17, green: 0.58, blue: 1.0)
    static let surface = Color.white.opacity(0.064)
    static let secondary = Color.white.opacity(0.67)
}

struct UsageHistoryPage: View {
    let model: DashboardModel
    @Bindable var book: HistoryBook
    @State private var exporting = false
    @State private var rebuilding = false
    @State private var document: HistoryCSV?
    @State private var exportError: String?
    @State private var custom = false
    @State private var start = Date.now
    @State private var end = Date.now

    private var l: Language { model.language }
    private var hosts: [String] { HistoryBook.hosts(model) }
    private var remoteOnly: Bool { book.scope.remoteHost != nil }
    private var scopeID: String { hosts.isEmpty ? "local" : book.scope.id }
    private var missing: [String] {
        hosts.filter { book.data["devices"][$0]["state"].text == "missing" }
    }
    private var stale: [String] {
        hosts.filter { book.data["devices"][$0]["state"].text == "cached" }
    }
    private var unavailable: Bool { remoteOnly && !missing.isEmpty && book.data["offlineSnapshot"].flag != true }
    private var providers: Set<String> { model.sources.intersection(["codex", "claude"]) }
    private var available: [HistorySource] {
        (model.codexEnabled ? [HistorySource.codex] : []) + (model.claudeEnabled ? [.claude, .desktop] : [])
    }
    private var selected: [HistorySource] { available.contains(book.source) ? [book.source] : available }
    private var report: HistoryReport {
        HistoryReport(data: book.data, span: book.span, sources: selected, scopeID: scopeID)
    }
    private var ready: Bool { !providers.isEmpty && book.covers(providers, hosts: hosts) }
    private var queryID: String {
        [book.scope.id, book.timeZoneID, hosts.joined(separator: ","), providers.sorted().joined(),
         String(model.canReadHistory), HistorySpan.key(book.span.prior)].joined(separator: "|")
    }
    private func refresh() { Task { await book.load(model, force: true) } }

    var body: some View {
        VStack(spacing: 0) {
            filters.padding(.horizontal, 22).padding(.vertical, 12)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    if providers.isEmpty {
                        empty(l.text("Enable Codex or Claude in Settings.", "请在设置中开启 Codex 或 Claude。"))
                    } else if ready && unavailable {
                        empty(l.text("Device offline. No synced history for these dates.", "设备离线，所选日期暂无已同步的历史。"))
                    } else if ready {
                        let values = report
                        if book.failed || !model.connected {
                            Label(l.text("Refresh failed. Showing the last snapshot.", "刷新失败，显示上次读取的数据。"), systemImage: "exclamationmark.triangle")
                                .foregroundStyle(DashboardTheme.warning)
                        } else if book.data["offlineSnapshot"].flag == true {
                            Label(l.text("Device offline. Showing the last saved totals.", "设备离线，显示上次保存的汇总。"),
                                  systemImage: "clock.arrow.circlepath").foregroundStyle(DashboardTheme.warning)
                        } else if book.data["cached"].flag == true {
                            Label(l.text("Showing saved totals while checking the logs…", "正在核对会话日志，暂时显示上次汇总…"),
                                  systemImage: "arrow.triangle.2.circlepath").foregroundStyle(HistoryStyle.secondary)
                        }
                        if book.data["offlineSnapshot"].flag != true { deviceStatus }
                        historyNotices(values)
                        HistoryCards(report: values, language: l)
                        HistoryChart(report: values, metric: $book.metric, language: l, remoteOnly: remoteOnly)
                        if !values.models.isEmpty { modelTable(values) }
                        if (book.data["skipped"].number ?? 0) > 0 || book.data["trafficError"].flag == true {
                            Text(l.text("Some logs or traffic samples were unavailable. Totals may be incomplete.",
                                        "部分日志或流量记录无法读取，统计可能不完整。")).foregroundStyle(DashboardTheme.warning)
                        }
                        if book.data["cacheError"].flag == true {
                            Text(l.text("Could not save the history cache.", "未能保存历史汇总缓存。")).foregroundStyle(DashboardTheme.warning)
                        }
                    } else if book.failed || model.needsReconnect {
                        empty(l.text("Could not read the history.", "暂时无法读取用量历史。"))
                    } else {
                        VStack(spacing: 12) {
                            ProgressView()
                            Text(scopeID == "local" ? l.text("Reading local session history…", "正在读取本机会话历史…")
                                 : l.text("Collecting and deduplicating usage…", "正在汇总设备用量并去重…"))
                            Text(l.text("The first scan can take a few moments.", "首次读取需要一些时间。")).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, minHeight: 290)
                    }
                }
                .padding(22).frame(maxWidth: 1400, alignment: .leading).frame(maxWidth: .infinity)
            }
            Divider()
            footer
        }
        .background(DashboardTheme.background.opacity(0.38))
        .confirmationDialog(l.text("Rebuild saved daily totals?", "重建已保存的每日汇总？"),
                            isPresented: $rebuilding, titleVisibility: .visible) {
            Button(l.text("Rebuild from logs", "从日志重建"), role: .destructive) {
                Task { await book.load(model, force: true, rebuild: true) }
            }
        } message: {
            Text(l.text("Replaces saved totals for this device scope and enabled sources with the logs in the loaded range. Older saved totals may disappear. Original logs are unchanged.",
                        "将按已加载的日期范围，用现存日志替换当前设备范围和已启用来源的历史汇总。更早的汇总可能消失。原始日志不受影响。"))
        }
        .navigationTitle(Destination.history.title(l))
        .toolbar {
            ToolbarItemGroup {
                Button(action: refresh) {
                    Label(l.text("Refresh history", "刷新历史"), systemImage: "arrow.clockwise")
                }.disabled(book.loading || !model.connected || providers.isEmpty).keyboardShortcut("r")
                Button {
                    document = HistoryCSV(report)
                    exporting = true
                } label: {
                    Label(l.text("Export CSV…", "导出 CSV…"), systemImage: "square.and.arrow.up")
                        .labelStyle(.titleAndIcon)
                }.disabled(!ready || unavailable || book.data["cached"].flag == true)
            }
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: .commaSeparatedText,
                      defaultFilename: "usage-\(remoteOnly ? "ssh" : scopeID)-\(book.source.rawValue)-\(HistorySpan.key(book.span.first))-\(HistorySpan.key(book.span.last))") { result in
            document = nil
            if case .failure(let error) = result { exportError = error.localizedDescription }
        }
        .alert(l.text("Export failed", "导出失败"), isPresented: Binding(
            get: { exportError != nil }, set: { if !$0 { exportError = nil } }
        )) { Button(l.text("OK", "好")) { exportError = nil } } message: { Text(exportError ?? "") }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
            custom = false
            rebuilding = false
            book.syncTimeZone()
        }
        .task(id: queryID) {
            book.today = .now
            await book.load(model)
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                book.syncTimeZone()
                book.today = .now
                if model.automatic { await book.load(model) }
            }
        }
        .onChange(of: hosts, initial: true) { book.reconcile(hosts: hosts) }
        .onChange(of: book.scope) { if remoteOnly && book.metric == .network { book.metric = .output } }
        .onChange(of: providers, initial: true) { if !available.contains(book.source) { book.source = .all } }
    }

    @ViewBuilder private func historyNotices(_ values: HistoryReport) -> some View {
        if values.total.unfinished > 0 {
            UnfinishedNotice(count: Int(values.total.unfinished), language: l)
        }
        if !values.retainedDays.isEmpty {
            HStack {
                let count = values.retainedDays.count
                Label(l.text("Saved totals used for \(count) days with incomplete coverage",
                             "有 \(count) 天的记录不完整，沿用已保存的汇总"), systemImage: "clock.arrow.circlepath")
                    .help(values.retainedDays.sorted().joined(separator: ", "))
                Spacer()
                Button(l.text("Rebuild…", "重建…")) { rebuilding = true }
                    .disabled(book.loading || !missing.isEmpty || !stale.isEmpty ||
                              book.data["cached"].flag == true || (book.data["skipped"].number ?? 0) > 0)
            }.font(.callout).foregroundStyle(HistoryStyle.secondary)
        }
    }

    private func empty(_ title: String) -> some View {
        ContentUnavailableView { Label(title, systemImage: "chart.bar") } actions: {
            if providers.isEmpty { SettingsLink { Text(l.text("Settings", "设置")) } }
            else if model.needsReconnect {
                Button(l.text("Reconnect", "重新连接")) { Task { await model.reconnect() } }
            } else { Button(l.text("Retry", "重试"), action: refresh) }
        }.frame(minHeight: 280)
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 5) {
                Text(Destination.history.title(l)).font(.system(size: 26, weight: .bold))
                Text(book.span.title(l)).font(.subheadline).foregroundStyle(HistoryStyle.secondary)
            }
            Spacer()
            if book.loading && ready { ProgressView().controlSize(.small) }
            if model.demo { Text(l.text("Demo", "演示")).font(.caption).foregroundStyle(.secondary) }
            if hosts.isEmpty {
                Label(l.text("This Mac", "此 Mac"), systemImage: "desktopcomputer")
                    .font(.callout).foregroundStyle(HistoryStyle.secondary)
            } else {
                Picker(l.text("Devices", "设备范围"), selection: $book.scope) {
                    ForEach(UsageScope.options(hosts: hosts)) { scope in
                        let title = scope == .combined ? l.text("All devices", "全部设备") : scope.title(l)
                        Label(title, systemImage: scope == .combined ? "desktopcomputer.and.macbook"
                              : scope == .local ? "laptopcomputer" : "network").tag(scope)
                    }
                }
                .labelsHidden().frame(minWidth: 145, idealWidth: 180, maxWidth: 218)
                .accessibilityIdentifier("history.device")
                .help(l.text("Changes this history page only", "仅切换本页的统计设备"))
            }
        }
    }

    @ViewBuilder private var deviceStatus: some View {
        if !missing.isEmpty || !stale.isEmpty {
            let synced = stale.map { host in
                let timestamp = book.data["devices"][host]["synced"].number
                let date = timestamp.map { Date(timeIntervalSince1970: $0).formatted(.dateTime.month().day().hour().minute().locale(l.locale)) }
                return host + (date.map { " (" + $0 + ")" } ?? "")
            }.joined(separator: ", ")
            let excluded = missing.joined(separator: ", ")
            VStack(alignment: .leading, spacing: 4) {
                if !missing.isEmpty {
                    Label(l.text("Offline · no fresh data · ", "离线 · 无新数据 · ") + excluded, systemImage: "wifi.slash")
                }
                if !stale.isEmpty {
                    Label(l.text("Last sync used · ", "计入上次同步的用量 · ") + synced,
                          systemImage: "clock.arrow.circlepath")
                }
                if stale.contains(where: { book.data["devices"][$0]["partial"].flag == true }) {
                    Text(l.text("Some earlier dates were not synced.", "部分较早日期尚未同步。"))
                }
            }
            .font(.callout).foregroundStyle(DashboardTheme.warning).textSelection(.enabled)
        }
    }

    private var sourcePicker: some View {
        Picker(l.text("Source", "来源"), selection: $book.source) {
            ForEach([HistorySource.all] + available) { source in
                Text(source.title(l)).tag(source)
            }
        }.labelsHidden().fixedSize().disabled(providers.isEmpty)
    }

    private var filters: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                sourcePicker
                Text(l.text("Subscriptions included · API equivalent", "含订阅来源（API 等值）"))
                    .font(.callout).foregroundStyle(.secondary).fixedSize()
                Spacer(minLength: 0)
                periods.fixedSize()
            }
            HStack {
                sourcePicker
                Spacer(minLength: 8)
                periods.fixedSize()
            }
            HStack { sourcePicker; Spacer(); periodMenu }
        }
        .popover(isPresented: $custom) {
            VStack(alignment: .leading, spacing: 13) {
                Text(l.text("Custom dates", "自定义日期")).font(.headline)
                DatePicker(l.text("From", "开始日期"), selection: $start, in: ...Date.now, displayedComponents: .date)
                    .onChange(of: start) {
                        end = min(max(end, start), HistorySpan.shifted(start, 364))
                    }
                DatePicker(l.text("Through", "结束日期"), selection: $end,
                           in: start...min(.now, HistorySpan.shifted(start, 364)), displayedComponents: .date)
                Text(l.text("Up to 365 days, inclusive", "包含首尾日期，最多 365 天")).font(.caption).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button(l.text("Cancel", "取消")) { custom = false }.keyboardShortcut(.cancelAction)
                    Button(l.text("Apply", "应用")) {
                        book.customStart = start
                        book.customEnd = end
                        book.period = .custom
                        custom = false
                    }.keyboardShortcut(.defaultAction)
                }
            }.padding(16).frame(width: 288)
        }
    }

    private func choose(_ period: HistoryPeriod) {
        if period == .custom {
            start = book.span.first
            end = book.span.last
            custom = true
        } else { book.period = period }
    }

    private var periods: some View {
        HStack(spacing: 6) {
            Picker(l.text("Date range", "时间范围"), selection: Binding(
                get: { book.period }, set: { choose($0) }
            )) {
                ForEach(HistoryPeriod.allCases.filter { $0 != .custom || book.period == .custom }) { item in
                    Text(item.title(l)).tag(item)
                }
            }.pickerStyle(.segmented).labelsHidden()
            Button { choose(.custom) } label: {
                Label(book.period == .custom ? l.text("Edit", "修改") : l.text("Custom", "自定义"),
                      systemImage: "calendar").labelStyle(.titleAndIcon)
            }
            .tint(book.period == .custom ? HistoryStyle.blue : nil)
        }
    }

    private var periodMenu: some View {
        Menu(book.period.title(l)) {
            ForEach(HistoryPeriod.allCases) { item in Button(item.title(l)) { choose(item) } }
        }.fixedSize()
    }

    private var footer: some View {
        HStack(spacing: 9) {
            if let updated = book.updated {
                Text(l.text("Updated ", "更新于 ") + updated.formatted(.dateTime.hour().minute().locale(l.locale)))
            }
            if ready, !remoteOnly, let first = report.trafficStart {
                Text("· " + l.text("Traffic since ", "流量始于 ") + first)
            }
            Spacer(minLength: 4)
            ViewThatFits(in: .horizontal) {
                Label(l.text("Daily totals only · No conversation content", "仅展示每日汇总和模型统计，不含对话正文"),
                      systemImage: "lock.shield").fixedSize()
                Image(systemName: "lock.shield")
            }
        }
        .font(.caption).foregroundStyle(HistoryStyle.secondary)
        .padding(.horizontal, 20).frame(minHeight: 35)
    }

    private func modelTable(_ report: HistoryReport) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(l.text("By model", "模型明细")).font(.headline)
            HStack {
                Text(l.text("Model", "模型"))
                Spacer()
                Text(l.text("Requests", "请求")).frame(width: 66, alignment: .trailing)
                Text(l.text("Output", "输出")).frame(width: 74, alignment: .trailing)
                Text(l.text("Avg tok/s", "平均 tok/s")).frame(width: 74, alignment: .trailing)
                Text(l.text("API equiv.", "API 等值")).frame(width: 92, alignment: .trailing)
            }.font(.caption).foregroundStyle(HistoryStyle.secondary)
            ForEach(report.models, id: \.key) { row in
                Divider()
                HStack {
                    Circle().fill(row.key.source.color).frame(width: 7, height: 7)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.key.name.isEmpty ? l.text("Unknown", "未知模型") : row.key.name)
                            .lineLimit(1).truncationMode(.middle)
                        if let period = row.key.reviewPeriod {
                            Text(period.title(l)).font(.caption).foregroundStyle(HistoryStyle.secondary)
                        }
                    }
                    .help(row.key.source.title(l) + " · " + row.key.name)
                    Spacer()
                    Text(MeterFormat.tokens(row.value.requests)).frame(width: 66, alignment: .trailing)
                    Text(MeterFormat.tokens(row.value.output)).frame(width: 74, alignment: .trailing)
                    Text(row.value.speed.map(MeterPalette.speed) ?? "—").frame(width: 74, alignment: .trailing)
                    Group {
                        switch row.key.reviewPeriod {
                        case .before: Text(l.text("Unpriced", "未定价")).foregroundStyle(HistoryStyle.secondary)
                        case .free: Text(l.text("Free · $0.00", "免费 · $0.00"))
                        case nil: Text(row.value.costLabel)
                        }
                    }.frame(width: 92, alignment: .trailing)
                }.font(.callout).monospacedDigit()
            }
        }.padding(16).background(HistoryStyle.surface, in: RoundedRectangle(cornerRadius: 13))
    }
}
