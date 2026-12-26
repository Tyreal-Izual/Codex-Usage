import SwiftUI

/// Sample the configured range without publishing any readings to LocalMonitor.
struct EffectPlayback {
    private static let levels = [0.0, 0.021, 0.077, 0.10, 0.20, 0.36, 0.56, 1, 0.28, 0.077]
    private(set) var index: Int?
    private(set) var completion: TimeInterval?
    private(set) var record: TimeInterval?
    var playing: Bool { index != nil }
    var progress: Double {
        guard let index else { return 0 }
        return Double(index + 1) / Double(Self.levels.count)
    }

    func speed(scale: Double) -> Double {
        let fraction = index.map { Self.levels[$0] } ?? 0.077
        return scale * fraction
    }

    mutating func start() {
        self = Self()
        index = 0
    }

    mutating func advance(now: TimeInterval) {
        guard let index else { return }
        let next = index + 1
        guard next < Self.levels.count else { stop(); return }
        self.index = next
        if next == 2 || next == 5 || Self.levels[next] == 1 { completion = now }
        if Self.levels[next] == 1 { record = now }
    }

    mutating func stop() { self = Self() }
}

struct EffectsSettings: View {
    @Bindable var monitor: LocalMonitor
    let isActive: Bool
    @State private var playback = EffectPlayback()
    @State private var previewTier: SpeedScale.Tier?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var language: Language { monitor.model.language }
    private var options: MeterOptions { monitor.options }

    var body: some View {
        Form {
            Section(language.text("Effect intensity", "特效强度")) {
                VStack(alignment: .leading, spacing: 10) {
                    Picker(language.text("Effect intensity", "特效强度"), selection: $monitor.options.effects) {
                        ForEach(OrbEffects.allCases, id: \.self) { Text($0.title(language)).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    Text(description).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }.padding(.vertical, 6)
            }
            Section(language.text("Preview", "效果预览")) {
                Picker(language.text("Vehicle", "预览载具"), selection: $previewTier) {
                    Text(language.text("Automatic", "自动切换")).tag(SpeedScale.Tier?.none)
                    ForEach(SpeedScale.Tier.allCases.dropFirst(), id: \.self) { tier in
                        Text(tier.name(language)).tag(Optional(tier))
                    }
                }
                HStack(spacing: 0) {
                    dial(floating: true)
                    Divider().frame(height: 152)
                    dial(floating: false)
                }.padding(.top, 10).padding(.bottom, 8)
                controls
                Text(language.text("An 8-second simulation uses your dial and speed scale. It leaves live readings and usage totals unchanged.",
                                   "使用当前表盘和量程播放 8 秒模拟数据，不会改变实时读数或计入用量。"))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .settingsForm()
        .task(id: playback.playing) {
            while playback.playing {
                do { try await Task.sleep(for: .milliseconds(800)) } catch { return }
                guard !Task.isCancelled else { return }
                playback.advance(now: Date.timeIntervalSinceReferenceDate)
            }
        }
        .onChange(of: isActive) { if !isActive { playback.stop() } }
        .onDisappear { playback.stop() }
    }

    private var profile: OrbProfile { options.profile(monitor.editingOrbID) ?? options.primary }
    private func previewScale(floating: Bool) -> Double {
        let scale = floating ? monitor.speedScale(for: profile) : monitor.speedScale()
        // A manually picked tier must remain reachable above the idle threshold.
        return previewTier == nil ? scale : max(50, scale)
    }

    private func previewSpeed(scale: Double) -> Double {
        previewTier?.previewRate(scale: scale) ?? playback.speed(scale: scale)
    }

    private func dial(floating: Bool) -> some View {
        let scale = previewScale(floating: floating)
        let speed = previewSpeed(scale: scale)
        let preview = OrbPreview(profile: profile, options: options, speed: speed)
        let size: CGFloat = floating ? 156 : 132
        return VStack(spacing: 0) {
            SpeedOrb(speed: speed, scale: scale, style: floating ? profile.style : options.menuStyle,
                     light: floating ? monitor.light(profile) : monitor.lightDial,
                     hero: !floating, floating: floating, effects: playback.playing ? options.effects : .off,
                     language: language, dots: floating ? preview.agents : speed > 0 ? MeterAgent.allCases : [], traffic: floating ? preview.traffic : Transfer(),
                     completion: playback.completion, record: previewTier == nil || previewTier == .rocket ? playback.record : nil,
                     information: preview.information, auxiliary: profile.auxiliary,
                     costUnit: floating && options.showCost && profile.costUnit,
                     theme: profile.titles, customTitles: profile.customTitles)
                .frame(width: size, height: size)
                .opacity(floating ? profile.opacity : 1)
                .frame(height: 218)
            Text(floating ? (options.additional.isEmpty ? language.text("Floating meter", "悬浮球") : profile.title)
                         : language.text("Menu dial", "菜单栏仪表"))
                .lineLimit(1).truncationMode(.middle).font(.callout.weight(.medium)).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity)
    }

    private var controls: some View {
        let scale = previewScale(floating: true)
        let speed = previewSpeed(scale: scale)
        let tier = SpeedScale.tier(speed, scale: scale)
        return HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(MeterPalette.speed(speed)).font(.system(.title2, design: .rounded, weight: .bold))
                    Text("tok/s").font(.callout).foregroundStyle(.secondary)
                    Text(profile.titles.label(tier, language, custom: profile.customTitles))
                        .font(.callout).foregroundStyle(.tint)
                }.monospacedDigit().lineLimit(1)
                ProgressView(value: playback.progress)
                    .progressViewStyle(.linear)
                    .controlSize(.small)
                    .accessibilityLabel(language.text("Preview progress", "预览进度"))
            }
            Button {
                if playback.playing { playback.stop() } else { playback.start() }
            } label: {
                Label(playback.playing ? language.text("Stop preview", "停止预览") : language.text("Preview effects", "预览特效"),
                      systemImage: playback.playing ? "stop.fill" : "play.fill")
                    .frame(minWidth: 120)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .accessibilityIdentifier("effects.preview")
        }.padding(.vertical, 5)
    }

    private var description: String {
        let l = language
        if reduceMotion {
            return l.text("Reduce Motion is on in macOS. Preview readings change without animation.",
                          "macOS 已开启「减弱动态效果」。预览会切换读数并保持静态表盘。")
        }
        switch options.effects {
        case .off: return l.text("Readings and dial positions update without animations.", "读数和仪表进度直接更新，关闭动画。")
        case .soft: return l.text("Gentle light trails, rolling digits and a pulse on completion.", "数字滚动，光尾柔和，响应完成时泛起一圈涟漪。")
        case .vivid: return l.text("Lightning arcs from rolling digits when speed changes quickly.", "速度快速变化时，闪电从滚动的数字跃向表盘边缘。")
        case .full: return l.text("More lightning branches, denser particles and brighter highlights.", "变速时闪电分叉更多，粒子更密，高光更亮。")
        }
    }
}
