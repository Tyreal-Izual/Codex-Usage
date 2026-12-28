import Foundation

/// Window countdowns and live spend change constantly. Only send a new
/// quota section on a meaningful change, once a minute, or on leaving.
struct ReportQuotaCadence {
    private var previous: [[JSONValue]]?
    private var lastSent: Date?

    private func signature(_ entries: [JSONValue]) -> [[JSONValue]] {
        entries.map { [$0["account"], $0["window"], $0["usedPercent"],
                       $0["estimate"]["confidence"], .bool($0["resetsInMs"] == .null)] }
    }

    func due(_ entries: [JSONValue], now: Date, leaving: Bool) -> [JSONValue]? {
        if entries.isEmpty && previous == nil { return nil }
        if let lastSent, !leaving, (0..<60).contains(now.timeIntervalSince(lastSent)),
           previous == signature(entries) { return nil }
        return entries
    }

    mutating func sent(_ entries: [JSONValue], now: Date) {
        previous = signature(entries)
        lastSent = now
    }
}

/// Local and public selections are independent. Only their field definitions are shared.
enum PreviewField: String, CaseIterable, Identifiable {
    case sources, models, harness, acceleration, effort, performance, cost, quotas
    var id: String { rawValue }
    var needsModels: Bool { [.harness, .acceleration, .effort, .performance].contains(self) }

    static func select(_ field: Self, enabled: Bool, in fields: inout Set<Self>) {
        if enabled {
            fields.insert(field)
            if field.needsModels { fields.insert(.models) }
        } else {
            fields.remove(field)
            if field == .models { fields = fields.filter { !$0.needsModels } }
        }
    }

    static func names(_ fields: Set<Self>, _ language: Language) -> String {
        allCases.filter(fields.contains).map { $0.title(language) }.joined(separator: language.text(", ", "、"))
    }

    func title(_ l: Language) -> String {
        switch self {
        case .sources: l.text("Sources and live rates", "来源与实时速度")
        case .models: l.text("Models and generating agents", "模型与生成中数量")
        case .harness: l.text("Requests by model and client", "模型与客户端请求数")
        case .acceleration: l.text("Speed modes", "加速模式")
        case .effort: l.text("Reasoning effort", "推理强度")
        case .performance: l.text("Performance and timing", "性能分与计时统计")
        case .cost: l.text("API-equivalent costs", "API 等值费用")
        case .quotas: l.text("Subscription windows", "订阅额度")
        }
    }
}

/// Project collector data through an allowlist before either signer sees it.
/// Public callers also intersect explicit consent with the current service document.
struct PreviewDetails {
    private(set) var sections: [String: JSONValue] = [:]
    private static let clients: Set<String> = ["codex", "claudeCode", "claudeDesktop"]
    private static let plans: Set<String> = ["free", "plus", "pro", "promax", "team", "business", "enterprise",
                                             "edu", "max", "max5x", "max20x", "prolite", "go"]
    private static let efforts: Set<String> = ["minimal", "low", "medium", "high", "xhigh", "max", "ultra",
                                               "persistent", "none", "unknown"]
    private static let modes: Set<String> = ["standard", "fast", "ultrafast", "unknown"]

    static func sample(_ fields: Set<PreviewField>, tags: [String: String]) throws -> Self {
        guard !fields.isEmpty else { return Self() }
        var url = Bundle.main.url(forResource: "report-preview", withExtension: "json")
        #if !USAGE_PACKAGED_RELEASE
        if url == nil {
            url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Resources/report-preview.json")
        }
        #endif
        guard let url else { throw PreviewError.invalid }
        let raw = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: url))
        let quotas = raw["quotas"].items.map { item -> JSONValue in
            var row = item.object
            row["account"] = .string(tags[item["source"].text] ?? "")
            return .object(row)
        }
        return try Self(raw, fields: fields, catalog: ["gpt-6.1-sol","claude-opus-5"], quotas: quotas)
    }

    init() {}

    init(_ raw: JSONValue, fields: Set<PreviewField>, catalog: Set<String>, quotas: [JSONValue]?) throws {
        guard !fields.isEmpty else { return }
        if fields.contains(.sources) {
            sections["sources"] = .array(raw["sources"].items.map {
                var item = $0.object
                if !fields.contains(.cost) { item.removeValue(forKey: "cost") }
                return .object(item)
            })
        }
        if fields.contains(.models) {
            let models = raw["models"].items
            let ids = models.map { $0["id"].text }
            guard models.count <= 16, !ids.contains(""), Set(ids).count == ids.count else {
                throw PreviewError.invalid
            }
            sections["models"] = .array(models.map { model in
                var item = model.object
                if !fields.contains(.cost) { item.removeValue(forKey: "deltaMicroUsd") }
                if !fields.contains(.harness) { item.removeValue(forKey: "harnessRequests") }
                if !fields.contains(.performance) {
                    item.removeValue(forKey: "perfScore")
                    item.removeValue(forKey: "perfStats")
                }
                if fields.contains(.effort) || fields.contains(.acceleration) {
                    item["modeUsage"] = .array(model["modeUsage"].items.filter { value in
                        switch value["kind"].text {
                        case "effort": fields.contains(.effort)
                        case "serviceTier": fields.contains(.acceleration)
                        default: false
                        }
                    })
                } else { item.removeValue(forKey: "modeUsage") }
                return .object(item)
            })
            if fields.contains(.performance) { sections["perfScore"] = raw["perfScore"] }
        }
        if fields.contains(.cost) { sections["cost"] = raw["cost"] }
        if fields.contains(.quotas), let quotas {
            guard quotas.count <= 16 else { throw PreviewError.invalid }
            sections["quotas"] = .array(quotas.map {
                var row = $0.object
                if !fields.contains(.models) { row["mix"] = .array([]) }
                return .object(row)
            })
        }
        try Self.check(.object(sections), key: "root", catalog: catalog)
    }

    // Permit only protocol fields and categorical strings. This second boundary
    // rejects unexpected data even if a future collector adds new properties.
    private static let allowed: [String: Set<String>] = [
        "root": ["models","sources","cost","perfScore","quotas"],
        "sources": ["source","agents","live","delta","cost"],
        "agents": ["active","tools","generating"],
        "live": ["outputTokS","totalTokS","estimatedShare"],
        "delta": ["requests","input","output","measuredOutput","measuredMs","cachedInput","cacheWriteInput","reasoning"],
        "cost": ["liveMicroUsdPerSecond","peakMicroUsdPerSecond","knownShare","deltaMicroUsd","unpricedRequests","priceVersion"],
        "models": ["id","sources","generating","requests","output","measuredOutput","measuredMs",
                   "modeUsage","harnessRequests","perfScore","perfStats","deltaMicroUsd"],
        "harnessRequests": ["source","requests"],
        "modeUsage": ["source","kind","mode","evidence","requests","output","measuredOutput","measuredMs"],
        "perfScore": ["form","score","thinkingTokS"],
        "perfStats": ["source","n","outputSum","durationMsSum","latencyBins","reasonN","reasonOutput",
                      "reasonDurationMsSum","cacheN","cacheInput","cacheCached","toolN","toolLnSum","toolFailed","activeMs"],
        "quotas": ["account","source","sources","plan","tier","window","usedPercent","percentAgeMs","resetsInMs",
                   "livePercent","liveEstimated","usedMicroUsd","observedUsedMicroUsd","unpricedRequests","estimate","mix","priceVersion"],
        "window": ["kind","name","minutes"],
        "estimate": ["capMicroUsd","lowMicroUsd","highMicroUsd","confidence","coverage","accountUsedMicroUsd","windows"],
        "mix": ["model","share"]
    ]

    private static func check(_ value: JSONValue, key: String, catalog: Set<String>) throws {
        switch value {
        case .object(let obj):
            guard let keys = allowed[key], Set(obj.keys).isSubset(of: keys) else { throw PreviewError.unexpectedFields }
            for (name, v) in obj { try check(v, key: name, catalog: catalog) }
        case .array(let values):
            if key == "modeUsage" && values.count > 64 { throw PreviewError.invalid }
            for v in values { try check(v, key: key, catalog: catalog) }
        case .string(let s):
            let safe: Bool = switch key {
            case "id", "model": ["local","unknown","other"].contains(s) || (catalog.contains(s) &&
                s.wholeMatch(of: #/[a-z0-9][a-z0-9._:-]{0,63}/#) != nil)
            case "source","sources": clients.contains(s)
            case "mode": efforts.contains(s) || modes.contains(s)
            case "kind": ["serviceTier","effort","fiveHour","sevenDay"].contains(s)
            case "evidence": ["recorded","selected","unknown"].contains(s)
            case "form": ["live","resting","none"].contains(s)
            case "plan","tier": plans.contains(s)
            case "confidence": ["low","medium","high","none"].contains(s)
            case "account": s.wholeMatch(of: #/[a-f0-9]{16}/#) != nil
            default: false
            }
            if !safe { throw PreviewError.unexpectedFields }
        case .integer(let n): guard (0...9_007_199_254_740_991).contains(n) else { throw PreviewError.invalid }
        case .number(let n): guard n.isFinite && n >= 0 else { throw PreviewError.invalid }
        case .bool, .null: break
        }
    }

    @MainActor static func quota(_ window: QuotaWindow, entry: JSONValue, tags: [String: String], now: Date) -> JSONValue? {
        guard !window.stale, let observed = window.observed, let reset = window.reset,
              reset > now, observed <= now, now.timeIntervalSince(observed) < 600,
              let used = entry["cost"].number, entry["multipleAccounts"].flag != true,
              let version = entry["priceVersion"].number else { return nil }
        let codex = window.source == "codex"
        let source = codex ? "codex" : "claudeCode"
        guard let tag = tags[source] else { return nil }
        func micro(_ amount: Double?) -> JSONValue {
            guard let amount, amount.isFinite, amount >= 0, amount <= 9_007_199_254 else { return .null }
            return .integer(Int((amount * 1_000_000).rounded()))
        }
        let plan = window.plan.lowercased()
        let observedCost = entry["observedCost"].number
        let cap = entry["cap"].number
        let extrapolate = (cap ?? 0) > 0 && observedCost != nil && entry["unknown"].number == 0 &&
            entry["incomplete"].flag != true
        let extrapolated = extrapolate ? max(0, used - (observedCost ?? used)) * 100 / (cap ?? 1) : 0
        return .object([
            "source": .string(source), "account": .string(tag),
            "sources": .array(codex ? [.string("codex")] : [.string("claudeCode"),.string("claudeDesktop")]),
            "plan": plans.contains(plan) ? .string(plan) : .null, "tier": .null,
            "window": .object(["name": .null, "kind": .string(window.seconds == 18_000 ? "fiveHour" : "sevenDay"),
                               "minutes": .integer(window.seconds / 60)]),
            "usedPercent": .number(window.used), "livePercent": .number(min(1000,window.used + extrapolated)),
            "liveEstimated": .bool(extrapolated > 0),
            "percentAgeMs": .integer(Int(now.timeIntervalSince(observed) * 1000)),
            "resetsInMs": .integer(Int(reset.timeIntervalSince(now) * 1000)),
            "usedMicroUsd": micro(used), "observedUsedMicroUsd": micro(observedCost),
            "unpricedRequests": entry["unknown"], "priceVersion": .integer(Int(version)),
            "estimate": .object(["confidence": .string(entry["confidence"].text.isEmpty ? "none" : entry["confidence"].text),
                "coverage": entry["coverage"], "windows": entry["periods"], "capMicroUsd": micro(cap),
                "lowMicroUsd": micro(entry["low"].number), "highMicroUsd": micro(entry["high"].number),
                "accountUsedMicroUsd": micro(entry["account"].number)]),
            "mix": .array(entry["mix"].items)
        ])
    }
}
