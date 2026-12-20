import Foundation
import CoreGraphics

/// Broad phase shared by picking and tile rendering. Buckets store sibling indices,
/// so queries always preserve painter's order, including inside frames.
nonisolated final class SceneIndex {
    fileprivate struct Cell: Hashable { let x, y: Int }
    fileprivate struct Grid: Sendable {
        let span: CGFloat
        init(_ ids: [UUID], doc: DesignDocument) {
            // Dense icon sheets need much smaller cells than artboard layouts.
            let sample = ids.prefix(32).compactMap { doc.nodes[$0] }.map { max($0.width, $0.height) }.sorted()
            span = sample.isEmpty ? 256 : min(1024, max(32, 2 * sample[sample.count / 2]))
        }
        var cells: [Cell: Set<Int>] = [:]
        var large = Set<Int>()
        var order: [UUID: Int] = [:]
        var membership: [Int: [Cell]] = [:]

        func keys(_ r: CGRect) -> [Cell]? {
            guard !r.isNull, r.minX > -1e15, r.maxX < 1e15, r.minY > -1e15, r.maxY < 1e15 else { return nil }
            let x = Int(floor(r.minX / span)), y = Int(floor(r.minY / span))
            let right = Int(floor(r.maxX / span)), bottom = Int(floor(r.maxY / span))
            guard right - x < 64, bottom - y < 64, (right-x+1)*(bottom-y+1) <= 128 else { return nil }
            var result: [Cell] = []
            for j in y...bottom { for i in x...right { result.append(Cell(x: i, y: j)) } }
            return result
        }

        mutating func update(_ n: Node, at i: Int) {
            for cell in membership.removeValue(forKey: i) ?? [] {
                cells[cell]?.remove(i)
                if cells[cell]?.isEmpty == true { cells[cell] = nil }
            }
            large.remove(i)
            order[n.id] = i
            // Unclipped containers can have descendants outside their own geometry.
            guard n.kind != .group || n.isBoolean, n.kind != .frame || n.clipsContent,
                  let keys = keys(n.previewBounds) else { large.insert(i); return }
            membership[i] = keys
            for cell in keys { cells[cell, default: []].insert(i) }
        }

        func query(_ ids: [UUID], _ rect: CGRect) -> [UUID] {
            guard let keys = keys(rect) else { return ids }
            var matches = large
            for key in keys {
                if let indices = cells[key] { matches.formUnion(indices) }
                if matches.count > ids.count / 2 { return ids }
            }
            return matches.sorted().map { ids[$0] }
        }
    }

    private var grids: [UUID?: Grid] = [:]
    private(set) var frames: [UUID] = []
    /// Conservative until the next rebuild, so reducing a blur still clears its old footprint.
    private(set) var blurReach: CGFloat = 0
    /// The page has a visible mask. Masked content must stay off the GPU fast path.
    private(set) var hasMasks = false

    init(_ doc: DesignDocument, page: Int) {
        func build(_ ids: [UUID], parent: UUID?) {
            var grid = ids.count >= 64 ? Grid(ids, doc: doc) : nil
            for (i, id) in ids.enumerated() {
                guard let n = doc.nodes[id] else { continue }
                if parent == nil && n.kind == .frame { frames.append(id) }
                if n.isActiveMask { hasMasks = true }
                blurReach = max(blurReach, n.blurReach)
                grid?.update(n, at: i)
                if !n.childIDs.isEmpty { build(n.childIDs, parent: id) }
            }
            grids[parent] = grid
        }
        build(doc.pages[page].rootIDs, parent: nil)
    }

    func update(_ ids: [UUID], in doc: DesignDocument) {
        for id in ids {
            guard let node = doc.nodes[id] else { continue }
            blurReach = max(blurReach, node.blurReach)
            guard let i = grids[node.parentID]?.order[id] else { continue }
            grids[node.parentID]?.update(node, at: i)
        }
    }

    // Arrays, sets and dictionaries stay shared until an edit changes a grid.
    struct Snapshot: Sendable {
        fileprivate let grids: [UUID?: Grid]
        func candidates(_ ids: [UUID], parent: UUID?, in rect: CGRect) -> [UUID] {
            grids[parent]?.query(ids, rect) ?? ids
        }
    }

    var snapshot: Snapshot { Snapshot(grids: grids) }

    func candidates(_ ids: [UUID], parent: UUID?, in rect: CGRect) -> [UUID] {
        grids[parent]?.query(ids, rect) ?? ids
    }
}

extension Node {
    nonisolated var previewBounds: CGRect {
        let pad = visualOutset + 1
        return aabb.insetBy(dx: -pad, dy: -pad)
    }
}

/// The key includes only geometry, so a translation or paint edit reuses the path.
nonisolated final class PreviewPaths {
    private struct Entry {
        let source: Node
        let path: CGPath
        func matches(_ n: Node) -> Bool {
            source.kind == n.kind && source.width == n.width && source.height == n.height &&
            source.cornerRadius == n.cornerRadius && source.cornerRadii == n.cornerRadii && source.cornerSmoothing == n.cornerSmoothing && source.sides == n.sides &&
            source.innerRadius == n.innerRadius && source.arc == n.arc && source.path == n.path
        }
    }
    private var text: [UUID: (Node, TextLayout.LineLayout)] = [:]

    func lineLayout(_ n: Node) -> TextLayout.LineLayout {
        if let (source, layout) = text[n.id], source.text == n.text, source.textStyle == n.textStyle, source.textRuns == n.textRuns,
           source.width == n.width, source.height == n.height, source.fills == n.fills { return layout }
        let layout = TextLayout.layout(n)
        if text.count >= 256 { text.removeAll(keepingCapacity: true) }
        text[n.id] = (n, layout)
        return layout
    }

    func purge() {
        text.removeAll()
        entries.removeAll()
    }

    private var entries: [UUID: Entry] = [:]
    func path(_ n: Node) -> CGPath {
        if let entry = entries[n.id], entry.matches(n) { return entry.path }
        let path = ShapeGeometry.path(for: n)
        if entries.count >= 8192 { entries.removeAll(keepingCapacity: true) }
        entries[n.id] = Entry(source: n, path: path)
        return path
    }
}
