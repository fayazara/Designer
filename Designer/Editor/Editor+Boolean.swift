import CoreGraphics
import Foundation

/// Boolean operations, Flatten and Outline Stroke.
///
/// A boolean layer is a `.group` with `booleanOp` set (see `BooleanOp`). Its children stay
/// editable and keep their own geometry; the boolean itself owns the fills, strokes and effects
/// and draws the combined outline. Every command here is one undo step.
extension Editor {
    // MARK: Availability

    /// Two or more selected layers that can all be operands (shapes, vectors, booleans, groups
    /// of those). Text, images, frames and lines are not: see `BooleanGeometry.isOperand`.
    var canCreateBoolean: Bool {
        _ = contentVersion
        let ids = topLevelSelection
        guard ids.count >= 2 else { return false }
        return ids.allSatisfy { id in document.nodes[id].map { BooleanGeometry.isOperand($0, in: document) } ?? false }
    }

    /// Every selected layer is a boolean, so the operation can be switched in place.
    var selectionIsBoolean: Bool {
        _ = contentVersion
        let nodes = topLevelSelection.compactMap { document.nodes[$0] }
        return !nodes.isEmpty && nodes.allSatisfy(\.isBoolean)
    }

    var canFlatten: Bool {
        _ = contentVersion
        let ids = topLevelSelection
        if ids.count == 1, let n = document.nodes[ids[0]] { return Self.flattenKind(of: n, in: document) != nil }
        return canCreateBoolean
    }

    var canOutlineStroke: Bool {
        _ = contentVersion
        return topLevelSelection.contains { document.nodes[$0].map(Self.hasOutlinableStroke) ?? false }
    }

    private enum FlattenKind { case bake, merge }

    /// How a single layer flattens: shapes and vectors with rounded corners are rewritten in
    /// place (`bake`); booleans and groups collapse into one new path (`merge`). A plain vector
    /// with nothing to bake has nothing to flatten.
    private static func flattenKind(of n: Node, in doc: DesignDocument) -> FlattenKind? {
        switch n.kind {
        case .rectangle, .ellipse, .polygon, .star, .line, .arrow: return .bake
        case .path: return n.cornerRadius > 0.01 && !(n.path?.points.isEmpty ?? true) ? .bake : nil
        case .group: return BooleanGeometry.isOperand(n, in: doc) ? .merge : nil
        case .frame, .text, .image: return nil
        }
    }

    private static func hasOutlinableStroke(_ n: Node) -> Bool {
        switch n.kind {
        case .rectangle, .ellipse, .polygon, .star, .line, .arrow, .path: return n.hasVisibleStroke
        case .group: return n.isBoolean && n.hasVisibleStroke
        case .frame, .text, .image: return false
        }
    }

    // MARK: Boolean operations

    /// ⌥⇧U / S / I / X. With a single boolean selected it switches the operation (like Figma);
    /// otherwise it combines the selected layers into a new boolean.
    func applyBoolean(_ op: BooleanOp) {
        if canCreateBoolean { createBoolean(op) } else if selectionIsBoolean { setBooleanOp(op) }
    }

    /// Wraps the selection in a boolean layer placed where the top-most selected layer was.
    ///
    /// The result takes its fills, strokes and effects from the bottom-most selected layer,
    /// which is what Sketch does and what makes Subtract read naturally (you keep the look of
    /// the shape being cut). Children keep their own styles, which are ignored while they are
    /// inside the boolean and reappear when it is ungrouped.
    func createBoolean(_ op: BooleanOp) {
        guard canCreateBoolean else { return }
        let ids = document.sortedByZ(topLevelSelection)
        guard let top = ids.last, let bottom = ids.first else { return }
        let parent = document.nodes[top]?.parentID
        let pi = pageIndex

        var node = Node(kind: .group, name: op.title, rect: .zero)
        node.booleanOp = op
        if let source = Self.styleSource(bottom, in: document) {
            node.fills = source.fills.map(Self.freshPaint)
            node.strokes = Self.bakedStrokes(source)
            node.shadows = source.shadows
            node.opacity = document.nodes[bottom]?.opacity ?? 1
        }
        if node.fills.isEmpty && node.strokes.isEmpty { node.fills = [Paint(.shapeDefault)] }
        let id = node.id
        perform("Boolean \(op.title)") { doc in
            let index = doc.siblings(of: top).firstIndex(of: top).map { $0 + 1 }
            doc.insert(node, parent: parent, pageIndex: pi, at: index)
            for child in ids { doc.move(child, toParent: id, pageIndex: pi, at: nil) }
            doc.refreshGroups(from: id)
        }
        selection = [id]
        expandedLayers.insert(id)
    }

    /// Switches the operation of the selected booleans.
    func setBooleanOp(_ op: BooleanOp) {
        let ids = topLevelSelection.filter { document.nodes[$0]?.isBoolean == true && document.nodes[$0]?.booleanOp != op }
        guard !ids.isEmpty else { return }
        perform("Boolean \(op.title)") { doc in
            for id in ids {
                guard var n = doc.nodes[id], let old = n.booleanOp else { continue }
                // Layers still carrying the default name follow the operation.
                if n.name == old.title { n.name = op.title }
                n.booleanOp = op
                doc.nodes[id] = n
                doc.fitGroup(id)
                doc.refreshAncestorGroups(of: id)
            }
        }
    }

    // MARK: Flatten (⌘E)

    /// Turns the selection into one editable vector path that looks the same.
    ///
    /// - A rectangle, ellipse, polygon, star or line becomes a vector in place (rounded
    ///   corners are baked into the points).
    /// - A boolean or group becomes a new path from its combined outline.
    /// - Several layers become one path: the union of their outlines, styled like the
    ///   bottom-most one. Overlapping shapes can't keep separate colours inside one path.
    func flattenSelection() {
        guard canFlatten else { return }
        let ids = document.sortedByZ(topLevelSelection)
        if ids.count == 1, let n = document.nodes[ids[0]], Self.flattenKind(of: n, in: document) == .bake {
            bakeInPlace(ids[0])
        } else {
            mergeIntoPath(ids)
        }
    }

    private func bakeInPlace(_ id: UUID) {
        guard var n = document.nodes[id] else { return }
        let v = VectorPath(cgPath: ShapeGeometry.path(for: n))
        guard !v.points.isEmpty else { return }
        // Per-side strokes can't live on a path: they become their own outline layers.
        let sideOutlines = n.activeStrokeSides != nil ? Self.strokeOutlineNodes(of: n, local: ShapeGeometry.path(for: n)) : []
        // Strokes drew with the old kind's default caps and joins; keep them explicitly.
        n.strokes = sideOutlines.isEmpty && n.activeStrokeSides == nil ? Self.bakedStrokes(n) : []
        n.strokeSides = nil
        n.kind = .path
        n.path = v
        n.cornerRadius = 0
        n.cornerRadii = nil
        n.cornerSmoothing = nil
        n.arc = nil
        Editor.normalizePath(&n)
        let result = n
        let pi = pageIndex
        perform("Flatten") { doc in
            doc.nodes[id] = result
            var index = (doc.siblings(of: id).firstIndex(of: id) ?? 0) + 1
            for o in sideOutlines {
                doc.insert(o, parent: result.parentID, pageIndex: pi, at: index)
                index += 1
            }
            doc.refreshAncestorGroups(of: id)
        }
        selection = Set([id] + sideOutlines.map(\.id))
    }

    private func mergeIntoPath(_ ids: [UUID]) {
        let parts = ids.compactMap { BooleanGeometry.operandPath($0, in: document) }
        guard !parts.isEmpty else { return }
        let outline = parts.count == 1 ? parts[0] : BooleanGeometry.combine(.union, parts)
        let v = VectorPath(cgPath: outline)
        guard let bottom = ids.first, let top = ids.last, !v.points.isEmpty else { return }

        var node = Node(kind: .path, name: "Vector", rect: .zero)
        node.path = v
        if ids.count == 1, let n = document.nodes[bottom], n.isBoolean {
            // Flattening a boolean keeps its own look and name.
            node.name = n.name
            node.fills = n.fills
            node.strokes = Self.bakedStrokes(n)
            node.shadows = n.shadows
            node.opacity = n.opacity
            node.blendMode = n.blendMode
            node.exports = n.exports
        } else if let source = Self.styleSource(bottom, in: document) {
            node.name = source.name
            node.fills = source.fills.map(Self.freshPaint)
            node.strokes = Self.bakedStrokes(source)
            node.shadows = source.shadows
        }
        if node.fills.isEmpty && node.strokes.isEmpty { node.fills = [Paint(.shapeDefault)] }
        Editor.normalizePath(&node)
        let result = node
        let parent = document.nodes[top]?.parentID
        let pi = pageIndex
        perform("Flatten") { doc in
            // Take the place of the top-most layer, then remove what was merged.
            let index = doc.siblings(of: top).firstIndex(of: top).map { $0 + 1 }
            doc.insert(result, parent: parent, pageIndex: pi, at: index)
            for id in ids { doc.delete(id) }
            doc.refreshAncestorGroups(of: result.id)
        }
        selection = [result.id]
    }

    // MARK: Outline Stroke (⌥⌘O)

    /// Converts each selected layer's strokes into filled vector paths (one per stroke, in the
    /// stroke's colour), honouring alignment, caps, joins, dashes and arrowheads.
    ///
    /// A layer that also has a visible fill or shadow stays, minus its strokes, with the
    /// outline above it. A stroke-only layer is replaced by the outline.
    func outlineStroke() {
        let ids = document.sortedByZ(topLevelSelection).filter { document.nodes[$0].map(Self.hasOutlinableStroke) ?? false }
        guard !ids.isEmpty else { return }
        let pi = pageIndex
        var created: [UUID] = []
        perform("Outline Stroke") { doc in
            for id in ids {
                guard var n = doc.nodes[id] else { continue }
                let local = n.isBoolean ? BooleanGeometry.localPath(for: n, in: doc) : ShapeGeometry.path(for: n)
                let outlines = Self.strokeOutlineNodes(of: n, local: local)
                guard !outlines.isEmpty else { continue }

                let keepsOriginal = n.hasVisibleFill || n.shadows.contains(where: \.isEnabled)
                var index = (doc.siblings(of: id).firstIndex(of: id) ?? 0) + 1
                let parent = n.parentID
                for o in outlines {
                    doc.insert(o, parent: parent, pageIndex: pi, at: index)
                    index += 1
                    created.append(o.id)
                }
                if keepsOriginal {
                    n.strokes = []
                    n.startMarker = .none
                    n.endMarker = .none
                    doc.nodes[id] = n
                } else {
                    // Insert first: deleting the last child of a group removes the group.
                    doc.delete(id)
                }
                if let first = outlines.first { doc.refreshAncestorGroups(of: first.id) }
            }
        }
        selection = Set(created)
    }

    /// One filled vector layer per visible stroke of `n`, in the stroke's colour, in the same
    /// place as `n` (the strokes' outlines, honouring per-side widths).
    private static func strokeOutlineNodes(of n: Node, local: CGPath) -> [Node] {
        var outlines: [Node] = []
        for s in n.strokes where s.isEnabled && s.width > 0 {
            let outline = BooleanGeometry.strokeOutline(of: n, path: local, stroke: s)
            let v = VectorPath(cgPath: outline)
            guard !v.points.isEmpty else { continue }
            var o = Node(kind: .path, name: n.name + " stroke", rect: n.rect)
            o.rotation = n.rotation; o.flipX = n.flipX; o.flipY = n.flipY
            o.path = v
            o.fills = [Paint(s.color)]
            o.opacity = n.opacity
            o.blendMode = n.blendMode
            Editor.normalizePath(&o)
            outlines.append(o)
        }
        return outlines
    }

    // MARK: Helpers

    /// The layer a boolean or flatten result copies its look from: the bottom-most selected
    /// layer, or for a group the bottom-most shape inside it.
    private static func styleSource(_ id: UUID, in doc: DesignDocument) -> Node? {
        guard let n = doc.nodes[id] else { return nil }
        if n.kind == .group && !n.isBoolean {
            for c in n.childIDs { if let s = styleSource(c, in: doc), BooleanGeometry.isOperand(s, in: doc) || s.isBoolean { return s } }
            return nil
        }
        return n
    }

    private static func freshPaint(_ p: Paint) -> Paint {
        var copy = p
        copy.id = UUID()
        return copy
    }

    /// Copies of the strokes with caps and joins spelled out, so a change of layer kind (a
    /// rectangle becoming a vector, a vector becoming a boolean's outline) doesn't change
    /// their default look.
    private static func bakedStrokes(_ n: Node) -> [Stroke] {
        // Per-side widths can't follow the layer into a path.
        if n.activeStrokeSides != nil { return [] }
        return n.strokes.map { s in
            var copy = s
            copy.id = UUID()
            copy.cap = s.resolvedCap(pathBased: n.isPathBased)
            copy.join = s.resolvedJoin(pathBased: n.isPathBased)
            return copy
        }
    }

    /// A boolean's outline changes when any operand does, so its footprint must be repainted
    /// along with the edited layers.
    func includingBooleanAncestors(_ ids: [UUID]) -> [UUID] {
        var out = ids
        var seen = Set(ids)
        for id in ids {
            for a in document.ancestors(of: id) where document.nodes[a]?.isBoolean == true && seen.insert(a).inserted { out.append(a) }
        }
        return out
    }
}
