import Foundation
import os.log
import SortmentExtension
#if canImport(UIKit)
import UIKit
#endif
#if canImport(UserNotifications)
import UserNotifications
#endif

private let defaultsSuite = "com.sortment.sdk"
private let requestTimeout: TimeInterval = 30
let sortmentLog = OSLog(subsystem: "com.sortment.sdk", category: "Sortment")

/// The SDK's queue: every change to its state happens here, in order.
final class DispatchScheduler: Scheduler {
    let queue = DispatchQueue(label: "com.sortment.sdk")

    func now() -> Int64 { Int64((Date().timeIntervalSince1970 * 1000).rounded()) }

    func execute(_ task: @escaping () -> Void) {
        queue.async(execute: task)
    }

    func schedule(afterMs delay: Int64, _ task: @escaping () -> Void) -> Cancelable {
        let item = DispatchWorkItem(block: task)
        queue.asyncAfter(deadline: .now() + .milliseconds(Int(max(0, delay))), execute: item)
        return Cancelable { item.cancel() }
    }
}

final class DefaultsStorage: KeyValueStorage {
    private let defaults: UserDefaults

    init() {
        defaults = UserDefaults(suiteName: defaultsSuite) ?? .standard
    }

    func get(_ key: String) -> String? { defaults.string(forKey: key) }

    func set(_ key: String, _ value: String) { defaults.set(value, forKey: key) }

    func remove(_ key: String) { defaults.removeObject(forKey: key) }
}

/// URLSession, with answers handed back on the SDK's queue.
final class SessionTransport: Transport {
    private let session: URLSession
    private let scheduler: Scheduler

    init(scheduler: Scheduler) {
        self.scheduler = scheduler
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        session = URLSession(configuration: configuration)
    }

    func send(_ request: HttpRequest, completion: @escaping (Result<HttpResponse, Error>) -> Void) {
        guard let url = URL(string: request.url) else {
            scheduler.execute { completion(.failure(TransportError.failed("Bad URL"))) }
            return
        }
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = request.method
        request.headers.forEach { urlRequest.setValue($0.value, forHTTPHeaderField: $0.key) }
        urlRequest.httpBody = request.body?.data(using: .utf8)
        session.dataTask(with: urlRequest) { [scheduler] data, response, error in
            let result: Result<HttpResponse, Error>
            if let error = error {
                result = .failure(error)
            } else if let http = response as? HTTPURLResponse {
                result = .success(HttpResponse(status: http.statusCode, body: data.flatMap { String(data: $0, encoding: .utf8) } ?? ""))
            } else {
                result = .failure(TransportError.failed("No HTTP response"))
            }
            scheduler.execute { completion(result) }
        }.resume()
    }
}

final class OSLogSink: LogSink {
    func log(_ level: LogLevel, _ message: String) {
        switch level {
        case .debug: os_log("%{public}@", log: sortmentLog, type: .debug, message)
        case .warn: os_log("%{public}@", log: sortmentLog, type: .default, message)
        case .error: os_log("%{public}@", log: sortmentLog, type: .error, message)
        }
    }
}

/// What doesn't change while the app runs, read on the main thread when the SDK starts.
struct StaticDeviceInfo {
    let osName: String
    let osVersion: String
    let model: String?
    let screenWidth: Int?
    let screenHeight: Int?

    /// Main thread only.
    static func read() -> StaticDeviceInfo {
        #if canImport(UIKit) && !os(watchOS)
        let bounds = UIScreen.main.bounds
        return StaticDeviceInfo(
            osName: "ios",
            osVersion: UIDevice.current.systemVersion,
            model: hardwareModel() ?? UIDevice.current.model,
            screenWidth: bounds.width > 0 ? Int(bounds.width) : nil,
            screenHeight: bounds.height > 0 ? Int(bounds.height) : nil
        )
        #else
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return StaticDeviceInfo(
            osName: "macos",
            osVersion: "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)",
            model: hardwareModel(),
            screenWidth: nil,
            screenHeight: nil
        )
        #endif
    }

    /// E.g. `iPhone17,1`; the simulator reports the device it simulates.
    private static func hardwareModel() -> String? {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return simulated }
        var info = utsname()
        uname(&info)
        let model = withUnsafeBytes(of: &info.machine) { buffer in
            String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        }
        return model.isEmpty ? nil : model
    }
}

/// The `NSExtension` dictionaries of the app's embedded extensions.
private func extensionInfos(_ app: Bundle) -> [[String: Any]] {
    guard let plugIns = app.builtInPlugInsURL,
          let names = try? FileManager.default.contentsOfDirectory(atPath: plugIns.path)
    else { return [] }
    return names.filter { $0.hasSuffix(".appex") }.compactMap { name in
        Bundle(url: plugIns.appendingPathComponent(name))?.infoDictionary?["NSExtension"] as? [String: Any]
    }
}

/// Whether the app embeds a Notification Service Extension, which is what attaches images and registers buttons.
func hasNotificationServiceExtension(_ app: Bundle) -> Bool {
    extensionInfos(app).contains { $0["NSExtensionPointIdentifier"] as? String == "com.apple.usernotifications.service" }
}

/**
 Whether the app embeds a Notification Content Extension that draws
 Sortment's category (`sortment.content`), which is what shows a carousel
 or a countdown's live timer.
 The category may be one string or a list.
 */
func hasSortmentContentExtension(_ app: Bundle) -> Bool {
    extensionInfos(app).contains { info in
        guard info["NSExtensionPointIdentifier"] as? String == "com.apple.usernotifications.content-extension" else { return false }
        let category = (info["NSExtensionAttributes"] as? [String: Any])?["UNNotificationExtensionCategory"]
        let categories = (category as? [String]) ?? [category as? String].compactMap { $0 }
        return categories.contains(SortmentPushContent.contentCategory)
    }
}

/// What the app's extensions let it show, as the push device registry expects.
func appPushCapabilities(_ app: Bundle) -> [String] {
    var capabilities: [String] = []
    if hasNotificationServiceExtension(app) { capabilities.append(richPushCapability) }
    if hasSortmentContentExtension(app) { capabilities.append(contentsOf: [carouselCapability, countdownCapability]) }
    return capabilities
}

final class ApplePlatform: Platform {
    let scheduler: Scheduler
    let storage: KeyValueStorage = DefaultsStorage()
    let transport: Transport
    let logSink: LogSink = OSLogSink()
    let pushPlatform = "ios"
    let pushCapabilities = appPushCapabilities(Bundle.main)
    private let info: StaticDeviceInfo

    init(info: StaticDeviceInfo) {
        let scheduler = DispatchScheduler()
        self.scheduler = scheduler
        transport = SessionTransport(scheduler: scheduler)
        self.info = info
    }

    func device() -> DeviceInfo {
        DeviceInfo(
            osName: info.osName,
            osVersion: info.osVersion,
            manufacturer: "Apple",
            model: info.model,
            screenWidth: info.screenWidth,
            screenHeight: info.screenHeight,
            locale: Locale.preferredLanguages.first ?? Locale.current.identifier,
            timezone: TimeZone.current.identifier
        )
    }

    func pushPermission(_ done: @escaping (String?) -> Void) {
        #if canImport(UserNotifications) && !os(watchOS)
        let scheduler = self.scheduler
        // Needs an app bundle: unit tests on the command line have none.
        guard Bundle.main.bundleIdentifier != nil else {
            scheduler.execute { done(nil) }
            return
        }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let state = pushPermissionState(settings.authorizationStatus)
            scheduler.execute { done(state) }
        }
        #else
        scheduler.execute { done(nil) }
        #endif
    }

    func takeReceivedPushes(appGroup: String) -> [[String: String]] {
        guard let defaults = UserDefaults(suiteName: appGroup) else { return [] }
        return SortmentReceivedPushes.take(from: defaults)
    }
}

#if canImport(UserNotifications) && !os(watchOS)
/// iOS's authorization as `push_permission_changed` reports it.
func pushPermissionState(_ status: UNAuthorizationStatus) -> String? {
    switch status {
    case .authorized: return "granted"
    case .provisional: return "provisional"
    case .denied: return "denied"
    case .notDetermined: return "not_determined"
    default:
        // `.ephemeral` (App Clips) can show notifications.
        return "granted"
    }
}
#endif
