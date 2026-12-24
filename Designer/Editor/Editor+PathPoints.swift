import CoreGraphics
import Foundation

/// Operations on the selected anchors of the path being edited (vector edit mode).
extension Editor {
    /// The path being edited, when it still exists.
    var editingPathNode: Node? { editingPathID.flatMap { document.nodes[$0] } }

    /// Selected anchors that are valid for the edited path, in order.
    var validSelectedPathPoints: [Int] {
        guard let v = editingPathNode?.path else { return [] }
        return selectedPathPoints.filter { v.points.indices.contains($0) }.sorted()
    }

    /// Page-space bounds of the selected anchors.
    var selectedPathPointBounds: CGRect? {
        guard let n = editingPathNode, let v = n.path else { return nil }
        let pts = validSelectedPathPoints.map { v.points[$0].p.applying(n.transform) }
        guard let first = pts.first else { return nil }
        return pts.dropFirst().reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
    }

    /// The mirroring shared by every selected anchor, or nil when mixed.
    var selectedPathPointMirror: PathMirror? {
        guard let v = editingPathNode?.path else { return nil }
        let modes = Set(validSelectedPathPoints.map { v.points[$0].effectiveMirror })
        return modes.count == 1 ? modes.first : nil
    }

    /// The corner radius shared by every selected anchor, or nil when mixed.
    var selectedPathPointRadius: Double? {
        guard let n = editingPathNode, let v = n.path else { return nil }
        let radii = Set(validSelectedPathPoints.map { v.points[$0].cornerRadius ?? n.cornerRadius })
        return radii.count == 1 ? radii.first : nil
    }

    func selectAllPathPoints() {
        guard let v = editingPathNode?.path else { return }
        selectedPathPoints = Set(v.points.indices)
    }

    /// Edits the edited path's points and refits the layer to them.
    private func editPathPoints(key: String, name: String, _ body: (inout VectorPath, CGAffineTransform) -> Bool) {
        guard let id = editingPathID, let n = document.nodes[id], var v = n.path else { return }
        guard body(&v, n.transform), v != n.path else { return }
        let apply: (inout DesignDocument) -> Void = { doc in
            guard var m = doc.nodes[id] else { return }
            m.path = v
            Editor.normalizePath(&m)
            doc.nodes[id] = m
            doc.refreshAncestorGroups(of: id)
        }
        if key.isEmpty {
            perform(name, structure: false, apply)
        } else {
            performCoalesced(key: key, name: name, apply)
        }
    }

    /// Moves the selected anchors (and their handles) by a page-space offset.
    func movePathPoints(by d: CGPoint, key: String = "nudgePoints", name: String = "Nudge Points") {
        let sel = validSelectedPathPoints
        guard !sel.isEmpty, d != .zero else { return }
        editPathPoints(key: key, name: name) { v, t in
            let inv = t.inverted()
            let local = d.applying(inv) - CGPoint.zero.applying(inv)
            for i in sel { v.points[i] = v.points[i].offset(by: local) }
            return true
        }
    }

    /// Positions the selection of anchors so its bounds start at x/y (page space).
    func setPathPointPosition(x: Double?, y: Double?) {
        guard let b = selectedPathPointBounds else { return }
        let d = CGPoint(x: x.map { CGFloat($0) - b.minX } ?? 0, y: y.map { CGFloat($0) - b.minY } ?? 0)
        movePathPoints(by: d, key: "pointPos", name: "Move Points")
    }

    /// Rounds the selected corners; the others keep the radius they have.
    func setPathPointRadius(_ r: Double) {
        let sel = validSelectedPathPoints
        guard !sel.isEmpty else { return }
        editPathPoints(key: "pointRadius", name: "Corner Radius") { v, _ in
            for i in sel { v.points[i].cornerRadius = max(r, 0) }
            return true
        }
    }

    func setPathPointMirror(_ mode: PathMirror) {
        let sel = validSelectedPathPoints
        guard !sel.isEmpty else { return }
        editPathPoints(key: "", name: "Mirroring") { v, _ in
            for i in sel {
                let nb = v.neighbours(of: i)
                v.points[i].applyMirror(mode, prev: nb.prev.map { v.points[$0].p }, next: nb.next.map { v.points[$0].p })
            }
            return true
        }
    }

    /// Deletes the selected anchors. Returns false when nothing is selected.
    @discardableResult
    func deleteSelectedPathPoints() -> Bool {
        let sel = Set(validSelectedPathPoints)
        guard !sel.isEmpty, let v = editingPathNode?.path else { return false }
        var w = v
        guard w.removePoints(sel) else {
            // Fewer than two anchors would be left: the layer goes instead.
            editingPathID = nil
            deleteSelection()
            return true
        }
        editPathPoints(key: "", name: sel.count == 1 ? "Delete Point" : "Delete Points") { v, _ in
            v = w
            return true
        }
        selectedPathPoints = []
        return true
    }
}
