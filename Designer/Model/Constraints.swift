import CoreGraphics
import Foundation

// Figma-style constraints: how a child of a frame follows the frame when it is resized.

/// What a child does along one axis when its frame changes size. "Start" is Left or Top and
/// "end" is Right or Bottom, depending on the axis.
nonisolated enum ConstraintKind: String, Codable, CaseIterable, Sendable {
    /// Keeps its distance from the left / top edge.
    case start
    /// Keeps its distance from the right / bottom edge.
    case end
    /// Keeps both distances, so it stretches (Left & Right, Top & Bottom).
    case both
    /// Keeps its distance from the centre.
    case center
    /// Position and size scale with the frame.
    case scale

    func title(_ axis: Axis) -> String {
        let h = axis == .horizontal
        switch self {
        case .start: return h ? "Left" : "Top"
        case .end: return h ? "Right" : "Bottom"
        case .both: return h ? "Left & Right" : "Top & Bottom"
        case .center: return "Center"
        case .scale: return "Scale"
        }
    }

    /// The child's new extent `[a, b]` along an axis, given its old extent in the frame's local
    /// space and the frame's old and new length.
    func resolve(_ a: Double, _ b: Double, old: Double, new: Double) -> (Double, Double) {
        let d = new - old
        switch self {
        case .start: return (a, b)
        case .end: return (a + d, b + d)
        case .both: return (a, b + d)
        case .center: return (a + d / 2, b + d / 2)
        case .scale:
            let k = old > 0.0001 ? new / old : 1
            return (a * k, b * k)
        }
    }
}

/// A node's constraints inside its parent frame. Left / Top is the default.
nonisolated struct NodeConstraints: Codable, Equatable, Sendable {
    var horizontal: ConstraintKind = .start
    var vertical: ConstraintKind = .start

    init(horizontal: ConstraintKind = .start, vertical: ConstraintKind = .start) {
        self.horizontal = horizontal; self.vertical = vertical
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        horizontal = try c.decodeIfPresent(ConstraintKind.self, forKey: .horizontal) ?? .start
        vertical = try c.decodeIfPresent(ConstraintKind.self, forKey: .vertical) ?? .start
    }

    subscript(axis: Axis) -> ConstraintKind {
        get { axis == .horizontal ? horizontal : vertical }
        set { if axis == .horizontal { horizontal = newValue } else { vertical = newValue } }
    }

    var isDefault: Bool { horizontal == .start && vertical == .start }
}

extension Node {
    nonisolated var resolvedConstraints: NodeConstraints { constraints ?? NodeConstraints() }
}

/// Applies children's constraints when a frame changes size. Nodes keep absolute page
/// coordinates, so everything is worked out in the frame's local space: each child's bounding
/// box is read through the frame's old transform, moved or stretched, and mapped back through
/// the new one.
nonisolated enum ConstraintEngine {
    private static let epsilon = 1e-6

    /// Re-places the children of `frameID` after the frame went from `old` to its current
    /// geometry. Children that auto layout positions are left to it; groups pass through.
    ///
    /// With `originals` (a resize gesture), descendants first return to their saved state, so
    /// every update works from the start of the drag. `apply: false` stops there: the frame
    /// resizes on its own and its children keep their place on the page.
    static func reflow(frame frameID: UUID, from old: Node, in doc: inout DesignDocument,
                       originals: [UUID: Node]? = nil, apply: Bool = true) {
        if let originals { restore(frameID, from: originals, in: &doc) }
        guard apply, let new = doc.nodes[frameID], new.kind == .frame else { return }
        let sameSize = abs(old.width - new.width) < epsilon && abs(old.height - new.height) < epsilon
        guard !(sameSize && old.transform == new.transform) else { return }
        visit(container: frameID, frame: frameID, old: old, new: new, in: &doc)
        doc.refreshAncestorGroups(of: frameID)
    }

    private static func restore(_ id: UUID, from originals: [UUID: Node], in doc: inout DesignDocument) {
        for d in doc.descendants(of: id) {
            guard var o = originals[d], let current = doc.nodes[d] else { continue }
            o.childIDs = current.childIDs
            o.parentID = current.parentID
            doc.nodes[d] = o
        }
    }

    /// Does this node respond to its frame's resizing? True for anything inside a frame (looking
    /// through plain groups) that auto layout isn't positioning, and not part of a boolean.
    static func hasConstraints(_ id: UUID, in doc: DesignDocument) -> Bool {
        guard let n = doc.nodes[id], !n.isLeafOfBoolean(in: doc) else { return false }
        var cur = n
        var steps = 0
        while let p = cur.parentID, let parent = doc.nodes[p], steps < 512 {
            steps += 1
            if parent.kind == .group { cur = parent; continue }
            guard parent.kind == .frame else { return false }
            // In-flow children belong to auto layout; a group in flow takes its contents with it.
            return !AutoLayoutEngine.isInFlow(cur.id, in: doc)
        }
        return false
    }

    private static func visit(container: UUID, frame frameID: UUID, old: Node, new: Node, in doc: inout DesignDocument) {
        guard let parent = doc.nodes[container] else { return }
        for cid in parent.childIDs {
            guard let c = doc.nodes[cid] else { continue }
            if container == frameID, AutoLayoutEngine.isInFlow(cid, in: doc) { continue }
            if c.kind == .group && !c.isBoolean {
                visit(container: cid, frame: frameID, old: old, new: new, in: &doc)
                doc.fitGroup(cid)
            } else {
                place(c, old: old, new: new, in: &doc)
            }
        }
    }

    private static func place(_ c: Node, old: Node, new: Node, in doc: inout DesignDocument) {
        let inverse = old.transform.inverted()
        let box = CGRect(points: c.pageCorners.map { $0.applying(inverse) })
        let k = c.resolvedConstraints
        let (x0, x1) = k.horizontal.resolve(box.minX, box.maxX, old: old.width, new: new.width)
        let (y0, y1) = k.vertical.resolve(box.minY, box.maxY, old: old.height, new: new.height)

        // Rotated layers keep their size; their bounding box is what the constraint positions.
        let rotated = AutoLayoutEngine.isRotated(c, in: old)
        let toPage = new.transform

        if c.isBoolean {
            let target = CGRect(points: CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0).corners.map { $0.applying(toPage) })
            if new.axisTilt == nil && new.rotation == 0 && !rotated && target.width > 0.0001 && target.height > 0.0001 {
                Editor.scale([c.id], from: c.aabb, to: target, in: &doc)
            } else {
                let d = target.center - c.aabb.center
                doc.translate(c.id, dx: d.x, dy: d.y)
                doc.fitGroup(c.id)
            }
            return
        }

        var n = c
        if !rotated {
            func wanted(_ a: Double, _ b: Double, _ current: Double) -> Double { b - a < 0.01 ? min(0.01, current) : b - a }
            let w = wanted(x0, x1, c.width), h = wanted(y0, y1, c.height)
            if abs(w - c.width) > epsilon || abs(h - c.height) > epsilon {
                Editor.resize(&n, width: w, height: h, anchorTopLeft: false)
            }
        }
        // Text may have refitted its height; keep it on the edge the constraint holds.
        let size = rotated ? box.size : CGSize(width: n.width, height: n.height)
        let cx = anchored(k.horizontal, x0, x1, size.width)
        let cy = anchored(k.vertical, y0, y1, size.height)
        n.setCenter(CGPoint(x: cx, y: cy).applying(toPage))
        doc.nodes[c.id] = n

        guard n.kind == .frame else { return }
        let resized = abs(n.width - c.width) > epsilon || abs(n.height - c.height) > epsilon
        visit(container: n.id, frame: n.id, old: c, new: n, in: &doc)
        if resized, n.isAutoLayoutFrame { AutoLayoutEngine.solve(&doc, ids: [n.id]) }
    }

    /// The centre along an axis for a layer of `size` whose extent was meant to be `[a, b]`.
    private static func anchored(_ kind: ConstraintKind, _ a: Double, _ b: Double, _ size: Double) -> Double {
        switch kind {
        case .start: return a + size / 2
        case .end: return b - size / 2
        case .both, .center, .scale: return (a + b) / 2
        }
    }
}

private extension Node {
    /// Inside a boolean, whose children are part of one shape rather than layers of the frame.
    nonisolated func isLeafOfBoolean(in doc: DesignDocument) -> Bool {
        doc.ancestors(of: id).contains { doc.nodes[$0]?.isBoolean == true }
    }
}
