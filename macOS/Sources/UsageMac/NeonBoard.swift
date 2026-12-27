import SwiftUI

/// The dashboard, floating panel and Settings sample use the same renderer.
struct NeonBoard: View {
    let value: NeonReading
    let options: NeonOptions
    let language: Language
    let scale: Double
    let effects: OrbEffects
    let light: Bool
    var showCost = true
    var paused = false
    var monitor: LocalMonitor?
    var embedded = false
    var history: NeonBoardHistory?
    var scope: NeonScope?
    var allowExpansion: () -> Bool = { true }
    static let margin: CGFloat = 18
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var trace = NeonTrace()
    @State private var previewHistory = NeonBoardHistory()
    @State private var rows: [NeonAgent] = []
    @State private var expanded: String?
    @State private var burst = 0.0
    @State private var leader = 0.0
    @State private var record = 0.0
    @State private var passes: [String: NeonPass] = [:]
    @State private var inspector = MenuInspector()
    @State private var punch = false
    private enum Milestone { case leader, peak }
    @State private var milestone: Milestone?

    private var l: Language { language }
    private var size: NeonSize { options.size }
    private var side: CGFloat { size.side }
    private var small: Bool { size == .small }
    private var rankHeight: CGFloat { size.rankRowHeight(count: options.visibleRanks) }
    // A scrolling dock can keep the decorative layers mounted at rest.
    // Settings previews and accessibility preferences keep their static style.
    private var decoration: OrbEffects { reduceMotion || (paused && !embedded) || contrast == .increased ? .off : effects }
    private var motion: OrbEffects { paused ? .off : decoration }
    private var heat: Double { MeterPalette.heat(value.speed, scale: scale) }
    private var ink: NeonInk { NeonInk(light: light, contrast: contrast == .increased, heat: heat) }
    private var glow: Bool { effects != .off && !light && !ink.contrast }
    private var width: CGFloat { side - 2*size.padding }

    var body: some View {
        ZStack {
            NeonArtwork(ink: ink, effects: effects, active: value.active && decoration != .off,
                        burst: burst, leader: leader, record: record, margin: Self.margin, paused: paused)
            VStack(alignment: .leading, spacing: 0) {
                hero
                speedBar.frame(height: 7).padding(.top, 6)
                headings.frame(height: 21)
                rankingList.frame(height: size.bodyHeight, alignment: .top)
                footer.frame(height: 23, alignment: .bottom)
            }
            .foregroundStyle(ink.primary)
            .lineLimit(1).monospacedDigit()
            .frame(width: width, height: side - size.padding*2)
        }
        .frame(width: side + 2*Self.margin, height: side + 2*Self.margin)
        .environment(\.colorScheme, light ? .light : .dark)
        .onChange(of: value, initial: true) { old, next in update(old, next) }
        .onChange(of: motion) {
            if !motion.hasLightning { clearHighlights() }
        }
        .onDisappear { inspector.close() }
        .onChange(of: embedded) {
            inspector.close()
            expanded = nil
        }
        .onChange(of: options.performance) { inspector.close() }
        .task(id: passes.values.first?.start) {
            guard !passes.isEmpty else { return }
            do { try await Task.sleep(for: .milliseconds(1100)) } catch { return }
            withAnimation(.easeOut(duration: 0.15)) { passes.removeAll() }
        }
        .task(id: expanded) {
            guard expanded != nil else { return }
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
            expanded = nil
        }
        .task(id: burst) {
            guard burst > 0 else { return }
            do { try await Task.sleep(for: .milliseconds(130)) } catch { return }
            withAnimation(.easeOut(duration: 0.25)) { punch = false }
        }
        .task(id: max(leader,record)) {
            guard milestone != nil else { return }
            do { try await Task.sleep(for: .milliseconds(1800)) } catch { return }
            withAnimation(.easeOut(duration: 0.3)) { milestone = nil }
        }
    }

    private func clearHighlights() {
        passes = [:]
        punch = false
        milestone = nil
        burst = 0
        leader = 0
        record = 0
    }

    private func update(_ old: NeonReading, _ next: NeonReading) {
        let session = history ?? previewHistory
        session.update(next, scope: scope)
        trace = session.trace
        let nextRanking = session.ranking
        let sorted = session.rows
        let now = Date.timeIntervalSinceReferenceDate
        let moving = motion != .off
        let rearranged = rows.map(\.id) != sorted.map(\.id)
        let animate = moving && !rows.isEmpty && old.available && next.available
        let transition: Animation = rearranged ? .spring(response: 0.47, dampingFraction: 0.86) : .easeOut(duration: 0.25)
        withAnimation(animate ? transition : nil) {
            rows = sorted
            if let expanded, !sorted.contains(where: { $0.id == expanded && !$0.children.isEmpty }) {
                self.expanded = nil
            }
        }
        guard moving, old.available, next.active, old.tick != next.tick else { clearHighlights(); return }
        if !nextRanking.gains.isEmpty {
            passes = nextRanking.gains.mapValues { NeonPass(places: $0, start: now) }
        }
        if motion.hasLightning && now - burst > 0.55 && next.speed > old.speed * 1.08 + 20 {
            burst = now
            withAnimation(.easeOut(duration: 0.1)) { punch = true }
        }
        if motion.hasLightning && nextRanking.newLeader {
            leader = now
            milestone = .leader
        } else if motion.hasLightning && next.peak > old.peak && old.peak > 0 && now - max(record, leader) > 2 {
            record = now
            milestone = .peak
        }
    }

    private var contextLabel: String {
        if value.held { return l.text("· Sync delayed", "· 同步延迟") }
        if milestone == .leader { return l.text("New leader", "领跑易主") }
        if milestone == .peak { return l.text("New peak", "新峰值") }
        let tools = value.tools == 1 ? "1 tool" : "\(value.tools) tools"
        return l.text("· \(value.generating) gen · \(tools)", "· 生成中 \(value.generating) · 工具 \(value.tools)")
    }

    private var hero: some View {
        let number = value.available ? MeterPalette.speed(value.speed) : "—"
        let font = NSFont.monospacedDigitSystemFont(ofSize: size.digits, weight: .bold)
        let measured = ceil((number as NSString).size(withAttributes: [.font: font]).width) + 2
        let hasGauge = options.performance || options.thinking || (options.cost && showCost)
        let readoutWidth = width - (hasGauge ? gaugeWidth + 7 : 0)
        let room = readoutWidth - (small ? 42 : 47)
        let tier = SpeedScale.tier(value.speed, scale: scale)
        return HStack(spacing: 7) {
            VStack(alignment: .leading,spacing: small ? 5 : 8) {
                HStack(alignment: .bottom,spacing: 6) {
                    RollingLabel(text:number, value:value.speed, size:size.digits, weight:.bold, color:ink.primary,
                                 animated:motion != .off, align:.leading)
                        .frame(width: min(room, measured))
                        .overlay { PeakSheen(start: record, color: ink.gold) }
                        .shadow(color:glow ? ink.accent.opacity(0.85) : .clear, radius:4)
                        .shadow(color:glow ? ink.accent.opacity(0.55) : .clear, radius:6 + heat*8)
                        .shadow(color:glow && heat > 0.85 ? .pink.opacity(0.85) : .clear, radius:0.4,x:1.8)
                        .shadow(color:glow && heat > 0.85 ? .cyan.opacity(0.8) : .clear, radius:0.4,x:-1.8)
                        .scaleEffect(punch && motion.hasLightning ? 1.045 : 1, anchor:.center)
                        .animation(motion != .off ? .easeOut(duration:0.22) : nil, value:measured)
                    Text("tok/s").font(.system(size: small ? 10 : 11, weight:.bold,design:.monospaced))
                        .tracking(0.7).foregroundStyle(ink.accent).padding(.bottom,3)
                }
                .anchorPreference(key: NeonSpeedBounds.self, value: .bounds) { $0 }
                HStack(spacing: small ? 4 : 7) {
                    let title = tier.name(l)
                    Text(!value.available ? l.text("Waiting","等待数据") : title)
                        .font(.system(size:small ? 11 : 12,weight:.bold))
                        .foregroundStyle(ink.accent)
                        .contentTransition(.opacity)
                        .animation(motion == .off ? nil : .easeInOut(duration: 0.2), value: title)
                    Text(contextLabel)
                        .font(.system(size:small ? 9 : 10,weight:.semibold))
                        .foregroundStyle(value.held || milestone != nil ? ink.gold : ink.secondary)
                        .contentTransition(.opacity)
                        .animation(motion == .off ? nil : .easeOut(duration: 0.22), value: milestone)
                }.minimumScaleFactor(0.74).id(language)
            }
            .help(value.held ? l.text("Includes the last reading from a delayed SSH device", "含同步延迟设备的上次读数")
                  : (value.estimated ? l.text("Includes an in-flight estimate", "含正在生成的估算速度")
                                     : l.text("Measured output over three seconds", "近三秒实测输出速度")))
            .accessibilityElement(children:.ignore)
            .accessibilityLabel("\(number) tok/s · \(value.generating) " + l.text("generating", "生成中")
                                + (value.held ? l.text(" · Sync delayed", " · 同步延迟") : ""))
            Spacer(minLength: 0)
            if hasGauge { gauge }
        }
        .frame(height: size.heroHeight)
        .backgroundPreferenceValue(NeonSpeedBounds.self) { anchor in
            if let anchor, value.available {
                GeometryReader { proxy in
                    NeonVehicle(tier: tier, speed: value.speed, scale: scale, ink: ink, motion: decoration,
                                placement: NeonVehiclePlacement(area: proxy.size, readout: proxy[anchor]), paused: paused)
                }
                .frame(width: readoutWidth)
                .clipped()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var gaugeWidth: CGFloat { small ? 83 : size == .medium ? 99 : 112 }

    private var gauge: some View {
        VStack(alignment: .center, spacing: small ? 2 : 3) {
            if options.performance {
                let contributor = value.top
                let score = contributor?.score
                let digits = score.map { Int($0.rounded()).formatted(.number.locale(Locale(identifier:"en_US"))) } ?? "—"
                Text(l.text("PERF", "性能")).font(.system(size:8,weight:.bold)).tracking(1.6).foregroundStyle(ink.secondary)
                Text(digits).foregroundStyle(ink.score)
                    .contentTransition(.numericText(value:score ?? 0))
                    .shadow(color:glow ? ink.score.opacity(0.7) : .clear,radius:5)
                    .font(.system(size:small ? 20 : size == .medium ? 23 : 26, weight:.bold, design:.monospaced))
                    .minimumScaleFactor(0.72)
                    .modifier(ScoreHover(monitor: monitor, inspector: inspector, id: contributor?.scoreID))
                HStack(spacing:2) {
                    let lit = Int((PerformanceScale.fraction(score ?? 0)*12).rounded())
                    ForEach(0..<12,id:\.self) { i in
                        RoundedRectangle(cornerRadius:1).fill(i<lit ? ink.score : ink.track)
                    }
                }.frame(width:small ? 59 : 74,height:3).padding(.bottom,1)
            }
            if options.thinking {
                subline(l.text("Think", "思考"), value.available ? MeterPalette.speed(value.thinking) : "—","tok/s")
            }
            if options.cost && showCost {
                subline(l.text("Cost", "费用"), value.spend.map { $0 == 0 ? "$0" : $0 < 0.001 ? "<$0.001" : String(format:"$%.3f", $0) } ?? "—", "/s")
            }
        }
        .frame(width:gaugeWidth)
        .animation(motion != .off ? .easeOut(duration:0.24) : nil,value:value.score)
        .help(l.text("Highest agent score · measured reasoning and API equivalent over the last 3 s.",
                     "最高 Agent 性能分 · 近 3 秒已计时的思考速度与 API 等值费用。"))
    }

    private func subline(_ label: String, _ n: String, _ unit: String) -> some View {
        HStack(alignment:.firstTextBaseline,spacing:2) {
            Text(label).foregroundStyle(ink.secondary)
            Spacer(minLength:1)
            Text(n).font(.system(size:small ? 9 : 10.5,weight:.bold,design:.monospaced))
            Text(unit).foregroundStyle(ink.secondary)
        }
        .font(.system(size:small ? 7.5 : 8.5,weight:.semibold)).minimumScaleFactor(0.7)
    }

    private var speedBar: some View {
        NeonStrip(level: heat, peak: MeterPalette.heat(value.peak, scale: scale), ink: ink)
            .shadow(color: glow ? ink.accent.opacity(0.52) : .clear, radius: 4)
            .animation(motion == .off ? nil : .easeOut(duration: 0.42), value: heat)
            .accessibilityHidden(true)
    }

    private var headings: some View {
        HStack(spacing:6) {
            Text("#").frame(width:17)
            Text("AGENT").tracking(1)
            if rows.count > options.visibleRanks {
                HStack(spacing: 3) {
                    Image(systemName: "arrow.up.arrow.down")
                    Text("\(rows.count)")
                }
                .foregroundStyle(ink.secondary)
                .help(l.text("Scroll for more agents. Returns to the top after \(options.returnSeconds) s.",
                             "滚动查看其他 Agent，停止操作 \(options.returnSeconds) 秒后回到榜首。"))
            }
            Spacer()
            if options.performance { Text(l.text("PERF", "性能")).frame(width:38,alignment:.trailing) }
            Text("tok/s").frame(width:45,alignment:.trailing)
        }.padding(.horizontal,5).font(.system(size:9,weight:.semibold,design:.monospaced)).foregroundStyle(ink.dim)
    }

    private var rankingList: some View {
        let list = NeonList(rows: rows, expanded: expanded, capacity: options.visibleRanks)
        let compactTrace = size.bodyHeight - CGFloat(list.viewportRows) * rankHeight < 50
        return VStack(spacing: 0) {
            if rows.isEmpty {
                VStack(spacing:6) {
                    Image(systemName:"waveform").font(.system(size:17, weight:.light))
                    Text(value.available ? l.text("Waiting for agent activity", "等待 Agent 开始工作") : l.text("No live data", "暂无实时数据"))
                        .font(.callout)
                }.frame(maxWidth:.infinity,maxHeight:.infinity).foregroundStyle(ink.secondary)
                .frame(height: value.available ? 2 * size.rowHeight : size.bodyHeight)
            } else if embedded && rows.count <= list.viewportRows {
                // Leave wheel events to Overview when the ranking already fits.
                VStack(spacing: 0) { rankingRows(list) }
                    .frame(height: CGFloat(list.viewportRows) * rankHeight)
            } else {
                NeonRankScroll(animated: motion != .off, inspecting: !list.overflow.isEmpty,
                               returnSeconds: options.returnSeconds, inspector: inspector) {
                    rankingRows(list)
                }
                .frame(height: CGFloat(list.viewportRows) * rankHeight)
                .id(options.visibleRanks)
            }
            if value.available {
                trend.padding(.top, small || compactTrace ? 2 : 5).padding(.bottom, small || compactTrace ? 4 : 7)
            }
        }
    }

    private func rankingRows(_ list: NeonList) -> some View {
        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
            groupRow(row, rank: index + 1, overflow: list.overflow)
            if row.id == expanded {
                ForEach(list.children) { child in rowView(child, nil) }
            }
        }
    }

    private var trend: some View {
        VStack(spacing: 4) {
            HStack {
                Text(l.text("Live", "实时"))
                Spacer()
                Text("30 s · tok/s")
            }.font(.system(size: 9, weight: .medium, design: .monospaced)).foregroundStyle(ink.secondary)
            Canvas { c, size in
                let samples = trace.points
                guard let last = samples.last else { return }
                let maxRate = max(10, samples.map(\.y).max() ?? 0)
                let h = max(1, size.height - 6)
                func position(_ point: CGPoint) -> CGPoint {
                    CGPoint(x: 3 + (1 - (last.x - point.x) / NeonTrace.seconds) * (size.width - 6),
                            y: 3 + h * (1 - point.y / maxRate))
                }
                var path = Path()
                path.addLines(samples.map(position))
                let tip = position(last)
                var area = path
                area.addLine(to: CGPoint(x: tip.x, y: size.height))
                if let first = samples.first {
                    area.addLine(to: CGPoint(x: position(first).x, y: size.height))
                }
                area.closeSubpath()
                let colors = Gradient(colors: [ink.accent.opacity(0.23), ink.accent.opacity(0)])
                c.fill(area, with: .linearGradient(colors, startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                c.stroke(path, with: .color(ink.accent), style: StrokeStyle(lineWidth: 1.3, lineJoin: .round))
                c.fill(Path(ellipseIn: CGRect(x: tip.x - 2.5, y: tip.y - 2.5, width: 5, height: 5)), with: .color(ink.accent))
            }
        }.padding(.horizontal, 5).accessibilityHidden(true)
    }

    private func groupRow(_ row: NeonAgent, rank: Int, overflow: [NeonAgent]) -> some View {
        let showing = Binding<Bool>(
            get: { expanded == row.id && !overflow.isEmpty },
            set: { if !$0 && expanded == row.id { expanded = nil } }
        )
        return rowView(row, rank)
            .onTapGesture { toggle(row) }
            .accessibilityAction(named: Text(l.text("Toggle subagents", "展开或收起子任务"))) { toggle(row) }
            .popover(isPresented: showing, arrowEdge: .trailing) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(row.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(l.text("\(overflow.count) subagents", "\(overflow.count) 个子任务")).foregroundStyle(ink.secondary)
                    }.font(.headline)
                    Divider()
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(overflow) { child in
                                NeonRow(row: child, rank: nil, share: row.speed > 0 ? child.speed / row.speed : 0,
                                        ink: ink, effects: motion, showPerformance: options.performance,
                                        compact: false, leader: false, expanded: false, pass: nil, language: l)
                                    .frame(height: 37)
                            }
                        }
                    }.frame(height: CGFloat(min(8, overflow.count)) * 37)
                }
                .frame(width: 310).padding(14)
                .foregroundStyle(ink.primary).background(.regularMaterial)
                .environment(\.colorScheme, light ? .light : .dark)
            }
    }

    private func toggle(_ row: NeonAgent) {
        guard allowExpansion(), !row.children.isEmpty else { return }
        inspector.close()
        withAnimation(motion != .off ? .easeOut(duration: 0.22) : nil) {
            expanded = expanded == row.id ? nil : row.id
        }
    }

    private func rowView(_ row: NeonAgent, _ rank: Int?) -> some View {
        NeonRow(row: row, rank: rank, share: value.speed > 0 ? min(1,row.speed/value.speed) : 0,
                ink: ink, effects: motion, showPerformance: options.performance, compact: rankHeight < 33,
                leader: rank == 1 && row.speed > 0, expanded: expanded == row.id, pass: passes[row.id], language:l)
            .zIndex(passes[row.id] == nil ? 0 : 1)
            .modifier(ScoreHover(monitor: monitor, inspector: inspector,
                                 id: options.performance && row.score != nil ? row.scoreID : nil))
            .frame(height: rankHeight)
            .transition(motion == .off ? .identity : .opacity.combined(with:.offset(y:8)))
    }

    private var footer: some View {
        HStack(spacing: 4) {
            Text(l.text("Today","今日")).foregroundStyle(ink.secondary)
            Text(value.available ? MeterFormat.tokens(value.output) : "—").fontWeight(.bold)
            if showCost, options.cost, let amount = value.cost {
                Spacer(minLength:2)
                Text(CostSummary.dollars(amount, compact: true, partial: value.partial, abbreviateAt: 100_000, wholeDollars: true))
            }
            Spacer(minLength:2)
            Text(l.text("Peak","峰值")).foregroundStyle(ink.secondary)
            Text(value.peak > 0 ? MeterPalette.speed(value.peak) : "—").fontWeight(.bold).foregroundStyle(ink.gold)
            Text("tok/s").foregroundStyle(ink.secondary)
        }
        .overlay(alignment: .top) { Rectangle().fill(ink.track).frame(height: 0.7).offset(y: -6) }
        .font(.system(size:small ? 9 : 10.5,weight:.medium, design:.monospaced)).minimumScaleFactor(0.76)
    }
}

/// Interpolate a single level instead of fading 24 independent lights.
private struct NeonStrip: View, Animatable {
    var level: Double
    let peak: Double
    let ink: NeonInk

    var animatableData: Double {
        get { level }
        set { level = newValue }
    }

    var body: some View {
        Canvas { c, size in
            let step = (size.width + 2) / 24
            let stop = min(23, max(0, Int(ceil(peak * 24)) - 1))
            for i in 0..<24 {
                let rect = CGRect(x: CGFloat(i) * step, y: 0, width: step - 2, height: size.height)
                let segment = Path(roundedRect: rect, cornerRadius: 1.5)
                c.fill(segment, with: .color(ink.track))
                let fraction = min(1, max(0, level * 24 - Double(i)))
                if fraction > 0 {
                    c.fill(segment, with: .color(ink.ramp(Double(i) / 23).opacity(fraction)))
                }
                if peak > 0 && i == stop {
                    let marker = fraction > 0 ? rect.insetBy(dx: (rect.width - 2.5) / 2, dy: 0) : rect
                    c.fill(Path(roundedRect: marker, cornerRadius: 1.25), with: .color(ink.gold))
                }
            }
        }
    }
}

/// Only the hovered contributor asks for the full performance breakdown.
private struct ScoreHover: ViewModifier {
    let monitor: LocalMonitor?
    let inspector: MenuInspector
    let id: String?
    @State private var anchor = AnchorView()
    @State private var hovered = false

    func body(content: Content) -> some View {
        content.background(RowAnchor(view: anchor))
            .onHover { inside in
                hovered = inside
                hover(inside, id)
            }
            .onChange(of: id) { old, new in
                guard hovered else { return }
                hover(false, old)
                hover(true, new)
            }
            .onDisappear { if hovered { hover(false, id) } }
    }

    private func hover(_ inside: Bool, _ key: String?) {
        guard let monitor, !monitor.model.demo, let key else { return }
        inspector.hover(inside, id: "neon-" + key, at: anchor, monitor: monitor)
    }
}

private struct PeakSheen: View {
    let start: TimeInterval
    let color: Color
    @State private var visible = false

    var body: some View {
        Color.clear.overlay {
            if visible {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { t in
                    let p = min(1, max(0, (t.date.timeIntervalSinceReferenceDate - start) / 0.65))
                    GeometryReader { g in
                        LinearGradient(colors: [.clear, color.opacity(0.42), .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 28).rotationEffect(.degrees(18))
                            .offset(x: (g.size.width + 42) * p - 34)
                    }.clipped()
                }
            }
        }.allowsHitTesting(false)
        .task(id: start) {
            visible = start > 0
            guard visible else { return }
            do { try await Task.sleep(for: .milliseconds(680)) } catch { return }
            visible = false
        }
    }
}
