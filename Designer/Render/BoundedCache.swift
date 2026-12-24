import Foundation

/// A small thread-safe cache for results that are cheap to keep and slow to recompute.
///
/// It holds two generations. When the newer one fills up the older one is dropped, and whatever
/// is used again moves back into the newer. So entries in use survive, where emptying a full
/// cache would make the next frame recompute everything at once.
nonisolated final class BoundedCache<Key: Hashable, Value>: @unchecked Sendable {
    private let lock = NSLock()
    private let generation: Int
    private var newer: [Key: Value] = [:]
    private var older: [Key: Value] = [:]

    /// `limit` is the most entries ever held.
    init(limit: Int) { generation = max(limit / 2, 1) }

    subscript(key: Key) -> Value? {
        get {
            lock.withLock {
                if let hit = newer[key] { return hit }
                guard let hit = older.removeValue(forKey: key) else { return nil }
                insert(hit, key)
                return hit
            }
        }
        set {
            lock.withLock {
                older[key] = nil
                if let newValue { insert(newValue, key) } else { newer[key] = nil }
            }
        }
    }

    private func insert(_ value: Value, _ key: Key) {
        if newer.count >= generation, newer[key] == nil {
            older = newer
            newer = [:]
        }
        newer[key] = value
    }

    var count: Int { lock.withLock { newer.count + older.count } }

    func removeAll() {
        lock.withLock { newer = [:]; older = [:] }
    }
}
