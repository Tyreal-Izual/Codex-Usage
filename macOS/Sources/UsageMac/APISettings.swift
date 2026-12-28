import AppKit
import SwiftUI

/// Session only: nothing here is bound to UserDefaults, files or a public transport.
@MainActor @Observable
final class ReportSimulation {
    @ObservationIgnored private var session: MockSession?
    @ObservationIgnored private var quotaBook = QuotaBook()
    @ObservationIgnored private var quotaTask: Task<Void, Never>?
    @ObservationIgnored private var nextQuotaRead = ContinuousClock.now
    private(set) var fields: Set<PreviewField> = []
    private(set) var omitted: [String] = []
    private(set) var quotaCount = 0
    @ObservationIgnored private var lastDemoTick: TimeInterval = 0
    private(set) var runID: String?
    private(set) var nickname = ""
    private(set) var registration: ReportPacket?
    private(set) var latest: ReportPacket?
    private(set) var count = 0
    private(set) var connected = 0
    private(set) var speed: Double?
    private(set) var failed = false
    var enabled: Bool { runID != nil }

    func select(_ field: PreviewField, enabled value: Bool) {
        guard !enabled else { return }
        PreviewField.select(field, enabled: value, in: &fields)
    }

    func refreshQuotasIfNeeded(_ monitor: LocalMonitor) {
        guard enabled, fields.contains(.quotas), !monitor.model.demo, quotaTask == nil,
              ContinuousClock.now >= nextQuotaRead else { return }
        nextQuotaRead = ContinuousClock.now.advanced(by: .seconds(15))
        let book = quotaBook
        quotaTask = Task { [weak self, weak monitor] in
            guard let monitor else { return }
            await book.refresh(monitor, preview: true)
            if !Task.isCancelled { self?.quotaTask = nil }
        }
    }

    func setEnabled(_ value: Bool) {
        guard enabled != value else { return }
        quotaTask?.cancel()
        quotaTask = nil
        nextQuotaRead = .now
        quotaBook = QuotaBook()
        omitted = []
        quotaCount = 0
        session = nil
        runID = nil
        latest = nil
        registration = nil
        speed = nil
        nickname = ""
        connected = 0
        count = 0
        failed = false
        guard value else { return }
        do {
            let mock = try MockSession()
            session = mock
            registration = mock.receiver.registration
            nickname = String(mock.nickname)
            runID = mock.runID
            lastDemoTick = ProcessInfo.processInfo.systemUptime
        } catch { failed = true }
    }

    func interrupted() {
        speed = nil
        connected = 0
    }

    func consume(_ value: JSONValue, monitor: LocalMonitor? = nil) {
        guard let session else { return }
        do {
            let sample = try JSONDecoder().decode(PreviewSample.self, from: JSONEncoder().encode(value))
            if sample.frame != nil {
                let now = Date.now
                var quotas = [JSONValue]()
                if let monitor, fields.contains(.quotas), !quotaBook.failed {
                    quotas = monitor.quotaWindows.compactMap {
                        PreviewDetails.quota($0, entry: quotaBook.entry($0, now: now), tags: session.quotaTags, now: now)
                    }
                }
                let catalog = fields.isEmpty ? [] : monitor?.prices.reportModelIDs ?? []
                let details = try PreviewDetails(value["previewDetails"], fields: fields,
                                                 catalog: catalog, quotas: quotas)
                try session.accept(sample, now: now, details: details)
                omitted = session.omitted
                quotaCount = quotas.count
            }
            connected = sample.connected
            speed = sample.live.outputTokS
            failed = false
            if session.count != count {
                latest = session.receiver.report
                count = session.count
            }
        } catch {
            interrupted()
            failed = true
        }
    }

    func demoTick() {
        guard enabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastDemoTick >= 5 {
            lastDemoTick = now
            do {
                try session?.example(fields: fields)
                latest = session?.receiver.report
                count = session?.count ?? 0
                quotaCount = fields.contains(.quotas) ? 2 : 0
            } catch { failed = true }
        }
        speed = PreviewSample.example.live.outputTokS
        connected = PreviewSample.example.connected
    }
}

struct APISettings: View {
    let monitor: LocalMonitor
    @State private var review: ReportReview?
    @State private var testFailed = false
    @State private var confirm = false
    @State private var draft = ""
    @State private var copied = false
    private var l: Language { monitor.model.language }
    private var simulation: ReportSimulation { monitor.simulation }
    private var uploader: ReportUploader { monitor.uploader }
    private var devices: Int { monitor.model.demo ? 3 : monitor.model.sshHosts.count + 1 }
    private var name: String? { ReportIdentity.normalized(draft) }
    private var available: Bool { !monitor.model.demo && (monitor.model.codexEnabled || monitor.model.claudeEnabled) }
    private var uploadReady: Bool { available && name != nil && !simulation.enabled }
    private var isPublic: Bool { uploader.enabled }

    var body: some View {
        Form {
            identity
            sharing
            publicOptions
            previewOptions
            localTest
            privacy
        }
        .settingsForm()
        .onAppear {
            draft = uploader.nickname
            uploader.saveProfile()
        }
        .sheet(item: $review) { ReportReviewSheet(review: $0, language: l) }
        .onChange(of: simulation.enabled) { if !simulation.enabled { review = nil } }
        .onChange(of: uploader.runID) { if review?.uploaded == true { review = nil } }
        .alert(l.text("Share with Codex Radar?", "开启本次公开上报？"), isPresented: $confirm) {
            Button(l.text("Cancel", "取消"), role: .cancel) {}
            Button(l.text("Start sharing", "确认上报")) {
                guard uploadReady, uploader.edit(draft) else { return }
                draft = uploader.nickname
                uploader.startConfirmed()
            }
        } message: {
            let user = name ?? ""
            Text(l.text("“\(user)” and combined speed from this Mac and all configured SSH hosts will be public. speed-api.codexradar.com receives your device ID, public key, platform, activity and token counts. Sharing reconnects automatically and stops on quit.",
                        "将以「\(user)」公开显示此 Mac 和所有已配置 SSH 主机的合计速度。speed-api.codexradar.com 会收到设备 ID、公钥、平台、活动与 token 计数。断线自动重连，退出即停止。")
                 + "\n\n" + publicSummary)
        }
    }

    private var identity: some View {
        Section(l.text("Leaderboard identity", "天梯身份")) {
            HStack {
                Text(l.text("Public nickname", "公开昵称"))
                Spacer(minLength: 12)
                TextField(l.text("Public nickname", "公开昵称"), text: $draft)
                    .labelsHidden().textFieldStyle(.roundedBorder).frame(width: 258)
                    .disabled(isPublic).accessibilityIdentifier("api.nickname")
                    .onChange(of: draft) { if !isPublic { uploader.edit(draft) } }
                    .onSubmit { if !isPublic && uploader.edit(draft) { draft = uploader.nickname } }
                Button { draft = ReportIdentity.guest() } label: {
                    Image(systemName: "dice")
                }.disabled(isPublic).help(l.text("Generate a random nickname", "随机生成昵称"))
            }
            HStack {
                Text("deviceId")
                Spacer()
                Text(verbatim: uploader.deviceID).textSelection(.enabled).font(.callout.monospaced())
                    .lineLimit(1).minimumScaleFactor(0.75)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(uploader.deviceID, forType: .string)
                    copied = true
                } label: { Image(systemName: copied ? "checkmark" : "doc.on.doc") }
                .help(l.text("Copy deviceId only", "仅复制 deviceId"))
                .accessibilityLabel(l.text("Copy deviceId", "复制 deviceId"))
                .accessibilityIdentifier("api.copyDeviceID")
                .task(id: copied) {
                    guard copied else { return }
                    try? await Task.sleep(for: .seconds(1.6))
                    copied = false
                }
            }
            if name == nil {
                Text(l.text("Use 2–32 characters starting with a letter or number. Single spaces and _ . - are allowed.",
                            "昵称须为 2–32 个字符，以文字或数字开头，支持单个空格和 _ . -。")).foregroundStyle(.orange)
            } else {
                Text(isPublic ? l.text("Turn off sharing to edit your nickname. Keep the device ID private.",
                                       "关闭上报后可修改昵称。请妥善保管 deviceId。")
                     : l.text("Your nickname is saved locally. Changes sync when you enable sharing. Keep the device ID private.",
                              "昵称保存在本机，下次手动开启上报时同步。请妥善保管 deviceId。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var sharing: some View {
        Section(l.text("Codex Radar · Public leaderboard", "Codex Radar · 公开天梯")) {
            Toggle(isOn: Binding(get: { isPublic }, set: { next in
                if next { confirm = true } else { uploader.stop() }
            })) {
                Label(l.text("Share for this launch", "仅本次启动上报"), systemImage: "arrow.up.circle")
            }
            .toggleStyle(.switch).accessibilityIdentifier("api.publish")
            .disabled(!isPublic && !uploadReady)
            HStack {
                Text(l.text("Destination", "接收端"))
                Spacer()
                Text("speed-api.codexradar.com").foregroundStyle(.secondary).textSelection(.enabled)
            }
            sharingStatus
            if isPublic {
                Text(l.text("Reconnects \(uploader.reconnects) · Identity reuses \(uploader.reuses) · Registration requests \(uploader.registrations) · Rate limits \(uploader.rateLimits)",
                            "重连 \(uploader.reconnects) 次 · 复用身份 \(uploader.reuses) 次 · 注册请求 \(uploader.registrations) 次 · 限流 \(uploader.rateLimits) 次"))
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("api.connections")
            }
            if uploader.runID != nil {
                if uploader.discarded > 0 {
                    Text(l.text("\(uploader.discarded) unsent windows discarded.",
                                "已丢弃 \(uploader.discarded) 批未发送数据。"))
                        .font(.caption).foregroundStyle(.orange)
                }
                HStack {
                    reading(uploader.speed, connected: uploader.connected)
                    Spacer()
                    Button(l.text("Review requests…", "查看请求…")) {
                        review = ReportReview(registration: uploader.registration, report: uploader.latest, sample: false, uploaded: true)
                    }
                    .disabled(uploader.registration == nil && uploader.latest == nil)
                }
            }
            if monitor.model.demo || simulation.enabled || !available {
                Text(monitor.model.demo ? l.text("Public sharing is disabled in demo mode.", "演示模式禁止公开上报。")
                     : simulation.enabled ? l.text("Stop local simulation before sharing.", "请先关闭本机模拟，再开启公开上报。")
                     : l.text("Enable Codex or Claude first.", "请先启用 Codex 或 Claude。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var sharingStatus: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(l.text("Status", "状态"))
            Spacer(minLength: 0)
            if let error = uploader.failure {
                VStack(alignment: .trailing, spacing: 4) {
                    Text(uploader.stage == .collector || uploader.stage == .key
                         ? error.message(l) : uploader.stage.title(l) + " · " + error.message(l))
                        .foregroundStyle(.orange)
                    if let date = uploader.retryAt {
                        TimelineView(.periodic(from: .now, by: 1)) { tick in
                            let seconds = max(0, Int(ceil(date.timeIntervalSince(tick.date))))
                            Text(l.text("Reconnecting in \(seconds)s · No backfill",
                                        "\(seconds) 秒后自动重连 · 不补传历史"))
                                .monospacedDigit()
                        }
                        .accessibilityIdentifier("api.retry")
                    } else {
                        Text(l.text("Sharing stopped. Resolve the issue before turning it on again.",
                                    "已停止上报，请处理上述问题后重新开启。"))
                    }
                }
                .font(.callout).foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
            } else if !isPublic {
                Text(l.text("Off · always off on launch", "已关闭 · 每次启动默认关闭")).foregroundStyle(.secondary)
            } else if uploader.runID == nil {
                ProgressView().controlSize(.small)
                Text((uploader.retryAttempt > 0 ? l.text("Reconnecting", "正在重连") : l.text("Connecting", "正在连接"))
                     + " · " + uploader.stage.title(l))
            } else if let accepted = uploader.lastAccepted {
                Text(l.text("Accepted \(uploader.count) · ", "已接收 \(uploader.count) 份 · ") +
                     accepted.formatted(.dateTime.hour().minute().second().locale(l.locale))).foregroundStyle(.green)
            } else {
                Text(uploader.retryAttempt > 0 ? l.text("Reconnected · waiting for new activity", "已重连 · 等待新活动")
                                               : l.text("Connected · waiting for activity", "已连接 · 等待活动数据"))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func reading(_ speed: Double?, connected: Int) -> some View {
        HStack {
            Text(l.text("\(connected)/\(devices) online", "\(connected)/\(devices) 台在线")).foregroundStyle(.secondary)
            Text(speed.map { MeterPalette.speed($0) + " tok/s" } ?? "—").font(.headline).monospacedDigit().foregroundStyle(.tint)
        }
    }

    private var publicSummary: String {
        let fields = uploader.fields
        guard !fields.isEmpty else { return l.text("Required fields only.", "仅发送必填字段。") }
        let names = PreviewField.names(fields, l)
        var text = l.text("Additional public fields include \(names).", "还将公开上报\(names)。")
        if fields.contains(.models) {
            text += "\n" + l.text("This includes recognized third-party model IDs. Custom route names stay private.",
                                  "包含已识别的第三方模型 ID。自定义路由名不会上报。")
        }
        if fields.contains(.quotas) { text += "\n" + quotaNotice }
        return text
    }

    private var quotaNotice: String {
        l.text("Quotas include a service-specific account tag, plan, reset time and window costs even when cost is off. The tag can link the same account across devices.",
               "额度含服务专用账号代号、套餐、重置时间和窗口费用，即使未选费用也会发送。该代号可关联同一账号的多台设备。")
    }

    private var publicOptions: some View {
        Section(l.text("Public report fields", "公开上报字段")) {
            HStack {
                let count = uploader.fields.count
                Label(count == 0 ? l.text("Required fields only", "仅必填字段")
                      : l.text("\(count) of 8 optional groups selected", "已勾选 \(count) / 8 组可选信息"),
                      systemImage: "checklist")
                Spacer()
                Button(l.text("Clear", "清空")) {
                    for field in PreviewField.allCases { uploader.select(field, enabled: false) }
                }.disabled(isPublic || count == 0 || monitor.model.demo)
            }
            fieldGrid(publicFields: true)
            Text(l.text("Model IDs include third-party models in Prices. Clearing models also clears client counts, speed modes, effort and performance. Extra models are grouped as other.",
                        "模型 ID 包含价格表中的第三方模型。取消模型时同步取消客户端请求数、加速模式、推理强度和性能统计。超出服务端上限的模型合并为 other。"))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if uploader.fields.contains(.quotas) {
                Text(quotaNotice).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if uploader.runID != nil {
                let missing = uploader.fields.subtracting(uploader.activeFields)
                if !missing.isEmpty {
                    let names = PreviewField.names(missing, l)
                    Text(l.text("Unavailable on this service · \(names)", "服务端未启用 · \(names)"))
                        .font(.caption).foregroundStyle(.orange)
                }
                if !uploader.omitted.isEmpty {
                    let names = PreviewField.names(uploader.omitted, l)
                    Text(l.text("Omitted to fit the last report · \(names)", "上次报文因大小限制省略 · \(names)"))
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            Text(isPublic ? l.text("Turn sharing off before changing the selection.", "关闭上报后可更改选择。")
                 : l.text("Selections are saved on this Mac. Sharing still needs confirmation on each launch.",
                          "勾选项保存在本机。每次启动仍须手动确认才能上报。"))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func fieldGrid(publicFields: Bool) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                  alignment: .leading, spacing: 10) {
            ForEach(PreviewField.allCases) { field in
                Toggle(field.title(l), isOn: Binding(
                    get: { (publicFields ? uploader.fields : simulation.fields).contains(field) },
                    set: { value in
                        if publicFields { uploader.select(field, enabled: value) }
                        else { simulation.select(field, enabled: value) }
                    }
                ))
                .toggleStyle(.checkbox)
                .accessibilityIdentifier((publicFields ? "api.public." : "api.preview.") + field.rawValue)
            }
        }
        .padding(.vertical, 4)
        .disabled(isPublic || (publicFields ? monitor.model.demo : simulation.enabled))
    }

    private var previewOptions: some View {
        Section(l.text("Local preview fields", "本地预览字段")) {
            HStack {
                Label(l.text("Preview only · no upload", "仅本机模拟，不上传"), systemImage: "lock.shield")
                    .foregroundStyle(.secondary)
                Spacer()
                Button(l.text("Copy public selection", "复制公开选项")) {
                    for field in PreviewField.allCases {
                        simulation.select(field, enabled: uploader.fields.contains(field))
                    }
                }.disabled(simulation.enabled || isPublic || uploader.fields.isEmpty)
                let all = simulation.fields.count == PreviewField.allCases.count
                Button(all ? l.text("Clear", "清空") : l.text("Select all", "全选")) {
                    for field in PreviewField.allCases { simulation.select(field, enabled: !all) }
                }
                .disabled(simulation.enabled || isPublic)
            }
            fieldGrid(publicFields: false)
            Text(l.text("The preview uses the same model IDs as sharing. Local runtimes use local, unrecognized models use unknown, and overflow goes into other. Quotas include plan, reset countdown and window costs even when costs are off. Account tags are temporary. No window token totals.",
                        "模拟与公开上报使用相同的模型 ID。本地推理记为 local，未知型号记为 unknown，超出上限的合并为 other。额度使用临时代号，含套餐、重置倒计时和本机周期费用，即使未选费用也会列出。不会附带周期 token 总量。"))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if simulation.enabled || isPublic {
                Text(l.text("Stop the current session to change preview fields.", "停止当前模拟或上报后可调整预览字段。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var localTest: some View {
        Section(l.text("Local testing", "本机测试")) {
            Toggle(isOn: Binding(get: { simulation.enabled }, set: { monitor.setSimulation($0) })) {
                Label(l.text("Simulate locally", "本机模拟上报"), systemImage: "lock.shield")
            }.toggleStyle(.switch).accessibilityIdentifier("api.mock").disabled(isPublic)
            if simulation.enabled {
                HStack {
                    Text(l.text("Temporary test identity", "临时模拟身份"))
                    Spacer()
                    Text(simulation.nickname)
                    reading(simulation.speed, connected: simulation.connected)
                }
            }
            HStack {
                Button(l.text("Test with sample data", "用样例自测")) {
                    do {
                        let mock = try MockSession()
                        try mock.example(fields: simulation.fields)
                        review = ReportReview(registration: mock.receiver.registration, report: mock.receiver.report, sample: true)
                        testFailed = false
                    } catch { testFailed = true }
                }.accessibilityIdentifier("api.sample")
                Spacer()
                Button(l.text("Review local data…", "审核本机模拟内容…")) {
                    review = ReportReview(registration: simulation.registration, report: simulation.latest, sample: monitor.model.demo)
                }.disabled(simulation.registration == nil)
            }
            if simulation.failed || testFailed {
                Label(l.text("Validation failed. The packet was rejected.", "校验失败，报文已拒收。"), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            if !simulation.omitted.isEmpty {
                Text(l.text("Over 16 KiB. Omitted ", "超过 16 KiB，已省略 ") + simulation.omitted.joined(separator: ", "))
                    .font(.caption).foregroundStyle(.orange)
            }
            if simulation.enabled && simulation.fields.contains(.quotas) && simulation.quotaCount == 0 {
                Text(l.text("Waiting for a recent subscription snapshot and a report window.",
                            "等待有效的近期额度快照和下一份模拟报文。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var privacy: some View {
        Section(l.text("Public sharing and privacy", "公开上报与隐私")) {
            Text(l.text("Sharing includes all configured devices, even those hidden from the meter. Required data includes new usage, speed, timing, dial level, identity and client versions. Only selected optional groups supported by the service can be added.",
                        "汇总所有已配置设备，包括仪表中未选中的设备。必填内容包括新增用量、速度、计时、档位、公开身份和客户端版本。仅附加已勾选且服务端支持的可选信息。"))
            Text(l.text("No conversations, paths, hostnames, raw account IDs, network traffic or credentials. The service sees your IP and activity times. Stopping does not erase earlier reports.",
                        "不含对话、路径、主机名、原始账号 ID、网络流量或凭据。服务端可见公网 IP 和活动时间。停止上报不会删除已发送的数据。"))
                .foregroundStyle(.secondary)
            HStack {
                Link(l.text("Terms", "使用说明"), destination: URL(string: "https://deng.codexradar.com/agent-speed/terms/")!)
                Link(l.text("Privacy", "隐私政策"), destination: URL(string: "https://deng.codexradar.com/agent-speed/privacy/")!)
            }
        }.font(.callout)
    }
}

struct ReportReview: Identifiable {
    let id = UUID()
    let registration: ReportPacket?
    let report: ReportPacket?
    let sample: Bool
    var uploaded = false
}

struct ReportReviewSheet: View {
    let review: ReportReview
    let language: Language
    @Environment(\.dismiss) private var dismiss
    @State private var isReport = true
    @State private var raw = false
    @State private var copied = false

    private var packet: ReportPacket? { isReport && review.report != nil ? review.report : review.registration }
    private var content: String { raw ? packet?.wireText ?? "" : packet?.formatted ?? "" }

    var body: some View {
        let l = language
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(review.uploaded ? l.text("Accepted requests", "已接收的请求") : l.text("Received locally", "本机接收记录"), systemImage: "checkmark.shield")
                    .font(.title2.weight(.semibold))
                Spacer()
                Text(review.sample ? l.text("Sample data", "模拟数据") : l.text("Snapshot · all devices", "快照 · 全部设备"))
                    .foregroundStyle(.secondary)
            }
            HStack {
                if review.registration != nil {
                    Picker(l.text("Packet", "报文"), selection: $isReport) {
                        Text(l.text("Registration", "注册")).tag(false)
                        Text(l.text("Report", "上报")).tag(true)
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 184)
                        .disabled(review.report == nil)
                } else {
                    Text(l.text("Report · existing device", "上报 · 复用设备身份"))
                }
                Spacer()
                Toggle(l.text("Raw request with headers", "原始请求（含请求头）"), isOn: $raw)
                    .toggleStyle(.checkbox)
            }
            Text("POST " + (packet?.route.rawValue ?? "") + "  ·  \(packet?.body.count ?? 0) B")
                .font(.callout.monospaced()).foregroundStyle(.secondary)
            ScrollView([.horizontal, .vertical]) {
                Text(verbatim: content).textSelection(.enabled).font(.system(size: 12, design: .monospaced))
                    .fixedSize().padding(12).frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 9))
            Text(review.uploaded ? l.text("AgentSpeed is the v1 wire identifier. Usage identifies itself in User-Agent. Do not share signed headers.",
                                          "AgentSpeed 是 v1 协议固定标识，User-Agent 标明 Usage。请勿分享签名请求头。") :
                 l.text("AgentSpeed is the v1 schema’s fixed test identifier. The loopback Host is for signature verification only. No public request was made. Review identifiers before sharing.",
                        "AgentSpeed 是 v1 测试格式的固定标识。回环地址仅用于本机验签，不连接公网。分享前请检查临时标识。"))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(copied ? l.text("Copied", "已复制") : l.text("Copy visible content", "复制当前内容")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(content, forType: .string)
                    copied = true
                }
                Spacer()
                Button(l.text("Done", "完成")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .onAppear { isReport = review.report != nil }
        .onChange(of: raw) { copied = false }
        .onChange(of: isReport) { copied = false }
        .padding(22).frame(width: 620, height: 542)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
