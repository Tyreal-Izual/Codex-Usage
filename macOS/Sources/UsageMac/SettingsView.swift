import SwiftUI

struct SettingsView: View {
    @Bindable var model: DashboardModel
    private var language: Language { model.language }
    var body: some View {
        Form {
            Section(language.text("General", "通用")) {
                Picker(language.text("Language", "语言"), selection: $model.language) {
                    ForEach(Language.allCases) { Text($0.label).tag($0) }
                }
                Toggle(language.text("Refresh automatically", "自动刷新"), isOn: $model.automatic)
                Stepper(value: $model.interval, in: 3...300) {
                    LabeledContent(language.text("Refresh interval", "刷新间隔"), value: "\(model.interval) s")
                }
                Stepper(value: $model.days, in: 1...365) {
                    LabeledContent(language.text("Daily history rows", "每日历史行数"), value: "\(model.days)")
                }
            }
            Section(language.text("Sources", "数据来源")) {
                Toggle("Codex", isOn: $model.codexEnabled)
                Toggle("Claude Code", isOn: $model.claudeEnabled)
                Toggle("Isambard", isOn: $model.isambardEnabled)
                Toggle("Codex Radar", isOn: $model.radarEnabled)
                Text(language.text("Radar syncs every 4 hours. Manual refresh checks all enabled sources immediately. Source choices are saved on this Mac.", "Radar 每 4 小时自动同步。手动刷新会立即检查所有已启用的来源。来源选择会保存在此 Mac 上。"))
                    .font(.caption).foregroundStyle(DashboardTheme.muted)
            }
            if (model.codexEnabled || model.claudeEnabled) && !model.demo {
                SSHHostSettings(model: model)
            }
            Section(language.text("Diagnostics", "诊断")) {
                HStack {
                    Button(language.text("Check setup", "检查配置")) { Task { await model.checkSetup() } }
                    Button(language.text("Reconnect collectors", "重新连接采集器")) { Task { await model.reconnect() } }
                        .disabled(model.connecting)
                }
                if !model.diagnostics.isEmpty {
                    ScrollView { Text(model.diagnostics).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(height: 140)
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(DashboardTheme.background)
        .frame(width: 480, height: model.diagnostics.isEmpty ? 630 : 720)
    }
}

private struct SSHHostSettings: View {
    @Bindable var model: DashboardModel
    @State private var draft = ""
    private var language: Language { model.language }
    private var host: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valid: Bool {
        host.utf8.count <= 255 && host.wholeMatch(of: #/(?:[A-Za-z0-9_][A-Za-z0-9_.-]*@)?[A-Za-z0-9][A-Za-z0-9_.-]*/#) != nil
    }

    var body: some View {
        Section(language.text("SSH hosts", "SSH 主机")) {
            Picker(language.text("Show usage for", "显示用量范围"), selection: $model.selectedUsageScope) {
                ForEach(UsageScope.options(hosts: model.sshHosts)) { scope in
                    Text(scope.title(language)).tag(scope)
                }
            }
            ForEach(model.sshHosts, id: \.self) { name in
                HStack {
                    Text(name)
                    Spacer()
                    Button(role: .destructive) { model.sshHosts.removeAll { $0 == name } } label: {
                        Label(language.text("Remove", "移除") + " " + name, systemImage: "minus.circle")
                    }.labelStyle(.iconOnly)
                }
            }
            HStack {
                TextField(language.text("SSH alias or user@host", "SSH 别名或 user@host"), text: $draft)
                    .onSubmit(addHost)
                Button(language.text("Add", "添加"), action: addHost)
                    .disabled(!valid || model.sshHosts.contains(host))
            }
            if !host.isEmpty && !valid {
                Text(language.text("Enter an SSH alias, hostname or user@host.", "请输入 SSH 别名、主机名或 user@host。"))
            } else {
                Text(language.text("Uses your existing SSH login and the host’s Python 3 to read usage for your enabled sources.", "使用现有 SSH 登录方式和远端 Python 3 读取已启用来源的用量。"))
                    .font(.caption).foregroundStyle(DashboardTheme.muted)
            }
        }
    }

    private func addHost() {
        guard valid, !model.sshHosts.contains(host) else { return }
        model.sshHosts.append(host)
        draft = ""
    }
}
