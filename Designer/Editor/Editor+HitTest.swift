import CoreGraphics
import Foundation

extension Editor {
    /// Does the node's painted geometry contain the page point?
    func nodeContains(_ n: Node, _ p: CGPoint, tolerance tol: CGFloat) -> Bool {
        let local = p.applying(n.transform.inverted())
        if n.isBoolean {
            // Hit the combined outline (and a stroke-width margin), not the children's boxes.
            let path = BooleanGeometry.localPath(for: n, in: document)
            if path.contains(local) { return true }
            return tol > 0 && path.copy(strokingWithWidth: tol * 2, lineCap: .round, lineJoin: .round, miterLimit: 10).contains(local)
        }
        switch n.kind {
        case .rectangle, .image, .text, .frame, .group:
            // Rounded corners (each with its own radius) leave the corner tips empty.
            if n.kind.supportsIndependentCorners, n.effectiveRadii.maxValue > 0.01 {
                let path = previewPaths.path(n)
                if path.contains(local) { return true }
                return tol > 0 && path.copy(strokingWithWidth: tol * 2, lineCap: .round, lineJoin: .round, miterLimit: 10).contains(local)
            }
            return n.localRect.insetBy(dx: -tol, dy: -tol).contains(local)
        case .ellipse, .polygon, .star:
            let path = previewPaths.path(n)
            if path.contains(local) { return true }
            return path.copy(strokingWithWidth: tol * 2, lineCap: .round, lineJoin: .round, miterLimit: 10).contains(local)
        case .line, .arrow, .path:
            let path = previewPaths.path(n)
            let closed = n.path?.closed ?? false
            if closed && path.contains(local) { return true }
            if n.hasVisibleFill && path.contains(local) { return true }
            let w = CGFloat(n.strokes.first { $0.isEnabled }?.width ?? 1)
            return path.copy(strokingWithWidth: max(w, tol * 2), lineCap: .round, lineJoin: .round, miterLimit: 10).contains(local)
        }
    }

    /// Layers in a child list that a mask below them hides at `p`: clicks outside the mask
    /// pass through them.
    private func maskedOut(_ ids: [UUID], at p: CGPoint, firstOnTop: Bool = false) -> Set<UUID> {
        var hidden = Set<UUID>()
        var outside = false
        for id in firstOnTop ? ids.reversed() : ids {
            guard let n = document.nodes[id] else { continue }
            if outside { hidden.insert(id) }
            if n.isActiveMask && !outside && !Masks.path(for: id, in: document).contains(p) { outside = true }
        }
        return hidden
    }

    /// The ancestor chain (root first) of the top-most node under the point.
    func hitChain(at p: CGPoint, tolerance: CGFloat) -> [UUID]? {
        let doc = document
        let query = CGRect(origin: p, size: .zero).insetBy(dx: -tolerance, dy: -tolerance)
        func search(_ ids: [UUID], parent: UUID? = nil) -> [UUID]? {
            let firstOnTop = parent.flatMap { doc.nodes[$0]?.paintsFirstOnTop } == true
            let clipped = Masks.containsMask(ids, in: doc) ? maskedOut(ids, at: p, firstOnTop: firstOnTop) : []
            let candidates = sceneIndex.candidates(ids, parent: parent, in: query)
            for id in firstOnTop ? candidates : candidates.reversed() {
                guard let n = doc.nodes[id], n.isVisible, !n.isLocked, !clipped.contains(id) else { continue }
                switch n.kind {
                case .group where n.isBoolean:
                    // Operands are reached by entering the boolean (selecting it or one of its children).
                    let entered = selection.contains(id) || selection.contains { document.isAncestor(id, of: $0) }
                    if entered, n.aabb.insetBy(dx: -tolerance, dy: -tolerance).contains(p),
                       let chain = search(n.childIDs, parent: id) { return [id] + chain }
                    if nodeContains(n, p, tolerance: tolerance) { return [id] }
                case .group:
                    guard n.aabb.insetBy(dx: -tolerance, dy: -tolerance).contains(p) else { continue }
                    if let chain = search(n.childIDs, parent: id) { return [id] + chain }
                case .frame:
                    let inside = nodeContains(n, p, tolerance: 0)
                    if n.clipsContent && !inside { continue }
                    if let chain = search(n.childIDs, parent: id) { return [id] + chain }
                    if inside { return [id] }
                default:
                    if nodeContains(n, p, tolerance: tolerance) { return [id] }
                }
            }
            return nil
        }
        return search(currentPage.rootIDs)
    }

    /// The layer a click selects. Root frames are transparent containers, groups are entered
    /// by double-clicking (or when the selection already lives inside them); ⌘ selects the leaf.
    func selectableHit(at p: CGPoint, deep: Bool) -> UUID? {
        guard let chain = hitChain(at: p, tolerance: 4 / camera.zoom) else { return nil }
        if deep { return chain.last }
        var i = 0
        // Main components and instances are selected as a whole; plain root frames are transparent.
        if chain.count > 1, document.nodes[chain[0]]?.kind == .frame, document.nodes[chain[0]]?.isComponentLike != true { i = 1 }
        var entered = Set<UUID>()
        for s in selection {
            entered.insert(s)
            entered.formUnion(document.ancestors(of: s))
        }
        // Enter groups that contain (or are) the current selection's context.
        while i < chain.count - 1 {
            let id = chain[i]
            let isEnteredGroup = entered.contains(id) && !selection.contains(id)
            let siblingSelected = document.nodes[id].map { n in n.childIDs.contains { selection.contains($0) } } ?? false
            if isEnteredGroup || siblingSelected { i += 1 } else { break }
        }
        return chain[i]
    }

    /// One level deeper than `selectableHit` — used by double-click on groups.
    func childHit(at p: CGPoint, inside container: UUID) -> UUID? {
        guard let chain = hitChain(at: p, tolerance: 4 / camera.zoom), let i = chain.firstIndex(of: container), i + 1 < chain.count else { return nil }
        return chain[i + 1]
    }

    func isRootFrame(_ id: UUID) -> Bool {
        guard let n = document.nodes[id] else { return false }
        return n.kind == .frame && n.parentID == nil && !n.isComponentLike
    }

    /// Normalises a path node so its bounds hug the path again without moving it on the page.
    static func normalizePath(_ n: inout Node) {
        guard var v = n.path, !v.points.isEmpty else { return }
        let b = ShapeGeometry.vector(v).boundingBoxOfPath
        guard !b.isNull, b.width.isFinite else { return }
        let newCenter = b.center.applying(n.transform)
        v.points = v.points.map { $0.offset(by: CGPoint(x: -b.minX, y: -b.minY)) }
        n.path = v
        n.width = b.width
        n.height = b.height
        n.setCenter(newCenter)
    }
}
