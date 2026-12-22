import Foundation

let messagesPath = "/api/v1/srt/sdk/in-app/messages"
/// Our own in-app events never trigger a check for more messages.
let inAppEventPrefix = "in_app_"

/// Placement keys as the server accepts them.
func isPlacementKey(_ key: String) -> Bool {
    key.range(of: "^[a-z][a-z0-9_]{0,63}$", options: .regularExpression) != nil
}

/// A string or null; anything else makes the message unreadable.
private func optionalString(_ value: JSON) -> (ok: Bool, value: String?) {
    switch value {
    case .null: return (true, nil)
    case let .string(text): return (true, text)
    default: return (false, nil)
    }
}

/// A message from the server, or nil when it isn't one this SDK can show.
func toInAppMessage(_ raw: JSON) -> InAppMessage? {
    guard raw.object != nil,
          let messageId = raw["messageId"].string,
          let type = raw["type"].string.flatMap(InAppMessageType.init(rawValue:)),
          let placementKey = raw["placementKey"].string,
          let title = raw["title"].string,
          let body = raw["body"].string,
          let dismissible = raw["dismissible"].bool,
          let rawCtas = raw["ctas"].array
    else { return nil }
    let image = optionalString(raw["imageUrl"])
    let url = optionalString(raw["url"])
    guard image.ok, url.ok else { return nil }
    var ctas: [InAppCta] = []
    for entry in rawCtas {
        let link = optionalString(entry["url"])
        guard entry.object != nil, let label = entry["label"].string, link.ok else { return nil }
        ctas.append(InAppCta(label: label, url: link.value))
    }
    return InAppMessage(
        messageId: messageId,
        type: type,
        placementKey: placementKey,
        title: title,
        body: body,
        imageUrl: image.value,
        ctas: ctas,
        url: url.value,
        dismissible: dismissible,
        maxImpressions: raw["maxImpressions"].int.map { Int($0) },
        campaignUuid: raw["campaignUuid"].string,
        journeyUuid: raw["journeyUuid"].string
    )
}

/// Schemes that can run code or read the device: never opened.
private let refusedSchemes: Set<String> = ["javascript", "data", "file", "vbscript", "about", "blob"]

/**
 `url` if the app may open it: a web link or an app deep link (`myapp://cart`).
 Anything without a scheme, or with one that can run code or read the device,
 is refused.
 */
func safeLink(_ url: String?) -> String? {
    guard let trimmed = url?.trimmingCharacters(in: .whitespacesAndNewlines),
          let match = trimmed.range(of: "^[a-zA-Z][a-zA-Z0-9+.-]*:", options: .regularExpression)
    else { return nil }
    let scheme = String(trimmed[match].dropLast()).lowercased()
    return refusedSchemes.contains(scheme) ? nil : trimmed
}

/// An image URL the SDK will load: https only.
func safeImage(_ url: String?) -> String? {
    guard let trimmed = url?.trimmingCharacters(in: .whitespacesAndNewlines),
          trimmed.range(of: "^https://\\S+$", options: [.regularExpression, .caseInsensitive]) != nil
    else { return nil }
    return trimmed
}

private func encodeComponent(_ value: String) -> String {
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-._~")
    return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
}

func inAppRequest(apiHost: String, writeKey: String, placementKey: String, userId: String, userHash: String?) -> HttpRequest {
    var params = ["placement=\(encodeComponent(placementKey))", "userId=\(encodeComponent(userId))"]
    if let hash = userHash { params.append("userHash=\(encodeComponent(hash))") }
    return HttpRequest(
        method: "GET",
        url: "\(trimmedHost(apiHost))\(messagesPath)?\(params.joined(separator: "&"))",
        headers: ["Authorization": "Bearer \(writeKey)"],
        body: nil
    )
}

/// The messages in a response; throws when the request failed.
func readInAppResponse(_ response: HttpResponse) throws -> [InAppMessage] {
    let body = JSON.parse(response.body)
    guard response.ok else {
        // The server says why, e.g. a missing or wrong `userHash`.
        let reason = body?["error"]["message"].string.map { ": \($0)" } ?? ""
        throw TransportError.failed("In-app request failed (HTTP \(response.status))\(reason)")
    }
    return (body?["results"]["messages"].array ?? []).compactMap(toInAppMessage)
}
