import Foundation

/**
 The SDK's data for one prefix, held in memory and written through to
 storage as JSON. Memory is the source of truth: one app process uses the
 SDK at a time.
 */
final class Store {
    private let storage: KeyValueStorage
    private let prefix: String
    private let keys: [String]
    private var values: [String: String] = [:]
    private var persistent = true

    init(storage: KeyValueStorage, prefix: String, keys: [String]) {
        self.storage = storage
        self.prefix = prefix
        self.keys = keys
    }

    func load() {
        for key in keys {
            if let raw = storage.get(prefix + key) { values[key] = raw }
        }
    }

    /**
     Without consent nothing may be written to the device: switching off
     deletes this store's keys from storage and keeps values in memory only.
     Switching on writes the in-memory values out.
     */
    func setPersistent(_ next: Bool) {
        guard next != persistent else { return }
        persistent = next
        if next {
            for (key, raw) in values { storage.set(prefix + key, raw) }
        } else {
            for key in keys { storage.remove(prefix + key) }
        }
    }

    /// The stored value, or `.null` when there is none or it is unreadable.
    func get(_ key: String) -> JSON {
        guard let raw = values[key] else { return .null }
        return JSON.parse(raw) ?? .null
    }

    func set(_ key: String, _ value: JSON) {
        let raw = value.serialized()
        values[key] = raw
        if persistent { storage.set(prefix + key, raw) }
    }

    func remove(_ key: String) {
        values[key] = nil
        if persistent { storage.remove(prefix + key) }
    }
}

func uuid() -> String { UUID().uuidString.lowercased() }

/**
 A short, stable id for a destination (API host + write key), so queues and
 identities of different projects in one app never mix. FNV-1a, 32 bits, over
 UTF-16 code units: the same function as the web, React Native and Android
 SDKs.
 */
func destinationId(apiHost: String, writeKey: String) -> String {
    var host = apiHost
    while host.hasSuffix("/") { host.removeLast() }
    let input = "\(host.lowercased())|\(writeKey)"
    var hash: UInt32 = 0x811c_9dc5
    for unit in input.utf16 {
        hash ^= UInt32(unit)
        hash = hash &* 0x0100_0193
    }
    return String(format: "%08x", hash)
}
