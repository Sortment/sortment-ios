import Foundation

/**
 A JSON value. Messages, stored data and server answers are all `JSON`, so
 what the SDK sends is exactly what was built, and tests can compare it.
 */
enum JSON: Equatable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSON])
    case object([String: JSON])

    // MARK: Reading

    var string: String? {
        if case let .string(value) = self { return value }
        return nil
    }

    /// A non-empty string: FCM and some libraries send absent values as "".
    var nonEmptyString: String? {
        guard let value = string, !value.isEmpty else { return nil }
        return value
    }

    var bool: Bool? {
        if case let .bool(value) = self { return value }
        return nil
    }

    var int: Int64? {
        switch self {
        case let .int(value): return value
        case let .double(value) where value == value.rounded() && abs(value) < 9e15: return Int64(value)
        default: return nil
        }
    }

    var object: [String: JSON]? {
        if case let .object(value) = self { return value }
        return nil
    }

    var array: [JSON]? {
        if case let .array(value) = self { return value }
        return nil
    }

    var isNull: Bool { self == .null }

    subscript(key: String) -> JSON {
        object?[key] ?? .null
    }

    // MARK: From Swift values

    /// Converts a value from the app (`[String: Any]` properties and traits).
    init(any value: Any?, depth: Int = 0) {
        guard let value = value, depth < 64 else {
            self = .null
            return
        }
        // `Any` can hold an Optional: unwrap it.
        let mirror = Mirror(reflecting: value)
        if mirror.displayStyle == .optional {
            self = JSON(any: mirror.children.first?.value, depth: depth + 1)
            return
        }
        switch value {
        case let json as JSON: self = json
        case is NSNull: self = .null
        case let text as String: self = .string(text)
        case let text as Substring: self = .string(String(text))
        // Exact types first: `as Bool` would also match an NSNumber 1 or 0.
        case let flag as Bool where type(of: value) == Bool.self: self = .bool(flag)
        case let number as NSNumber where type(of: value) is NSNumber.Type:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .bool(number.boolValue)
            } else if CFNumberIsFloatType(number) {
                self = .double(number.doubleValue)
            } else {
                self = .int(number.int64Value)
            }
        case let number as Int: self = .int(Int64(number))
        case let number as Int64: self = .int(number)
        case let number as Int32: self = .int(Int64(number))
        case let number as UInt: self = number <= UInt(Int64.max) ? .int(Int64(number)) : .double(Double(number))
        case let number as Double: self = .double(number)
        case let number as Float: self = .double(Double(number))
        case let number as Decimal: self = .double(NSDecimalNumber(decimal: number).doubleValue)
        case let date as Date: self = .string(isoTimestamp(date))
        case let url as URL: self = .string(url.absoluteString)
        case let list as [Any?]: self = .array(list.map { JSON(any: $0, depth: depth + 1) })
        case let map as [String: Any?]:
            self = .object(map.mapValues { JSON(any: $0, depth: depth + 1) })
        case let map as [AnyHashable: Any?]:
            var result: [String: JSON] = [:]
            for (key, item) in map { result[String(describing: key.base)] = JSON(any: item, depth: depth + 1) }
            self = .object(result)
        default: self = .string(String(describing: value))
        }
    }

    static func object(any value: [String: Any]) -> [String: JSON] {
        value.mapValues { JSON(any: $0) }
    }

    /// The value as Foundation types, for the app (e.g. `InAppMessage` data).
    var foundationValue: Any {
        switch self {
        case .null: return NSNull()
        case let .bool(value): return value
        case let .int(value): return value
        case let .double(value): return value
        case let .string(value): return value
        case let .array(value): return value.map { $0.foundationValue }
        case let .object(value): return value.mapValues { $0.foundationValue }
        }
    }

    // MARK: Text

    /// Compact JSON with sorted keys.
    func serialized() -> String {
        var out = ""
        write(into: &out, depth: 0)
        return out
    }

    private func write(into out: inout String, depth: Int) {
        guard depth < 64 else {
            out += "null"
            return
        }
        switch self {
        case .null: out += "null"
        case let .bool(value): out += value ? "true" : "false"
        case let .int(value): out += String(value)
        case let .double(value):
            if !value.isFinite {
                out += "null"
            } else if value == value.rounded() && abs(value) < 1e15 {
                out += String(Int64(value))
            } else {
                out += String(value)
            }
        case let .string(value): JSON.writeString(value, into: &out)
        case let .array(items):
            out += "["
            for (index, item) in items.enumerated() {
                if index > 0 { out += "," }
                item.write(into: &out, depth: depth + 1)
            }
            out += "]"
        case let .object(map):
            out += "{"
            for (index, key) in map.keys.sorted().enumerated() {
                if index > 0 { out += "," }
                JSON.writeString(key, into: &out)
                out += ":"
                map[key]!.write(into: &out, depth: depth + 1)
            }
            out += "}"
        }
    }

    private static func writeString(_ value: String, into out: inout String) {
        out += "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if scalar.value < 0x20 || scalar.value == 0x2028 || scalar.value == 0x2029 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        out += "\""
    }

    /// Parses JSON text; nil when it is not JSON.
    static func parse(_ text: String) -> JSON? {
        guard let data = text.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        else { return nil }
        return JSON(foundation: value)
    }

    static func parse(_ data: Data) -> JSON? {
        guard let value = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return nil }
        return JSON(foundation: value)
    }

    private init(foundation value: Any) {
        switch value {
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .bool(number.boolValue)
            } else if CFNumberIsFloatType(number) {
                self = .double(number.doubleValue)
            } else {
                self = .int(number.int64Value)
            }
        case let text as String: self = .string(text)
        case let list as [Any]: self = .array(list.map { JSON(foundation: $0) })
        case let map as [String: Any]: self = .object(map.mapValues { JSON(foundation: $0) })
        default: self = .null
        }
    }
}

extension JSON: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral,
    ExpressibleByFloatLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByNilLiteral
{
    init(stringLiteral value: String) { self = .string(value) }
    init(integerLiteral value: Int64) { self = .int(value) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
    init(floatLiteral value: Double) { self = .double(value) }
    init(arrayLiteral elements: JSON...) { self = .array(elements) }
    init(dictionaryLiteral elements: (String, JSON)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, last in last }))
    }

    init(nilLiteral _: ()) { self = .null }
}

/// UTF-8 size, as the server counts it.
func byteLength(_ value: String) -> Int { value.utf8.count }

/// ISO-8601 in UTC with milliseconds, like JavaScript's toISOString.
func isoTimestamp(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "UTC")
    formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"
    return formatter.string(from: date)
}
