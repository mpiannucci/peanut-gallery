import Foundation

/// When discarded photos are deleted without being asked.
struct RetentionPolicy: Equatable {
    static let daysKey = "retentionDays"
    static let startKey = "retentionStart"
    static let choices = [0, 7, 14, 30]

    /// Zero means never.
    var days: Int
    /// When this setting was chosen. Older discards count from here, so that switching it on
    /// never deletes anything immediately.
    var start: Date

    var isEnabled: Bool { days > 0 }

    static func current(_ defaults: UserDefaults = .standard) -> RetentionPolicy {
        // Without a start date nothing can be dated safely, so count from now.
        RetentionPolicy(days: defaults.integer(forKey: daysKey), start: defaults.object(forKey: startKey) as? Date ?? .now)
    }

    static func choose(days: Int, now: Date = .now, defaults: UserDefaults = .standard) {
        defaults.set(now, forKey: startKey)
        defaults.set(days, forKey: daysKey)
    }

    func deadline(for shot: Shot) -> Date? {
        guard isEnabled, shot.status == .discarded, !shot.isOnCard, let discardedAt = shot.discardedAt else { return nil }
        return max(discardedAt, start).addingTimeInterval(Double(days) * 86_400)
    }

    /// Whole days remaining, rounded up.
    func daysLeft(for shot: Shot, now: Date = .now) -> Int? {
        deadline(for: shot).map { max(0, Int(($0.timeIntervalSince(now) / 86_400).rounded(.up))) }
    }
}
