import Foundation

enum AutoEvents {
    static let appInstalled = "app_installed"
    static let appUpdated = "app_updated"
    static let appOpened = "app_opened"
    static let appBackgrounded = "app_backgrounded"
    static let deepLinkOpened = "deep_link_opened"
    static let sessionStart = "session_started"
}

/*
 Queue, identity and session data live under `srt:<destination id>:`, so each
 project (API host + write key) only ever reads and sends its own. Consent is
 the user's choice for the whole app, so it is shared.
 */
private let storagePrefix = "srt:"
private let consentStoragePrefix = "srt-consent:"
private let consentKey = "state"
private let anonymousIdKey = "anonymous_id"
private let userIdKey = "user_id"
private let traitsKey = "traits"
/// The brand server's HMAC of the user id, for identity verification.
private let userHashKey = "user_hash"
/// Impressions this device recorded: `[{id, count}]`, oldest first.
private let impressionsKey = "in_app_impressions"
private let maxRememberedImpressions = 200
let installedKey = "installed"
let appVersionKey = "app_version"

/// Every key the SDK stores for a destination: read on start, deleted on denial.
private let dataKeys = [
    queueKey, anonymousIdKey, userIdKey, traitsKey, userHashKey, impressionsKey, sessionKey, campaignKey,
    installedKey, appVersionKey, pushTokenKey, pushDisableKey, pushPermissionKey, lastPushKey,
]

/// Calls made before `start`, or held while consent is pending.
private let maxBuffered = 100
/// Polling faster than this would eat the key's request limit.
let minPollSeconds = 30
private let maxPushBackoffMs: Int64 = 60000

/**
 The SDK's core. Every method runs on the platform's scheduler queue;
 `Sortment` gets there from any thread.
 */
final class SortmentClient: InAppStoreDeps {
    private struct Ready {
        let options: SortmentOptions
        let app: AppInfo?
        let writeKey: String
        let store: Store
        let consentStore: Store
        let queue: EventQueue
        let masker: Masker
        let sessions: SessionTracker
    }

    private let platform: Platform
    let logger: Logger
    let inApp: InAppStore

    private var state: Ready?
    private var started = false
    private var consent: ConsentState = .granted
    private var beforeReady: [() -> Void] = []
    private var heldForConsent: [[String: JSON]] = []
    /// Notifications already recorded as opened in this process.
    private var openedPushes: Set<String> = []
    private var receivedPushes: Set<String> = []
    private var dismissedPushes: Set<String> = []
    /// Bumped when in-app answers already asked for must not be shown any more (consent denied, user reset).
    private var inAppGeneration = 0
    /// The latest queued event that may trigger a journey. Messages are looked for again once the server has it.
    private var refreshAfterMessageId: String?
    /// One push registration at a time, so an older one can never land after a newer one.
    private var pushSending = false
    /// The saved token's user changed (or it is new) since it was last registered.
    private var pushStale = false
    private var pushRetry: Cancelable?
    private var pushFailures = 0

    /// Opens links from in-app messages; set by the app layer.
    var openUrl: (String) -> Void = { _ in }

    init(platform: Platform) {
        self.platform = platform
        logger = Logger(platform.logSink)
        inApp = InAppStore(scheduler: platform.scheduler)
        inApp.deps = self
    }

    var isReady: Bool { state != nil }

    /// Starts the SDK. False, with the reason in the log, when the key or options are unusable.
    @discardableResult
    func start(writeKey: String, options: SortmentOptions, app: AppInfo?) -> Bool {
        if started {
            logger.warn("start was already called; ignoring.")
            return false
        }
        logger.debugEnabled = options.debug
        if writeKey.trimmingCharacters(in: .whitespaces).isEmpty {
            logger.error("Sortment needs a write key.")
            return false
        }
        guard writeKey.hasPrefix("srt_pk_") else {
            logger.error("This is not a publishable key. Secret keys must never be shipped in an app: create a publishable key (srt_pk_…) instead.")
            return false
        }
        guard options.apiHost.range(of: "^https?://", options: [.regularExpression, .caseInsensitive]) != nil else {
            logger.error("apiHost must start with http:// or https://.")
            return false
        }
        started = true
        var resolved = options
        resolved.flushAt = min(max(1, options.flushAt), Limits.maxBatchSize)
        resolved.inApp.pollIntervalSeconds = options.inApp.pollIntervalSeconds > 0 ? max(minPollSeconds, options.inApp.pollIntervalSeconds) : 0

        let consentStore = Store(storage: platform.storage, prefix: consentStoragePrefix, keys: [consentKey])
        let store = Store(
            storage: platform.storage,
            prefix: "\(storagePrefix)\(destinationId(apiHost: resolved.apiHost, writeKey: writeKey)):",
            keys: dataKeys
        )
        consentStore.load()
        store.load()
        switch consentStore.get(consentKey).string {
        case "granted": consent = .granted
        case "denied": consent = .denied
        default: consent = resolved.defaultConsent
        }
        store.setPersistent(consent == .granted)

        let queue = EventQueue(
            store: store,
            config: QueueConfig(
                apiHost: resolved.apiHost,
                writeKey: writeKey,
                flushAt: resolved.flushAt,
                flushIntervalMs: Int64(resolved.flushIntervalSeconds * 1000),
                maxQueueSize: resolved.maxQueueSize,
                maxRetries: resolved.maxRetries
            ),
            platform: platform,
            logger: logger,
            canSend: { [weak self] in self?.consent == .granted },
            onSent: { [weak self] ids in self?.eventsSent(ids) }
        )
        state = Ready(
            options: resolved,
            app: app,
            writeKey: writeKey,
            store: store,
            consentStore: consentStore,
            queue: queue,
            masker: Masker(enabled: resolved.maskSensitiveFields, extraKeys: resolved.sensitiveFields),
            sessions: SessionTracker(store: store, timeoutMinutes: resolved.sessionTimeoutMinutes)
        )
        logger.debug("Ready, consent \(consent.rawValue)")

        // Events left over from an earlier launch.
        if consent == .granted && queue.size > 0 { queue.flush() }

        let buffered = beforeReady
        beforeReady = []
        buffered.forEach { $0() }

        // A push disable from an earlier launch the server never confirmed.
        syncPush()

        if resolved.autoCapture.appLifecycle { recordInstallOrUpdate() }
        checkPush()

        // After the replay, so a buffered `identify` counts.
        inApp.start(pollIntervalSeconds: resolved.inApp.pollIntervalSeconds)
        inApp.refresh()
        return true
    }

    /// Ties this device to a known user. Traits are merged with ones sent before for the same user.
    func identify(_ userId: String, traits: [String: JSON], userHash: String?) {
        if deferUntilReady({ self.identify(userId, traits: traits, userHash: userHash) }) { return }
        guard !userId.trimmingCharacters(in: .whitespaces).isEmpty else {
            logger.error("identify needs a non-empty user id.")
            return
        }
        let state = self.state!
        let previousUserId = currentUserId()
        let previousTraits = previousUserId == userId ? (state.store.get(traitsKey).object ?? [:]) : [:]
        // Masked before storing, so redacted values never reach the device.
        let merged = state.masker.maskObject(previousTraits.merging(traits) { _, new in new })
        state.store.set(userIdKey, .string(userId))
        state.store.set(traitsKey, .object(merged))
        if let hash = userHash {
            state.store.set(userHashKey, .string(hash))
        } else if previousUserId != userId {
            // A hash only ever belongs to the user it was computed for.
            state.store.remove(userHashKey)
        }
        send(["type": "identify", "userId": .string(userId), "traits": .object(merged)])
        refreshPushRegistration()
        // Messages on screen were someone else's, or nobody's.
        if previousUserId != userId {
            inAppGeneration += 1
            inApp.reset()
        }
    }

    func track(_ event: String, properties: [String: JSON]) {
        if deferUntilReady({ self.track(event, properties: properties) }) { return }
        let name = event.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else {
            logger.error("track needs an event name.")
            return
        }
        send(["type": "track", "event": .string(name), "properties": .object(state!.masker.maskObject(properties))])
    }

    func screen(_ name: String, properties: [String: JSON]) {
        if deferUntilReady({ self.screen(name, properties: properties) }) { return }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            logger.error("screen needs a screen name.")
            return
        }
        send(["type": "screen", "name": .string(trimmed), "properties": .object(state!.masker.maskObject(properties))])
    }

    /// Links `previousId` (by default the current user or anonymous id) to `userId`, the new current user.
    func alias(_ userId: String, previousId: String?) {
        if deferUntilReady({ self.alias(userId, previousId: previousId) }) { return }
        guard !userId.trimmingCharacters(in: .whitespaces).isEmpty else {
            logger.error("alias needs a non-empty user id.")
            return
        }
        let state = self.state!
        let previousUserId = currentUserId()
        let from = previousId ?? previousUserId ?? anonymousId()!
        if userId != previousUserId { state.store.remove(userHashKey) }
        state.store.set(userIdKey, .string(userId))
        send(["type": "alias", "userId": .string(userId), "previousId": .string(from)])
        if userId != previousUserId {
            inAppGeneration += 1
            inApp.reset()
        }
    }

    /// Forgets the user, e.g. on logout: new anonymous id, new session.
    func reset() {
        if deferUntilReady({ self.reset() }) { return }
        let state = self.state!
        for key in [userIdKey, traitsKey, userHashKey, impressionsKey, anonymousIdKey, campaignKey] {
            state.store.remove(key)
        }
        state.sessions.reset()
        // Messages on screen, or on their way, were the previous user's.
        inAppGeneration += 1
        inApp.reset()
        // Notifications on this device now belong to the next user.
        refreshPushRegistration()
    }

    func setPushToken(_ token: PushToken) {
        if deferUntilReady({ self.setPushToken(token) }) { return }
        guard !token.token.isEmpty else {
            logger.error("setPushToken needs a token.")
            return
        }
        guard consent == .granted else {
            logger.warn("No tracking consent: push not registered.")
            return
        }
        if pendingPushDisables().contains(token) {
            // E.g. the app registering its token on launch: it must not undo the opt-out.
            logger.warn("Push is still being disabled for this token: not registered again.")
            return
        }
        state!.store.set(pushTokenKey, pushTokenToJson(token))
        pushStale = true
        syncPush()
    }

    /// Turns push off for the saved token. The request is kept, on the device too, and retried until the server confirms it.
    func disablePush() {
        if deferUntilReady({ self.disablePush() }) { return }
        let state = self.state!
        guard let token = pushTokenFromJson(state.store.get(pushTokenKey)) else { return }
        let disables = pendingPushDisables().filter { $0 != token } + [token]
        state.store.set(pushDisableKey, .array(disables.map(pushTokenToJson)))
        state.store.remove(pushTokenKey)
        pushStale = false
        syncPush()
    }

    /**
     Records that the user opened a Sortment notification, with `actionId`
     when they tapped one of its buttons. False for notifications Sortment
     didn't send. Each counts once.
     */
    @discardableResult
    func trackPushOpened(_ data: JSON, actionId: String? = nil, card: (id: String, index: Int)? = nil) -> Bool {
        guard var properties = readSortmentPushData(data), let id = properties["sortmentMessageId"]?.string else { return false }
        if let actionId = actionId { properties["actionId"] = .string(actionId) }
        if let card = card {
            properties["cardId"] = .string(card.id)
            properties["cardIndex"] = .int(Int64(card.index))
        }
        if openedPushes.insert(id).inserted { track(pushOpenedEvent, properties: properties) }
        rememberPush(properties)
        return true
    }

    /**
     Records that a Sortment notification reached the device; `receivedAt`
     is when the extension saw it, sent later. False for notifications
     Sortment didn't send. Each counts once.
     */
    @discardableResult
    func trackPushReceived(_ data: JSON, receivedAt: String? = nil) -> Bool {
        guard var properties = pushEventProperties(data), let id = properties["sortmentMessageId"]?.string else { return false }
        if let receivedAt = receivedAt { properties["receivedAt"] = .string(receivedAt) }
        if receivedPushes.insert(id).inserted { track(pushReceivedEvent, properties: properties) }
        rememberPush(properties, at: receivedAt)
        return true
    }

    /// Records that a Sortment notification was swiped away. False for notifications Sortment didn't send. Each counts once.
    @discardableResult
    func trackPushDismissed(_ data: JSON) -> Bool {
        guard let properties = pushEventProperties(data), let id = properties["sortmentMessageId"]?.string else { return false }
        if dismissedPushes.insert(id).inserted { track(pushDismissedEvent, properties: properties) }
        return true
    }

    /**
     Sends what the extension saw arrive as `push_received`, then reads the
     notification permission and records `push_permission_changed` when it
     differs from the one seen before, with the last Sortment push so a
     turn-off can be credited to it. iOS never reports either while the app
     is in the background, so this runs on start and on each open.
     */
    func checkPush() {
        guard let state = state else { return }
        if let group = state.options.appGroup {
            platform.takeReceivedPushes(appGroup: group).forEach { entry in
                var data: [String: JSON] = [:]
                entry.forEach { data[$0.key] = .string($0.value) }
                trackPushReceived(.object(data), receivedAt: entry["receivedAt"])
            }
        }
        platform.pushPermission { [weak self] current in
            guard let self = self, let current = current, let state = self.state else { return }
            let previous = state.store.get(pushPermissionKey).string
            if let change = pushPermissionChange(previous: previous, current: current, lastPush: state.store.get(lastPushKey)) {
                self.track(pushPermissionChangedEvent, properties: change)
            }
            if previous != current { state.store.set(pushPermissionKey, .string(current)) }
        }
    }

    /// Keeps `push` as the last Sortment push this device got, seen at `timestamp` (now when nil).
    private func rememberPush(_ push: [String: JSON], at timestamp: String? = nil) {
        let now = isoTimestamp(Date(timeIntervalSince1970: Double(platform.scheduler.now()) / 1000))
        state?.store.set(lastPushKey, lastPushToJson(push, at: timestamp ?? now))
    }

    func trackInApp(_ message: InAppMessage, _ action: InAppAction) {
        if deferUntilReady({ self.trackInApp(message, action) }) { return }
        if action == .impression {
            countImpression(message.messageId)
        } else {
            inApp.markClosed(message.messageId)
        }
        track(action.event, properties: [
            "messageId": .string(message.messageId),
            "placementKey": .string(message.placementKey),
            "campaignUuid": message.campaignUuid.map { JSON.string($0) } ?? .null,
            "journeyUuid": message.journeyUuid.map { JSON.string($0) } ?? .null,
        ])
        // So it isn't fetched again before the queue would flush.
        if action != .impression { flush(nil) }
    }

    /// The user's messages for a placement, without the ones seen enough on this device.
    func getInAppMessages(_ placementKey: String, _ done: @escaping ([InAppMessage]) -> Void) {
        load(placementKey) { [weak self] messages in
            done(messages.filter { !(self?.seenEnough($0) ?? false) })
        }
    }

    /**
     Records the user's tracking consent and remembers it. Granting sends
     events held while consent was pending; denying discards everything queued
     and removes the SDK's data for this project from the device.
     */
    func setConsent(_ granted: Bool) {
        if deferUntilReady({ self.setConsent(granted) }) { return }
        let state = self.state!
        state.consentStore.set(consentKey, .string(granted ? "granted" : "denied"))
        let wasGranted = consent == .granted
        consent = granted ? .granted : .denied
        let held = heldForConsent
        heldForConsent = []
        if granted {
            if !wasGranted { state.store.setPersistent(true) }
            held.forEach { state.queue.enqueue($0) }
            if !wasGranted { inApp.refresh() }
            return
        }
        state.queue.clear()
        state.store.setPersistent(false)
        // Nothing may be shown, or fetched, without consent; answers on their way are dropped.
        inAppGeneration += 1
        refreshAfterMessageId = nil
        inApp.clear()
    }

    func flush(_ done: (() -> Void)?) {
        guard let state = state, consent == .granted else {
            done?()
            return
        }
        state.queue.flush(done)
    }

    /// The anonymous id, created on first use; nil before start.
    func anonymousId() -> String? {
        guard let store = state?.store else { return nil }
        if let existing = store.get(anonymousIdKey).nonEmptyString { return existing }
        let created = uuid()
        store.set(anonymousIdKey, .string(created))
        return created
    }

    func currentUserId() -> String? {
        state?.store.get(userIdKey).nonEmptyString
    }

    func consentState() -> ConsentState { consent }

    /// Queued messages, for tests.
    func queued() -> [[String: JSON]] { state?.queue.messages ?? [] }

    func destroy() {
        beforeReady = []
        heldForConsent = []
        state?.queue.stop()
        inApp.stop()
        pushRetry?.cancel()
        pushRetry = nil
        pushSending = false
        pushStale = false
        pushFailures = 0
        refreshAfterMessageId = nil
        state = nil
        started = false
    }

    // MARK: Auto-capture, called by the app lifecycle observer.

    func appOpened(fromBackground: Bool) {
        guard let state = state else { return }
        inApp.setForeground(true)
        // Push registrations that gave up retrying get another go.
        syncPush()
        checkPush()
        guard state.options.autoCapture.appLifecycle else { return }
        var properties = versionProperties(state.app)
        properties["fromBackground"] = .bool(fromBackground)
        track(AutoEvents.appOpened, properties: properties)
    }

    func appBackgrounded(_ done: (() -> Void)? = nil) {
        guard let state = state else {
            done?()
            return
        }
        inApp.setForeground(false)
        if state.options.autoCapture.appLifecycle { track(AutoEvents.appBackgrounded, properties: [:]) }
        // The OS may suspend the app soon after it is backgrounded.
        flush(done)
    }

    func deepLinkOpened(_ url: String) {
        guard let state = state, state.options.autoCapture.deepLinks else { return }
        let masked = state.masker.maskUrl(url)
        send(["type": "track", "event": .string(AutoEvents.deepLinkOpened), "properties": ["url": .string(masked)]], campaign: campaignFromUrl(masked))
    }

    private func versionProperties(_ app: AppInfo?) -> [String: JSON] {
        guard let app = app else { return [:] }
        return ["version": .string(app.version), "build": app.build.map { JSON.string($0) } ?? .null]
    }

    /// `app_installed` on the first launch with the SDK, or `app_updated` when the version changed.
    private func recordInstallOrUpdate() {
        let state = self.state!
        let app = state.app
        let previous = state.store.get(appVersionKey)
        if state.store.get(installedKey) != .bool(true) {
            state.store.set(installedKey, .bool(true))
            track(AutoEvents.appInstalled, properties: versionProperties(app))
        } else if let app = app, previous.object != nil,
                  previous["version"].string != app.version || previous["build"].string != app.build
        {
            var properties = versionProperties(app)
            properties["previousVersion"] = previous["version"]
            properties["previousBuild"] = previous["build"]
            track(AutoEvents.appUpdated, properties: properties)
        }
        if let app = app { state.store.set(appVersionKey, .object(versionProperties(app))) }
    }

    // MARK: InAppStoreDeps

    /// Messages for a placement, without this device's view limits.
    func load(_ placementKey: String, _ done: @escaping ([InAppMessage]) -> Void) {
        guard let state = state else {
            logger.error("Call Sortment.start before asking for in-app messages.")
            done([])
            return
        }
        guard isPlacementKey(placementKey) else {
            logger.error("\"\(placementKey)\" is not a placement key: use lowercase letters, digits and _.")
            done([])
            return
        }
        guard let userId = currentUserId() else {
            logger.debug("No in-app messages before identify.")
            done([])
            return
        }
        guard consent == .granted else {
            done([])
            return
        }
        let generation = inAppGeneration
        let request = inAppRequest(
            apiHost: state.options.apiHost,
            writeKey: state.writeKey,
            placementKey: placementKey,
            userId: userId,
            userHash: state.store.get(userHashKey).string
        )
        platform.transport.send(request) { [weak self] result in
            guard let self = self else { return }
            var messages: [InAppMessage] = []
            do {
                messages = try readInAppResponse(result.get())
            } catch {
                self.logger.error("Could not load in-app messages: \(error)")
            }
            // The user changed, or consent was denied, while asking: drop them.
            let current = self.currentUserId() == userId && self.inAppGeneration == generation && self.consent == .granted
            done(current ? messages : [])
        }
    }

    func seenEnough(_ message: InAppMessage) -> Bool {
        guard let limit = message.maxImpressions else { return false }
        return impressionCount(message.messageId) >= limit
    }

    func record(_ message: InAppMessage, _ action: InAppAction) {
        trackInApp(message, action)
    }

    func open(_ url: String) {
        openUrl(url)
    }

    private func impressions() -> [(String, Int)] {
        (state?.store.get(impressionsKey).array ?? []).compactMap { entry in
            guard let id = entry["id"].string, let count = entry["count"].int else { return nil }
            return (id, Int(count))
        }
    }

    private func impressionCount(_ messageId: String) -> Int {
        impressions().first { $0.0 == messageId }?.1 ?? 0
    }

    private func countImpression(_ messageId: String) {
        var counts = impressions()
        let next = (counts.first { $0.0 == messageId }?.1 ?? 0) + 1
        // Oldest first, refreshed on each impression.
        counts.removeAll { $0.0 == messageId }
        counts.append((messageId, next))
        if counts.count > maxRememberedImpressions { counts.removeFirst(counts.count - maxRememberedImpressions) }
        state?.store.set(impressionsKey, .array(counts.map { ["id": .string($0.0), "count": .int(Int64($0.1))] }))
    }

    // MARK: Push

    private func pendingPushDisables() -> [PushToken] {
        pushTokensFromJson(state?.store.get(pushDisableKey) ?? .null)
    }

    private func forgetPushDisable(_ token: PushToken) {
        guard let store = state?.store else { return }
        let left = pendingPushDisables().filter { $0 != token }
        if left.isEmpty { store.remove(pushDisableKey) } else { store.set(pushDisableKey, .array(left.map(pushTokenToJson))) }
    }

    /**
     Sends the next push registration the server doesn't have yet: pending
     disables first, then the saved token for the current user. One request at
     a time, built when it is sent, so the last one to land always has the
     latest user and opt-out.
     */
    private func syncPush() {
        guard let state = state, !pushSending, pushRetry == nil else { return }
        let disable = pendingPushDisables().first
        var enable: PushToken?
        if disable == nil && pushStale && consent == .granted {
            enable = pushTokenFromJson(state.store.get(pushTokenKey))
        }
        guard let token = disable ?? enable else { return }
        let enabled = disable == nil
        // A user change while this is on its way marks it stale again.
        if enabled { pushStale = false }
        let info = platform.device()
        let request = pushRegistrationRequest(
            apiHost: state.options.apiHost,
            writeKey: state.writeKey,
            token: token,
            device: PushDevice(
                platform: platform.pushPlatform,
                anonymousId: anonymousId()!,
                userId: currentUserId(),
                appVersion: state.app?.version,
                capabilities: platform.pushCapabilities,
                osVersion: info.osVersion.isEmpty ? nil : info.osVersion,
                manufacturer: info.manufacturer,
                model: info.model
            ),
            enabled: enabled
        )
        pushSending = true
        let maxRetries = state.options.maxRetries
        let store = state.store
        platform.transport.send(request) { [weak self] result in
            // Answers to a stopped client's requests change nothing.
            guard let self = self, self.state?.store === store else { return }
            self.pushSending = false
            let response = try? result.get()
            if let response = response, response.ok {
                self.pushFailures = 0
                if !enabled { self.forgetPushDisable(token) }
                self.logger.debug("Push \(enabled ? "registered" : "disabled")")
            } else if let response = response, isPermanentFailure(response.status) {
                // Sending it again won't help.
                self.pushFailures = 0
                if !enabled { self.forgetPushDisable(token) }
                self.logger.error("Push device registration failed: HTTP \(response.status) \(response.body.prefix(300))")
            } else {
                self.logger.warn("Push device registration failed (\(response.map { "HTTP \($0.status)" } ?? "no response")), will retry.")
                if enabled { self.pushStale = true }
                self.schedulePushRetry(maxRetries: maxRetries)
            }
            self.syncPush()
        }
    }

    /// Backs off after a failed registration; after `maxRetries`, waits for the next launch or activation.
    private func schedulePushRetry(maxRetries: Int) {
        pushFailures += 1
        if pushFailures > maxRetries {
            pushFailures = 0
            logger.error("Push device registration keeps failing; will try again when the app is opened.")
            return
        }
        let delay = min(Int64(1000) << Int64(min(pushFailures - 1, 16)), maxPushBackoffMs)
        pushRetry = platform.scheduler.schedule(afterMs: delay) { [weak self] in
            self?.pushRetry = nil
            self?.syncPush()
        }
    }

    /// Keeps a registered push token tied to the current user.
    private func refreshPushRegistration() {
        guard let state = state, !state.store.get(pushTokenKey).isNull else { return }
        pushStale = true
        syncPush()
    }

    /// The server has these messages: look for what the latest triggering event may have sent.
    private func eventsSent(_ ids: Set<String>) {
        guard let trigger = refreshAfterMessageId, ids.contains(trigger) else { return }
        refreshAfterMessageId = nil
        inApp.afterEventsSent()
    }

    // MARK: Sending

    /// True when the call was kept for when `start` has run.
    private func deferUntilReady(_ call: @escaping () -> Void) -> Bool {
        if state != nil { return false }
        if started { return true }
        if beforeReady.count < maxBuffered { beforeReady.append(call) }
        return true
    }

    /// Builds and queues a message. `campaign` (from a deep link) becomes the campaign of this and later events of the session.
    private func send(_ fields: [String: JSON], campaign: [String: JSON]? = nil) {
        guard let state = state, consent != .denied else { return }
        let now = platform.scheduler.now()
        var sessionId: String?
        var isNewSession = false
        if state.options.autoCapture.sessions {
            let session = state.sessions.touch(now: now)
            sessionId = session.id
            isNewSession = session.isNew
            // Attribution is per session.
            if isNewSession { state.store.remove(campaignKey) }
        }
        if let campaign = campaign { state.store.set(campaignKey, .object(campaign)) }

        var common: [String: JSON] = [
            "messageId": .string(uuid()),
            "timestamp": .string(isoTimestamp(Date(timeIntervalSince1970: Double(now) / 1000))),
            "userId": currentUserId().map { JSON.string($0) } ?? .null,
            "anonymousId": .string(anonymousId()!),
            "context": .object(buildContext(store: state.store, device: platform.device(), app: state.app, sessionId: sessionId)),
        ]
        if isNewSession {
            var start = common
            start["messageId"] = .string(uuid())
            start["type"] = "track"
            start["event"] = .string(AutoEvents.sessionStart)
            start["properties"] = .object([:])
            deliver(start)
        }
        common.merge(fields) { _, new in new }
        deliver(common)
        // Events can trigger journeys that send an in-app message.
        let type = common["type"]?.string
        if consent == .granted,
           type == "screen" || (type == "track" && !(common["event"]?.string ?? "").hasPrefix(inAppEventPrefix))
        {
            refreshAfterMessageId = common["messageId"]?.string
        }
    }

    private func deliver(_ message: [String: JSON]) {
        logger.debug("Queued \(JSON.object(message).serialized())")
        if consent == .pending {
            if heldForConsent.count < maxBuffered { heldForConsent.append(message) }
            return
        }
        state!.queue.enqueue(message)
    }
}
