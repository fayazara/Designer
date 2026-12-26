import CoreGraphics
import Foundation

nonisolated struct Page: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var rootIDs: [UUID] = []
    var background = RGBA(hex: "F5F5F5")!
    /// Ruler guides; optional so older documents (which have none) still decode.
    var guides: [Guide]?
    /// Background of the Present window; nil uses the default. Optional so older documents decode.
    var presentationBackground: RGBA?
    /// Variable modes for everything on the page (collection id → mode id).
    var variableModes: [String: UUID]?
}

/// The whole file: pages, a flat node table and shared image assets.
nonisolated struct DesignDocument: Codable, Sendable {
    /// 2: overrides are kept per property (`Components.upgradeOverrides`).
    var version = 2
    var pages: [Page]
    var nodes = NodeTable()
    var assets: [UUID: Data] = [:]
    /// Shared colour, text and effect styles. Absent from older files.
    var styles = StyleLibrary()
    /// Stable identity that keys this document's version history (Application Support). Files
    /// saved before it existed get one on open, which the next save writes.
    var documentID = UUID()
    /// Shared libraries this document uses and their cached copies (see SharedLibrary.swift).
    var libraryUse = LibraryUsage()
    /// Set once the document has published itself as a library.
    var libraryPublish: LibraryPublishInfo?
    /// Named values with modes, e.g. light and dark (see Variables.swift).
    var variables = VariableLibrary()
    /// Comments pinned to the canvas (see Collaboration.swift).
    var comments: [DesignComment] = []
    /// What is being made, for whom and how it should feel: read by whoever designs here next.
    var brief: String?
    /// When design and code last agreed.
    var codeSync: CodeSyncPoint?

    init() {
        pages = [Page(name: "Page 1")]
    }

    private enum CodingKeys: String, CodingKey { case version, pages, nodes, assets, styles, id, libraryUse, libraryPublish, variables, comments, brief, codeSync }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        pages = try c.decode([Page].self, forKey: .pages)
        var list = try c.nestedUnkeyedContainer(forKey: .nodes)
        while !list.isAtEnd {
            let node = try list.decode(Node.self)
            if nodes[node.id] == nil { nodes[node.id] = node }
        }
        let raw = try c.decodeIfPresent([String: Data].self, forKey: .assets) ?? [:]
        for (key, bytes) in raw {
            if let id = UUID(uuidString: key) { assets[id] = bytes }
        }
        styles = try c.decodeIfPresent(StyleLibrary.self, forKey: .styles) ?? StyleLibrary()
        documentID = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        libraryUse = try c.decodeIfPresent(LibraryUsage.self, forKey: .libraryUse) ?? LibraryUsage()
        libraryPublish = try c.decodeIfPresent(LibraryPublishInfo.self, forKey: .libraryPublish)
        variables = try c.decodeIfPresent(VariableLibrary.self, forKey: .variables) ?? VariableLibrary()
        comments = try c.decodeIfPresent([DesignComment].self, forKey: .comments) ?? []
        brief = try c.decodeIfPresent(String.self, forKey: .brief)
        codeSync = try c.decodeIfPresent(CodeSyncPoint.self, forKey: .codeSync)
        if pages.isEmpty { pages = [Page(name: "Page 1")] }
        // A package keeps its layers apart; `DesignPackage` upgrades once it has them.
        if !nodes.isEmpty { Components.upgradeOverrides(&self) }
    }

    func encode(to encoder: Encoder) throws {
        try Scene(self).encode(to: encoder)
    }

    /// Both formats persist the same reachable layers, including live library components.
    struct Scene: Encodable {
        private let document: DesignDocument
        private let usage: LibraryUsage
        let ordered: [UUID]
        let assets: [UUID: Data]
        let inlineContent: Bool

        init(_ doc: DesignDocument, inlineContent: Bool = true) {
            document = doc
            self.inlineContent = inlineContent
            usage = doc.libraryUse.isEmpty ? doc.libraryUse : doc.liveLibraryUsage()
            var layers: [UUID] = []
            layers.reserveCapacity(doc.nodes.count)
            var stack = Array((doc.pages.flatMap(\.rootIDs) + usage.items.map(\.id)).reversed())
            var seen = Set<UUID>()
            var used: [UUID: Data] = [:]
            while let id = stack.popLast() {
                guard seen.insert(id).inserted, let node = doc.nodes[id] else { continue }
                layers.append(id)
                stack.append(contentsOf: node.childIDs.reversed())
                if !doc.assets.isEmpty {
                    for ref in node.assetRefs { used[ref] = doc.assets[ref] }
                }
            }
            ordered = layers
            assets = used
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(document.version, forKey: .version)
            try c.encode(document.pages, forKey: .pages)
            var nodes = c.nestedUnkeyedContainer(forKey: .nodes)
            if inlineContent {
                for id in ordered {
                    if let node = document.nodes[id] { try nodes.encode(node) }
                }
                let raw = Dictionary(uniqueKeysWithValues: assets.map { ($0.key.uuidString, $0.value) })
                try c.encode(raw, forKey: .assets)
            }
            if !document.styles.isEmpty { try c.encode(document.styles, forKey: .styles) }
            try c.encode(document.documentID, forKey: .id)
            if !usage.isEmpty { try c.encode(usage, forKey: .libraryUse) }
            try c.encodeIfPresent(document.libraryPublish, forKey: .libraryPublish)
            if !document.variables.isEmpty { try c.encode(document.variables, forKey: .variables) }
            if !document.comments.isEmpty { try c.encode(document.comments, forKey: .comments) }
            try c.encodeIfPresent(document.brief, forKey: .brief)
            try c.encodeIfPresent(document.codeSync, forKey: .codeSync)
        }
    }

    // MARK: Queries

    subscript(id: UUID) -> Node? { nodes[id] }

    func pageIndex(of pageID: UUID) -> Int? { pages.firstIndex { $0.id == pageID } }

    func pageIndex(containing id: UUID) -> Int? {
        var root = id
        while let p = nodes.parent(of: root) { root = p }
        return pages.firstIndex { $0.rootIDs.contains(root) }
    }

    func siblings(of id: UUID) -> [UUID] {
        guard nodes.contains(id) else { return [] }
        if let p = nodes.parent(of: id) { return nodes.children(of: p) }
        guard let pi = pageIndex(containing: id) else { return [] }
        return pages[pi].rootIDs
    }

    func children(of parent: UUID?, pageIndex: Int) -> [UUID] {
        if let parent { return nodes.children(of: parent) }
        return pages[pageIndex].rootIDs
    }

    /// Parent first, root last.
    func ancestors(of id: UUID) -> [UUID] {
        var result: [UUID] = []
        var cur = nodes.parent(of: id)
        while let c = cur { result.append(c); cur = nodes.parent(of: c) }
        return result
    }

    func isAncestor(_ a: UUID, of b: UUID) -> Bool {
        var cur = nodes.parent(of: b)
        while let c = cur { if c == a { return true }; cur = nodes.parent(of: c) }
        return false
    }

    /// Depth-first, excluding `id` itself.
    func descendants(of id: UUID) -> [UUID] {
        var out: [UUID] = []
        func walk(_ i: UUID) { for c in nodes.children(of: i) { out.append(c); walk(c) } }
        walk(id)
        return out
    }

    func depth(of id: UUID) -> Int {
        var depth = 0
        var cur = nodes.parent(of: id)
        while let c = cur { depth += 1; cur = nodes.parent(of: c) }
        return depth
    }

    /// Is the node and every ancestor visible?
    func isEffectivelyVisible(_ id: UUID) -> Bool {
        guard nodes.isVisible(id) == true else { return false }
        return ancestors(of: id).allSatisfy { nodes.isVisible($0) ?? true }
    }

    func isEffectivelyLocked(_ id: UUID) -> Bool {
        guard let n = nodes[id] else { return true }
        return n.isLocked || ancestors(of: id).contains { nodes[$0]?.isLocked ?? false }
    }

    /// Bounds including the strokes, shadows and blur of a node and of what an unclipped container
    /// holds. Text counts as its box: use it for placing and exporting, `paintBounds` for drawing.
    func visualBounds(_ id: UUID) -> CGRect { reach(of: id, glyphs: false) }

    /// Everything a node can paint, with the glyphs that reach past a text layer's box. Pictures
    /// and redrawn areas have to cover this, or they cut the text.
    func paintBounds(_ id: UUID) -> CGRect { reach(of: id, glyphs: true) }

    private func reach(of id: UUID, glyphs: Bool) -> CGRect {
        guard let n = nodes[id] else { return .null }
        let outset = glyphs ? n.paintOutset : n.visualOutset
        var r = n.aabb.insetBy(dx: -outset, dy: -outset)
        // A boolean paints only its own combined outline, never its children.
        if (n.kind == .group && n.booleanOp == nil) || (n.kind == .frame && !n.clipsContent) {
            for box in Masks.visibleBoxes(n.childIDs, in: self, glyphs: glyphs, box: { reach(of: $0, glyphs: glyphs) }) { r = r.union(box) }
            // Shadows of the content land beyond the content, not just beyond the container's box.
            if n.shadowsFollowContent {
                let far = n.shadows.reduce(CGFloat(0)) { $1.isEnabled && !$1.isInner ? max($0, n.reach(of: $1)) : $0 }
                r = r.insetBy(dx: -far, dy: -far)
            }
            // Blurring the container smears its content past the content's own bounds.
            if let blur = n.activeLayerBlur { r = r.insetBy(dx: -blur.reach, dy: -blur.reach) }
        }
        return r
    }

    /// `ids` in painting order, bottom → top. Layers of different pages go in page order.
    func sortedByZ(_ ids: [UUID]) -> [UUID] {
        guard ids.count > 1 else { return ids }
        // Compare paths of positions from the page down, looking each sibling list up once.
        var positions: [UUID?: [UUID: Int]] = [:]
        func position(_ id: UUID, in parent: UUID?) -> Int {
            if let known = positions[parent] { return known[id] ?? 0 }
            let list = parent.map { nodes.children(of: $0) } ?? pages.flatMap(\.rootIDs)
            let map = Dictionary(list.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
            positions[parent] = map
            return map[id] ?? 0
        }
        let keyed = ids.map { id -> (id: UUID, path: [Int]) in
            var path: [Int] = []
            var cur = id
            while true {
                let parent = nodes.parent(of: cur)
                path.append(position(cur, in: parent))
                guard let parent else { break }
                cur = parent
            }
            return (id, path.reversed())
        }
        return keyed.sorted { $0.path.lexicographicallyPrecedes($1.path) }.map(\.id)
    }

    // MARK: Mutations

    mutating func insert(_ node: Node, parent: UUID?, pageIndex: Int, at index: Int? = nil) {
        var n = node
        n.parentID = parent
        nodes[n.id] = n
        if let parent, var p = nodes[parent] {
            let i = clamp(index ?? p.childIDs.count, 0, p.childIDs.count)
            p.childIDs.insert(n.id, at: i)
            nodes[parent] = p
        } else {
            let count = pages[pageIndex].rootIDs.count
            pages[pageIndex].rootIDs.insert(n.id, at: clamp(index ?? count, 0, count))
            nodes[n.id]?.parentID = nil
        }
    }

    /// Removes the node from its parent's child list without deleting it.
    mutating func detach(_ id: UUID) {
        guard let n = nodes[id] else { return }
        if let p = n.parentID {
            nodes[p]?.childIDs.removeAll { $0 == id }
        } else if let pi = pageIndex(containing: id) {
            pages[pi].rootIDs.removeAll { $0 == id }
        }
    }

    mutating func delete(_ id: UUID) {
        guard nodes[id] != nil else { return }
        let parent = nodes[id]?.parentID
        detach(id)
        for d in descendants(of: id) { nodes[d] = nil }
        nodes[id] = nil
        // An empty group has no geometry — remove it as well.
        if let parent, let p = nodes[parent], p.kind == .group {
            if p.childIDs.isEmpty { delete(parent) } else { refreshGroups(from: parent) }
        }
    }

    mutating func move(_ id: UUID, toParent parent: UUID?, pageIndex: Int, at index: Int?) {
        let oldParent = nodes[id]?.parentID
        detach(id)
        insert(nodes[id]!, parent: parent, pageIndex: pageIndex, at: index)
        if let oldParent, nodes[oldParent]?.kind == .group {
            if nodes[oldParent]?.childIDs.isEmpty == true { delete(oldParent) } else { refreshGroups(from: oldParent) }
        }
        refreshAncestorGroups(of: id)
    }

    mutating func translate(_ id: UUID, dx: Double, dy: Double) {
        guard nodes.contains(id) else { return }
        nodes[id]?.x += dx
        nodes[id]?.y += dy
        for c in nodes.children(of: id) { translate(c, dx: dx, dy: dy) }
    }

    /// Rotates a node (and its subtree) about `pivot` by `delta` degrees.
    mutating func rotate(_ id: UUID, by delta: Double, around pivot: CGPoint) {
        guard var n = nodes[id] else { return }
        if n.kind != .group {
            let c = n.center.rotated(by: radians(delta), around: pivot)
            n.rotation = normalizeDegrees(n.rotation + delta)
            n.setCenter(c)
            nodes[id] = n
        }
        for c in n.childIDs { rotate(c, by: delta, around: pivot) }
        if n.kind == .group { fitGroup(id) }
    }

    /// Recomputes a group's bounds from its children. A boolean hugs its combined outline
    /// instead (falling back to its children when the result is empty, so it stays selectable).
    mutating func fitGroup(_ id: UUID) {
        guard var g = nodes[id], g.kind == .group else { return }
        let boxes = Masks.visibleBoxes(g.childIDs, in: self, includeHidden: true) { nodes[$0]?.aabb ?? .null }
        guard let u = (g.booleanOp != nil ? BooleanGeometry.resultBounds(of: g, in: self) : nil) ?? CGRect.union(boxes) else { return }
        g.x = u.minX; g.y = u.minY; g.width = u.width; g.height = u.height; g.rotation = 0
        nodes[id] = g
    }

    mutating func refreshGroups(from id: UUID) {
        if nodes[id]?.kind == .group { fitGroup(id) }
        refreshAncestorGroups(of: id)
    }

    mutating func refreshAncestorGroups(of id: UUID) {
        var cur = nodes.parent(of: id)
        while let c = cur {
            if nodes.kind(of: c) == .group { fitGroup(c) }
            cur = nodes.parent(of: c)
        }
    }

    /// A deep copy of the subtree with fresh IDs. Returns the new root and all copied nodes.
    func cloneSubtree(_ id: UUID) -> (root: UUID, nodes: [Node], idMap: [UUID: UUID])? {
        guard nodes[id] != nil else { return nil }
        var out: [Node] = []
        var idMap: [UUID: UUID] = [:]
        func copy(_ i: UUID, parent: UUID?) -> UUID {
            var n = nodes[i]!
            n.id = UUID()
            idMap[i] = n.id
            n.parentID = parent
            let oldChildren = n.childIDs
            n.childIDs = []
            let index = out.count
            out.append(n)
            out[index].childIDs = oldChildren.map { copy($0, parent: n.id) }
            return n.id
        }
        let root = copy(id, parent: nodes[id]?.parentID)
        return (root, out, idMap)
    }
}
