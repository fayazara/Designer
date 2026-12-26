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
    /// How far a change on this page can alter pixels beyond itself.
    private(set) var blurReach: CGFloat = 0
    /// The page has a visible mask. Masked content must stay off the GPU fast path.
    private(set) var hasMasks = false

    init(_ doc: DesignDocument, page: Int) {
        func build(_ ids: [UUID], parent: UUID?) {
            grids[parent] = Self.grid(ids, in: doc)
            for id in ids {
                guard let n = doc.nodes[id] else { continue }
                if parent == nil && n.kind == .frame { frames.append(id) }
                if n.isActiveMask { hasMasks = true }
                blurReach = max(blurReach, n.blurReach)
                if !n.childIDs.isEmpty { build(n.childIDs, parent: id) }
            }
        }
        build(doc.pages[page].rootIDs, parent: nil)
    }

    /// Brings the index in line with an edit that changed `ids`, rebuilding only the lists whose
    /// layers were added, removed or reordered.
    func update(_ ids: [UUID], from old: DesignDocument, oldPage: Int, to new: DesignDocument, page: Int) {
        let roots = new.pages[page].rootIDs
        let rootsChanged = roots != old.pages[oldPage].rootIDs
        var rebuilt = Set<UUID?>()
        if rootsChanged { rebuilt.insert(nil) }
        var lostMask = false, gainedMask = false, kindChanged = false, lostReach = false
        for id in ids {
            let a = old.nodes[id], b = new.nodes[id]
            if a?.isActiveMask == true, b?.isActiveMask != true { lostMask = true }
            if b?.isActiveMask == true, a?.isActiveMask != true { gainedMask = true }
            if a?.kind != b?.kind { kindChanged = true }
            if let reach = a?.blurReach, reach > 0, reach >= blurReach, reach > b?.blurReach ?? 0 { lostReach = true }
            guard let b else { grids[id] = nil; continue }
            blurReach = max(blurReach, b.blurReach)
            if a?.childIDs != b.childIDs { rebuilt.insert(id) }
        }
        for parent in rebuilt {
            grids[parent] = Self.grid(parent.map { new.nodes[$0]?.childIDs ?? [] } ?? roots, in: new)
        }
        for id in ids {
            guard let node = new.nodes[id], !rebuilt.contains(node.parentID),
                  let i = grids[node.parentID]?.order[id] else { continue }
            grids[node.parentID]?.update(node, at: i)
        }
        if rootsChanged || kindChanged { frames = roots.filter { new.nodes[$0]?.kind == .frame } }
        if lostReach {
            func reach(_ ids: [UUID]) -> CGFloat {
                ids.reduce(0) { most, id in new.nodes[id].map { max(most, $0.blurReach, reach($0.childIDs)) } ?? most }
            }
            blurReach = reach(roots)
        }
        if lostMask || (gainedMask && !hasMasks) {
            func search(_ ids: [UUID]) -> Bool {
                ids.contains { id in new.nodes[id].map { $0.isActiveMask || search($0.childIDs) } ?? false }
            }
            hasMasks = search(roots)
        }
    }

    /// Short lists are quicker to walk than to look up.
    private static func grid(_ ids: [UUID], in doc: DesignDocument) -> Grid? {
        guard ids.count >= 64 else { return nil }
        var grid = Grid(ids, doc: doc)
        for (i, id) in ids.enumerated() { if let n = doc.nodes[id] { grid.update(n, at: i) } }
        return grid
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
        let pad = visualOutset + glyphOutset + 1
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
    private let texts: BoundedCache<UUID, (Node, TextLayout.LineLayout)>
    private let outlines: BoundedCache<UUID, Entry>

    init(outlines: Int = 16384, texts: Int = 512) {
        self.outlines = BoundedCache(limit: outlines)
        self.texts = BoundedCache(limit: texts)
    }

    func lineLayout(_ n: Node) -> TextLayout.LineLayout {
        if let (source, layout) = texts[n.id], source.text == n.text, source.textStyle == n.textStyle, source.textRuns == n.textRuns,
           source.width == n.width, source.height == n.height, source.fills == n.fills { return layout }
        let layout = TextLayout.layout(n)
        texts[n.id] = (n, layout)
        return layout
    }

    func path(_ n: Node) -> CGPath {
        if let entry = outlines[n.id], entry.matches(n) { return entry.path }
        let path = ShapeGeometry.path(for: n)
        outlines[n.id] = Entry(source: n, path: path)
        return path
    }

    func purge() {
        texts.removeAll()
        outlines.removeAll()
    }
}
