import Foundation

/**
 What the SDK's core needs from the device. `ApplePlatform` provides the real
 one; tests provide fakes. Every callback runs on the scheduler's queue, the
 only place the SDK's state is touched.
 */
protocol Platform: AnyObject {
    var storage: KeyValueStorage { get }
    var transport: Transport { get }
    var scheduler: Scheduler { get }
    var logSink: LogSink { get }
    /// `ios` or `android`, as the push device registry expects.
    var pushPlatform: String { get }
    /// What the app can show in a notification, as the push device registry expects (`rich_push_v1`).
    var pushCapabilities: [String] { get }
    /// Read when each message is built: the screen size and locale can change.
    func device() -> DeviceInfo
    /**
     The notification permission as `push_permission_changed` reports it
     (`granted`, `provisional`, `denied`, `not_determined`), or nil when it
     can't be read. `done` runs on the scheduler's queue.
     */
    func pushPermission(_ done: @escaping (String?) -> Void)
    /// The notifications the extension saw arrive, kept in `appGroup`, oldest first; forgets them.
    func takeReceivedPushes(appGroup: String) -> [[String: String]]
}

struct DeviceInfo: Equatable {
    let osName: String
    let osVersion: String
    let manufacturer: String?
    let model: String?
    /// In points; nil before the app has a screen.
    let screenWidth: Int?
    let screenHeight: Int?
    let locale: String?
    let timezone: String?
}

/// Synchronous string storage, e.g. UserDefaults.
protocol KeyValueStorage: AnyObject {
    func get(_ key: String) -> String?
    func set(_ key: String, _ value: String)
    func remove(_ key: String)
}

final class Cancelable {
    private var action: (() -> Void)?

    init(_ action: @escaping () -> Void) { self.action = action }

    func cancel() {
        action?()
        action = nil
    }
}

protocol Scheduler: AnyObject {
    /// Milliseconds since 1970.
    func now() -> Int64
    func execute(_ task: @escaping () -> Void)
    func schedule(afterMs delay: Int64, _ task: @escaping () -> Void) -> Cancelable
}

struct HttpRequest {
    let method: String
    let url: String
    let headers: [String: String]
    let body: String?
}

struct HttpResponse {
    let status: Int
    let body: String
    var ok: Bool { (200...299).contains(status) }
}

enum TransportError: Error {
    case failed(String)
}

protocol Transport: AnyObject {
    /// Sends off the SDK's queue; `completion` runs on the scheduler's queue.
    func send(_ request: HttpRequest, completion: @escaping (Result<HttpResponse, Error>) -> Void)
}

enum LogLevel { case debug, warn, error }

protocol LogSink: AnyObject {
    func log(_ level: LogLevel, _ message: String)
}

/// Errors always reach the log; debug and warnings only with `debug` on.
final class Logger {
    private let sink: LogSink
    var debugEnabled = false

    init(_ sink: LogSink) { self.sink = sink }

    func debug(_ message: @autoclosure () -> String) {
        if debugEnabled { sink.log(.debug, message()) }
    }

    func warn(_ message: @autoclosure () -> String) {
        if debugEnabled { sink.log(.warn, message()) }
    }

    func error(_ message: String) {
        sink.log(.error, message)
    }
}
