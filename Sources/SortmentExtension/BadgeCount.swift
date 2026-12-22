import Foundation

/**
 The app icon badge count Sortment keeps for +1 badges. iOS can't tell the
 extension the current badge, so the count is kept in the UserDefaults of an
 app group the app and its Notification Service Extension share, named by
 `SortmentAppGroup` in both targets' Info.plist.

 A notification with `sortmentBadgeIncrement` adds to the count and shows it;
 one with `aps.badge` sets the count to that number (iOS shows it itself);
 `Sortment.resetBadge()` sets it to 0.
 */
package final class SortmentBadgeCount {
    /// The Info.plist key naming the app group, in the app and in the extension.
    package static let appGroupInfoKey = "SortmentAppGroup"
    package static let countKey = "com.sortment.sdk.badgeCount"
    /// The extensions of notifications that arrive together run in one process.
    private static let lock = NSLock()

    private let defaults: UserDefaults

    package init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// The count in the app group named by `SortmentAppGroup` in the bundle's Info.plist; nil without one.
    package convenience init?(bundle: Bundle) {
        self.init(appGroup: bundle.object(forInfoDictionaryKey: Self.appGroupInfoKey) as? String)
    }

    package convenience init?(appGroup: String?) {
        guard let group = appGroup?.trimmingCharacters(in: .whitespaces), !group.isEmpty,
              let defaults = UserDefaults(suiteName: group)
        else { return nil }
        self.init(defaults: defaults)
    }

    package var count: Int {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        return max(0, defaults.integer(forKey: Self.countKey))
    }

    package func reset() {
        Self.lock.lock()
        defaults.set(0, forKey: Self.countKey)
        Self.lock.unlock()
    }

    /**
     Updates the count for a notification arriving and returns the badge it
     should show: the new count for a +1 badge, nil to leave the
     notification's badge as it came (a number badge, or none).
     */
    package func apply(_ userInfo: [AnyHashable: Any]) -> Int? {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        if let badge = SortmentPushContent.apsBadge(userInfo) {
            defaults.set(badge, forKey: Self.countKey)
            return nil
        }
        guard let increment = SortmentPushContent.badgeIncrement(userInfo) else { return nil }
        let (sum, overflow) = max(0, defaults.integer(forKey: Self.countKey)).addingReportingOverflow(increment)
        let next = overflow ? Int.max : sum
        defaults.set(next, forKey: Self.countKey)
        return next
    }
}
