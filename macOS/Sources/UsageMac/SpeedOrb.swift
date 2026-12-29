import AppKit
import SwiftUI

enum MeterPalette {
    static let sky = Color(red: 0.35, green: 0.8, blue: 1)
    static let mint = Color(red: 0.28, green: 0.9, blue: 0.74)
    static let lilac = Color(red: 0.72, green: 0.61, blue: 1)

    static func source(_ id: String) -> Color {
        (id == "codex" ? MeterAgent.codex : .claude).ink(light: false)
    }

    static func name(_ id: String) -> String {
        switch id {
        case "codex": return "Codex"
        case "desktop": return "Claude Desktop"
        default: return "Claude Code"
        }
    }

    static func speed(_ rate: Double) -> String { SpeedScale.format(rate) }

    static func liveSpeed(_ rate: Double, estimated: Bool) -> String {
        (estimated && rate > 0 ? "≈" : "") + speed(rate)
    }
}

struct OrbSummary: Equatable {
    let output: Double
    let agents: Int

    init(sources: [String], data: JSONValue) {
        output = sources.reduce(0) { $0 + (data[$1]["output"].number ?? 0) }
        agents = sources.reduce(0) { $0 + Int(data[$1]["recentAgents"].number ?? 0) }
    }

    var tokens: String {
        MeterFormat.tokens(output).replacingOccurrences(of: #"[.]0+(?=[kMB]$)"#,
                                                      with: "", options: .regularExpression)
    }

    func text(_ language: Language) -> String {
        let today = language.text("Today ", "今日 ")
        let count = language.text(agents == 1 ? "1 agent" : "\(agents) agents", "\(agents) 个 agent")
        return "\(today)\(tokens) · \(count)"
    }
}

enum OrbLayout {
    static func candidate(speed: Double, scale: Double, held: SpeedScale.Tier?) -> SpeedScale.Tier {
        let next = SpeedScale.tier(speed, scale: scale)
        guard let held, next != .idle, next.rawValue < held.rawValue else { return next }
        return speed >= 0.90 * held.fraction * scale ? held : next
    }

    static func fitsAuxiliary(_ diameter: CGFloat, style: String) -> Bool {
        diameter >= minimumAuxiliaryDiameter(style)
    }

    static func minimumAuxiliaryDiameter(_ style: String) -> CGFloat {
        ["needle", "reactor", "vehicle", "pilot"].contains(style) ? 96 : 80
    }
    static func unitY(style: String, auxiliary: Bool) -> Double {
        if style == "vehicle" || style == "pilot" { return 0.185 }
        if style == "reactor" || style == "needle" { return 0.127 }
        return auxiliary ? 0.174 : 0.141
    }
}

struct SpeedOrb: View {
    let speed: Double
    let scale: Double
    let style: String
    var light = false
    var summary: OrbSummary?
    var hero = false
    var floating = false
    var effects: OrbEffects = .vivid
    var language: Language = .en
    var dots: [MeterAgent] = []
    var traffic = Transfer()
    var completion: TimeInterval?
    var record: TimeInterval?
    var information = OrbInformation()
    var auxiliary: OrbAuxiliary = .sources
    var costUnit = false
    var available = true
    var theme: OrbTitles = .vehicles
    var customTitles: [String] = []
    var estimated = false
    private var titleLabel: String { theme.label(tier, language, custom: customTitles) }
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var showingRecord = false
    @State private var sweepStart: TimeInterval?
    @State private var tierFlash: TimeInterval?
    @State private var heldTitle: SpeedScale.Tier?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var orbit = OrbitPhase()
    @State private var gauge = GaugeMotion()
    @State private var coasting = false
    @State private var strike = DigitLightning()

    private var heat: Double { MeterPalette.heat(speed, scale: scale) }
    private var color: Color {
        if heat == 0 { return Color(white: light ? 0.32 : 0.65) }
        return light ? MeterPalette.daySpectrum(heat, text: true) : MeterPalette.spectrum(heat)
    }
    private var ink: Color { light ? Color(red: 0.07, green: 0.079, blue: 0.103) : .white }
    private var shadow: Color { light ? .white : .black }
    private var animated: Bool { !reduceMotion && effects != .off && contrast != .increased }
    private var illustrated: Bool { style == "vehicle" || style == "pilot" }
    private var compact: Bool { style == "needle" || style == "reactor" }
    private var showInfo: Bool { available && (traffic.active || auxiliary == .performance) }
    private var valueLabel: String {
        guard available else { return "—" }
        return costUnit ? information.rateLabel : MeterPalette.liveSpeed(speed, estimated: estimated)
    }
    private var unit: String { costUnit ? "$/s" : "tok/s" }
    private var idleSweep: Bool { animated && available && floating && style == "led" && heat == 0 && !coasting }
    private var allowsLightning: Bool { floating && !hero && !reduceMotion && effects.hasLightning }
    private var moving: Bool { animated && (heat > 0 || coasting || showingRecord || sweepStart != nil) }
    private var proposed: SpeedScale.Tier {
        OrbLayout.candidate(speed: speed, scale: scale, held: heldTitle)
    }
    private var tier: SpeedScale.Tier {
        if floating && animated, let heldTitle { return heldTitle }
        return SpeedScale.tier(speed, scale: scale)
    }

    var body: some View {
        GeometryReader { box in
            let d = min(box.size.width, box.size.height)
            let extent = floating ? d * 1.4 : d
            ZStack {
                TimelineView(.animation(minimumInterval: effects == .soft ? 1 / 24 : 1 / 40, paused: !moving)) { timeline in
                    let t = timeline.date.timeIntervalSinceReferenceDate
                    OrbArtwork(heat: moving ? gauge.sample(at: t).value : heat, style: style,
                               effects: moving ? effects : .off, time: t, phase: orbit.phase(at: t),
                               pulseAge: t - (completion ?? 0), recordAge: t - (record ?? 0), floating: floating,
                               light: light, strike: strike,
                               sweepAge: t - (sweepStart ?? 0), tierAge: t - (tierFlash ?? 0),
                               sideReadout: showInfo && OrbLayout.fitsAuxiliary(d, style: style), celebrating: showingRecord)
                }
                .frame(width: extent, height: extent)
                .onChange(of: speed) { old, new in
                    guard allowsLightning else { return }
                    strike.update(from: old, to: new, scale: scale, effects: effects,
                                  now: Date.timeIntervalSinceReferenceDate)
                }
                .onChange(of: allowsLightning) {
                    if !allowsLightning { strike = DigitLightning() }
                }
                .onChange(of: heat, initial: true) { old, new in
                    let t = Date.timeIntervalSinceReferenceDate
                    orbit.setHeat(new, at: t)
                    gauge.set(new, at: t, animated: animated)
                    coasting = animated && old > 0 && new == 0
                }
                .onChange(of: tier) {
                    if animated && speed > 0 { tierFlash = Date.timeIntervalSinceReferenceDate }
                }
                .task(id: idleSweep) {
                    sweepStart = nil
                    guard idleSweep else { return }
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .seconds(5)) } catch { return }
                        sweepStart = Date.timeIntervalSinceReferenceDate
                        do { try await Task.sleep(for: .seconds(1)) } catch { return }
                        sweepStart = nil
                    }
                }
                .task(id: animated && floating && effects.hasLightning ? record : nil) {
                    showingRecord = false
                    guard let record, animated, floating, effects.hasLightning else { return }
                    let remaining = 1.8 - (Date.timeIntervalSinceReferenceDate - record)
                    guard remaining > 0 else { return }
                    showingRecord = true
                    do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
                    showingRecord = false
                }
                .task(id: coasting) {
                    guard coasting else { return }
                    do { try await Task.sleep(for: .milliseconds(810)) } catch { return }
                    coasting = false
                }
                if hero {
                    ZStack {
                        MeterVehicle(tier: tier, speed: speed, scale: scale, color: color, light: light,
                                     effects: animated ? effects : .off)
                            .id(tier)
                            .transition(.asymmetric(insertion: .offset(x: -d * 0.22).combined(with: .opacity),
                                                    removal: .offset(x: d * 0.26).combined(with: .opacity)))
                    }
                    .frame(width: d, height: d)
                    .animation(animated ? .easeInOut(duration: 0.28) : nil, value: tier)
                    .mask(RadialGradient(colors: [.white, .clear], center: .center,
                                         startRadius: d * 0.306, endRadius: d * 0.358))
                } else {
                    readout(d)
                }
                AgentActivityLights(sources: dots, diameter: d, light: light, animated: animated)
                    .padding(.horizontal, d * 0.025)
                    .frame(height: d * 0.064)
                    .background((light ? Color.white : Color.black).opacity(style == "reactor" && !dots.isEmpty ? 0.9 : 0), in: Capsule())
                    .offset(y: d * (style == "reactor" ? 0.362 : 0.374))
            }.frame(width: d, height: d)
        }
        .aspectRatio(1, contentMode: .fit)
        .task(id: floating && animated && available ? proposed : nil) {
            guard floating && animated && available else { heldTitle = nil; return }
            let candidate = proposed
            if let heldTitle, heldTitle != .idle, heldTitle != candidate {
                // Only the title waits for a sustained change. Digits and heat remain live.
                do { try await Task.sleep(for: .milliseconds(candidate == .idle ? 3000 : 800)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            heldTitle = candidate
        }
        .onChange(of: scale) { heldTitle = SpeedScale.tier(speed, scale: scale) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibleReading)
    }

    private var accessibleReading: String {
        guard available else { return language.text("Source unavailable", "来源不可用") }
        var labels = [valueLabel + " " + unit, summaryText ?? titleLabel] + dots.map(\.name)
        if estimated { labels.append(language.text("Includes estimated output", "含估算输出")) }
        if auxiliary == .performance {
            if let score = information.score { labels.append(language.text("Performance ", "性能 ") + String(Int(score.rounded()))) }
            labels.append(language.text("Thinking ", "思考 ") + MeterPalette.speed(information.thinking) + " tok/s")
        } else if traffic.active {
            labels.append(language.text("Download ", "下载 ") + TransferFormat.compact(traffic.down))
            labels.append(language.text("Upload ", "上传 ") + TransferFormat.compact(traffic.up))
        }
        return labels.joined(separator: " · ")
    }

    private var summaryText: String? {
        guard let summary else { return nil }
        if costUnit {
            let today = language.text("Today ", "今日 ")
            return today + (information.today ?? "—") + " · \(summary.agents)" + language.text(" agents", " 个 agent")
        }
        return summary.text(language)
    }

    @ViewBuilder private func upper(_ d: CGFloat) -> some View {
        if showingRecord {
            Label(language.text("NEW PEAK", "新峰值"), systemImage: "flag.checkered")
                .font(.system(size: max(7, d * 0.053), weight: .bold))
                .lineLimit(1).minimumScaleFactor(0.65)
                .foregroundStyle(.black).padding(.horizontal, d * 0.042).padding(.vertical, d * 0.015)
                .background(.yellow.gradient, in: Capsule())
                .transition(.scale(scale: 0.7).combined(with: .opacity))
        } else if showInfo, auxiliary == .performance, OrbLayout.fitsAuxiliary(d, style: style) {
            let score = information.score.map { Int($0.rounded()).formatted(.number.locale(Locale(identifier:"en_US"))) } ?? "—"
            let thinking = MeterPalette.speed(information.thinking)
            VStack(spacing: 0) {
                Text(language.text("PERF ", "性能 ") + score)
                    .font(.system(size: max(7, d * 0.061), weight: .semibold))
                Text(language.text("TH ", "思考 ") + thinking + " tok/s")
                    .font(.system(size: max(6, d * 0.048), weight: .medium))
                    .opacity(0.8)
            }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.64).foregroundStyle(ink)
        } else if showInfo, traffic.active, OrbLayout.fitsAuxiliary(d, style: style) {
            VStack(spacing: 0) {
                transfer(traffic.down, arrow: "↓", diameter: d)
                transfer(traffic.up, arrow: "↑", diameter: d)
            }.transition(.opacity)
        }
    }

    private func readout(_ d: CGFloat) -> some View {
        let elevated = (showInfo && OrbLayout.fitsAuxiliary(d, style: style)) || showingRecord
        let vehicle = illustrated
        let valueSize = compact ? 0.183 : vehicle ? 0.196 : 0.246
        let y = compact ? 0.009 : vehicle ? 0.043 : elevated ? 0.012 : -0.018
        let lean = animated && effects.hasLightning && heat > 0.67 ? -0.095 * heat : 0
        return ZStack {
            if style == "vehicle" && !showingRecord {
                let span = d * (elevated ? 0.32 : 0.45)
                MeterVehicle(tier: tier, speed: speed, scale: scale, color: color, light: light,
                             effects: animated ? effects : .off)
                    .id(tier).frame(width: span, height: span)
                    .offset(x: elevated ? -d * 0.17 : 0, y: -d * 0.192)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
            }
            upper(d)
                .frame(width: d * (vehicle ? 0.34 : compact ? 0.39 : 0.49))
                .offset(x: vehicle && !showingRecord ? d * 0.119 : 0)
                .padding(.vertical, 1)
                .background((light ? Color.white : Color.black).opacity(style == "liquid" && elevated && !showingRecord ? 0.57 : 0),
                            in: RoundedRectangle(cornerRadius: d * 0.056))
                .offset(y: -d * (compact ? 0.155 : vehicle ? 0.195 : 0.213))
                .shadow(color: shadow, radius: 1.4)
                .animation(animated ? .easeOut(duration: 0.2) : nil, value: tier)
            RollingLabel(text: valueLabel, value: costUnit ? information.spend ?? 0 : speed,
                         size: d * valueSize, color: ink.opacity(speed < 0.5 ? 0.68 : 1), animated: animated)
                .frame(width: d * (compact ? 0.52 : 0.67))
                .shadow(color: shadow.opacity(0.94), radius: d * 0.027, y: 1.2)
                .shadow(color: color.opacity(moving ? max(0, heat - 0.38) * (light ? 0.18 : 1) : 0), radius: d * 0.032)
                .transformEffect(CGAffineTransform(a: 1, b: 0, c: lean, d: 1,
                                                   tx: -lean * d * valueSize / 2, ty: 0))
                .offset(y: y * d)
            Text(unit)
                .font(.system(size: max(6.5, d * (compact ? 0.06 : 0.073)), weight: .medium))
                .tracking(d * 0.003).foregroundStyle(ink.opacity(light ? 0.65 : 0.7))
                .shadow(color: shadow, radius: 1.6)
                .contentTransition(.opacity)
                .offset(y: d * OrbLayout.unitY(style: style, auxiliary: elevated))
            title(d)
                .frame(width: d * (compact ? 0.47 : 0.55))
                .shadow(color: shadow, radius: 1.4)
                .offset(y: d * (compact ? 0.22 : vehicle ? 0.281 : summary != nil ? 0.278 : elevated ? 0.264 : 0.236))
        }
        .animation(animated ? .smooth(duration: 0.27) : nil, value: elevated)
        .animation(animated ? .easeOut(duration: 0.2) : nil, value: costUnit)
        .animation(animated ? .easeInOut(duration: 0.19) : nil, value: summary != nil)
    }

    @ViewBuilder private func title(_ d: CGFloat) -> some View {
        if let summary, let text = summaryText {
            let amount = costUnit ? information.today ?? "—" : summary.tokens
            Group {
                if d >= 110 && !compact {
                    Text(text).allowsTightening(true)
                } else {
                    HStack(spacing: 2) {
                        Text(amount)
                        Image(systemName: "cpu").imageScale(.small)
                        Text(String(summary.agents))
                    }
                }
            }
            .font(.system(size: max(6.5, d * 0.054), weight: .medium))
            .monospacedDigit().foregroundStyle(ink.opacity(0.86))
            .lineLimit(1).minimumScaleFactor(0.60)
            .transition(.opacity)
        } else {
            let label = available ? titleLabel.uppercased() : language.text("Unavailable", "暂无数据")
            RollingLabel(text: label, value: Double(tier.rawValue), size: max(7, d * (compact ? 0.057 : 0.067)),
                         weight: .semibold, color: style == "liquid" && heat > 0.18 ? ink : color,
                         digits: false, animated: animated)
                .transition(.opacity)
        }
    }

    private func transfer(_ rate: Double, arrow: String, diameter d: Double) -> some View {
        let size = max(5.8, d * (compact ? 0.044 : 0.05))
        return HStack(spacing: d * 0.01) {
            Text(arrow).font(.system(size: size, weight: .bold))
            RollingLabel(text: TransferFormat.compact(rate), value: rate, size: size, weight: .semibold,
                         color: ink, animated: animated, align: .trailing)
                .frame(width: max(20, d * (compact ? 0.255 : 0.29)))
        }
        .foregroundStyle(ink).opacity(rate >= 1 ? (light ? 0.78 : 0.88) : 0.54)
    }
}

enum TransferFormat {
    static func compact(_ rate: Double) -> String {
        if rate < 1000 { return "\(Int(max(0, rate))) B/s" }
        let amount = rate >= 1e9 ? rate / 1e9 : rate >= 1e6 ? rate / 1e6 : rate / 1e3
        return String(format: amount < 10 ? "%.2f" : amount < 100 ? "%.1f" : "%.0f", amount)
            + (rate >= 1e9 ? " GB/s" : rate >= 1e6 ? " MB/s" : " KB/s")
    }
}
