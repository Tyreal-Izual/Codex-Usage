import AppKit
import SwiftUI

/// Session only: nothing here is bound to UserDefaults, files or a public transport.
@MainActor @Observable
final class ReportSimulation {
    @ObservationIgnored private var session: MockSession?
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

    func setEnabled(_ value: Bool) {
        guard enabled != value else { return }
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

    func consume(_ value: JSONValue) {
        guard let session else { return }
        do {
            let sample = try JSONDecoder().decode(PreviewSample.self, from: JSONEncoder().encode(value))
            try session.accept(sample)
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
                try session?.accept(.example)
                latest = session?.receiver.report
                count = session?.count ?? 0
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
        .onChange(of: uploader.enabled) { if !uploader.enabled { review = nil } }
        .alert(l.text("Share with Codex Radar?", "开启本次公开上报？"), isPresented: $confirm) {
            Button(l.text("Cancel", "取消"), role: .cancel) {}
            Button(l.text("Start sharing", "确认上报")) {
                guard uploadReady, uploader.edit(draft) else { return }
                draft = uploader.nickname
                uploader.startConfirmed()
            }
        } message: {
            let user = name ?? ""
            Text(l.text("Public nickname “\(user)” and combined speed from this Mac and all configured SSH hosts will appear on the leaderboard. speed-api.codexradar.com receives your device ID, public key, platform, activity and token counts. A changed name updates this device’s public nickname. Off again on relaunch.",
                        "将以「\(user)」公开显示此 Mac 和所有已配置 SSH 主机的合计速度。speed-api.codexradar.com 会收到设备 ID、公钥、平台、活动与 token 计数。修改后的昵称会同步到该设备的公开记录。下次启动仍默认关闭。"))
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
            HStack {
                Text(l.text("Status", "状态"))
                Spacer()
                if let error = uploader.failure {
                    Text(error.message(l)).font(.callout).foregroundStyle(.orange)
                } else if !isPublic {
                    Text(l.text("Off · always off on launch", "已关闭 · 每次启动默认关闭")).foregroundStyle(.secondary)
                } else if uploader.runID == nil {
                    ProgressView().controlSize(.small)
                    Text(l.text("Verifying service and device…", "正在验证服务和设备…"))
                } else if let accepted = uploader.lastAccepted {
                    Text(l.text("Accepted \(uploader.count) · ", "已接收 \(uploader.count) 份 · ") + accepted.formatted(.dateTime.hour().minute().second().locale(l.locale)))
                        .foregroundStyle(.green)
                } else {
                    Text(l.text("Registered · waiting for activity", "已注册 · 等待活动数据")).foregroundStyle(.secondary)
                }
            }
            if uploader.runID != nil {
                if uploader.discarded > 0 {
                    Text(l.text("\(uploader.discarded) unsent windows expired or were replaced.",
                                "有 \(uploader.discarded) 批未发送数据已过期或被更新的批次替换。"))
                        .font(.caption).foregroundStyle(.orange)
                }
                HStack {
                    reading(uploader.speed, connected: uploader.connected)
                    Spacer()
                    Button(l.text("Review requests…", "查看请求…")) {
                        review = ReportReview(registration: uploader.registration, report: uploader.latest, sample: false, uploaded: true)
                    }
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

    private func reading(_ speed: Double?, connected: Int) -> some View {
        HStack {
            Text(l.text("\(connected)/\(devices) online", "\(connected)/\(devices) 台在线")).foregroundStyle(.secondary)
            Text(speed.map { MeterPalette.speed($0) + " tok/s" } ?? "—").font(.headline).monospacedDigit().foregroundStyle(.tint)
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
                        try mock.accept(.example)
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
        }
    }

    private var privacy: some View {
        Section(l.text("Required fields only", "仅限必填字段")) {
            Text(l.text("Sharing combines all configured devices, even those hidden from the meter. Only new usage, rates, counts, timing, dial level, public identity and client versions are sent. The signing key stays in Keychain.",
                        "汇总本机及全部已配置的 SSH 主机，包括仪表中未选中的设备。仅上报新增用量、速度、计数、计时、档位、公开身份和版本信息。签名私钥保存在钥匙串。"))
            Text(l.text("No conversations, paths, hostnames, model names, costs, quotas, traffic or credentials. The service can see your public IP and activity times. Switching off stops new requests and does not erase prior data.",
                        "不含对话、路径、主机名、模型名、费用、额度、流量和凭据。服务端可见公网 IP 和活动时间。关闭后停止新请求，不删除已上报的数据。"))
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
                Picker(l.text("Packet", "报文"), selection: $isReport) {
                    Text(l.text("Registration", "注册")).tag(false)
                    Text(l.text("Report", "上报")).tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 184)
                    .disabled(review.report == nil)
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
