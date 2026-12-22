import Foundation

/// One card of a Sortment carousel push.
package struct SortmentCarouselCard: Equatable {
    /// Reported back as `cardId` when the card is tapped.
    package let id: String
    package let title: String
    package let body: String?
    /// Https only.
    package let imageUrl: URL
    /// Opened when the card is tapped; nil opens the push's own link.
    package let url: String?

    package init(id: String, title: String, body: String?, imageUrl: URL, url: String?) {
        self.id = id
        self.title = title
        self.body = body
        self.imageUrl = imageUrl
        self.url = url
    }

    /// The identifier of the card's image among the notification's attachments.
    package var attachmentId: String { "sortment-card-\(id)" }
}

/// A carousel push's cards, from `sortmentCarousel`.
package struct SortmentCarousel: Equatable {
    /// Android turns the cards by itself; iOS always swipes.
    package let autoPlay: Bool
    package let cards: [SortmentCarouselCard]
}

extension SortmentPushContent {
    /**
     The category Sortment sets on a push its Notification Content Extension
     draws: a carousel or a countdown. The app's content extension
     names it in its Info.plist under `UNNotificationExtensionCategory`.
     */
    package static let contentCategory = "sortment.content"
    /// A carousel has 2 to 10 cards, as Sortment's editor allows.
    static let minCards = 2
    static let maxCards = 10

    /**
     The carousel, from `sortmentCarousel`: a JSON object as a string
     (Firebase data values are strings) or an object. Cards without an id,
     a title or an https image are left out, as are repeated ids. Nil when
     fewer than two cards are left, or the push has none.
     */
    package static func carousel(_ userInfo: [AnyHashable: Any]) -> SortmentCarousel? {
        // The cards travel at the top level only: Sortment doesn't copy them into `body`.
        let top = userInfo.reduce(into: [String: Any]()) { result, entry in
            if let key = entry.key as? String { result[key] = entry.value }
        }
        guard messageId(userInfo) != nil else { return nil }
        let rawValue = top["sortmentCarousel"] ?? fields(userInfo)?["sortmentCarousel"]
        let raw: Any?
        if let text = rawValue as? String {
            raw = text.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) }
        } else {
            raw = rawValue
        }
        guard let object = raw as? [String: Any] else { return nil }
        var seen = Set<String>()
        let cards = (object["cards"] as? [Any] ?? []).compactMap { item -> SortmentCarouselCard? in
            guard let entry = item as? [String: Any],
                  let id = trimmed(entry["id"]), let title = trimmed(entry["title"]),
                  let image = trimmed(entry["image"]).flatMap(URL.init(string:)), image.scheme?.lowercased() == "https",
                  seen.insert(id).inserted
            else { return nil }
            return SortmentCarouselCard(id: id, title: title, body: trimmed(entry["body"]), imageUrl: image, url: trimmed(entry["url"]))
        }
        guard cards.count >= minCards else { return nil }
        return SortmentCarousel(autoPlay: object["autoPlay"] as? Bool ?? false, cards: Array(cards.prefix(maxCards)))
    }

    private static func trimmed(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}

/**
 The card a person tapped in the Notification Content Extension, handed to
 the app. The extension can only open the app (as a tap on the notification),
 not tell it which card, so it leaves the card in the App Group's defaults
 under the message id, and the app takes it from there when it handles the
 tap. Without an App Group (`SortmentAppGroup` in both Info.plists) the tap
 opens the push's own link and counts as a plain open.
 */
package struct SortmentCardSelection {
    /// The Info.plist key naming the App Group the app and its extensions share.
    package static let appGroupKey = "SortmentAppGroup"
    private static let prefix = "sortment.carousel.selected."

    private let defaults: UserDefaults?

    package init(defaults: UserDefaults?) {
        self.defaults = defaults
    }

    /// The App Group's defaults named in `bundle`'s Info.plist, if any.
    package init(bundle: Bundle) {
        let group = (bundle.object(forInfoDictionaryKey: Self.appGroupKey) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.init(defaults: group.flatMap { $0.isEmpty ? nil : UserDefaults(suiteName: $0) })
    }

    /// Whether a selection can be handed over at all.
    package var isAvailable: Bool { defaults != nil }

    package func record(cardId: String, messageId: String) {
        defaults?.set(cardId, forKey: Self.prefix + messageId)
    }

    /// The card tapped in the message, once: it is removed as it is read.
    package func take(messageId: String) -> String? {
        guard let defaults = defaults else { return nil }
        let key = Self.prefix + messageId
        let card = defaults.string(forKey: key)
        defaults.removeObject(forKey: key)
        return card
    }
}
