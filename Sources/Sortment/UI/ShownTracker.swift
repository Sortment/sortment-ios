import Foundation

/**
 Tells the SDK when a message comes on screen and leaves it, on the main
 thread. A message that leaves and comes back within `graceSeconds` (a
 rotation, a list reload) stays on screen: one impression, not two.
 */
final class ShownTracker {
    private let graceSeconds: TimeInterval
    private let report: (InAppMessage, Bool) -> Void
    private var counts: [String: Int] = [:]
    private var pendingHides: [String: DispatchWorkItem] = [:]

    init(graceSeconds: TimeInterval = 1, report: @escaping (InAppMessage, Bool) -> Void) {
        self.graceSeconds = graceSeconds
        self.report = report
    }

    static let shared = ShownTracker { message, visible in Sortment.inAppShown(message, visible: visible) }

    func show(_ message: InAppMessage) {
        let count = counts[message.messageId] ?? 0
        counts[message.messageId] = count + 1
        if count > 0 { return }
        if let pending = pendingHides.removeValue(forKey: message.messageId) {
            pending.cancel()
            return
        }
        report(message, true)
    }

    func hide(_ message: InAppMessage) {
        let left = (counts[message.messageId] ?? 1) - 1
        if left > 0 {
            counts[message.messageId] = left
            return
        }
        counts[message.messageId] = nil
        let hide = DispatchWorkItem { [weak self] in
            self?.pendingHides[message.messageId] = nil
            self?.report(message, false)
        }
        pendingHides[message.messageId] = hide
        DispatchQueue.main.asyncAfter(deadline: .now() + graceSeconds, execute: hide)
    }
}
