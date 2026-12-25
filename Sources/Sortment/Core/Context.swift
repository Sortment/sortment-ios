import Foundation

let campaignKey = "campaign"
let libraryName = "sortment-ios"
let sdkVersion = "0.2.1"

/// UTM parameters and ad click ids, stored as `context.campaign`.
private let campaignParams = [
    "utm_source": "source",
    "utm_medium": "medium",
    "utm_campaign": "name",
    "utm_term": "term",
    "utm_content": "content",
    "gclid": "gclid",
    "fbclid": "fbclid",
    "msclkid": "msclkid",
]

/// Campaign parameters in a deep link, or nil when it has none.
func campaignFromUrl(_ url: String) -> [String: JSON]? {
    guard let queryStart = url.firstIndex(of: "?") else { return nil }
    let query = String(url[url.index(after: queryStart)...]).components(separatedBy: "#")[0]
    var campaign: [String: JSON] = [:]
    for (key, value) in readParams(query) {
        if let name = campaignParams[key], !value.isEmpty {
            campaign[name] = .string(String(value.prefix(255)))
        }
    }
    return campaign.isEmpty ? nil : campaign
}

func buildContext(store: Store, device: DeviceInfo, app: AppInfo?, sessionId: String?) -> [String: JSON] {
    var context: [String: JSON] = [
        "library": ["name": .string(libraryName), "version": .string(sdkVersion)],
        "os": ["name": .string(device.osName), "version": .string(device.osVersion)],
    ]
    if device.manufacturer != nil || device.model != nil {
        context["device"] = [
            "manufacturer": device.manufacturer.map { JSON.string($0) } ?? .null,
            "model": device.model.map { JSON.string($0) } ?? .null,
        ]
    }
    if let app = app {
        context["app"] = ["version": .string(app.version), "build": app.build.map { JSON.string($0) } ?? .null]
    }
    if let width = device.screenWidth, let height = device.screenHeight {
        context["screen"] = ["width": .int(Int64(width)), "height": .int(Int64(height))]
    }
    if let locale = device.locale { context["locale"] = .string(locale) }
    if let timezone = device.timezone { context["timezone"] = .string(timezone) }
    if let sessionId = sessionId { context["sessionId"] = .string(sessionId) }
    if let campaign = store.get(campaignKey).object { context["campaign"] = .object(campaign) }
    return context
}

let sessionKey = "session"

/**
 Sessions end after `timeoutMinutes` without an event. The session id goes in
 every event's context; a new session also sends `session_started`.
 */
final class SessionTracker {
    private let store: Store
    private let timeoutMinutes: Int

    init(store: Store, timeoutMinutes: Int) {
        self.store = store
        self.timeoutMinutes = timeoutMinutes
    }

    func touch(now: Int64) -> (id: String, isNew: Bool) {
        let stored = store.get(sessionKey)
        let storedId = stored["id"].string
        let lastActivity = stored["lastActivity"].int
        let isNew = storedId == nil || lastActivity == nil || now - lastActivity! > Int64(timeoutMinutes) * 60000
        let id = isNew ? uuid() : storedId!
        store.set(sessionKey, ["id": .string(id), "lastActivity": .int(now)])
        return (id, isNew)
    }

    func reset() { store.remove(sessionKey) }
}
