import SwiftUI

extension UpdateRelease {
    /// Display the release's own language section as plain text. Do not
    /// resolve links, load embedded images or execute content from the feed.
    func highlights(_ language: Language) -> [String] {
        let lines = notes.components(separatedBy: .newlines)
        let heading = language.text("### English", "### 简体中文")
        let start = lines.firstIndex(of: heading).map { $0 + 1 } ?? 0
        let section = lines.dropFirst(start).prefix { !$0.hasPrefix("#") }
        return section.filter { $0.hasPrefix("- ") }.prefix(6).map {
            String($0.dropFirst(2).prefix(420))
                .replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "`", with: "")
        }
    }
}

struct UpdateSection: View {
    @Bindable var updates: UpdateController
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let language: Language
    private var l: Language { language }

    var body: some View {
        Section(l.text("Software update", "软件更新")) {
            HStack(spacing: 12) {
                statusSymbol
                VStack(alignment: .leading, spacing: 4) {
                    Text(statusText).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
                    if let date = updates.lastChecked, updates.stage == nil {
                        Text(l.text("Last checked ", "上次检查 ") +
                             date.formatted(.dateTime.month().day().hour().minute().locale(l.locale)))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                controls
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .contain)

            if case .downloading(let fraction) = updates.stage {
                ProgressView(value: fraction, total: 1)
                    .progressViewStyle(.linear)
                    .accessibilityLabel(l.text("Downloading update", "正在下载更新"))
            }
            if let release = updates.release, updates.stage == nil {
                offer(release)
            } else if updates.failure != nil && !updates.busy {
                Link(l.text("Open GitHub Releases", "打开 GitHub 发布页"), destination: UpdateRelease.releases)
            }

            Toggle(isOn: $updates.automatic) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(l.text("Automatically check for updates", "自动检查更新"))
                    Text(l.text("Checks GitHub every six hours. Downloads start only when you choose to update.",
                                "每 6 小时检查一次 GitHub，只有点击更新后才会下载安装包。"))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.switch)
            .disabled(!updates.supportsInstall || updates.stage != nil)
            .accessibilityIdentifier("updates.automatic")
        }
    }

    @ViewBuilder private var statusSymbol: some View {
        Group {
            if updates.busy {
                ProgressView().controlSize(.small)
            } else if updates.failure != nil {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            } else if updates.release != nil {
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(Color.accentColor)
            } else if updates.justUpdated || updates.lastChecked != nil && updates.skipped == nil {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(.secondary)
            }
        }.font(.title2).frame(width: 26).accessibilityHidden(true)
    }

    private var statusText: String {
        if updates.demo { return l.text("Updates are disabled in demo mode.", "演示模式下不检查或安装更新。") }
        if !updates.canCheck { return l.text("Updates require a packaged app.", "请使用打包后的应用检查更新。") }
        if updates.checking { return l.text("Checking GitHub…", "正在检查 GitHub…") }
        if let stage = updates.stage {
            switch stage {
            case .downloading(let value):
                return l.text("Downloading update", "正在下载更新") + " · \(Int((value * 100).rounded()))%"
            case .verifying: return l.text("Verifying SHA-256 and app signature…", "正在校验 SHA-256 和应用签名…")
            case .installing: return l.text("Preparing installation…", "正在准备安装…")
            case .restarting: return l.text("Restarting Usage…", "正在重启 Usage…")
            }
        }
        if let error = updates.failure { return error.message(l) }
        if let release = updates.release {
            return l.text("Usage \(release.version) is available", "发现新版本 Usage \(release.version)")
        }
        if updates.justUpdated { return l.text("Usage was updated successfully.", "Usage 已成功更新。") }
        if let version = updates.skipped { return l.text("Skipped \(version)", "已跳过 \(version)") }
        if updates.lastChecked != nil { return l.text("Usage is up to date", "已是最新版本") }
        return l.text("Check for a newer version of Usage", "检查是否有新版 Usage")
    }

    @ViewBuilder private var controls: some View {
        if updates.cancellable || updates.checking {
            Button(l.text("Cancel", "取消")) { updates.cancel() }
        } else if !updates.busy {
            if updates.canInstall {
                Button(l.text("Update and Restart", "更新并重启")) { updates.install() }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("updates.install")
            } else {
                Button(l.text("Check for Updates", "检查更新")) { updates.check() }
                    .disabled(!updates.canCheck)
                    .accessibilityIdentifier("updates.check")
            }
        }
    }

    private func offer(_ release: UpdateRelease) -> some View {
        let notes = release.highlights(l)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                if notes.isEmpty {
                    Link(l.text("Release notes", "更新说明"), destination: release.page)
                } else {
                    Button {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { expanded.toggle() }
                    } label: {
                        Label(l.text("Release notes", "更新说明"), systemImage: expanded ? "chevron.down" : "chevron.right")
                    }.buttonStyle(.link)
                }
                Text(ByteCountFormatter.string(fromByteCount: Int64(release.archive.size), countStyle: .file))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if updates.supportsInstall {
                    Button(l.text("Check again", "重新检查")) { updates.check() }
                }
                Button(l.text("Skip this version", "跳过此版本")) { updates.skip() }
            }
            if expanded && !notes.isEmpty {
                ForEach(notes.indices, id: \.self) { index in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("•")
                        Text(verbatim: notes[index]).fixedSize(horizontal: false, vertical: true)
                    }.font(.callout)
                }
            }
            if !notes.isEmpty && (expanded || updates.failure != nil || !updates.supportsInstall) {
                Link(l.text("View on GitHub", "在 GitHub 上查看"), destination: release.page)
            }
        }
        .disabled(updates.busy)
    }

}
