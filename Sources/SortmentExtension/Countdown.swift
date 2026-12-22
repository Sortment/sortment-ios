import Foundation

/// A countdown push's timer, from `sortmentCountdown`.
package struct SortmentCountdown: Equatable {
    /// When the timer reaches zero.
    package let endsAt: Date
    /// Android removes the notification at the end; iOS can't, and shows that it ended.
    package let removeAtEnd: Bool
    /// The title once ended; nil keeps the push's.
    package let endedTitle: String?
    /// The text once ended; nil keeps the push's.
    package let endedBody: String?

    package init(endsAt: Date, removeAtEnd: Bool, endedTitle: String?, endedBody: String?) {
        self.endsAt = endsAt
        self.removeAtEnd = removeAtEnd
        self.endedTitle = endedTitle
        self.endedBody = endedBody
    }

    /// Whether the time is up at `now`.
    package func hasEnded(at now: Date) -> Bool { now >= endsAt }

    /**
     The line the Service Extension writes under the message, in the
     phone's language and time zone: "Ends in 2 hr, 15 min, at 20:00", or
     "Ends Dec 24 at 20:00" when it is more than a day away. Nil once ended.
     */
    package func endsLine(now: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String? {
        let left = endsAt.timeIntervalSince(now)
        guard left > 0 else { return nil }
        let time = DateFormatter()
        time.locale = locale
        time.timeZone = timeZone
        if left > 24 * 60 * 60 {
            time.setLocalizedDateFormatFromTemplate("MMMd jm")
            return "Ends \(time.string(from: endsAt))"
        }
        time.dateStyle = .none
        time.timeStyle = .short
        return "Ends in \(Self.duration(left, locale: locale)), at \(time.string(from: endsAt))"
    }

    /// What is left on the timer, as the content extension shows it: `1:02:05`, `12:05`.
    package static func timerText(_ left: TimeInterval) -> String {
        let seconds = max(0, Int(left.rounded(.up)))
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        let rest = seconds % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, rest)
            : String(format: "%02d:%02d", minutes, rest)
    }

    private static func duration(_ interval: TimeInterval, locale: Locale) -> String {
        let formatter = DateComponentsFormatter()
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        formatter.calendar = calendar
        formatter.unitsStyle = .short
        formatter.maximumUnitCount = 2
        formatter.allowedUnits = interval < 60 ? [.second] : [.hour, .minute]
        return formatter.string(from: interval) ?? ""
    }
}

extension SortmentPushContent {
    /**
     The countdown, from `sortmentCountdown`: a JSON object as a string
     (Firebase data values are strings) or an object, with `end` in seconds
     since 1970. Nil when the push has none, it can't be read, or the push
     is a carousel (the carousel wins).
     */
    package static func countdown(_ userInfo: [AnyHashable: Any]) -> SortmentCountdown? {
        // Sent at the top level only: Sortment doesn't copy it into `body`.
        let top = userInfo.reduce(into: [String: Any]()) { result, entry in
            if let key = entry.key as? String { result[key] = entry.value }
        }
        guard messageId(userInfo) != nil, carousel(userInfo) == nil else { return nil }
        let rawValue = top["sortmentCountdown"] ?? fields(userInfo)?["sortmentCountdown"]
        let raw: Any?
        if let text = rawValue as? String {
            raw = text.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) }
        } else {
            raw = rawValue
        }
        guard let object = raw as? [String: Any],
              let end = (object["end"] as? NSNumber)?.doubleValue, end > 0
        else { return nil }
        let remove = (object["remove"] as? Bool) ?? false
        return SortmentCountdown(
            endsAt: Date(timeIntervalSince1970: end),
            removeAtEnd: remove,
            endedTitle: remove ? nil : nonEmpty(object["title"]),
            endedBody: remove ? nil : nonEmpty(object["body"])
        )
    }

    private static func nonEmpty(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}
