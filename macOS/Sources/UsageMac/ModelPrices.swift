import SwiftUI

enum PriceMode: String, CaseIterable, Identifiable {
    case standard, fast, ultrafast
    var id: String { rawValue }
    func title(_ l: Language) -> String {
        switch self {
        case .standard: l.text("Standard", "标准")
        case .fast: "Fast"
        case .ultrafast: "Ultrafast"
        }
    }
}

struct ModelPrice: Identifiable {
    let model: String
    let provider: String
    let aliases: [String]
    let free: Bool
    let offPeak: Bool
    let above: Int
    let prices: JSONValue
    let until: String
    var id: String { "\(model)-\(above)" }

    func matches(_ query: String) -> Bool {
        query.isEmpty || model.localizedCaseInsensitiveContains(query)
            || provider.localizedCaseInsensitiveContains(query)
            || aliases.contains { $0.localizedCaseInsensitiveContains(query) }
    }

    private static func usesOffPeak(_ plan: JSONValue, utc: String, weekday: Int) -> Bool {
        guard plan["prices"]["input"].number != nil else { return false }
        let dates = plan["offPeakDates"].items
        if dates.contains(where: { $0.text == String(utc.prefix(10)) }) { return true }
        let days = plan["peakWeekdays"].items
        if !days.isEmpty && !days.contains(where: { $0.number == Double(weekday) }) { return true }
        let minute = String(utc.dropFirst(11).prefix(5))
        return !plan["peakUtc"].items.contains {
            let range = $0.text.split(separator: "-").map(String.init)
            return range.count == 2 && range[0] <= minute && minute < range[1]
        }
    }

    static func rows(_ data: JSONValue, mode: PriceMode, now: Date) -> [ModelPrice] {
        let utc = String(now.ISO8601Format().prefix(16)) + "Z"
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = .gmt
        let weekday = (calendar.component(.weekday, from: now) + 5) % 7 + 1
        var rows: [Self] = []
        for entry in data["models"].items {
            let free = mode == .standard && entry["free"].flag == true
            let plan = mode == .standard ? entry : entry[mode.rawValue]
            let period = plan["periods"].items.first {
                let start = $0["from"].text, end = $0["to"].text
                return (start.isEmpty || start <= utc) && (end.isEmpty || utc < end)
            } ?? plan
            let offPeak = usesOffPeak(period["offPeak"], utc: utc, weekday: weekday)
            let rates = offPeak ? period["offPeak"] : period
            guard free || rates["prices"]["input"].number != nil else { continue }
            let aliases = entry["aliases"].items.map(\.text)
            for row in [rates["prices"]] + rates["tiers"].items {
                rows.append(Self(model: entry["id"].text, provider: entry["provider"].text,
                                 aliases: aliases, free: free, offPeak: offPeak,
                                 above: Int(row["above"].number ?? 0), prices: row, until: period["to"].text))
            }
        }
        return rows.sorted { ($0.provider != "openai" ? 1 : 0) < ($1.provider != "openai" ? 1 : 0) }
    }

    func rate(_ field: String) -> String {
        if free { return "0" }
        guard let n = prices[field].number else { return "—" }
        return n.formatted(.number.locale(Locale(identifier: "en_US")).precision(.fractionLength(0...6)))
    }
}

@MainActor @Observable
final class PriceBook {
    let model: DashboardModel
    private let defaults: UserDefaults
    private(set) var catalog: JSONValue {
        didSet { reportModelIDs = Self.canonicalIDs(catalog) }
    }
    // Permit canonical IDs only. Aliases and raw routing labels stay local.
    private(set) var reportModelIDs: Set<String> = []
    private static func canonicalIDs(_ catalog: JSONValue) -> Set<String> {
        Set(catalog["models"].items.map { $0["id"].text })
    }
    private(set) var loading = false
    private(set) var unavailable = false
    @ObservationIgnored private var worker: Task<Void, Never>?
    var automatic: Bool {
        didSet {
            guard !model.demo else { return }
            defaults.set(automatic, forKey: "automaticPriceSync")
            if automatic { Task { await load(refresh: true) } }
        }
    }

    init(model: DashboardModel, defaults: UserDefaults) {
        self.model = model
        self.defaults = defaults
        automatic = defaults.object(forKey: "automaticPriceSync") as? Bool ?? DefaultSettings.automaticPriceSync
        var url = Bundle.main.url(forResource: "model-prices", withExtension: "json")
        #if !USAGE_PACKAGED_RELEASE
        if url == nil {
            url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("backend/model-prices.json")
        }
        #endif
        if let url, let data = try? Data(contentsOf: url), let value = try? JSONDecoder().decode(JSONValue.self, from: data) {
            catalog = value
        } else {
            catalog = .null
        }
        reportModelIDs = Self.canonicalIDs(catalog)
    }

    func start() {
        guard !model.demo, worker == nil else { return }
        // Check once after launch, then sleep until the persisted daily deadline.
        // An offline helper or disabled sync never starts a network request.
        worker = Task { [weak self] in
            var wait = 60.0
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(wait)) } catch { return }
                guard let self else { return }
                if automatic && model.connected { await load(refresh: true) }
                let attempted = catalog["attempted"].number ?? 0
                let remaining = attempted + 86400 - Date.now.timeIntervalSince1970
                wait = remaining > 0 ? min(86400, remaining) : 300
            }
        }
    }

    func stop() {
        worker?.cancel()
        worker = nil
    }

    func load(refresh: Bool = false, force: Bool = false) async {
        guard !model.demo, !loading, !refresh || automatic || force else { return }
        loading = true
        defer { loading = false }
        do {
            let response = try await model.priceTable(refresh: refresh, force: force)
            guard !Task.isCancelled, !response["models"].items.isEmpty else { return }
            catalog = response
            unavailable = false
        } catch {
            if !Task.isCancelled { unavailable = true }
        }
    }
}

struct PriceSettings: View {
    @Bindable var book: PriceBook
    @State private var mode: PriceMode = .standard
    @State private var search = ""
    private var l: Language { book.model.language }

    var body: some View {
        // A grouped Form disables the nested Table's own scroll view on macOS.
        // Keep the page scrollable on short screens and the table independent.
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                updates
                prices
            }
            .frame(maxWidth: 704)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color(nsColor: .windowBackgroundColor))
        .task { await book.load() }
    }

    private var updates: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 9) {
                Toggle(isOn: $book.automatic) {
                    Text(l.text("Check for new prices daily", "每天检查模型价格更新"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch)
                .disabled(book.model.demo)
                Divider()
                HStack {
                    let catalog = book.catalog
                    let version = Int(catalog["version"].number ?? 0)
                    Link("Agent Speed", destination: URL(string: "https://github.com/zoefix/agent-speed/blob/main/spec/assets/prices-schema-2.json")!)
                    Text("v\(version) · \(catalog["updated"].text)").foregroundStyle(.secondary)
                    Spacer()
                    if book.loading { ProgressView().controlSize(.small) }
                    Button(l.text("Check now", "立即检查")) { Task { await book.load(force: true) } }
                        .disabled(book.model.demo || book.loading || !book.model.connected)
                }
                Divider()
                HStack {
                    if book.model.demo {
                        Text(l.text("Demo uses bundled prices. No network requests.", "演示模式使用内置价格，不联网。"))
                    } else if book.unavailable || book.catalog["failed"].flag == true {
                        Label(l.text("Check failed. Retaining the last valid prices.", "检查失败，继续使用上次有效价格。"),
                              systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    } else {
                        Text(book.catalog["bundled"].flag == false ? l.text("Cached snapshot", "已缓存价格") : l.text("Bundled prices", "内置价格"))
                    }
                    Spacer()
                    if let checked = book.catalog["checked"].number, checked > 0 {
                        Text(l.text("Checked ", "上次检查 ") + Date(timeIntervalSince1970: checked)
                            .formatted(.dateTime.month().day().hour().minute().locale(l.locale)))
                    }
                }.font(.callout).foregroundStyle(.secondary)
            }.padding(4)
        } label: {
            Text(l.text("Price updates", "价格更新")).font(.headline)
        }
    }

    private var prices: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 16) {
                    Picker(l.text("Service tier", "加速档位"), selection: $mode) {
                        ForEach(PriceMode.allCases) { Text($0.title(l)).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: .infinity, alignment: .leading)
                    TextField(l.text("Filter models", "搜索模型"), text: $search,
                              prompt: Text(l.text("Model or provider", "搜索模型或厂商")))
                        .labelsHidden().textFieldStyle(.roundedBorder).frame(width: 196)
                }
                Divider()
                TimelineView(.periodic(from: .now, by: 60)) { timeline in
                    table(now: timeline.date)
                }
                Divider()
                Text(l.text("Only models priced for the selected tier appear. Thresholds use input tokens including cache. A dash means the model has no separate rate for that category.",
                            "只列出该档位已定价的模型。长上下文按含缓存的输入量判断。「—」表示该项未单列价格。"))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(4)
        } label: {
            Text(l.text("API equivalent · USD per million tokens", "API 等值 · 美元 / 百万 token")).font(.headline)
        }
    }

    private func table(now: Date) -> some View {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let rows = ModelPrice.rows(book.catalog, mode: mode, now: now).filter { $0.matches(query) }
        let count = Set(rows.map(\.model)).count
        return VStack(spacing: 8) {
            HStack {
                Text(l.text("\(count) models", "\(count) 个模型")).fontWeight(.medium)
                Spacer()
                Text(l.text("Prices depend on the input length", "按请求输入长度匹配单价"))
            }.font(.caption).foregroundStyle(.secondary)
            // Start a fresh native table at the top for each tier. A model can
            // have different thresholds and row heights in the other tiers.
            priceTable(rows).id(mode)
        }
    }

    private func priceTable(_ rows: [ModelPrice]) -> some View {
        Table(rows) {
            TableColumn(l.text("Model", "模型")) { row in
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.model).lineLimit(1).truncationMode(.middle)
                        .help(([row.provider, row.model] + row.aliases).joined(separator: " · "))
                    if row.free || row.offPeak {
                        Text(row.free ? l.text("Free", "免费") : l.text("Off-peak", "低峰价"))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    if row.above > 0 {
                        Text("> " + row.above.formatted() + " tokens").font(.caption2).foregroundStyle(.secondary)
                    }
                    if !row.until.isEmpty {
                        Text(l.text("Until ", "截至 ") + row.until.replacingOccurrences(of: "T", with: " ")
                            .replacingOccurrences(of: "Z", with: " UTC"))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }.width(min: 152, ideal: 205)
            TableColumn(l.text("Input", "输入")) { Text($0.rate("input")) }.width(min: 50, ideal: 68)
            TableColumn(l.text("Read", "缓存读")) { Text($0.rate("cachedInput")) }.width(min: 50, ideal: 70)
            TableColumn(l.text("Write", "缓存写")) { Text($0.rate("cacheWrite")) }.width(min: 50, ideal: 70)
            TableColumn(l.text("Write 1h", "写入 1h")) { Text($0.rate("cacheWrite1h")) }.width(min: 55, ideal: 80)
            TableColumn(l.text("Output", "输出")) { Text($0.rate("output")) }.width(min: 50, ideal: 70)
        }
        .tableStyle(.bordered(alternatesRowBackgrounds: true))
        .monospacedDigit()
        .frame(height: min(260, max(104, 32 + CGFloat(rows.count) * 46)))
        .overlay {
            if rows.isEmpty { Text(l.text("No matching prices", "未找到匹配的价格")).foregroundStyle(.secondary) }
        }
    }
}
