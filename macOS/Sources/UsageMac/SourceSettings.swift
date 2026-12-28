import SwiftUI

struct SourceSettings: View {
    @Bindable var model: DashboardModel
    private var l: Language { model.language }

    var body: some View {
        Form {
            Section(l.text("Usage and limits", "本机用量与账户额度")) {
                source("Codex", .local, $model.codexEnabled,
                       l.text("Local sessions and archives provide token counts. Online limits use the signed-in ChatGPT account.",
                              "从本机会话和归档读取 token。通过已登录的 ChatGPT 账户查询在线额度。"),
                       location: "CODEX_HOME · ~/.codex/{sessions, archived_sessions}")
                source("Claude Code + Desktop", .claude, $model.claudeEnabled,
                       l.text("Local project logs include identifiable Desktop sessions. Limits use a captured snapshot or a configured /usage refresh.",
                              "从本机项目日志识别 Code 和 Desktop 会话。额度来自采集快照或已配置的 /usage 刷新。"),
                       location: "CLAUDE_CONFIG_DIR · ~/.claude/projects")
                if model.adminEnabled && model.codexEnabled {
                    Label(l.text("OpenAI Admin API reporting is configured.", "已配置 OpenAI 管理 API 报表。"),
                          systemImage: "key").font(.caption)
                }
            }
            Section(l.text("Public services", "公开服务")) {
                source("Isambard", .isambard, $model.isambardEnabled,
                       l.text("Service status and planned maintenance from docs.isambard.ac.uk.",
                              "从 docs.isambard.ac.uk 获取服务状态及维护计划。"))
                source("Codex Radar", .radar, $model.radarEnabled,
                       l.text("Public performance data from codexradar.com. Syncs every four hours.",
                              "从 codexradar.com 读取公开性能数据，每 4 小时同步。"))
            }
            Section(l.text("Data boundaries", "数据范围")) {
                Text(l.text("Paths above show the defaults. Environment variables can override them. Switching off a source preserves its files. Choose live devices and the history scope independently in Connections.",
                            "上方为默认路径，可由对应环境变量覆盖。关闭来源会保留原文件。在「连接」中分别设置实时设备和历史用量范围。"))
                Text(l.text("Public checks send no account or chat data. Public speed sharing is a separate opt-in under API and resets on launch. A configured Claude refresh can run the Claude CLI.",
                            "公开服务查询不发送账户或对话数据。公开测速需在 API 中单独开启，每次启动默认关闭。已配置的 Claude 额度刷新可能运行 Claude CLI。"))
            }.font(.callout).foregroundStyle(.secondary)
        }.settingsForm()
    }

    private func source(_ name: String, _ report: Report, _ binding: Binding<Bool>,
                        _ detail: String, location: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(name).fontWeight(.semibold)
                Spacer()
                status(report, enabled: binding.wrappedValue)
                Toggle(name, isOn: binding).labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
            Text(detail).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let location {
                Text(verbatim: location).font(.caption.monospaced()).foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }.padding(.vertical, 4)
    }

    @ViewBuilder private func status(_ report: Report, enabled: Bool) -> some View {
        Group {
            if !enabled { Text(l.text("Off", "已关闭")) }
            else if model.demo { Text(l.text("Demo", "演示")) }
            else if model.pending.contains(report) || model.connecting { Text(l.text("Updating", "刷新中")) }
            else if model.needsReconnect || model.reportState(report).error != nil {
                Text(l.text("Check connection", "请检查连接")).foregroundStyle(.orange)
            } else if let updated = model.updated[report] {
                Text(l.text("Updated ", "更新于 ") + updated.formatted(date: .omitted, time: .shortened))
            } else { Text(l.text("Enabled", "已开启")) }
        }.font(.caption).foregroundStyle(.secondary)
    }
}

struct AboutSettings: View {
    let language: Language
    let updates: UpdateController
    private var version: String {
        let info = Bundle.main.infoDictionary
        guard let version = info?["CFBundleShortVersionString"] as? String,
              let build = info?["CFBundleVersion"] as? String else {
            return language.text("Development build", "开发版本")
        }
        return language.text("Version ", "版本 ") + "\(version)  (\(build))"
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 16) {
                    Image(nsImage: NSApplication.shared.applicationIconImage)
                        .resizable().frame(width: 76, height: 76).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Usage for Mac").font(.title.bold())
                        Text(version).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        Text(language.text("Local usage, limits and live token rates",
                                           "本机用量、账户额度与实时输出速度"))
                            .font(.callout)
                    }
                }.padding(.vertical, 6)
            }
            UpdateSection(updates: updates, language: language)
            Section(language.text("Project", "项目信息")) {
                Text(language.text("This version supports the GitHub rename from Codex-Usage to MultiAgent-Usage. The app stays Usage for Mac.",
                                   "此版本支持 GitHub 仓库从 Codex-Usage 更名为 MultiAgent-Usage。应用仍叫 Usage for Mac。"))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                link(language.text("Source code", "项目源码"), "chevron.left.forwardslash.chevron.right",
                     UpdateRelease.project)
                link(language.text("Privacy and limitations", "隐私与使用限制"), "hand.raised",
                     UpdateRelease.project + language.text("/blob/main/docs/privacy.md", "/blob/main/docs/privacy.zh-CN.md"))
                link(language.text("MIT license", "MIT 许可证"), "doc.text",
                     UpdateRelease.project + "/blob/main/LICENCE")
            }
            Section(language.text("Acknowledgments", "致谢与参考")) {
                link("Agent Speed · zoefix", "gauge.with.dots.needle.50percent",
                     "https://github.com/zoefix/agent-speed")
                Text(language.text("Meter design, performance metrics and model pricing reference Agent Speed under the MIT license. Check the active price table in Prices.",
                                   "仪表设计、性能指标与模型价目表参考 Agent Speed（MIT）。当前价格版本可在「模型价格」中查看。"))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let url = Bundle.main.resourceURL?.appendingPathComponent("helper/Licenses/AgentSpeed.txt"),
                   FileManager.default.fileExists(atPath: url.path) {
                    Button(language.text("Show bundled notices in Finder", "在访达中显示随包许可声明")) {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                }
            }
        }.settingsForm()
    }

    private func link(_ title: String, _ icon: String, _ url: String) -> some View {
        Link(destination: URL(string: url)!) {
            HStack {
                Label(title, systemImage: icon)
                Spacer()
                Image(systemName: "arrow.up.right").font(.caption)
            }.contentShape(Rectangle())
        }
    }
}
