import Foundation

final class SettingsStore {
    static let shared = SettingsStore()

    private let defaults: UserDefaults
    private let refreshIntervalKey = "com.yuyu.neonbar.refreshIntervalMinutes"
    private let migratedKey = "com.yuyu.neonbar.migratedFromAgyBar"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func migrateFromLegacyAgyBarIfNeeded() {
        guard !defaults.bool(forKey: migratedKey) else { return }

        if defaults.object(forKey: refreshIntervalKey) == nil,
           let legacyDefaults = UserDefaults(suiteName: "com.yuyu.agybar"),
           legacyDefaults.object(forKey: "com.yuyu.agybar.refreshIntervalMinutes") != nil {
            let legacyRaw = legacyDefaults.integer(forKey: "com.yuyu.agybar.refreshIntervalMinutes")
            if let interval = RefreshInterval(rawValue: legacyRaw) {
                defaults.set(interval.rawValue, forKey: refreshIntervalKey)
                AppLogger.shared.info("Migrated refresh interval from legacy AgyBar: \(interval.displayTitle)")
            }
        }

        defaults.set(true, forKey: migratedKey)
    }

    var refreshInterval: RefreshInterval {
        get {
            if defaults.object(forKey: refreshIntervalKey) == nil {
                return .fifteenMinutes
            }
            let raw = defaults.integer(forKey: refreshIntervalKey)
            return RefreshInterval(rawValue: raw) ?? .fifteenMinutes
        }
        set {
            defaults.set(newValue.rawValue, forKey: refreshIntervalKey)
            AppLogger.shared.info("Updated refresh interval setting to: \(newValue.displayTitle)")
        }
    }
}
