import Foundation
import UserNotifications

/// Like Spotify's monthly recap: on the 1st, the first time Pulse opens it shows last month's Wrapped by itself
/// (once, only if you listened that month). Opened first on a later day, it doesn't pop up: it's in Stats.
/// A notification on the 1st at 10:00 says it's ready.
/// Opened from Stats, Wrapped works as always.
@MainActor enum MonthlyWrapped {
    private static let seenKey = "monthlyWrappedSeen"
    private static let askedKey = "monthlyWrappedAsked"
    private static let notificationID = "monthlyWrapped"

    /// The month to show now, if any. Call when the app comes to the front.
    static func due(_ stats: ListenStats) -> WrapPeriod? {
        let d = UserDefaults.standard
        let now = ListenStats.monthKey(.now)
        let last = d.string(forKey: seenKey)
        d.set(now, forKey: seenKey)
        schedule(stats)
        // First launch with this feature: nothing to catch up on.
        guard let last, last != now, Calendar.current.component(.day, from: .now) == 1,
              let prev = Calendar.current.date(byAdding: .month, value: -1, to: .now) else { return nil }
        let c = Calendar.current.dateComponents([.year, .month], from: prev)
        guard let y = c.year, let m = c.month, (stats.months[ListenStats.monthKey(prev)]?.seconds ?? 0) >= 60 else { return nil }
        return .month(y, m)
    }

    /// First launch of this version: iOS asks once whether Pulse may send notifications (Settings → Notifications →
    /// Pulse changes it later). Local notifications need no push setup, so this works for a sideloaded app.
    static func askOnce(_ stats: ListenStats) {
        let d = UserDefaults.standard
        guard !d.bool(forKey: askedKey) else { return }
        d.set(true, forKey: askedKey)
        Task {
            let ok = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
            if ok { schedule(stats) }
        }
    }

    /// One notification for the next 1st at 10:00, naming the month that's ending. Redone on every launch, so it
    /// always has the right month and is skipped for a month without music.
    static func schedule(_ stats: ListenStats) {
        let hasMusic = (stats.months[ListenStats.monthKey(.now)]?.seconds ?? 0) >= 60
        let month = Date.now.formatted(.dateTime.month(.wide))
        Task {
            let center = UNUserNotificationCenter.current()
            let s = await center.notificationSettings()
            guard s.authorizationStatus == .authorized || s.authorizationStatus == .provisional else { return }
            center.removePendingNotificationRequests(withIdentifiers: [notificationID])
            guard hasMusic, let next = Calendar.current.date(byAdding: .month, value: 1, to: .now) else { return }
            var when = Calendar.current.dateComponents([.year, .month], from: next)
            when.day = 1
            when.hour = 10
            let content = UNMutableNotificationContent()
            content.title = "Your \(month) Wrapped is ready"
            content.body = "Your top songs, artists and habits from \(month)."
            content.sound = .default
            let request = UNNotificationRequest(identifier: notificationID, content: content,
                                               trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false))
            try? await center.add(request)
        }
    }
}
