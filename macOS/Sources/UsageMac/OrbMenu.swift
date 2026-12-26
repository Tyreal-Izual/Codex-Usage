import AppKit

enum OrbOperation: CaseIterable {
    case add, duplicate, split, merge, hide, remove

    func title(_ l: Language) -> String {
        switch self {
        case .add: l.text("Add meter", "添加悬浮球")
        case .duplicate: l.text("Duplicate", "复制悬浮球")
        case .split: l.text("Split by source", "按来源拆分")
        case .merge: l.text("Merge all…", "全部合并…")
        case .hide: l.text("Hide this meter", "隐藏此球")
        case .remove: l.text("Remove…", "移除…")
        }
    }
}

extension LocalMonitor {
    func canPerform(_ operation: OrbOperation, on p: OrbProfile) -> Bool {
        switch operation {
        case .add, .duplicate: return options.profiles.count < MeterOptions.limit
        case .merge, .remove: return !options.additional.isEmpty
        case .split:
            let n = OrbSource.split(p.orbSource, available: sources).count
            return n > 1 && options.profiles.count + n - 1 <= MeterOptions.limit
        case .hide: return p.visible && options.floating
        }
    }

    func perform(_ operation: OrbOperation, on id: String) {
        guard let p = options.profile(id), canPerform(operation, on: p) else { return }
        let l = model.language
        if operation == .remove || operation == .merge {
            let alert = NSAlert()
            let merge = operation == .merge
            alert.messageText = merge ? l.text("Merge all meters?", "合并所有悬浮球？")
                : l.text("Remove \(p.title)?", "移除「\(p.title)」？")
            alert.informativeText = merge
                ? l.text("Keep this meter’s settings and combine all enabled sources. The other layouts will be removed.",
                         "保留此球的设置，合并所有来源，并移除其余悬浮球的布局。")
                : l.text("Only this meter’s display settings will be removed.", "只移除此球的显示设置。")
            alert.addButton(withTitle: merge ? l.text("Merge", "合并") : l.text("Remove", "移除")).hasDestructiveAction = true
            alert.addButton(withTitle: l.text("Cancel", "取消")).keyEquivalent = "\u{1b}"
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        var next = options
        var selected = id
        switch operation {
        case .add: selected = next.add() ?? id
        case .duplicate: selected = next.add(copying: p) ?? id
        case .split: next.split(id, sources: sources)
        case .merge: next.merge(into: id)
        case .hide:
            if next.visibleOrbs.count == 1 { next.floating = false }
            else { var hidden = p; hidden.visible = false; next.replace(hidden) }
        case .remove:
            next.remove(id)
            selected = next.primary.id
        }
        if operation == .split || operation == .duplicate || operation == .add {
            placeNewMeters(&next, beside: id)
        }
        options = next
        editingOrbID = selected
    }
}

/// Present in screen coordinates so the menu doesn't inherit a panel's old Space.
@MainActor
final class OrbMenu: NSObject {
    private let monitor: LocalMonitor
    private let profile: OrbProfile
    private var actions: [() -> Void] = []
    private var l: Language { monitor.model.language }
    private weak var sizeLabel: NSTextField?

    init(monitor: LocalMonitor, profile: OrbProfile) {
        self.monitor = monitor
        self.profile = profile
    }

    private func item(_ menu: NSMenu, _ title: String, checked: Bool = false, enabled: Bool = true,
                      action: @escaping () -> Void) {
        let choice = menu.addItem(withTitle: title, action: #selector(invoke(_:)), keyEquivalent: "")
        choice.target = self
        choice.tag = actions.count
        choice.isEnabled = enabled
        choice.state = checked ? .on : .off
        actions.append(action)
    }

    @objc private func invoke(_ sender: NSMenuItem) { actions[sender.tag]() }

    private func submenu(_ menu: NSMenu, _ title: String) -> NSMenu {
        let child = NSMenu(title: title)
        child.autoenablesItems = false
        menu.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = child
        return child
    }

    private func setting<T: Equatable>(_ menu: NSMenu, _ title: String, _ key: WritableKeyPath<OrbProfile,T>,
                                       _ value: T, enabled: Bool = true) {
        item(menu, title, checked: profile[keyPath: key] == value, enabled: enabled) { [monitor, profile] in
            monitor.editOrb(profile.id) { $0[keyPath: key] = value }
        }
    }

    private func toggle(_ menu: NSMenu, _ title: String, _ key: WritableKeyPath<OrbProfile,Bool>) {
        item(menu, title, checked: profile[keyPath: key]) { [monitor, profile] in
            monitor.editOrb(profile.id) { $0[keyPath: key].toggle() }
        }
    }

    @objc private func resize(_ sender: NSSlider) {
        let size = (sender.doubleValue / 4).rounded() * 4
        sizeLabel?.stringValue = "\(Int(size)) pt"
        monitor.editOrb(profile.id) { $0.diameter = size }
    }

    private func sizes(_ menu: NSMenu) {
        let sub = submenu(menu, l.text("Size", "大小"))
        for size in [112.0, 140, 148, 196] { setting(sub, "\(Int(size)) pt", \.diameter, size) }
        let row = NSView(frame: NSRect(x: 0, y: 0, width: 234, height: 34))
        let slider = NSSlider(value: profile.diameter, minValue: 64, maxValue: 240, target: self, action: #selector(resize(_:)))
        slider.frame = NSRect(x: 15, y: 6, width: 148, height: 22)
        slider.setAccessibilityLabel(l.text("Size", "大小"))
        let label = NSTextField(labelWithString: "\(Int(profile.diameter)) pt")
        label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        label.frame = NSRect(x: 170, y: 9, width: 56, height: 17)
        sizeLabel = label
        row.addSubview(slider)
        row.addSubview(label)
        let control = NSMenuItem()
        control.view = row
        sub.addItem(control)
    }

    func build() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let id = profile.id
        menu.addItem(withTitle: profile.title, action: nil, keyEquivalent: "").isEnabled = false
        menu.addItem(.separator())
        let style = submenu(menu, l.text("Dial", "表盘样式"))
        for mode in OrbStyle.allCases { setting(style, mode.title(l), \.style, mode.rawValue) }
        let source = submenu(menu, l.text("Sources", "来源"))
        for choice in OrbSource.choices { setting(source, OrbSource.title(choice), \.orbSource, choice) }
        let unit = submenu(menu, l.text("Unit", "单位"))
        setting(unit, "tok/s", \.costUnit, false)
        setting(unit, l.text("$/s · API equivalent", "$/s · API 等值"), \.costUnit, true, enabled: monitor.options.showCost)
        let info = submenu(menu, l.text("Upper readout", "上方读数"))
        for mode in OrbAuxiliary.allCases { setting(info, mode.title(l), \.auxiliary, mode) }
        let appearance = submenu(menu, l.text("Appearance", "外观"))
        for mode in OrbAppearance.allCases { setting(appearance, mode.title(l), \.appearance, mode) }
        sizes(menu)
        let effects = submenu(menu, l.text("Effects · all windows", "特效 · 全部悬浮窗"))
        for mode in OrbEffects.allCases {
            item(effects, mode.title(l), checked: mode == monitor.options.effects) { [monitor] in monitor.options.effects = mode }
        }
        menu.addItem(.separator())
        toggle(menu, l.text("Show name", "显示名称"), \.showName)
        toggle(menu, l.text("Always on top", "始终置顶"), \.alwaysOnTop)
        toggle(menu, l.text("All Spaces", "所有桌面"), \.allSpaces)
        toggle(menu, l.text("Click through", "鼠标穿透"), \.ignoreClicks)
        menu.addItem(.separator())
        for op in OrbOperation.allCases {
            item(menu, op.title(l), enabled: monitor.canPerform(op, on: profile)) { [monitor] in monitor.perform(op, on: id) }
        }
        menu.addItem(.separator())
        item(menu, l.text("Meter settings…", "悬浮球设置…")) { [monitor] in monitor.showOrbSettings(id) }
        item(menu, l.text("Open Usage", "打开 Usage")) { [monitor] in monitor.navigate?(.dashboard) }
        item(menu, l.text("Quit Usage", "退出 Usage")) { NSApp.terminate(nil) }
        return menu
    }

    func show(at point: CGPoint) {
        // AppKit does not retain menu item targets.
        withExtendedLifetime(self) {
            _ = build().popUp(positioning: nil, at: point, in: nil)
        }
    }
}
