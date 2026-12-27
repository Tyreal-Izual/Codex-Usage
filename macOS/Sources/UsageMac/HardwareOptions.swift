import SwiftUI
import UniformTypeIdentifiers

/// Keep local moves out of text fields and other applications.
private struct HardwareMove: Codable, Transferable {
    let list: UUID
    let index: Int
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: UTType(exportedAs: "com.tyreal.codex-usage.hardware-move"))
            .visibility(.ownProcess)
    }
}

/// Shared by Connections and the Overview popover.
struct HardwareOptions: View {
    let model: DashboardModel
    @State private var dragID = UUID()
    @State private var target: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var l: Language { model.language }
    private var order: [String] { model.hardwareOrder }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text(l.text("SSH host", "SSH 主机")).frame(maxWidth: .infinity, alignment: .leading)
                Text(l.text("Display name", "显示名称")).frame(width: 120, alignment: .leading)
                Text(l.text("System", "系统")).frame(width: 100, alignment: .leading)
                Text(l.text("Order", "顺序")).frame(width: 50)
            }
            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .padding(.leading, 29).padding(.bottom, 6)
            ForEach(Array(order.enumerated()), id: \.element) { index, host in
                row(index: index, host: host)
            }
        }
        .onChange(of: order) { dragID = UUID() }
        Text(l.text("Drag the handle or use the arrows to reorder cards. Each enabled host uses one read-only SSH connection with a one-second sampling interval.",
                    "拖动左侧手柄或点击箭头调整卡片顺序。每台启用的主机使用一条独立的只读 SSH 连接，每秒采样一次。"))
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func row(index: Int, host: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal")
                .font(.callout.weight(.medium)).foregroundStyle(.secondary)
                .frame(width: 19, height: 32).contentShape(Rectangle())
                .draggable(HardwareMove(list: dragID, index: index)) {
                    Label(model.hardwareNames[host] ?? host, systemImage: "server.rack")
                        .padding(9).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                }
                .help(l.text("Drag to reorder", "拖动排序"))
            Text(host).lineLimit(1).truncationMode(.middle).help(host)
                .frame(maxWidth: .infinity, alignment: .leading)
            TextField(l.text("Display name", "显示名称"), text: Binding(
                get: { model.hardwareNames[host] ?? "" },
                set: { model.hardwareNames[host] = $0.isEmpty ? nil : String($0.prefix(40)) }
            )).labelsHidden().textFieldStyle(.roundedBorder).frame(width: 120)
            Picker(l.text("Platform for \(host)", "\(host) 的系统"), selection: Binding(
                get: { model.hardwarePlatforms[host] ?? "off" },
                set: { model.hardwarePlatforms[host] = $0 == "off" ? nil : $0 }
            )) {
                Text(l.text("Off", "关闭")).tag("off")
                Text("Linux").tag("linux")
                Text("Windows").tag("windows")
            }.labelsHidden().frame(width: 100)
                .disabled(model.hardwarePlatforms[host] == nil && model.hardwarePlatforms.count >= 16)
                .help(l.text("Linux requires Python 3.7+. Windows requires a PowerShell SSH shell. Enable up to 16 hosts.",
                             "Linux 需要 Python 3.7+。Windows 需要 PowerShell 作为 SSH 默认终端。最多启用 16 台。"))
            HStack(spacing: 2) {
                arrow(host, index: index, up: true)
                arrow(host, index: index, up: false)
            }
        }
        .frame(height: 39)
        .background(Divider(), alignment: .top)
        .background(target == host ? DashboardTheme.accent.opacity(0.15) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
        .dropDestination(for: HardwareMove.self) { items, _ in
            guard items.count == 1, let item = items.first, item.list == dragID,
                  order.indices.contains(item.index), item.index != index else { return false }
            move(order[item.index], to: index)
            return true
        } isTargeted: { active in
            if active { target = host } else if target == host { target = nil }
        }
    }

    private func arrow(_ host: String, index: Int, up: Bool) -> some View {
        let destination = index + (up ? -1 : 1)
        let name = model.hardwareNames[host] ?? host
        let label = up ? l.text("Move \(name) up", "上移 \(name)") : l.text("Move \(name) down", "下移 \(name)")
        return Button { move(host, to: destination) } label: {
            Image(systemName: up ? "chevron.up" : "chevron.down")
                .font(.caption.weight(.bold)).frame(width: 24, height: 24)
                .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!order.indices.contains(destination))
        .accessibilityLabel(label).help(label)
    }

    private func move(_ host: String, to index: Int) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
            model.moveHardwareHost(host, to: index)
        }
        target = nil
    }
}

struct HardwareConfiguration: View {
    let model: DashboardModel
    let done: () -> Void
    private var l: Language { model.language }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                DashboardTitle(text: l.text("SSH hardware", "SSH 硬件监控"), symbol: "server.rack")
                Spacer()
                Button(action: done) {
                    Text(l.text("Done", "完成")).font(.callout.weight(.semibold))
                        .foregroundStyle(DashboardTheme.background)
                        .padding(.horizontal, 13).padding(.vertical, 5)
                        .background(DashboardTheme.accent, in: RoundedRectangle(cornerRadius: 7))
                }.keyboardShortcut(.defaultAction).buttonStyle(.plain)
            }.dashboardHeader()
            DashboardDivider()
            if model.hardwareOrder.count <= 7 {
                options.fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView { options }.frame(height: 380)
            }
        }
        .frame(width: 536)
        .background(DashboardTheme.panelStrong)
        .foregroundStyle(DashboardTheme.ink).tint(DashboardTheme.accent)
        .environment(\.colorScheme, .dark)
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 10) {
            HardwareOptions(model: model)
        }.padding(.horizontal, 16).padding(.vertical, 14)
    }
}
