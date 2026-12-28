import SwiftUI

private enum PerformanceMetric: String, CaseIterable, Identifiable {
    case output, latency, thinking, pace, duration, success, cache
    var id: String { rawValue }

    func title(_ l: Language) -> String {
        switch self {
        case .output: return l.text("Throughput", "输出吞吐")
        case .latency: return l.text("First output P50", "首段延迟 P50")
        case .thinking: return l.text("Reasoning", "思考速度")
        case .pace: return l.text("Tool pace", "行动节奏")
        case .duration: return l.text("Tool time", "工具耗时")
        case .success: return l.text("Tool success", "工具成功率")
        case .cache: return l.text("Cache hits", "缓存命中")
        }
    }

    func detail(_ l: Language) -> String {
        switch self {
        case .output: return l.text("Output per second, including initial wait", "响应期间平均每秒生成的 token")
        case .latency: return l.text("Median wait for the first logged content", "从发出请求到首段内容出现的中位时间")
        case .thinking: return l.text("Recorded reasoning tokens per second", "有推理记录的响应中，每秒生成的推理 token")
        case .pace: return l.text("Completed calls per active minute", "每个活跃分钟内完成的工具调用")
        case .duration: return l.text("Geometric mean of call-to-result time", "从调用到返回结果的几何平均耗时")
        case .success: return l.text("Successful calls with known outcomes", "有明确结果的调用中，成功调用所占的比例")
        case .cache: return l.text("Share of input tokens read from cache", "输入 token 中从缓存读取的比例")
        }
    }

    func format(_ x: Double, _ l: Language) -> String {
        switch self {
        case .output, .thinking: return String(format: x < 10 ? "%.1f" : "%.0f", x) + " tok/s"
        case .pace: return String(format: "%.1f", x) + l.text(" /min", " 次/分")
        case .latency, .duration:
            return x < 1000 ? String(format: "%.0f", x) + l.text(" ms", " 毫秒")
                : String(format: "%.1f", x / 1000) + l.text(" s", " 秒")
        case .success, .cache: return String(format: "%.0f%%", x * 100)
        }
    }
}

struct PerformanceCard: View {
    let monitor: LocalMonitor
    let agentID: String
    var close: () -> Void
    private var l: Language { monitor.model.language }
    private var row: JSONValue {
        if agentID.hasPrefix("neon-") {
            return monitor.data["board"]["agents"].items.first { "neon-" + $0["id"].text == agentID } ?? .null
        }
        return monitor.data["agents"].items.first { $0["id"].text == agentID } ?? .null
    }
    private var performance: JSONValue { row["performance"] }
    private var n: Int { Int(performance["samples"].number ?? 0) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.horizontal, 14).padding(.vertical, 12)
            Divider().padding(.horizontal, 14)
            ScrollView {
                if performance == .null && agentID.hasPrefix("neon-") {
                    ProgressView().controlSize(.small).padding()
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        summary
                        group(l.text("Speed", "速度"), [.output, .latency, .thinking])
                        group(l.text("Efficiency", "效率"), [.pace, .duration, .success, .cache])
                        behavior
                        Divider()
                        footer
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
                }
            }.scrollBounceBehavior(.basedOnSize)
        }
        .monospacedDigit()
        .foregroundStyle(.white.opacity(0.96))
        .background { GlassBackdrop(radius: 16) }
        .environment(\.colorScheme, .dark)
        .environment(\.locale, l.locale)
        .onChange(of: row == .null) { if row == .null { close() } }
    }

    private var header: some View {
        let name = MeterPalette.name(row["source"].text)
        let label = AgentDisplayName(row, showProjects: monitor.options.showProjects,
                                     hardwareNames: monitor.model.hardwareNames)
        return HStack(alignment: .top, spacing: 8) {
            Circle().fill(MeterPalette.source(row["source"].text)).frame(width: 8, height: 8).padding(.top, 5)
            VStack(alignment: .leading, spacing: 3) {
                Text(label.title).font(.headline).lineLimit(label.subtitleHost.isEmpty ? 1 : 2)
                    .truncationMode(.middle).help(label.title)
                Text([row["model"].text, name, label.subtitleHost].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button(action: close) { Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(.secondary) }
                .buttonStyle(.plain).accessibilityLabel(l.text("Close details", "关闭详情"))
        }
    }

    private var summary: some View {
        let score = performance["score"].number
        let weakest = PerformanceMetric.allCases.compactMap { metric -> (PerformanceMetric, Double)? in
            guard let number = performance["metrics"][metric.rawValue]["score"].number else { return nil }
            return (metric, number)
        }.min { $0.1 < $1.1 }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(score.map(Self.points) ?? "—").font(.system(size: 34, weight: .bold, design: .rounded))
                    .lineLimit(1).minimumScaleFactor(0.62)
                Spacer()
                if let relative = row["relative"].number {
                    Text(l.text("vs today ", "比今日均速 ") + String(format: "%+.0f%%", (relative - 1) * 100))
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .padding(.horizontal, 8).padding(.vertical, 4).background(.white.opacity(0.10), in: Capsule())
                        .help(l.text("Recent output speed compared with today’s average for this model.",
                                     "最近输出速度与同一来源、同一模型的今日均速对比。"))
                }
            }
            PerformanceScale(score: score)
            if let score, let weakest {
                Text(String(format: "%.2f", score / 1000) + l.text("× reference · Lowest: ", " 倍参考水平 · 最低项 ") + weakest.0.title(l))
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text(l.text("Waiting for timed responses (\(n)/3)", "等待有效计时请求（\(n)/3）"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func group(_ name: String, _ metrics: [PerformanceMetric]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(name).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(metrics) { metric in
                let data = performance["metrics"][metric.rawValue]
                let score = data["score"].number
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(metric.title(l)).lineLimit(1).minimumScaleFactor(0.8)
                        Spacer(minLength: 0)
                        Text(data["value"].number.map { metric.format($0, l) } ?? "—")
                            .lineLimit(1).minimumScaleFactor(0.8)
                        PerformanceScale(score: score, compact: true).frame(width: 44)
                        Text(score.map(Self.points) ?? "—").lineLimit(1).minimumScaleFactor(0.7)
                            .frame(width: 43, alignment: .trailing)
                    }.font(.system(size: 12.5, weight: .semibold))
                    Text(metric.detail(l)).font(.caption2).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }.accessibilityElement(children: .combine)
            }
        }
    }

    private var behavior: some View {
        let calls = Int(performance["calls"].number ?? 0)
        let unique = Int(performance["distinct"].number ?? 0)
        let failed = Int(performance["failed"].number ?? 0)
        let fixed = Int(performance["fixed"].number ?? 0)
        let known = Int(performance["known"].number ?? 0)
        return VStack(alignment: .leading, spacing: 5) {
            Text(l.text("Tool activity", "行为")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            if calls > 0 {
                let percent = Int((Double(unique) * 100 / Double(calls)).rounded())
                Label(l.text("\(percent)% distinct · \(failed) failed · \(fixed) recovered",
                             "不同动作 \(percent)% · 失败 \(failed) · 重试成功 \(fixed)"), systemImage: "list.bullet")
                    .font(.callout.weight(.medium))
                Text(l.text("\(calls) completed calls · \(known) known outcomes", "已完成 \(calls) 次调用 · \(known) 次有明确结果"))
                    .font(.caption2).foregroundStyle(.secondary)
            } else {
                Text(l.text("No completed tool calls in this sample", "样本内暂无已完成的工具调用")).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(l.text("\(n) timed responses · last 30 minutes", "有效计时请求 \(n) 个 · 近 30 分钟"))
            if !row["effort"].text.isEmpty {
                Text(l.text("Reasoning effort  ", "推理强度  ") + row["effort"].text)
            }
            if let mode = AgentAcceleration(tier: row["tier"].text) {
                HStack(spacing: 4) {
                    Text(l.text("Acceleration", "加速档位"))
                    AccelerationSymbol(mode: mode)
                    Text(mode.detail).fontWeight(.medium)
                }
            } else if !row["tier"].text.isEmpty {
                Text(l.text("Service tier  ", "服务档位  ") + row["tier"].text)
            }
            let source = row["source"].text == "desktop" ? "claude" : row["source"].text
            let usage = monitor.processSample[source]
            if row["host"].text.isEmpty, monitor.options.agentNetworkEnabled, let down = usage["received"].number, let up = usage["sent"].number {
                Text(l.text("Source sampled", "来源采样流量") + "  ↓ \(MeterFormat.tokens(down))B  ↑ \(MeterFormat.tokens(up))B")
            }
            Text(l.text("1,000 is a reference, not an industry standard. The weighted score uses up to 20 timed responses. Missing metrics are excluded.",
                        "1,000 为参考水平，分数无上限。取最近至多 20 次有效响应加权计算，缺失项不计分。"))
                .font(.caption2).padding(.top, 4).fixedSize(horizontal: false, vertical: true)
        }.font(.caption).foregroundStyle(.secondary)
    }

    private static func points(_ score: Double) -> String {
        Int(score.rounded()).formatted(.number.locale(Locale(identifier: "en_US")))
    }
}

struct PerformanceScale: View {
    let score: Double?
    var compact = false
    static func fraction(_ score: Double) -> Double {
        min(1, max(0, (log2(max(score, 1) / 1000) + 2) / 4))
    }
    var body: some View {
        GeometryReader { box in
            let w = box.size.width
            let height: CGFloat = compact ? 8 : 6
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.12)).frame(height: height)
                if let score {
                    Capsule().fill(.linearGradient(colors: [compact ? .indigo.opacity(0.7) : .cyan, Color(red: 0.74, green: 0.8, blue: 1)],
                                                   startPoint: .leading, endPoint: .trailing))
                        .frame(width: w * Self.fraction(score), height: height)
                }
                ForEach(compact ? [1000] : [500, 1000, 2000], id: \.self) { tick in
                    Rectangle().fill(.white.opacity(tick == 1000 ? 0.54 : 0.28))
                        .frame(width: 1, height: height + (compact ? 0 : tick == 1000 ? 6 : 2))
                        .offset(x: w * Self.fraction(Double(tick)))
                }
            }.frame(width: w, height: 12)
            if !compact {
                ForEach([500, 1000, 2000, 4000], id: \.self) { tick in
                    Text(String(tick)).font(.caption2).foregroundStyle(.secondary)
                        .position(x: min(w - 13, w * Self.fraction(Double(tick))), y: 22)
                }
            }
        }.frame(height: compact ? 12 : 30).accessibilityHidden(true)
    }
}
