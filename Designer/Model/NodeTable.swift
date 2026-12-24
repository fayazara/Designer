import Foundation

/// Every layer of a document, by id.
///
/// A plain dictionary of layers has to copy all of them when one changes after a snapshot was
/// taken, and snapshots are taken all the time: for undo, saving, version history and drawing.
/// Here layers sit in boxes spread over small shards, all copy-on-write, so a snapshot costs
/// nothing and the next change copies one shard's references and the one layer it touches.
/// Two snapshots can also be compared quickly, by skipping everything they still share.
nonisolated struct NodeTable: Sendable {
    /// Changed only while nothing else refers to it, which is what makes sharing it safe.
    fileprivate final class Box: @unchecked Sendable {
        /// Nil only for the moment in which a caller removes the layer.
        var node: Node?
        init(_ node: Node?) { self.node = node }
    }

    fileprivate final class Shard: @unchecked Sendable {
        var boxes: [UUID: Box]
        init(_ boxes: [UUID: Box] = [:]) { self.boxes = boxes }
    }

    private static let shardCount = 1024
    private static let noShards = [Shard?](repeating: nil, count: shardCount)

    fileprivate var shards = noShards
    private(set) var count = 0

    init() {}

    var isEmpty: Bool { count == 0 }

    /// Mixes several bytes, so ids that aren't random still spread out.
    @inline(__always)
    private static func shard(_ id: UUID) -> Int {
        let u = id.uuid
        return Int(u.0 ^ u.3 ^ u.5 ^ u.10) | Int((u.13 ^ u.15) & 3) << 8
    }

    func contains(_ id: UUID) -> Bool { shards[Self.shard(id)]?.boxes[id] != nil }

    subscript(id: UUID) -> Node? {
        // Lends the layer instead of copying it: reading one property stays cheap.
        _read {
            if let box = shards[Self.shard(id)]?.boxes[id] { yield box.node } else { yield nil }
        }
        _modify {
            let i = Self.shard(id)
            if shards[i]?.boxes[id] == nil {
                var node: Node?
                yield &node
                if let node { insert(node, id, in: i) }
            } else {
                let box = uniqueBox(id, in: i)
                defer {
                    if box.node == nil {
                        shards[i]!.boxes[id] = nil
                        count -= 1
                    }
                }
                yield &box.node
            }
        }
        set {
            let i = Self.shard(id)
            if let newValue {
                if shards[i]?.boxes[id] == nil { insert(newValue, id, in: i) } else { uniqueShard(i).boxes[id] = Box(newValue) }
            } else if shards[i]?.boxes[id] != nil {
                uniqueShard(i).boxes[id] = nil
                count -= 1
            }
        }
    }

    // Reading one property through the subscript copies the whole layer first. Walking the tree
    // needs just these, many times over.

    func parent(of id: UUID) -> UUID? { shards[Self.shard(id)]?.boxes[id]?.node?.parentID }
    func children(of id: UUID) -> [UUID] { shards[Self.shard(id)]?.boxes[id]?.node?.childIDs ?? [] }
    func kind(of id: UUID) -> NodeKind? { shards[Self.shard(id)]?.boxes[id]?.node?.kind }
    func isVisible(_ id: UUID) -> Bool? { shards[Self.shard(id)]?.boxes[id]?.node?.isVisible }
    func isBoolean(_ id: UUID) -> Bool {
        guard let box = shards[Self.shard(id)]?.boxes[id] else { return false }
        return box.node?.kind == .group && box.node?.booleanOp != nil
    }

    enum ComponentRole { case main, instance, set }
    func componentRole(of id: UUID) -> ComponentRole? {
        guard let box = shards[Self.shard(id)]?.boxes[id], box.node?.kind == .frame else { return nil }
        if box.node?.isComponent == true { return .main }
        if box.node?.componentID != nil { return .instance }
        return box.node?.isComponentSet == true ? .set : nil
    }

    /// Stores a layer and returns the one it replaced.
    @discardableResult
    mutating func updateValue(_ node: Node, forKey id: UUID) -> Node? {
        let old = self[id]
        self[id] = node
        return old
    }

    private mutating func insert(_ node: Node, _ id: UUID, in i: Int) {
        uniqueShard(i).boxes[id] = Box(node)
        count += 1
    }

    private mutating func uniqueShard(_ i: Int) -> Shard {
        if shards[i] == nil {
            shards[i] = Shard()
        } else if !isKnownUniquelyReferenced(&shards[i]) {
            shards[i] = Shard(shards[i]!.boxes)
        }
        return shards[i]!
    }

    private mutating func uniqueBox(_ id: UUID, in i: Int) -> Box {
        let shard = uniqueShard(i)
        if !isKnownUniquelyReferenced(&shard.boxes[id]) { shard.boxes[id] = Box(shard.boxes[id]!.node) }
        return shard.boxes[id]!
    }

    // MARK: Comparing

    /// Ids that were added, removed or changed between `old` and this table.
    func changes(since old: NodeTable) -> [UUID] {
        var out: [UUID] = []
        for i in 0..<Self.shardCount {
            let a = old.shards[i], b = shards[i]
            if a === b { continue }
            let before = a?.boxes ?? [:], after = b?.boxes ?? [:]
            if Self.compareInStep(before, after, into: &out) { continue }
            for (id, box) in after {
                guard let was = before[id] else { out.append(id); continue }
                if was !== box, was.node != box.node { out.append(id) }
            }
            for id in before.keys where after[id] == nil { out.append(id) }
        }
        return out
    }

    /// A shard copied for an edit keeps its layout until layers are added or removed, so both
    /// can usually be walked side by side without looking anything up.
    private static func compareInStep(_ before: [UUID: Box], _ after: [UUID: Box], into out: inout [UUID]) -> Bool {
        guard before.count == after.count else { return false }
        let start = out.count
        var b = after.makeIterator()
        for (id, was) in before {
            guard let (other, box) = b.next(), other == id else {
                out.removeSubrange(start...)
                return false
            }
            if was !== box, was.node != box.node { out.append(id) }
        }
        return true
    }

    /// True when both tables hold the very same unchanged layer, without comparing its contents.
    func sharesNode(_ id: UUID, with other: NodeTable) -> Bool {
        let i = Self.shard(id)
        guard let a = shards[i], let b = other.shards[i] else { return false }
        if a === b { return a.boxes[id] != nil }
        guard let x = a.boxes[id], let y = b.boxes[id] else { return false }
        return x === y
    }
}

nonisolated extension NodeTable: Equatable {
    static func == (a: NodeTable, b: NodeTable) -> Bool { a.count == b.count && a.changes(since: b).isEmpty }
}

nonisolated extension NodeTable: Sequence {
    struct Iterator: IteratorProtocol {
        private let shards: [Shard?]
        private var next_ = 0
        private var current: Dictionary<UUID, Box>.Iterator?

        fileprivate init(_ shards: [Shard?]) { self.shards = shards }

        mutating func next() -> (key: UUID, value: Node)? {
            while true {
                if let entry = current?.next() {
                    if let node = entry.value.node { return (entry.key, node) }
                    continue
                }
                guard next_ < shards.count else { return nil }
                current = shards[next_]?.boxes.makeIterator()
                next_ += 1
            }
        }
    }

    func makeIterator() -> Iterator { Iterator(shards) }
    var underestimatedCount: Int { count }

    var keys: Set<UUID> {
        var out = Set<UUID>(minimumCapacity: count)
        for case let shard? in shards { out.formUnion(shard.boxes.keys) }
        return out
    }

    struct Values: Sequence {
        fileprivate let table: NodeTable
        struct Iterator: IteratorProtocol {
            fileprivate var entries: NodeTable.Iterator
            mutating func next() -> Node? { entries.next()?.value }
        }
        func makeIterator() -> Iterator { Iterator(entries: table.makeIterator()) }
        var underestimatedCount: Int { table.count }
        var first: Node? { first { _ in true } }
    }

    var values: Values { Values(table: self) }
}

nonisolated extension NodeTable: ExpressibleByDictionaryLiteral {
    init(dictionaryLiteral elements: (UUID, Node)...) {
        self.init()
        for (id, node) in elements { self[id] = node }
    }
}
