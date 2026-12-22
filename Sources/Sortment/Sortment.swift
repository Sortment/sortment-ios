import Foundation
import SortmentExtension
import UserNotifications
#if canImport(UIKit)
import UIKit
#endif

/**
 The Sortment iOS SDK. Call `start` once, early in
 `application(_:didFinishLaunchingWithOptions:)`; every other method can be
 called from any thread, before or after it.

 ```swift
 Sortment.start(writeKey: "srt_pk_…")
 Sortment.identify("user-42", traits: ["plan": "pro"])
 Sortment.track("Added to cart", properties: ["sku": "TSHIRT-01", "price": 25])
 ```
 */
public enum Sortment {
    private final class Runtime {
        let platform: Platform
        let client: SortmentClient
        let options: SortmentOptions
        var observers: [NSObjectProtocol] = []

        init(platform: Platform, client: SortmentClient, options: SortmentOptions) {
            self.platform = platform
            self.client = client
            self.options = options
        }
    }

    private static let lock = NSLock()
    private static var runtime: Runtime?
    /// Calls made before `start`, run once it has.
    private static var beforeStart: [(SortmentClient) -> Void] = []
    /// Set by the app; read and called on the main thread.
    private static var linkHandler: ((URL) -> Bool)?
    /// Main thread only. Read when a link is followed: links can be followed before `start`.
    private static var universalLinkHosts: [String] = []
    /// Notifications whose link was followed in this process. Main thread only.
    private static var followedPushes: Set<String> = []

    /**
     Starts the SDK with a publishable key (`srt_pk_…`). Reads the app's
     version from its Info.plist unless `options.app` is set. Call it on the
     main thread.
     */
    public static func start(writeKey: String, options: SortmentOptions = SortmentOptions()) {
        let info = onMain { StaticDeviceInfo.read() }
        let platform = ApplePlatform(info: info)
        var options = options
        if options.appGroup == nil {
            options.appGroup = Bundle.main.object(forInfoDictionaryKey: appGroupInfoKey) as? String
        }
        start(writeKey: writeKey, options: options, platform: platform, app: options.app ?? readAppInfo())
    }

    static func start(writeKey: String, options: SortmentOptions, platform: Platform, app: AppInfo?) {
        lock.lock()
        if runtime != nil {
            lock.unlock()
            os_log_warn("start was already called; ignoring.")
            return
        }
        let client = SortmentClient(platform: platform)
        let created = Runtime(platform: platform, client: client, options: options)
        runtime = created
        let queued = beforeStart
        beforeStart = []
        lock.unlock()

        client.openUrl = { url in DispatchQueue.main.async { follow(url) } }
        onMainAsync { universalLinkHosts = options.universalLinkHosts }
        platform.scheduler.execute {
            guard client.start(writeKey: writeKey, options: options, app: app) else { return }
            queued.forEach { $0(client) }
            _ = client.inApp.subscribe { snapshot in DispatchQueue.main.async { publish(snapshot) } }
        }
        DispatchQueue.main.async { observeLifecycle(created) }
    }

    /**
     Ties this device to a known user. Earlier anonymous events stay linked
     through the anonymous id. Traits are merged with ones sent before. Pass
     `userHash` when the project has in-app identity verification on.
     */
    public static func identify(_ userId: String, traits: [String: Any?] = [:], userHash: String? = nil) {
        let copy = JSON.object(any: traits.mapValues { $0 as Any })
        onSdkQueue { $0.identify(userId, traits: copy, userHash: userHash) }
    }

    /// Records a custom event, e.g. `track("Added to cart", properties: ["price": 600])`.
    public static func track(_ event: String, properties: [String: Any?] = [:]) {
        let copy = JSON.object(any: properties.mapValues { $0 as Any })
        onSdkQueue { $0.track(event, properties: copy) }
    }

    /// Records a screen view.
    public static func screen(_ name: String, properties: [String: Any?] = [:]) {
        let copy = JSON.object(any: properties.mapValues { $0 as Any })
        onSdkQueue { $0.screen(name, properties: copy) }
    }

    /// Links `previousId` (by default the current user or anonymous id) to `userId`, the new current user.
    public static func alias(_ userId: String, previousId: String? = nil) {
        onSdkQueue { $0.alias(userId, previousId: previousId) }
    }

    /// Forgets the user, e.g. on logout: new anonymous id, new session.
    public static func reset() {
        onSdkQueue { $0.reset() }
    }

    /**
     Records the user's tracking consent and remembers it. Granting sends
     events held while consent was pending; denying discards everything
     queued and removes the SDK's data for this project from the device.
     */
    public static func setConsent(_ granted: Bool) {
        onSdkQueue { $0.setConsent(granted) }
    }

    /// Sends queued events now; `completion` runs on the main thread once the queue has been tried.
    public static func flush(completion: (() -> Void)? = nil) {
        onSdkQueue { client in
            client.flush { completion.map { done in DispatchQueue.main.async(execute: done) } }
        }
    }

    /**
     Registers this device for push notifications with the APNs token from
     `application(_:didRegisterForRemoteNotificationsWithDeviceToken:)`.
     */
    public static func setPushToken(deviceToken: Data) {
        setPushToken(PushToken(provider: .apns, token: hexToken(deviceToken)))
    }

    /// Registers this device for push notifications, e.g. with an FCM token.
    public static func setPushToken(_ token: PushToken) {
        onSdkQueue { $0.setPushToken(token) }
    }

    /// Stops push notifications to this device.
    public static func disablePush() {
        onSdkQueue { $0.disablePush() }
    }

    /**
     Clears the app icon's badge and the count +1 badges add to. Call it when
     the user has seen what the badge counted, e.g. when the app becomes
     active or the inbox is opened. The count is kept in the app group named
     by `SortmentAppGroup` in the app's and the extension's Info.plist.
     */
    public static func resetBadge() {
        SortmentBadgeCount(bundle: .main)?.reset()
        #if canImport(UIKit) && !os(watchOS)
        onMainAsync {
            if #available(iOS 16.0, *) {
                UNUserNotificationCenter.current().setBadgeCount(0)
            } else {
                UIApplication.shared.applicationIconBadgeNumber = 0
            }
        }
        #endif
    }

    /**
     Records that the user opened a Sortment notification, then follows its
     link, if it has one (see `setLinkHandler`). Call it from
     `userNotificationCenter(_:didReceive:withCompletionHandler:)` with
     `response.notification.request.content.userInfo`. Returns false for
     notifications Sortment didn't send. Each notification counts, and its
     link is followed, once.

     Pass `followLink: false` when the app opens the link itself.
     */
    @discardableResult
    public static func trackPushOpened(userInfo: [AnyHashable: Any], followLink: Bool = true) -> Bool {
        let target: PushOpenTarget
        if let tapped = tappedCard(userInfo) {
            target = .card(tapped.card, tapped.index)
        } else {
            target = .notification
        }
        return pushOpened(userInfo: userInfo, target: target, followLink: followLink)
    }

    /**
     Handles a tap on a Sortment notification or one of its buttons. Call
     it from `userNotificationCenter(_:didReceive:withCompletionHandler:)`.
     Records `push_opened`, with `actionId` set to the button's id when a
     button was tapped, then follows the button's link, or the
     notification's for a tap on the notification itself (see
     `setLinkHandler`). A button without a link just opens the app. A tap
     on a carousel card (see `SortmentNotificationViewController`) records
     `cardId` and `cardIndex` and follows the card's link.

     The user swiping a notification away records `push_dismissed`. iOS
     reports that only for notifications whose category has
     `customDismissAction`, which `SortmentNotificationService` sets: without
     the extension, dismissals aren't seen.

     Returns false for notifications Sortment didn't send. Each notification
     counts, and its link is followed, once.
     */
    @discardableResult
    public static func handleNotificationResponse(_ response: UNNotificationResponse, followLink: Bool = true) -> Bool {
        let userInfo = response.notification.request.content.userInfo
        let action = response.actionIdentifier
        if action == UNNotificationDismissActionIdentifier {
            let json = userInfoJson(userInfo)
            guard readSortmentPushData(json) != nil else { return false }
            onSdkQueue { $0.trackPushDismissed(json) }
            return true
        }
        if action == UNNotificationDefaultActionIdentifier {
            return trackPushOpened(userInfo: userInfo, followLink: followLink)
        }
        guard let button = SortmentPushContent.buttons(userInfo).first(where: { $0.id == action }) else {
            // An action of the app's own: the user opened the notification.
            return pushOpened(userInfo: userInfo, target: .notification, followLink: followLink)
        }
        return pushOpened(userInfo: userInfo, target: .button(button), followLink: followLink)
    }

    /// The carousel card the content extension says was tapped in this notification, once.
    private static func tappedCard(_ userInfo: [AnyHashable: Any]) -> (card: SortmentCarouselCard, index: Int)? {
        guard let carousel = SortmentPushContent.carousel(userInfo),
              let messageId = SortmentPushContent.messageId(userInfo),
              let cardId = SortmentCardSelection(bundle: .main).take(messageId: messageId),
              let index = carousel.cards.firstIndex(where: { $0.id == cardId })
        else { return nil }
        return (carousel.cards[index], index)
    }

    /**
     Records `push_received` for a Sortment notification that arrived while
     the app is open. Call it from
     `userNotificationCenter(_:willPresent:withCompletionHandler:)` with
     `notification.request.content.userInfo`. Notifications that arrive
     while the app is in the background are recorded by
     `SortmentNotificationService` (see `SortmentOptions.appGroup`); each
     counts once. Returns false for notifications Sortment didn't send.
     */
    @discardableResult
    public static func trackPushReceived(userInfo: [AnyHashable: Any]) -> Bool {
        let json = userInfoJson(userInfo)
        guard readSortmentPushData(json) != nil else { return false }
        onSdkQueue { $0.trackPushReceived(json) }
        return true
    }

    /**
     Whether a push is Sortment's daily silent check, which only tells
     Sortment the app is still installed (Apple refuses an uninstalled app's
     token). It is a background push with no alert and no
     `sortmentMessageId`, so nothing is shown or recorded for it. It reaches
     `application(_:didReceiveRemoteNotification:fetchCompletionHandler:)`
     only when the app has the remote-notification background mode; call the
     completion handler with `.noData` for it.
     */
    public static func isSilentPush(userInfo: [AnyHashable: Any]) -> Bool {
        isSortmentSilentPush(userInfoJson(userInfo))
    }

    private static func userInfoJson(_ userInfo: [AnyHashable: Any]) -> JSON {
        var data: [String: Any] = [:]
        userInfo.forEach { key, value in
            if let key = key as? String { data[key] = value }
        }
        return JSON.object(JSON.object(any: data))
    }

    private static func pushOpened(userInfo: [AnyHashable: Any], target: PushOpenTarget, followLink: Bool) -> Bool {
        let json = userInfoJson(userInfo)
        guard let push = readSortmentPushData(json) else { return false }
        let link: String?
        switch target {
        case .notification:
            onSdkQueue { $0.trackPushOpened(json) }
            link = push["url"]?.string
        case let .button(button):
            onSdkQueue { $0.trackPushOpened(json, actionId: button.id) }
            link = button.url
        case let .card(card, index):
            onSdkQueue { $0.trackPushOpened(json, card: (card.id, index)) }
            // A card without a link of its own opens the push's.
            link = card.url ?? push["url"]?.string
        }
        if followLink, let id = push["sortmentMessageId"]?.string, let url = link {
            onMainAsync {
                // The app may report one notification from more than one place.
                guard followedPushes.insert(id).inserted else { return }
                follow(url)
            }
        }
        return true
    }

    /**
     Lets the app open links from notifications and in-app messages itself,
     e.g. with its router. Return true when the app handled the link; false
     lets the SDK open it. Called on the main thread, once the app is active.
     Pass nil to remove it.

     Without a handler, or when it returns false, links to
     `SortmentOptions.universalLinkHosts` go to the app's universal link
     handling (`scene(_:continue:)` or `application(_:continue:restorationHandler:)`)
     and every other link to `UIApplication.open`, which also opens the
     app's own custom scheme links through `application(_:open:options:)`
     or `scene(_:openURLContexts:)`.
     */
    public static func setLinkHandler(_ handler: ((URL) -> Bool)?) {
        onMain { linkHandler = handler }
    }

    /**
     Records a deep link the app was opened with, and its UTM parameters as
     the session's campaign. Call it from `application(_:open:options:)`,
     `scene(_:openURLContexts:)` or SwiftUI's `onOpenURL`.
     */
    public static func openURL(_ url: URL) {
        let link = url.absoluteString
        onSdkQueue { $0.deepLinkOpened(link) }
    }

    /**
     The identified user's in-app messages for a placement, for rendering
     them yourself; `SortmentPlacementView` does this for you. `completion`
     runs on the main thread, with no messages before `identify`, without
     consent, or when the request fails. Record what happens with `trackInApp`.
     */
    public static func getInAppMessages(placementKey: String, completion: @escaping ([InAppMessage]) -> Void) {
        onSdkQueue { client in
            client.getInAppMessages(placementKey) { messages in DispatchQueue.main.async { completion(messages) } }
        }
    }

    /// Records that the user saw, tapped or closed a message you rendered yourself.
    public static func trackInApp(_ message: InAppMessage, action: InAppAction) {
        onSdkQueue { $0.trackInApp(message, action) }
    }

    /**
     Shows a placement's toasts and modals over the app without a
     `SortmentPlacementView`. Call the returned closure when the screen goes away.
     */
    public static func showPlacement(_ placementKey: String) -> () -> Void {
        mountPlacement(placementKey)
        var removed = false
        let lock = NSLock()
        return {
            lock.lock()
            let first = !removed
            removed = true
            lock.unlock()
            if first { unmountPlacement(placementKey) }
        }
    }

    /// The current user id once known, or nil. `completion` runs on the main thread.
    public static func getUserId(completion: @escaping (String?) -> Void) {
        onSdkQueue { client in
            let id = client.currentUserId()
            DispatchQueue.main.async { completion(id) }
        }
    }

    /// The anonymous id, or nil before start. `completion` runs on the main thread.
    public static func getAnonymousId(completion: @escaping (String?) -> Void) {
        onSdkQueue { client in
            let id = client.anonymousId()
            DispatchQueue.main.async { completion(id) }
        }
    }

    // MARK: For the views. Main thread only.

    private static var snapshotListeners: [Int: (InAppSnapshot) -> Void] = [:]
    private static var nextListener = 0
    private(set) static var lastSnapshot = InAppSnapshot.empty

    static func observeInApp(_ listener: @escaping (InAppSnapshot) -> Void) -> () -> Void {
        let id = nextListener
        nextListener += 1
        snapshotListeners[id] = listener
        listener(lastSnapshot)
        return { snapshotListeners[id] = nil }
    }

    static func mountPlacement(_ placementKey: String) { onSdkQueue { $0.inApp.mount(placementKey) } }

    static func unmountPlacement(_ placementKey: String) { onSdkQueue { $0.inApp.unmount(placementKey) } }

    static func inAppShown(_ message: InAppMessage, visible: Bool) {
        onSdkQueue { client in
            if visible { client.inApp.shown(message) } else { client.inApp.hidden(message) }
        }
    }

    static func inAppClicked(_ message: InAppMessage, url: String?) { onSdkQueue { $0.inApp.click(message, url: url) } }

    static func inAppDismissed(_ message: InAppMessage) { onSdkQueue { $0.inApp.dismiss(message) } }

    static var inAppOptions: InAppOptions {
        lock.lock()
        defer { lock.unlock() }
        return runtime?.options.inApp ?? InAppOptions()
    }

    private static func publish(_ snapshot: InAppSnapshot) {
        lastSnapshot = snapshot
        snapshotListeners.values.forEach { $0(snapshot) }
        #if canImport(UIKit)
        InAppOverlay.shared.render(snapshot)
        #endif
    }

    /// For tests: forgets the running SDK.
    static func stopForTesting() {
        lock.lock()
        let current = runtime
        runtime = nil
        beforeStart = []
        lock.unlock()
        current?.observers.forEach { NotificationCenter.default.removeObserver($0) }
        current?.platform.scheduler.execute { current?.client.destroy() }
    }

    // MARK: Internals

    /// Runs `call` on the SDK's queue, or keeps it for when `start` is called.
    private static func onSdkQueue(_ call: @escaping (SortmentClient) -> Void) {
        lock.lock()
        guard let current = runtime else {
            if beforeStart.count < 100 { beforeStart.append(call) }
            lock.unlock()
            return
        }
        lock.unlock()
        current.platform.scheduler.execute { call(current.client) }
    }

    private static func onMainAsync(_ work: @escaping () -> Void) {
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    private static func onMain<T>(_ work: () -> T) -> T {
        if Thread.isMainThread { return work() }
        return DispatchQueue.main.sync(execute: work)
    }

    private static func observeLifecycle(_ runtime: Runtime) {
        #if canImport(UIKit) && !os(watchOS)
        let center = NotificationCenter.default
        let client = runtime.client
        let scheduler = runtime.platform.scheduler
        var opened = false
        var backgrounded = false
        let active = center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            // Also sent after the notification center or a system alert closes: only count real opens.
            guard !opened || backgrounded else { return }
            let fromBackground = backgrounded
            opened = true
            backgrounded = false
            scheduler.execute { client.appOpened(fromBackground: fromBackground) }
        }
        let background = center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            backgrounded = true
            // Lets the last events go out before the app is suspended.
            var task = UIBackgroundTaskIdentifier.invalid
            let end = {
                if task != .invalid {
                    UIApplication.shared.endBackgroundTask(task)
                    task = .invalid
                }
            }
            task = UIApplication.shared.beginBackgroundTask(withName: "Sortment flush") { end() }
            scheduler.execute { client.appBackgrounded { DispatchQueue.main.async { end() } } }
        }
        runtime.observers = [active, background]
        // Started after the app became active, e.g. lazily: it is open now.
        if UIApplication.shared.applicationState == .active {
            opened = true
            scheduler.execute { client.appOpened(fromBackground: false) }
        }
        #endif
    }

    /// Main thread only.
    private static func follow(_ url: String) {
        #if canImport(UIKit) && !os(watchOS)
        guard let link = followableLink(url) else {
            os_log_warn("Not a link that can be opened: \(url)")
            return
        }
        whenActive {
            if let handler = linkHandler, handler(link) { return }
            if linkRoute(link, universalLinkHosts: universalLinkHosts) == .universalLink, continueUniversalLink(link) { return }
            UIApplication.shared.open(link, options: [:]) { opened in
                if !opened { os_log_warn("No app can open \(url)") }
            }
        }
        #endif
    }

    #if canImport(UIKit) && !os(watchOS)
    /// Runs `work` now if the app is active, or once it becomes active: a tapped notification
    /// is reported while the app is still launching or coming to the foreground.
    private static func whenActive(_ work: @escaping () -> Void) {
        if UIApplication.shared.applicationState == .active {
            work()
            return
        }
        var observer: NSObjectProtocol?
        observer = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            if let current = observer { NotificationCenter.default.removeObserver(current) }
            observer = nil
            work()
        }
    }

    /// Hands a universal link to the app as iOS does when the user taps one elsewhere. False when the app takes none.
    private static func continueUniversalLink(_ link: URL) -> Bool {
        let activity = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        activity.webpageURL = link
        let app = UIApplication.shared
        let scenes = app.connectedScenes
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        if let scene = scene, let delegate = scene.delegate, delegate.responds(to: #selector(UISceneDelegate.scene(_:continue:))) {
            delegate.scene?(scene, continue: activity)
            return true
        }
        if let delegate = app.delegate, delegate.responds(to: #selector(UIApplicationDelegate.application(_:continue:restorationHandler:))) {
            return delegate.application?(app, continue: activity, restorationHandler: { _ in }) ?? false
        }
        os_log_warn("\(link) is a universal link, but the app doesn't handle universal links; opening it in the browser.")
        return false
    }
    #endif

    private static func readAppInfo() -> AppInfo? {
        let info = Bundle.main.infoDictionary ?? [:]
        guard let version = info["CFBundleShortVersionString"] as? String else { return nil }
        return AppInfo(version: version, build: info["CFBundleVersion"] as? String)
    }

    private static func os_log_warn(_ message: String) {
        OSLogSink().log(.warn, message)
    }
}

/// What a person tapped to open a Sortment notification.
enum PushOpenTarget {
    case notification
    case button(SortmentPushButton)
    case card(SortmentCarouselCard, Int)
}

