import Foundation

let devicesPath = "/api/v1/srt/sdk/push/devices"
let pushTokenKey = "push_token"
/// Tokens turned off with `disablePush` that the server hasn't confirmed yet.
let pushDisableKey = "push_disable"
let pushOpenedEvent = "push_opened"
/**
 Images and action buttons, drawn by the app's Notification Service
 Extension (`SortmentNotificationService`). Without one, iOS shows neither, so
 only apps that embed one say so.
 */
let richPushCapability = "rich_push_v1"
/**
 A carousel's cards, drawn by the app's Notification Content Extension
 (`SortmentNotificationViewController`) for Sortment's `sortment.content`
 category. Without one iOS shows the first card's image only.
 */
let carouselCapability = "carousel_v1"
/**
 A countdown's live timer, drawn by the same Notification Content Extension.
 Without one Sortment writes the end time into the message.
 */
let countdownCapability = "countdown_v1"

func pushTokenToJson(_ token: PushToken) -> JSON {
    ["provider": .string(token.provider.rawValue), "token": .string(token.token)]
}

func pushTokenFromJson(_ value: JSON) -> PushToken? {
    guard let provider = value["provider"].string.flatMap(PushProvider.init(rawValue:)),
          let token = value["token"].nonEmptyString
    else { return nil }
    return PushToken(provider: provider, token: token)
}

func pushTokensFromJson(_ value: JSON) -> [PushToken] {
    (value.array ?? []).compactMap(pushTokenFromJson)
}

struct PushDevice {
    let platform: String
    let anonymousId: String
    let userId: String?
    let appVersion: String?
    let capabilities: [String]
    /// For the delivery funnel's breakdowns.
    var osVersion: String? = nil
    var manufacturer: String? = nil
    var model: String? = nil
}

func pushRegistrationRequest(apiHost: String, writeKey: String, token: PushToken, device: PushDevice, enabled: Bool) -> HttpRequest {
    let body: JSON = [
        "provider": .string(token.provider.rawValue),
        "platform": .string(device.platform),
        "token": .string(token.token),
        "subscription": .null,
        "anonymousId": .string(device.anonymousId),
        "userId": device.userId.map { JSON.string($0) } ?? .null,
        "enabled": .bool(enabled),
        "appVersion": device.appVersion.map { JSON.string($0) } ?? .null,
        "sdkName": .string(libraryName),
        "sdkVersion": .string(sdkVersion),
        "capabilities": .array(device.capabilities.map { JSON.string($0) }),
        "osVersion": device.osVersion.map { JSON.string($0) } ?? .null,
        "deviceManufacturer": device.manufacturer.map { JSON.string($0) } ?? .null,
        "deviceModel": device.model.map { JSON.string($0) } ?? .null,
    ]
    return HttpRequest(
        method: "POST",
        url: trimmedHost(apiHost) + devicesPath,
        headers: ["Content-Type": "application/json", "Authorization": "Bearer \(writeKey)"],
        body: body.serialized()
    )
}

/**
 The Sortment fields of an opened notification's `userInfo`, or nil when
 Sortment didn't send it. Also looks one level down (`data`, `body`), where
 some libraries put the payload.
 */
func readSortmentPushData(_ data: JSON) -> [String: JSON]? {
    let candidates = [data, data["data"], data["body"]]
    guard let found = candidates.first(where: { $0["sortmentMessageId"].nonEmptyString != nil }) else { return nil }
    func field(_ key: String) -> JSON { found[key].nonEmptyString.map { JSON.string($0) } ?? .null }
    return [
        "sortmentMessageId": field("sortmentMessageId"),
        "campaignUuid": field("campaignUuid"),
        "journeyUuid": field("journeyUuid"),
        "url": field("url"),
    ]
}

/// The data key of Sortment's silent push (the daily uninstall check).
let silentPushKey = "sortmentSilent"

/**
 Whether a push is Sortment's silent uninstall check: a background push
 (`content-available`, no alert) with `sortmentSilent: "1"` and no
 `sortmentMessageId`, at the top or one level down. It only lets Sortment
 see the app is still installed; nothing is shown or recorded for it.
 */
func isSortmentSilentPush(_ data: JSON) -> Bool {
    [data, data["data"], data["body"]].contains { $0[silentPushKey].nonEmptyString == "1" }
}

/// An APNs device token as the hex string APNs expects.
func hexToken(_ data: Data) -> String {
    data.map { String(format: "%02x", $0) }.joined()
}

/// The Info.plist key naming the App Group the app shares with its Notification Service Extension.
let appGroupInfoKey = "SortmentAppGroup"
let pushReceivedEvent = "push_received"
let pushDismissedEvent = "push_dismissed"
let pushPermissionChangedEvent = "push_permission_changed"
/// The notification permission last seen, to tell when it changes.
let pushPermissionKey = "push_permission"
/// The last Sortment push received or opened, to credit a turn-off to.
let lastPushKey = "last_push"

/// The Sortment fields of a push, without its link, or nil when Sortment didn't send it.
func pushEventProperties(_ data: JSON) -> [String: JSON]? {
    guard var properties = readSortmentPushData(data), properties["sortmentMessageId"]?.string != nil else { return nil }
    properties.removeValue(forKey: "url")
    return properties
}

/// A push to remember as the last one: its Sortment fields and when it was seen.
func lastPushToJson(_ push: [String: JSON], at timestamp: String) -> JSON {
    .object([
        "sortmentMessageId": push["sortmentMessageId"] ?? .null,
        "campaignUuid": push["campaignUuid"] ?? .null,
        "journeyUuid": push["journeyUuid"] ?? .null,
        "at": .string(timestamp),
    ])
}

/**
 The properties of `push_permission_changed`, or nil when there is nothing
 to report: the permission is the one seen before, or wasn't seen before
 (the first read only records it).
 */
func pushPermissionChange(previous: String?, current: String, lastPush: JSON) -> [String: JSON]? {
    guard let previous = previous, previous != current else { return nil }
    func last(_ key: String) -> JSON { lastPush[key].nonEmptyString.map { JSON.string($0) } ?? .null }
    return [
        "previous": .string(previous),
        "current": .string(current),
        "lastSortmentMessageId": last("sortmentMessageId"),
        "lastCampaignUuid": last("campaignUuid"),
        "lastJourneyUuid": last("journeyUuid"),
        "lastPushAt": last("at"),
    ]
}
