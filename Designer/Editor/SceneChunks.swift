import Foundation
import Synchronization

extension DesignPackage {
    /// One immutable comparison point per open file. Never clear dirty flags on save:
    /// cancellation, undo and overlapping snapshots can all change the next baseline.
    nonisolated final class Cache: Sendable {
        struct Baseline: Sendable {
            let nodes: NodeTable
            let chunks: [String: Chunk]
        }
        private let state = Mutex<Baseline?>(nil)

        func load() -> Baseline? { state.withLock { $0 } }
        func store(_ document: DesignDocument, chunks: [String: Chunk]) {
            let next = Baseline(nodes: document.nodes, chunks: chunks)
            state.withLock { $0 = next }
        }
    }

    nonisolated struct Chunk: Sendable {
        let ids: Set<UUID>
        let compressed: Data
        let length: Int

        /// Partition by UUID prefix so inserting, moving or deleting a layer doesn't
        /// shift the boundaries of unrelated groups. A small scene needs just one file.
        static func groups(_ ids: [UUID]) -> [String: [UUID]] {
            guard !ids.isEmpty else { return [:] }
            let limit = 512
            if ids.count <= limit { return ["all.json.lz4": ids] }
            var result: [String: [UUID]] = [:]
            for (prefix, group) in Dictionary(grouping: ids, by: { $0.uuid.0 >> 4 }) {
                if group.count <= limit {
                    result[String(format: "%x.json.lz4", prefix)] = group
                } else {
                    for (byte, bucket) in Dictionary(grouping: group, by: { $0.uuid.0 }) {
                        result[String(format: "%02x.json.lz4", byte)] = bucket
                    }
                }
            }
            return result
        }

        static func encode(_ ids: [UUID], nodes: NodeTable, previous: Cache.Baseline?,
                           encoder: JSONEncoder) throws -> (chunks: [String: Chunk], encoded: Int) {
            var chunks: [String: Chunk] = [:]
            var encoded = 0
            for (name, group) in groups(ids) {
                let members = Set(group)
                // Compare actual values, including indirect changes from layout and components.
                // The page roots and childIDs, not file order, determine stacking.
                if let previous, let old = previous.chunks[name], old.ids == members,
                   group.allSatisfy({ nodes.sharesNode($0, with: previous.nodes) || previous.nodes[$0] == nodes[$0] }) {
                    chunks[name] = old
                    continue
                }
                let bytes = try encoder.encode(group.compactMap { nodes[$0] })
                let compressed = try (bytes as NSData).compressed(using: .lz4) as Data
                chunks[name] = Chunk(ids: members, compressed: compressed, length: bytes.count)
                encoded += 1
            }
            return (chunks, encoded)
        }
    }
}
