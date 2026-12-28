import Foundation

enum DashboardLaunch: String, CaseIterable {
    case remember, menuOnly, open

    func title(_ language: Language) -> String {
        switch self {
        case .remember: language.text("Remember last state", "记住上次状态")
        case .menuOnly: language.text("Menu bar only", "仅菜单栏")
        case .open: language.text("Open main window", "打开主窗口")
        }
    }
}

/// Installation defaults for the Mac app. Keep the existing UserDefaults keys
/// so upgrades can adopt preferences written before schema versions existed.
enum DefaultSettings {
    static let schemaVersion = 1
    static let language: Language = Locale.preferredLanguages.first?.hasPrefix("zh") == true ? .zh : .en
    static let days = 30
    static let interval = 15
    static let automatic = true
    static let automaticPriceSync = true
    static let automaticUpdates = true
    static let dashboardLaunch = DashboardLaunch.remember
    static let sources: Set<String> = ["codex", "claude", "radar"]
    static let meterKey = "localMeter.v1"
    static let neonKey = "neonCockpit.v1"

    static func prepare(_ defaults: UserDefaults) {
        let version = defaults.integer(forKey: "settingsSchemaVersion")
        guard version <= schemaVersion else { return }

        // Never seed "sources" before the collector has detected local clients.
        // An empty list, like a false switch, is an explicit preference.
        let initial: [String: Any] = [
            "language": language.rawValue, "days": days, "interval": interval, "automatic": automatic,
            "automaticPriceSync": automaticPriceSync, "updates.automatic": automaticUpdates,
            "dashboardLaunch": dashboardLaunch.rawValue, "dashboardWasOpen": false, "launchAtLogin": false,
            "sshHosts": [String](), "codexUsageScope": UsageScope.combined.id,
            "excludedLiveDevices": [String](), "sshHardwarePlatforms": [String: String](),
            "sshHardwareNames": [String: String](), "sshHardwareOrder": defaults.stringArray(forKey: "sshHosts") ?? [],
            "radar.v1.optionalFields": [String]()
        ]
        for (key, value) in initial where defaults.object(forKey: key) == nil {
            defaults.set(value, forKey: key)
        }

        // The option types own their field defaults and legacy migrations.
        // Leave unreadable blobs intact rather than replacing them at launch.
        func upgrade(_ key: String, encode: (Data?) throws -> Data) throws {
            let data = defaults.data(forKey: key)
            if defaults.object(forKey: key) != nil {
                guard version < schemaVersion, let data,
                      (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else { return }
            }
            defaults.set(try encode(data), forKey: key)
        }
        do {
            try upgrade(meterKey) { try MeterOptions.load($0).preferences() }
            try upgrade(neonKey) { try JSONEncoder().encode(NeonOptions.load($0)) }
            if version < schemaVersion { defaults.set(schemaVersion, forKey: "settingsSchemaVersion") }
        } catch {
            // Retry the migration on next launch without clearing existing preferences.
        }
    }
}

/// Fill missing fields from the current type. If a value changed type or an
/// enum case disappeared, discard only the field identified by JSONDecoder.
func decodePreferences<T: Codable>(_ type: T.Type, saved: [String: Any], template: [String: Any]) -> T? {
    var overrides = saved
    while true {
        let fields = template.merging(overrides) { _, saved in saved }
        do {
            let data = try JSONSerialization.data(withJSONObject: fields)
            return try JSONDecoder().decode(type, from: data)
        } catch let error as DecodingError {
            let context: DecodingError.Context
            switch error {
            case .typeMismatch(_, let detail), .valueNotFound(_, let detail),
                 .dataCorrupted(let detail), .keyNotFound(_, let detail):
                context = detail
            @unknown default: return nil
            }
            guard let key = context.codingPath.first?.stringValue,
                  overrides.removeValue(forKey: key) != nil else { return nil }
        } catch { return nil }
    }
}
