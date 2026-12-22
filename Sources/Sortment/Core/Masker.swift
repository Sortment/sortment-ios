import Foundation

let redacted = "[redacted]"

/// Matched anywhere in the key, once separators are removed.
private let sensitiveSubstrings = [
    "password", "passwd", "passcode", "secret", "token", "apikey", "accesskey", "privatekey",
    "authorization", "cookie", "creditcard", "cardnumber", "ccnumber", "securitycode",
]

/// Matched as whole words only: `pin` but not `shipping`.
private let sensitiveWords: Set<String> = ["pwd", "pin", "otp", "cvv", "cvc", "ssn", "iban", "auth", "cc"]

private let maxDepth = 10

/// `userPassword` → ["user", "password"]; `api-key` → ["api", "key"].
private func words(_ key: String) -> [String] {
    var spaced = ""
    var previous: Character?
    for character in key {
        if let last = previous, character.isUppercase, last.isLowercase || last.isNumber {
            spaced.append("_")
        }
        spaced.append(character)
        previous = character
    }
    var result: [String] = []
    var current = ""
    for scalar in spaced.lowercased().unicodeScalars {
        if ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) {
            current.unicodeScalars.append(scalar)
        } else if !current.isEmpty {
            result.append(current)
            current = ""
        }
    }
    if !current.isEmpty { result.append(current) }
    return result
}

/**
 Replaces the values of sensitive-looking keys (passwords, tokens, card
 numbers, …) with `[redacted]` before they leave the device. The same rules as
 the other Sortment SDKs.
 */
final class Masker {
    private let enabled: Bool
    private let extra: Set<String>

    init(enabled: Bool, extraKeys: [String]) {
        self.enabled = enabled
        extra = Set(extraKeys.map { $0.lowercased() })
    }

    func isSensitiveKey(_ key: String) -> Bool {
        guard enabled else { return false }
        if extra.contains(key.lowercased()) { return true }
        let parts = words(key)
        let compact = parts.joined()
        return sensitiveSubstrings.contains { compact.contains($0) } || parts.contains { sensitiveWords.contains($0) }
    }

    func maskObject(_ value: [String: JSON]) -> [String: JSON] {
        guard enabled else { return value }
        return mask(.object(value), depth: 0).object ?? value
    }

    private func mask(_ value: JSON, depth: Int) -> JSON {
        // Keys this deep aren't checked, so the whole object goes.
        guard depth <= maxDepth else {
            switch value {
            case .object, .array: return .string(redacted)
            default: return value
            }
        }
        switch value {
        case let .object(map):
            var masked: [String: JSON] = [:]
            for (key, item) in map {
                masked[key] = isSensitiveKey(key) ? .string(redacted) : mask(item, depth: depth + 1)
            }
            return .object(masked)
        case let .array(items):
            return .array(items.map { mask($0, depth: depth + 1) })
        default:
            return value
        }
    }

    /**
     Drops `user:password@`, and masks sensitive parameters in a URL's query and fragment
     (`#access_token=…`, `#/reset?token=…`). Works on the text, so custom
     schemes keep their exact form.
     */
    func maskUrl(_ rawUrl: String) -> String {
        guard enabled else { return rawUrl }
        let url = stripUserInfo(rawUrl)
        let hashAt = url.firstIndex(of: "#")
        let beforeHash = hashAt.map { String(url[..<$0]) } ?? url
        var result: String
        if let queryAt = beforeHash.firstIndex(of: "?") {
            result = String(beforeHash[...queryAt]) + maskQuery(String(beforeHash[beforeHash.index(after: queryAt)...]))
        } else {
            result = beforeHash
        }
        if let hashAt = hashAt {
            var fragment = String(url[url.index(after: hashAt)...])
            if let queryAt = fragment.firstIndex(of: "?") {
                fragment = String(fragment[...queryAt]) + maskQuery(String(fragment[fragment.index(after: queryAt)...]))
            } else if fragment.contains("=") {
                fragment = maskQuery(fragment)
            }
            result += "#" + fragment
        }
        return result
    }

    private static let encodedRedacted = "%5Bredacted%5D"

    private func maskQuery(_ query: String) -> String {
        query.components(separatedBy: "&").map { part in
            let rawKey = part.firstIndex(of: "=").map { String(part[..<$0]) } ?? part
            return isSensitiveKey(decodeComponent(rawKey)) ? "\(rawKey)=\(Masker.encodedRedacted)" : part
        }.joined(separator: "&")
    }
}

/// Drops the user name and password from a URL
/// (`https://alice:pw@shop.example.com/` → `https://shop.example.com/`).
func stripUserInfo(_ url: String) -> String {
    guard let match = url.range(of: "^\\s*[A-Za-z][A-Za-z0-9+.-]*://[^/?#\\\\]*@", options: .regularExpression),
          let schemeEnd = url.range(of: "://", range: match) else { return url }
    return String(url[..<schemeEnd.upperBound]) + String(url[match.upperBound...])
}

/// Decodes a query component (`+` is a space); the text as is when malformed.
func decodeComponent(_ text: String) -> String {
    let spaced = text.replacingOccurrences(of: "+", with: " ")
    return spaced.removingPercentEncoding ?? spaced
}

/// A query string's parameters in order, decoded.
func readParams(_ query: String) -> [(String, String)] {
    query.components(separatedBy: "&").filter { !$0.isEmpty }.map { part in
        guard let equals = part.firstIndex(of: "=") else { return (decodeComponent(part), "") }
        return (decodeComponent(String(part[..<equals])), decodeComponent(String(part[part.index(after: equals)...])))
    }
}
