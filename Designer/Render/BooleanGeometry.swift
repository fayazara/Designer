import CoreGraphics
import Foundation

/// Outlines for boolean layers (a `.group` with `booleanOp`) and for Outline Stroke.
///
/// Everything here works in page space unless a name says "local". Nodes store absolute page
/// coordinates, so a child's outline is just its node-local outline moved by `node.transform`;
/// no parent transforms are involved.
///
/// Results are computed with Core Graphics' path boolean operations, which keep curves as
/// curves and fill correctly under the non-zero winding rule the renderer uses.
nonisolated enum BooleanGeometry {
    // MARK: Operands

    /// Can this node be an operand of a boolean operation? Shapes, vector paths, booleans and
    /// groups that hold at least one of those. Text and images are left out (their outlines
    /// aren't vector geometry), as are frames (containers) and lines/arrows (no area: use
    /// Outline Stroke first to turn them into shapes).
    static func isOperand(_ n: Node, in doc: DesignDocument) -> Bool {
        switch n.kind {
        case .rectangle, .ellipse, .polygon, .star: return true
        case .path: return !(n.path?.points.isEmpty ?? true)
        case .group: return n.childIDs.contains { id in doc.nodes[id].map { isOperand($0, in: doc) } ?? false }
        case .frame, .line, .arrow, .text, .image: return false
        }
    }

    /// The outline of a node in page space, or nil when it contributes nothing (hidden, not an
    /// operand kind, or empty). Nested booleans contribute their combined result.
    static func operandPath(_ id: UUID, in doc: DesignDocument) -> CGPath? {
        guard let n = doc.nodes[id], n.isVisible else { return nil }
        switch n.kind {
        case .rectangle, .ellipse, .polygon, .star, .path:
            var t = n.transform
            let path = ShapeGeometry.path(for: n)
            guard !path.isEmpty, let out = path.copy(using: &t) else { return nil }
            return out
        case .group:
            if n.isBoolean {
                let r = resultPath(of: n, in: doc)
                return r.isEmpty ? nil : r
            }
            // A plain group takes part as the union of what it holds.
            let parts = n.childIDs.compactMap { operandPath($0, in: doc) }
            guard !parts.isEmpty else { return nil }
            return combine(.union, parts)
        case .frame, .line, .arrow, .text, .image:
            return nil
        }
    }

    /// Applies `op` to outlines given bottom-most first. Subtract removes everything above the
    /// first outline from it; exclude keeps the areas covered an odd number of times.
    static func combine(_ op: BooleanOp, _ operands: [CGPath]) -> CGPath {
        guard let first = operands.first else { return CGPath(rect: .null, transform: nil) }
        let rest = operands.dropFirst()
        guard !rest.isEmpty else { return first.normalized() }
        switch op {
        case .union:
            return rest.reduce(first) { $0.union($1) }
        case .subtract:
            let cutter = rest.dropFirst().reduce(rest.first!) { $0.union($1) }
            return first.subtracting(cutter)
        case .intersect:
            return rest.reduce(first) { $0.intersection($1) }
        case .exclude:
            return rest.reduce(first) { $0.symmetricDifference($1) }
        }
    }

    // MARK: Boolean layers

    /// The combined outline of a boolean layer's children, in page space.
    static func resultPath(of boolean: Node, in doc: DesignDocument) -> CGPath {
        guard let op = boolean.booleanOp else { return CGPath(rect: .null, transform: nil) }
        let key = signature(of: boolean, in: doc)
        if let hit = cache.lookup(boolean.id, key) { return hit }
        let parts = boolean.childIDs.compactMap { operandPath($0, in: doc) }
        let path = parts.isEmpty ? CGPath(rect: .null, transform: nil) : combine(op, parts)
        cache.store(boolean.id, key, path)
        return path
    }

    /// The outline in the boolean's own coordinates (0…w, 0…h), which is what the renderer,
    /// hit-testing and SVG export draw after applying `node.transform`. Uses the stored x/y
    /// so the page-space result is exact even if the cached bounds lag a mutation.
    static func localPath(for boolean: Node, in doc: DesignDocument) -> CGPath {
        let page = resultPath(of: boolean, in: doc)
        var t = CGAffineTransform(translationX: -boolean.x, y: -boolean.y)
        return page.copy(using: &t) ?? page
    }

    /// Tight bounds of the result, or nil when it is empty (e.g. intersecting disjoint shapes).
    static func resultBounds(of boolean: Node, in doc: DesignDocument) -> CGRect? {
        let path = resultPath(of: boolean, in: doc)
        guard !path.isEmpty else { return nil }
        let b = path.boundingBoxOfPath
        return b.isNull || !b.width.isFinite || !b.height.isFinite ? nil : b
    }

    // MARK: Cache

    /// What a result depends on: the operation and every descendant's geometry, never its paint.
    private struct Key: Equatable {
        var id: UUID
        var kind: NodeKind
        var op: BooleanOp?
        var visible: Bool
        var x, y, width, height, rotation: Double
        var flipX, flipY: Bool
        var cornerRadius: Double
        var cornerRadii: CornerRadii?
        var cornerSmoothing: Double?
        var sides: Int
        var innerRadius: Double
        var arc: EllipseArc?
        var path: VectorPath?
        var children: [UUID]
    }

    private static func signature(of boolean: Node, in doc: DesignDocument) -> [Key] {
        var keys: [Key] = []
        func add(_ n: Node, isRoot: Bool) {
            // The boolean's own bounds are derived from the result, so they never invalidate it.
            var k = Key(id: n.id, kind: n.kind, op: n.booleanOp, visible: n.isVisible,
                        x: n.x, y: n.y, width: n.width, height: n.height, rotation: n.rotation,
                        flipX: n.flipX, flipY: n.flipY, cornerRadius: n.cornerRadius, cornerRadii: n.cornerRadii, cornerSmoothing: n.cornerSmoothing, sides: n.sides,
                        innerRadius: n.innerRadius, arc: n.arc, path: n.path, children: n.childIDs)
            if isRoot { k.x = 0; k.y = 0; k.width = 0; k.height = 0; k.visible = true }
            keys.append(k)
            for c in n.childIDs { if let child = doc.nodes[c] { add(child, isRoot: false) } }
        }
        add(boolean, isRoot: true)
        return keys
    }

    /// Results are looked up on every repaint and while dragging, so keep the last one per
    /// boolean. Tiles can render off the main thread, hence the lock.
    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [UUID: (key: [Key], path: CGPath)] = [:]

        func lookup(_ id: UUID, _ key: [Key]) -> CGPath? {
            lock.lock(); defer { lock.unlock() }
            guard let e = entries[id], e.key == key else { return nil }
            return e.path
        }

        func store(_ id: UUID, _ key: [Key], _ path: CGPath) {
            lock.lock(); defer { lock.unlock() }
            if entries.count >= 1024 { entries.removeAll(keepingCapacity: true) }
            entries[id] = (key, path)
        }
    }
    private static let cache = Cache()

    // MARK: Outline stroke

    /// The filled outline of one stroke of `node`, in node-local coordinates.
    ///
    /// Alignment follows the renderer: centre strokes are the stroked path itself; inside
    /// strokes are a double-width stroke clipped to the shape; outside strokes are a
    /// double-width stroke with the shape removed. Open paths always stroke at the centre.
    /// Arrow markers are part of the outline so nothing the stroke drew is lost.
    static func strokeOutline(of node: Node, path local: CGPath, stroke s: Stroke) -> CGPath {
        let w = CGFloat(s.width)
        guard w > 0 else { return CGPath(rect: .null, transform: nil) }
        if let sides = node.activeStrokeSides {
            guard !sides.isZero else { return CGPath(rect: .null, transform: nil) }
            let region = SideStrokes.filledRegion(of: node, sides: sides, align: s.align)
            guard s.dash > 0 else { return region.normalized() }
            // Dashes: each side's band, dashed, within the region.
            var dashed: CGPath?
            for band in SideStrokes.bands(of: node, sides: sides, align: s.align) {
                let line = band.line.copy(dashingWithPhase: 0, lengths: [CGFloat(s.dash), CGFloat(s.dash)])
                let part = line.copy(strokingWithWidth: band.width, lineCap: .butt, lineJoin: .miter, miterLimit: 4)
                dashed = dashed.map { $0.union(part) } ?? part
            }
            return (dashed ?? CGPath(rect: .null, transform: nil)).intersection(region).normalized()
        }
        let pathBased = node.isPathBased
        let cap = s.resolvedCap(pathBased: pathBased).cg, join = s.resolvedJoin(pathBased: pathBased).cg
        let open = node.isPathBased && !(node.path?.closed ?? false)
        let source = s.dash > 0 ? local.copy(dashingWithPhase: 0, lengths: [CGFloat(s.dash), CGFloat(s.dash)]) : local

        var outline: CGPath
        if open || s.align == .center {
            outline = source.copy(strokingWithWidth: w, lineCap: cap, lineJoin: join, miterLimit: 4)
        } else {
            let wide = source.copy(strokingWithWidth: w * 2, lineCap: cap, lineJoin: join, miterLimit: 4)
            outline = s.align == .inside ? wide.intersection(local) : wide.subtracting(local)
        }

        if node.isPathBased, let v = node.path, !v.closed, let t = ShapeGeometry.endTangents(v) {
            for (marker, end) in [(node.startMarker, t.start), (node.endMarker, t.end)] {
                guard let m = ShapeGeometry.marker(marker, tip: end.0, from: end.1, strokeWidth: w) else { continue }
                let shape = m.filled ? m.path : m.path.copy(strokingWithWidth: w, lineCap: .round, lineJoin: .round, miterLimit: 4)
                outline = outline.union(shape)
            }
        }
        return outline.normalized()
    }
}
