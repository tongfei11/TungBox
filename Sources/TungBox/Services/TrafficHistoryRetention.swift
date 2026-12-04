import Foundation

enum TrafficHistoryRetention {
    static let historyKey = "tungbox_traffic_history"
    static let versionKey = "tungbox_traffic_history_version"
    static let currentVersion = 1

    /// Legacy totals contain no recoverable destination breakdown. Reset once
    /// so totals and classified bytes start accumulating from the same point.
    static func load(defaults: UserDefaults = .standard, now: Date = Date(), calendar: Calendar = .current) -> [String: [String: Int]] {
        if defaults.integer(forKey: versionKey) < currentVersion {
            defaults.removeObject(forKey: historyKey)
            defaults.set(currentVersion, forKey: versionKey)
            return [:]
        }
        let history = defaults.dictionary(forKey: historyKey) as? [String: [String: Int]] ?? [:]
        let result = retained(history, now: now, calendar: calendar)
        if result != history {
            defaults.set(result, forKey: historyKey)
        }
        return result
    }

    static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return String(
            format: "%04d-%02d-%02d",
            components.year ?? 0,
            components.month ?? 0,
            components.day ?? 0
        )
    }

    /// The dashboard exposes today plus the preceding 29 calendar days.
    static func retained(_ history: [String: [String: Int]], now: Date = Date(), calendar: Calendar = .current) -> [String: [String: Int]] {
        guard let oldest = calendar.date(byAdding: .day, value: -29, to: calendar.startOfDay(for: now)) else { return [:] }
        let firstKey = dayKey(for: oldest, calendar: calendar)
        let lastKey = dayKey(for: now, calendar: calendar)
        return history.filter { $0.key >= firstKey && $0.key <= lastKey }
    }
}
