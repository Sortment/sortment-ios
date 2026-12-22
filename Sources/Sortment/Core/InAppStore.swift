import Foundation

/// Events may trigger journeys; their messages take a moment to arrive after the server received the event.
let eventRefreshDelayMs: Int64 = 8000

/// What the views show: the messages of every placement on screen.
struct InAppSnapshot: Equatable {
    /// Placement key → its messages, highest priority first.
    let messages: [String: [InAppMessage]]

    func banners(_ placementKey: String) -> [InAppMessage] {
        (messages[placementKey] ?? []).filter { $0.type == .banner }
    }

    private var all: [InAppMessage] {
        messages.keys.sorted().flatMap { messages[$0] ?? [] }
    }

    var toasts: [InAppMessage] { all.filter { $0.type == .toast } }

    /// One at a time: the others wait until it closes.
    var modal: InAppMessage? { all.first { $0.type == .modal } }

    static let empty = InAppSnapshot(messages: [:])
}

protocol InAppStoreDeps: AnyObject {
    /// The current user's messages for a placement; empty when there's no user.
    func load(_ placementKey: String, _ done: @escaping ([InAppMessage]) -> Void)
    /// True once this device recorded the message's view limit.
    func seenEnough(_ message: InAppMessage) -> Bool
    /// Records what the user did. A click or dismissal closes the message.
    func record(_ message: InAppMessage, _ action: InAppAction)
    /// Opens a web link or deep link.
    func open(_ url: String)
}

/**
 In-app state: which placements are on screen, what each one shows, and when
 to look for new messages:
 - when a placement is shown, and when the user changes;
 - when the app becomes active again;
 - a few seconds after events reached the server (they may trigger a journey);
 - on a slow poll while the app is active.

 Runs on the SDK's queue; views get `InAppSnapshot`s.
 */
final class InAppStore {
    private let scheduler: Scheduler
    weak var deps: InAppStoreDeps?

    /// Placement key → how many views show it.
    private var mounted: [String: Int] = [:]
    private var messages: [String: [InAppMessage]] = [:]
    /// Clicked or dismissed since the app started: never shown again.
    private var closed: Set<String> = []
    /// Message id → how many views draw it right now.
    private var onScreen: [String: Int] = [:]
    private var listeners: [Int: (InAppSnapshot) -> Void] = [:]
    private var nextListener = 0
    private var inFlight: Set<String> = []
    /// Placements asked for again while being fetched.
    private var again: Set<String> = []
    private var pollTimer: Cancelable?
    private var eventTimer: Cancelable?
    private var pollIntervalMs: Int64 = 0
    private(set) var foreground = true

    init(scheduler: Scheduler) {
        self.scheduler = scheduler
    }

    @discardableResult
    func subscribe(_ listener: @escaping (InAppSnapshot) -> Void) -> () -> Void {
        let id = nextListener
        nextListener += 1
        listeners[id] = listener
        listener(snapshot())
        return { [weak self] in self?.listeners[id] = nil }
    }

    func snapshot() -> InAppSnapshot {
        InAppSnapshot(messages: messages.filter { mounted[$0.key] != nil })
    }

    /// A view started showing a placement. The first one fetches its messages.
    func mount(_ placementKey: String) {
        let count = mounted[placementKey] ?? 0
        mounted[placementKey] = count + 1
        if count == 0 { refreshPlacement(placementKey) }
    }

    func unmount(_ placementKey: String) {
        let left = (mounted[placementKey] ?? 1) - 1
        if left > 0 {
            mounted[placementKey] = left
            return
        }
        mounted[placementKey] = nil
        messages[placementKey] = nil
        emit()
    }

    /// A view drew a message. The first draw records an impression; drawing it again after it left the screen records another.
    func shown(_ message: InAppMessage) {
        let count = onScreen[message.messageId] ?? 0
        onScreen[message.messageId] = count + 1
        if count == 0 { deps?.record(message, .impression) }
    }

    func hidden(_ message: InAppMessage) {
        let left = (onScreen[message.messageId] ?? 1) - 1
        onScreen[message.messageId] = left > 0 ? left : nil
    }

    /// The user tapped a message or one of its buttons.
    func click(_ message: InAppMessage, url: String?) {
        deps?.record(message, .click)
        if let target = safeLink(url) { deps?.open(target) }
    }

    /// The user closed a message.
    func dismiss(_ message: InAppMessage) {
        deps?.record(message, .dismiss)
    }

    /// Takes a clicked or dismissed message off the screen for good.
    func markClosed(_ messageId: String) {
        guard closed.insert(messageId).inserted else { return }
        var changed = false
        for (key, list) in messages {
            let next = list.filter { $0.messageId != messageId }
            if next.count != list.count {
                messages[key] = next
                changed = true
            }
        }
        if changed { emit() }
    }

    /// Forgets everything shown: the user changed. Then looks again.
    func reset() {
        messages = [:]
        closed = []
        onScreen = [:]
        emit()
        refresh()
    }

    /// Takes every message off the screen and cancels the pending event refresh, without looking again: consent was denied.
    func clear() {
        eventTimer?.cancel()
        eventTimer = nil
        messages = [:]
        onScreen = [:]
        emit()
    }

    /// Looks for new messages in every placement on screen.
    func refresh() {
        for key in mounted.keys.sorted() { refreshPlacement(key) }
    }

    /// The server accepted a batch with an event that may trigger a journey: refresh when its message has had time to arrive.
    func afterEventsSent() {
        eventTimer?.cancel()
        eventTimer = scheduler.schedule(afterMs: eventRefreshDelayMs) { [weak self] in
            self?.eventTimer = nil
            self?.refresh()
        }
    }

    /// Starts polling; 0 turns it off.
    func start(pollIntervalSeconds: Int) {
        stop()
        pollIntervalMs = Int64(pollIntervalSeconds) * 1000
        schedulePoll()
    }

    func stop() {
        pollTimer?.cancel()
        eventTimer?.cancel()
        pollTimer = nil
        eventTimer = nil
        pollIntervalMs = 0
    }

    /// The app became active or went to the background.
    func setForeground(_ next: Bool) {
        let was = foreground
        foreground = next
        if next && !was { refresh() }
    }

    private func schedulePoll() {
        guard pollIntervalMs > 0 else { return }
        pollTimer = scheduler.schedule(afterMs: pollIntervalMs) { [weak self] in
            guard let self = self else { return }
            if self.foreground { self.refresh() }
            self.schedulePoll()
        }
    }

    /**
     Fetches a placement, or, while it is already being fetched, once more when
     that fetch is done: what triggered this call may have changed the answer.
     */
    private func refreshPlacement(_ key: String) {
        guard !inFlight.contains(key) else {
            again.insert(key)
            return
        }
        guard let deps = deps else { return }
        inFlight.insert(key)
        deps.load(key) { [weak self] loaded in
            guard let self = self else { return }
            if self.mounted[key] != nil {
                self.messages[key] = self.merge(key, loaded)
                self.emit()
            }
            self.inFlight.remove(key)
            if self.again.remove(key) != nil { self.refreshPlacement(key) }
        }
    }

    /**
     The fetched messages, minus closed ones and ones seen enough on this
     device. A message on screen stays until the user closes it, even when its
     own impression used up its limit and the server stopped sending it.
     */
    private func merge(_ key: String, _ loaded: [InAppMessage]) -> [InAppMessage] {
        let visible = { (message: InAppMessage) in self.onScreen[message.messageId] != nil }
        let next = loaded.filter { message in
            !closed.contains(message.messageId) && (visible(message) || !(deps?.seenEnough(message) ?? false))
        }
        let ids = Set(next.map { $0.messageId })
        let kept = (messages[key] ?? []).filter { visible($0) && !ids.contains($0.messageId) && !closed.contains($0.messageId) }
        return next + kept
    }

    private func emit() {
        let current = snapshot()
        for id in listeners.keys.sorted() { listeners[id]?(current) }
    }
}
