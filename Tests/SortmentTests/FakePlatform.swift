import Foundation
@testable import Sortment

/// Runs tasks at once, and timers when the test moves the clock.
final class FakeScheduler: Scheduler {
    private final class Timer {
        let at: Int64
        let task: () -> Void
        var cancelled = false

        init(at: Int64, task: @escaping () -> Void) {
            self.at = at
            self.task = task
        }
    }

    var time: Int64 = 1_700_000_000_000
    private var timers: [Timer] = []

    func now() -> Int64 { time }

    func execute(_ task: @escaping () -> Void) { task() }

    func schedule(afterMs delay: Int64, _ task: @escaping () -> Void) -> Cancelable {
        let timer = Timer(at: time + delay, task: task)
        timers.append(timer)
        return Cancelable { timer.cancelled = true }
    }

    func advance(_ ms: Int64) {
        let end = time + ms
        while let next = timers.filter({ !$0.cancelled && $0.at <= end }).min(by: { $0.at < $1.at }) {
            timers.removeAll { $0 === next }
            time = next.at
            next.task()
        }
        time = end
    }
}

final class MemoryStorage: KeyValueStorage {
    var values: [String: String] = [:]

    func get(_ key: String) -> String? { values[key] }

    func set(_ key: String, _ value: String) { values[key] = value }

    func remove(_ key: String) { values[key] = nil }
}

/// Holds requests until the test answers them.
final class FakeTransport: Transport {
    static let okBody = #"{"status":"ok","results":{"received":1,"queued":1,"results":[]}}"#

    final class Pending {
        let request: HttpRequest
        let completion: (Result<HttpResponse, Error>) -> Void

        init(request: HttpRequest, completion: @escaping (Result<HttpResponse, Error>) -> Void) {
            self.request = request
            self.completion = completion
        }

        var body: JSON { JSON.parse(request.body ?? "") ?? .null }
        var batch: [JSON] { body["batch"].array ?? [] }
        var events: [String?] { batch.map { $0["event"].string ?? $0["type"].string } }

        func respond(_ status: Int = 200, _ body: String = FakeTransport.okBody) {
            completion(.success(HttpResponse(status: status, body: body)))
        }
    }

    var pending: [Pending] = []
    /// Answers requests at once with this, when set.
    var autoRespond: ((HttpRequest) -> HttpResponse)?

    func send(_ request: HttpRequest, completion: @escaping (Result<HttpResponse, Error>) -> Void) {
        if let auto = autoRespond {
            completion(.success(auto(request)))
        } else {
            pending.append(Pending(request: request, completion: completion))
        }
    }

    func next() -> Pending { pending.removeFirst() }

    func respond(_ status: Int = 200, _ body: String = FakeTransport.okBody) {
        next().respond(status, body)
    }

    func fail() {
        next().completion(.failure(TransportError.failed("offline")))
    }
}

final class FakeLogSink: LogSink {
    var logs: [(LogLevel, String)] = []

    func log(_ level: LogLevel, _ message: String) { logs.append((level, message)) }
}

final class FakePlatform: Platform {
    let memory = MemoryStorage()
    let fakeTransport = FakeTransport()
    let clock = FakeScheduler()
    let sink = FakeLogSink()
    let pushPlatform = "ios"
    var pushCapabilities: [String] = []

    var storage: KeyValueStorage { memory }
    var transport: Transport { fakeTransport }
    var scheduler: Scheduler { clock }
    var logSink: LogSink { sink }

    func device() -> DeviceInfo {
        DeviceInfo(
            osName: "ios",
            osVersion: "26.5",
            manufacturer: "Apple",
            model: "iPhone18,1",
            screenWidth: 402,
            screenHeight: 874,
            locale: "en-US",
            timezone: "Asia/Kolkata"
        )
    }

    var errors: [String] { sink.logs.filter { $0.0 == .error }.map { $0.1 } }

    var permission: String? = "granted"
    /// What the extension kept, per app group.
    var receivedPushes: [String: [[String: String]]] = [:]

    func pushPermission(_ done: @escaping (String?) -> Void) {
        done(permission)
    }

    func takeReceivedPushes(appGroup: String) -> [[String: String]] {
        defer { receivedPushes[appGroup] = nil }
        return receivedPushes[appGroup] ?? []
    }
}
