import Foundation

/**
 Sortment notifications the Notification Service Extension saw, kept in the
 app group the extension and the app share until the app sends them as
 `push_received`. The extension runs in its own process and can't send
 events itself.
 */
package enum SortmentReceivedPushes {
    package static let key = "sortment.received_pushes"
    /// The oldest are dropped past this many, e.g. when the app isn't opened for a long time.
    static let maxKept = 100

    /// Keeps a Sortment notification as received at `date`. Other notifications are ignored.
    package static func record(_ userInfo: [AnyHashable: Any], at date: Date, in defaults: UserDefaults) {
        guard let fields = SortmentPushContent.fields(userInfo), let id = SortmentPushContent.messageId(userInfo) else { return }
        var entry = ["sortmentMessageId": id, "receivedAt": timestamp(date)]
        for key in ["campaignUuid", "journeyUuid"] {
            if let value = (fields[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                entry[key] = value
            }
        }
        var kept = defaults.array(forKey: key) as? [[String: String]] ?? []
        kept.append(entry)
        if kept.count > maxKept { kept.removeFirst(kept.count - maxKept) }
        defaults.set(kept, forKey: key)
    }

    /// The notifications kept so far, oldest first, and forgets them.
    package static func take(from defaults: UserDefaults) -> [[String: String]] {
        let kept = defaults.array(forKey: key) as? [[String: String]] ?? []
        if !kept.isEmpty { defaults.removeObject(forKey: key) }
        return kept
    }

    /// ISO-8601 in UTC with milliseconds, like the SDK's event timestamps.
    static func timestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"
        return formatter.string(from: date)
    }
}
