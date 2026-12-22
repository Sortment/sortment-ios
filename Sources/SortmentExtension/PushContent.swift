import Foundation

/// One action button of a Sortment notification.
package struct SortmentPushButton: Equatable {
    /// Reported back as `actionId` when the button is tapped; also the notification action's identifier.
    package let id: String
    package let label: String
    /// Opened when the button is tapped; nil just opens the app.
    package let url: String?

    package init(id: String, label: String, url: String?) {
        self.id = id
        self.label = label
        self.url = url
    }
}

/**
 Reads what Sortment put in a notification's `userInfo`. Sortment sends its
 keys at the top level (and again under `body`, for expo-notifications);
 other libraries may put them under `data`.
 */
package enum SortmentPushContent {
    /// The prefix of the categories Sortment registers for a message's buttons.
    package static let categoryPrefix = "sortment."
    /**
     The category of Sortment notifications without buttons, when the app
     didn't give them one: no actions, but iOS reports their dismissal.
     */
    package static let dismissCategory = categoryPrefix + "dismiss"
    /// At most this many buttons are shown, as Sortment's editor allows.
    static let maxButtons = 3

    /// The dictionary holding Sortment's keys, or nil when Sortment didn't send the notification.
    package static func fields(_ userInfo: [AnyHashable: Any]) -> [String: Any]? {
        let top = stringKeyed(userInfo)
        let candidates = [top, top["data"] as? [String: Any], top["body"] as? [String: Any]]
        return candidates.compactMap { $0 }.first { nonEmpty($0["sortmentMessageId"]) != nil }
    }

    package static func messageId(_ userInfo: [AnyHashable: Any]) -> String? {
        fields(userInfo).flatMap { nonEmpty($0["sortmentMessageId"]) }
    }

    /**
     The buttons, from `sortmentButtons`: a JSON array as a string (Firebase
     data values are strings) or an array. Buttons without an id or a label
     are left out, as are repeated ids.
     */
    package static func buttons(_ userInfo: [AnyHashable: Any]) -> [SortmentPushButton] {
        guard let fields = fields(userInfo) else { return [] }
        let raw: Any?
        if let text = fields["sortmentButtons"] as? String {
            raw = text.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) }
        } else {
            raw = fields["sortmentButtons"]
        }
        var seen = Set<String>()
        let buttons = (raw as? [Any] ?? []).compactMap { item -> SortmentPushButton? in
            guard let entry = item as? [String: Any],
                  let id = nonEmpty(entry["id"]), let label = nonEmpty(entry["label"]),
                  seen.insert(id).inserted
            else { return nil }
            return SortmentPushButton(id: id, label: label, url: nonEmpty(entry["url"]))
        }
        return Array(buttons.prefix(maxButtons))
    }

    /**
     The image to attach: `imageUrl` from Sortment's own APNs payload,
     `fcm_options.image` when sent through Firebase, or `sortmentImageUrl`.
     Https only.
     */
    package static func imageUrl(_ userInfo: [AnyHashable: Any]) -> URL? {
        let top = stringKeyed(userInfo)
        let fcm = (top["fcm_options"] as? [String: Any])?["image"]
        let candidates = [top["imageUrl"], fcm, fields(userInfo)?["imageUrl"], fields(userInfo)?["sortmentImageUrl"]]
        for candidate in candidates {
            if let text = nonEmpty(candidate), let url = URL(string: text), url.scheme?.lowercased() == "https" { return url }
        }
        return nil
    }

    /// The category the message's buttons go under: the one Sortment set (`sortment.<message id>`), or one made from the message id.
    package static func category(_ userInfo: [AnyHashable: Any], current: String) -> String? {
        if current.hasPrefix(categoryPrefix) { return current }
        return messageId(userInfo).map { categoryPrefix + $0 }
    }

    /// How much a +1 badge adds: `sortmentBadgeIncrement`, text (`"1"`) or a number; nil when absent or not positive.
    package static func badgeIncrement(_ userInfo: [AnyHashable: Any]) -> Int? {
        guard let value = fields(userInfo)?["sortmentBadgeIncrement"] else { return nil }
        let amount: Int?
        if let text = nonEmpty(value) {
            amount = Int(text)
        } else if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            amount = number.intValue
        } else {
            amount = nil
        }
        return amount.flatMap { $0 > 0 ? $0 : nil }
    }

    /// Apple's `aps.badge`, the number the app icon is set to; nil when absent.
    package static func apsBadge(_ userInfo: [AnyHashable: Any]) -> Int? {
        guard let aps = stringKeyed(userInfo)["aps"] as? [String: Any],
              let number = aps["badge"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID()
        else { return nil }
        return max(0, number.intValue)
    }

    private static func stringKeyed(_ value: [AnyHashable: Any]) -> [String: Any] {
        var result: [String: Any] = [:]
        value.forEach { key, item in if let key = key as? String { result[key] = item } }
        return result
    }

    private static func nonEmpty(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}
