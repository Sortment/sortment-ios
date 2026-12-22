import Foundation

enum Limits {
    static let maxBatchSize = 100
    static let maxMessageBytes = 32 * 1024
    /// Below the server's 500 KB, leaving room for the envelope.
    static let maxBatchBytes = 480 * 1024
}

let batchPath = "/api/v1/srt/sdk/batch"
let queueKey = "queue"
private let maxBackoffMs: Double = 60000

struct QueueConfig {
    let apiHost: String
    let writeKey: String
    let flushAt: Int
    let flushIntervalMs: Int64
    let maxQueueSize: Int
    let maxRetries: Int
}

func isPermanentFailure(_ status: Int) -> Bool {
    (400...499).contains(status) && status != 408 && status != 429
}

func trimmedHost(_ host: String) -> String {
    var trimmed = host
    while trimmed.hasSuffix("/") { trimmed.removeLast() }
    return trimmed
}

/**
 Messages waiting to be sent, kept on the device so they survive restarts and
 offline periods. Sends a batch when `flushAt` messages are waiting or
 `flushIntervalMs` after the first, and retries failures with exponential
 backoff. One send at a time.
 */
final class EventQueue {
    private struct Item {
        let message: [String: JSON]
        let attempts: Int
    }

    private let store: Store
    private let config: QueueConfig
    private let platform: Platform
    private let logger: Logger
    private let canSend: () -> Bool
    /// Called with the message ids of each batch the server accepted.
    private let onSent: (Set<String>) -> Void
    private let random: () -> Double

    private var items: [Item]
    private var timer: Cancelable?
    private var sending = false
    private var waiting: [() -> Void] = []
    private var consecutiveFailures = 0
    /// After a failed send, no automatic send before this time, even when new messages reach `flushAt`.
    private var retryAt: Int64 = 0

    init(
        store: Store,
        config: QueueConfig,
        platform: Platform,
        logger: Logger,
        canSend: @escaping () -> Bool,
        onSent: @escaping (Set<String>) -> Void,
        random: @escaping () -> Double = { Double.random(in: 0..<1) }
    ) {
        self.store = store
        self.config = config
        self.platform = platform
        self.logger = logger
        self.canSend = canSend
        self.onSent = onSent
        self.random = random
        items = (store.get(queueKey).array ?? []).compactMap { entry in
            guard let message = entry["message"].object else { return nil }
            return Item(message: message, attempts: Int(entry["attempts"].int ?? 0))
        }
    }

    var size: Int { items.count }

    /// The queued messages, oldest first. For tests.
    var messages: [[String: JSON]] { items.map { $0.message } }

    func enqueue(_ message: [String: JSON]) {
        let bytes = byteLength(JSON.object(message).serialized())
        if bytes > Limits.maxMessageBytes {
            logger.error("Dropped \"\(message["type"]?.string ?? "")\" message: it is \(bytes) bytes, the limit is \(Limits.maxMessageBytes).")
            return
        }
        items.append(Item(message: message, attempts: 0))
        let overflow = items.count - config.maxQueueSize
        if overflow > 0 {
            items.removeFirst(overflow)
            logger.warn("Queue full: dropped the \(overflow) oldest.")
        }
        save()
        if items.count >= config.flushAt && platform.scheduler.now() >= retryAt {
            flush()
        } else {
            schedule(afterMs: config.flushIntervalMs)
        }
    }

    /// Sends everything queued; `done` runs once the queue has been tried.
    func flush(_ done: (() -> Void)? = nil) {
        if let done = done { waiting.append(done) }
        if sending { return }
        cancelTimer()
        drain()
    }

    func clear() {
        cancelTimer()
        items = []
        save()
    }

    func stop() { cancelTimer() }

    private func drain() {
        guard !items.isEmpty, canSend() else {
            finish()
            return
        }
        sending = true
        sendBatch { [weak self] ok in
            guard let self = self else { return }
            self.sending = false
            if ok {
                self.drain()
            } else {
                let delay = min(1000 * pow(2, Double(self.consecutiveFailures)), maxBackoffMs)
                let jittered = Int64(delay * (0.5 + self.random() / 2))
                self.retryAt = self.platform.scheduler.now() + jittered
                self.cancelTimer()
                self.schedule(afterMs: jittered)
                self.finish()
            }
        }
    }

    private func finish() {
        let callbacks = waiting
        waiting = []
        callbacks.forEach { $0() }
    }

    private func sendBatch(_ done: @escaping (Bool) -> Void) {
        let (body, count) = buildBody()
        let ids = Set(items.prefix(count).compactMap { $0.message["messageId"]?.string })
        let request = HttpRequest(
            method: "POST",
            url: trimmedHost(config.apiHost) + batchPath,
            headers: ["Content-Type": "application/json", "Authorization": "Bearer \(config.writeKey)"],
            body: body
        )
        platform.transport.send(request) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case let .failure(error):
                self.logger.warn("Send failed, will retry: \(error)")
                done(self.recordFailure(ids))
            case let .success(response) where response.ok:
                self.consecutiveFailures = 0
                self.retryAt = 0
                self.logRejected(response.body)
                self.remove(ids)
                self.onSent(ids)
                done(true)
            case let .success(response) where isPermanentFailure(response.status):
                self.consecutiveFailures = 0
                self.retryAt = 0
                self.logger.error(
                    "Sortment rejected \(ids.count) event(s) with HTTP \(response.status). Check the write key; app keys must not be limited to web origins. \(response.body.prefix(500))"
                )
                self.remove(ids)
                done(true)
            case let .success(response):
                self.logger.warn("HTTP \(response.status), will retry.")
                done(self.recordFailure(ids))
            }
        }
    }

    /// Counts a failed send. Always false: stop draining and back off.
    private func recordFailure(_ ids: Set<String>) -> Bool {
        consecutiveFailures += 1
        let before = items.count
        items = items
            .map { ids.contains($0.message["messageId"]?.string ?? "") ? Item(message: $0.message, attempts: $0.attempts + 1) : $0 }
            .filter { $0.attempts < config.maxRetries }
        if items.count < before {
            logger.warn("Dropped \(before - items.count) event(s) after \(config.maxRetries) failed sends.")
        }
        save()
        return false
    }

    /// The server accepts a batch even when some messages are invalid.
    private func logRejected(_ body: String) {
        guard let results = JSON.parse(body)?["results"]["results"].array else { return }
        for result in results where result["status"].string == "rejected" {
            let id = result["messageId"].string ?? "#\(result["index"].int ?? -1)"
            logger.error("Event \(id) was rejected: \(result["error"].string ?? "")")
        }
    }

    private func buildBody() -> (String, Int) {
        let sentAt = JSON.string(isoTimestamp(Date(timeIntervalSince1970: Double(platform.scheduler.now()) / 1000)))
        var batch: [JSON] = []
        var bytes = byteLength(JSON.object(["batch": .array([]), "sentAt": sentAt]).serialized())
        let limit = min(config.flushAt, Limits.maxBatchSize)
        for item in items {
            let messageBytes = byteLength(JSON.object(item.message).serialized()) + 1
            if batch.count >= limit || bytes + messageBytes > Limits.maxBatchBytes { break }
            batch.append(.object(item.message))
            bytes += messageBytes
        }
        return (JSON.object(["batch": .array(batch), "sentAt": sentAt]).serialized(), batch.count)
    }

    private func remove(_ ids: Set<String>) {
        items.removeAll { ids.contains($0.message["messageId"]?.string ?? "") }
        save()
    }

    private func schedule(afterMs delay: Int64) {
        guard timer == nil else { return }
        timer = platform.scheduler.schedule(afterMs: delay) { [weak self] in
            self?.timer = nil
            self?.flush()
        }
    }

    private func cancelTimer() {
        timer?.cancel()
        timer = nil
    }

    private func save() {
        if items.isEmpty {
            store.remove(queueKey)
        } else {
            store.set(queueKey, .array(items.map { ["message": .object($0.message), "attempts": .int(Int64($0.attempts))] }))
        }
    }
}
