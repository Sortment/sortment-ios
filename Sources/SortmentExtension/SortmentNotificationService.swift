import Foundation
import UserNotifications

/**
 Shows Sortment notifications' images and action buttons, downloads a
 carousel's card images for the Notification Content Extension
 (`SortmentNotificationViewController`), and writes how long a countdown
 has left into the message ("Ends in 2 hr, 15 min, at 20:00"). Make it the
 principal class of the app's Notification Service Extension, or subclass it:

 ```swift
 import SortmentExtension

 class NotificationService: SortmentNotificationService {}
 ```

 For a Sortment notification it attaches the image, registers the
 message's buttons and sets a +1 badge (see `appGroup`), then delivers it.
 If the image can't be downloaded in time the text is delivered alone. Its
 category reports the notification being swiped away, so
 `Sortment.handleNotificationResponse` can record `push_dismissed`.

 To record `push_received` and count +1 badges, give the extension and the
 app the same App Group and set its id as `SortmentAppGroup` (a string) in
 both Info.plists, or override `appGroup`.

 The app sends what the extension saw the next time it starts or comes
 to the foreground. Other notifications are delivered as
 they came; override `didReceive` to handle them, and call `super` for the
 rest.
 */
open class SortmentNotificationService: UNNotificationServiceExtension {
    /// How long the image may take to download, in seconds. iOS gives the extension about 30 in all.
    open var imageTimeout: TimeInterval { 20 }

    /**
     The App Group shared with the app: `SortmentAppGroup` in the
     extension's Info.plist. Received notifications wait there for the app to
     send them, and the count for +1 badges is kept there. Nil records none,
     and a +1 badge then leaves the app icon's badge as it is.
     */
    open var appGroup: String? { Bundle.main.object(forInfoDictionaryKey: SortmentBadgeCount.appGroupInfoKey) as? String }

    private let lock = NSLock()
    private var contentHandler: ((UNNotificationContent) -> Void)?
    private var content: UNMutableNotificationContent?
    private var downloads: [URLSessionDownloadTask] = []

    override open func didReceive(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        let userInfo = request.content.userInfo
        guard SortmentPushContent.messageId(userInfo) != nil,
              let content = request.content.mutableCopy() as? UNMutableNotificationContent
        else {
            contentHandler(request.content)
            return
        }
        lock.lock()
        self.contentHandler = contentHandler
        self.content = content
        lock.unlock()

        let suiteName = appGroup
        if let badge = SortmentBadgeCount(appGroup: suiteName)?.apply(userInfo) {
            content.badge = NSNumber(value: badge)
        }
        if let suite = suiteName, let defaults = UserDefaults(suiteName: suite) {
            SortmentReceivedPushes.record(userInfo, at: Date(), in: defaults)
        }

        let group = DispatchGroup()
        let buttons = SortmentPushContent.buttons(userInfo)
        if let carousel = SortmentPushContent.carousel(userInfo) {
            // The content extension draws the cards and shows the buttons
            // itself. Its category also reports the dismissal.
            content.categoryIdentifier = SortmentPushContent.contentCategory
            group.enter()
            Self.register(category: SortmentPushContent.contentCategory, buttons: []) { group.leave() }
            group.enter()
            attachCards(carousel.cards, to: content) { group.leave() }
        } else if let countdown = SortmentPushContent.countdown(userInfo) {
            // The banner can't tick: it gets the time left, the content extension the live timer.
            Self.write(countdown, into: content, now: Date())
            content.categoryIdentifier = SortmentPushContent.contentCategory
            group.enter()
            Self.register(category: SortmentPushContent.contentCategory, buttons: []) { group.leave() }
            if let imageUrl = SortmentPushContent.imageUrl(userInfo) {
                group.enter()
                attachImage(imageUrl, to: content) { group.leave() }
            }
        } else {
            if !buttons.isEmpty, let category = SortmentPushContent.category(userInfo, current: content.categoryIdentifier) {
                content.categoryIdentifier = category
                group.enter()
                Self.register(category: category, buttons: buttons) { group.leave() }
            } else if buttons.isEmpty, content.categoryIdentifier.isEmpty {
                // Only so iOS reports the dismissal; a category the app set is kept.
                content.categoryIdentifier = SortmentPushContent.dismissCategory
                group.enter()
                Self.register(category: SortmentPushContent.dismissCategory, buttons: []) { group.leave() }
            }
            if let imageUrl = SortmentPushContent.imageUrl(userInfo) {
                group.enter()
                attachImage(imageUrl, to: content) { group.leave() }
            }
        }
        group.notify(queue: .global()) { [weak self] in self?.deliver() }
    }

    /**
     The countdown's time left on a line under the message, in the phone's
     language and time zone. A push that arrives after the end (Sortment
     doesn't send one, and Apple drops one still waiting then) shows the
     ended title and text instead.
     */
    static func write(_ countdown: SortmentCountdown, into content: UNMutableNotificationContent, now: Date) {
        if let line = countdown.endsLine(now: now) {
            content.body = content.body.isEmpty ? line : "\(content.body)\n\(line)"
            return
        }
        if let title = countdown.endedTitle { content.title = title }
        if let body = countdown.endedBody { content.body = body }
    }

    /// iOS is about to stop the extension: deliver what is ready.
    override open func serviceExtensionTimeWillExpire() {
        lock.lock()
        let tasks = downloads
        lock.unlock()
        tasks.forEach { $0.cancel() }
        deliver()
    }

    /// Delivers the notification once.
    private func deliver() {
        lock.lock()
        let handler = contentHandler
        let ready = content
        contentHandler = nil
        lock.unlock()
        if let handler = handler, let ready = ready { handler(ready) }
    }

    private func attachImage(_ url: URL, to content: UNMutableNotificationContent, done: @escaping () -> Void) {
        download(url, identifier: "sortment-image") { [weak self] attachment in
            defer { done() }
            guard let self = self, let attachment = attachment else { return }
            self.lock.lock()
            content.attachments = [attachment]
            self.lock.unlock()
        }
    }

    /**
     Downloads every card's image at once and attaches them in the cards'
     order, so the first card's is the notification's thumbnail and the
     content extension finds each card's by `attachmentId`. A card whose
     image fails is left without one; the content extension downloads it
     again when it shows.
     */
    private func attachCards(_ cards: [SortmentCarouselCard], to content: UNMutableNotificationContent, done: @escaping () -> Void) {
        let group = DispatchGroup()
        var found = [String: UNNotificationAttachment]()
        let foundLock = NSLock()
        cards.forEach { card in
            group.enter()
            download(card.imageUrl, identifier: card.attachmentId) { attachment in
                if let attachment = attachment {
                    foundLock.lock()
                    found[card.id] = attachment
                    foundLock.unlock()
                }
                group.leave()
            }
        }
        group.notify(queue: .global()) { [weak self] in
            defer { done() }
            guard let self = self else { return }
            foundLock.lock()
            let ordered = cards.compactMap { found[$0.id] }
            foundLock.unlock()
            self.lock.lock()
            content.attachments = ordered
            self.lock.unlock()
        }
    }

    private func download(_ url: URL, identifier: String, done: @escaping (UNNotificationAttachment?) -> Void) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = imageTimeout
        config.timeoutIntervalForResource = imageTimeout
        let session = URLSession(configuration: config)
        let task = session.downloadTask(with: url) { file, response, _ in
            defer { session.finishTasksAndInvalidate() }
            guard let file = file,
                  let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode)
            else {
                done(nil)
                return
            }
            done(Self.attachment(file: file, mimeType: http.mimeType, url: url, identifier: identifier))
        }
        lock.lock()
        downloads.append(task)
        lock.unlock()
        task.resume()
    }

    /// The downloaded image as an attachment, or nil if it isn't one iOS can show.
    private static func attachment(file: URL, mimeType: String?, url: URL, identifier: String) -> UNNotificationAttachment? {
        guard let ext = imageExtension(mimeType: mimeType, url: url) else { return nil }
        let target = FileManager.default.temporaryDirectory
            .appendingPathComponent("sortment-\(UUID().uuidString)")
            .appendingPathExtension(ext)
        do {
            try FileManager.default.moveItem(at: file, to: target)
            return try UNNotificationAttachment(identifier: identifier, url: target, options: nil)
        } catch {
            return nil
        }
    }

    /// iOS reads an attachment's type from its file extension.
    static func imageExtension(mimeType: String?, url: URL) -> String? {
        switch mimeType?.lowercased() {
        case "image/jpeg", "image/jpg": return "jpg"
        case "image/png": return "png"
        case "image/gif": return "gif"
        case "image/heic": return "heic"
        default:
            let ext = url.pathExtension.lowercased()
            return ["jpg", "jpeg", "png", "gif", "heic"].contains(ext) ? ext : nil
        }
    }

    /**
     Adds the message's category to the app's, keeping the app's own and
     the Sortment ones of notifications still on screen. Each message has
     its own category, so old ones would otherwise pile up.
     */
    private static func register(category: String, buttons: [SortmentPushButton], done: @escaping () -> Void) {
        let center = UNUserNotificationCenter.current()
        let actions = buttons.map { UNNotificationAction(identifier: $0.id, title: $0.label, options: [.foreground]) }
        // `customDismissAction`: iOS tells the app when the notification is swiped away.
        let added = UNNotificationCategory(identifier: category, actions: actions, intentIdentifiers: [], options: [.customDismissAction])
        center.getNotificationCategories { existing in
            center.getDeliveredNotifications { delivered in
                let onScreen = Set(delivered.map { $0.request.content.categoryIdentifier })
                let kept = existing.filter { !$0.identifier.hasPrefix(SortmentPushContent.categoryPrefix) || onScreen.contains($0.identifier) }
                center.setNotificationCategories(kept.filter { $0.identifier != category }.union([added]))
                // The category has to be in place before the notification shows.
                center.getNotificationCategories { _ in done() }
            }
        }
    }
}
