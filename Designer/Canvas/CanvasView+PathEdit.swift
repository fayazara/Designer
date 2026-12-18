import AppKit

/// The segment under the cursor while a vector is being edited.
struct PathHover: Equatable {
    var a: Int
    var b: Int
    /// Where the cursor falls on the segment (snapped to 0.5 near the midpoint dot).
    var t: CGFloat
    /// That point, in page coordinates.
    var point: CGPoint
    /// The segment's midpoint, in page coordinates.
    var mid: CGPoint
    var nearMid: Bool
}

/// Vector edit mode: double-click a path (or press Return) to edit its points.
///
/// - **Move** drags anchors and handles; clicking a segment adds a point there (snapping to
///   the midpoint dot) and keeps dragging it.
/// - **Bend** drags a segment into a curve; the grabbed spot follows the cursor exactly.
///   Holding ⌘ with Move bends too.
/// - **Cut** splits the outline at a segment or an anchor: a closed shape opens, an open
///   path becomes two pieces that stay in the same layer.
extension CanvasView {
    var editingPathNode: Node? { editor.editingPathID.flatMap { editor.document.nodes[$0] } }

    /// The tool in effect, with ⌘ temporarily turning Move into Bend.
    func effectivePathTool(_ flags: NSEvent.ModifierFlags = NSEvent.modifierFlags) -> PathEditTool {
        if editor.pathEditTool == .move && flags.contains(.command) { return .bend }
        return editor.pathEditTool
    }

    /// Anchors whose handles are shown: the selected anchor and its neighbours, plus the ends
    /// of a segment being bent.
    func pathHandleAnchors(_ v: VectorPath) -> Set<Int> {
        var out: Set<Int> = []
        if let i = editor.selectedPathPoint, v.points.indices.contains(i) {
            out.insert(i)
            let n = v.neighbours(of: i)
            if let p = n.prev { out.insert(p) }
            if let q = n.next { out.insert(q) }
        }
        if case let .pathBend(st) = gesture {
            out.insert(st.a); out.insert(st.b)
        }
        return out.filter { v.points.indices.contains($0) }
    }

    // MARK: Hit testing

    func pathHandleHit(_ n: Node, screen: CGPoint) -> (Int, PathPart)? {
        guard let v = n.path else { return nil }
        let t = n.transform
        func s(_ p: CGPoint) -> CGPoint { editor.camera.toScreen(p.applying(t)) }
        for i in pathHandleAnchors(v).sorted() {
            let p = v.points[i]
            if let c = p.outC, s(c).distance(to: screen) < 6 { return (i, .outC) }
            if let c = p.inC, s(c).distance(to: screen) < 6 { return (i, .inC) }
        }
        var best: (Int, CGFloat)?
        for (i, p) in v.points.enumerated() {
            let d = s(p.p).distance(to: screen)
            if d < 7, d < (best?.1 ?? .infinity) { best = (i, d) }
        }
        return best.map { ($0.0, .anchor) }
    }

    /// The segment within a few screen pixels of `screen`, if any.
    func pathSegmentHit(_ n: Node, screen: CGPoint) -> PathHover? {
        guard let v = n.path, v.points.count >= 2 else { return nil }
        let t = n.transform
        let local = editor.camera.toPage(screen).applying(t.inverted())
        var best: PathHover?
        var bestD = 6 / zoom
        for (a, b) in v.segments {
            let c = v.cubic(a, b)
            let (tt, d) = c.nearest(to: local)
            guard d <= bestD else { continue }
            bestD = d
            let mid = c.point(at: 0.5).applying(t)
            let nearMid = editor.camera.toScreen(mid).distance(to: screen) < 8
            let tUse = nearMid ? 0.5 : tt
            best = PathHover(a: a, b: b, t: tUse, point: c.point(at: tUse).applying(t), mid: mid, nearMid: nearMid)
        }
        return best
    }

    /// Refreshes the hovered segment; returns whether it changed.
    @discardableResult
    func updatePathHover(screen: CGPoint) -> Bool {
        var h: PathHover?
        if case .idle = gesture, let n = editingPathNode, pathHandleHit(n, screen: screen) == nil {
            h = pathSegmentHit(n, screen: screen)
        }
        guard h != pathHover else { return false }
        pathHover = h
        needsDisplay = true
        return true
    }

    // MARK: Mouse

    /// Handles a click while editing a path. Returns false when the click is outside the
    /// path, which ends edit mode.
    func pathEditMouseDown(_ n: Node, event: NSEvent, screen: CGPoint, page: CGPoint) -> Bool {
        let tool = effectivePathTool(event.modifierFlags)
        if let (i, part) = pathHandleHit(n, screen: screen) {
            if tool == .cut, part == .anchor {
                cutPath(n, atAnchor: i)
                return true
            }
            if event.clickCount == 2, part == .anchor { togglePointSmooth(n, i); return true }
            editor.selectedPathPoint = i
            editor.beginGesture()
            gesture = .pathPoint(.init(nodeID: n.id, index: i, part: part, original: n))
            needsDisplay = true
            return true
        }
        if let hit = pathSegmentHit(n, screen: screen) {
            pathHover = nil
            switch tool {
            case .move: insertPointAndDrag(n, hit)
            case .bend: beginBend(n, hit, page: page)
            case .cut: cutPath(n, segment: hit)
            }
            needsDisplay = true
            return true
        }
        if editor.nodeContains(n, page, tolerance: 4 / zoom) {
            editor.selectedPathPoint = nil
            needsDisplay = true
            return true
        }
        return false
    }

    /// Writes `m` back during a gesture, keeping its place in the tree.
    private func replaceInGesture(_ m: Node) {
        let id = m.id
        editor.updateInGesture(affecting: [id]) { doc in
            guard let current = doc.nodes[id] else { return }
            var m = m
            m.childIDs = current.childIDs
            m.parentID = current.parentID
            doc.nodes[id] = m
            doc.refreshAncestorGroups(of: id)
        }
    }

    private func insertPointAndDrag(_ n: Node, _ hit: PathHover) {
        guard var v = n.path else { return }
        let index = v.insertPoint(segment: hit.a, hit.b, t: hit.t)
        var m = n
        m.path = v
        Editor.normalizePath(&m)
        editor.beginGesture()
        replaceInGesture(m)
        editor.selectedPathPoint = index
        gesture = .pathPoint(.init(nodeID: n.id, index: index, part: .anchor, original: m, undoName: "Add Point"))
    }

    private func beginBend(_ n: Node, _ hit: PathHover, page: CGPoint) {
        editor.beginGesture()
        editor.selectedPathPoint = nil
        gesture = .pathBend(.init(nodeID: n.id, a: hit.a, b: hit.b, t: hit.t, start: page, original: n))
    }

    func updateBend(_ st: CanvasGesture.PathBendState, page: CGPoint) {
        guard let original = st.original.path,
              original.points.indices.contains(st.a), original.points.indices.contains(st.b) else { return }
        // The drag in the path's own (unrotated, unflipped) coordinates.
        let inv = st.original.transform.inverted()
        let delta = page.applying(inv) - st.start.applying(inv)
        var v = original
        v.bend(segment: st.a, st.b, t: st.t, delta: delta, from: original)
        var m = st.original
        m.path = v
        Editor.normalizePath(&m)
        replaceInGesture(m)
    }

    private func cutPath(_ n: Node, atAnchor i: Int) {
        guard var v = n.path, let head = v.cut(at: i) else { NSSound.beep(); return }
        commitCut(n, v, head: head)
    }

    private func cutPath(_ n: Node, segment hit: PathHover) {
        guard var v = n.path else { return }
        let i = v.insertPoint(segment: hit.a, hit.b, t: hit.t)
        guard let head = v.cut(at: i) else { return }
        commitCut(n, v, head: head)
    }

    private func commitCut(_ n: Node, _ v: VectorPath, head: Int) {
        editor.update([n.id], key: "", name: "Cut Path") { m in
            m.path = v
            Editor.normalizePath(&m)
        }
        editor.selectedPathPoint = head
        needsDisplay = true
    }

    func togglePointSmooth(_ n: Node, _ i: Int) {
        guard var v = n.path, v.points.indices.contains(i) else { return }
        var pt = v.points[i]
        if pt.isSmooth {
            pt.inC = nil; pt.outC = nil
        } else {
            let nb = v.neighbours(of: i)
            let prev = nb.prev.map { v.points[$0].p } ?? pt.p
            let next = nb.next.map { v.points[$0].p } ?? pt.p
            let t = (next - prev) / 4
            guard t.length > 0.001 else { return }
            if nb.prev != nil { pt.inC = pt.p - t }
            if nb.next != nil { pt.outC = pt.p + t }
        }
        v.points[i] = pt
        editor.update([n.id], key: "", name: "Edit Path") { m in
            m.path = v
            Editor.normalizePath(&m)
        }
    }

    func deleteSelectedPathPoint() -> Bool {
        guard let id = editor.editingPathID, let i = editor.selectedPathPoint, let n = editor.document.nodes[id],
              var v = n.path, v.points.indices.contains(i) else { return false }
        guard v.removePoint(i) else { NSSound.beep(); return true }
        editor.update([id], key: "", name: "Delete Point") { m in
            m.path = v
            Editor.normalizePath(&m)
        }
        editor.selectedPathPoint = nil
        return true
    }

    // MARK: Cursor

    /// The cursor for the current spot while editing a path, or nil to fall through.
    func pathEditCursor(screen: CGPoint) -> NSCursor? {
        guard let n = editingPathNode else { return nil }
        let tool = effectivePathTool()
        if case .pathBend = gesture { return Cursors.bend }
        if pathHandleHit(n, screen: screen) != nil { return tool == .cut ? Cursors.scissors : .arrow }
        guard pathHover != nil || pathSegmentHit(n, screen: screen) != nil else { return .arrow }
        switch tool {
        case .move: return Cursors.penAdd
        case .bend: return Cursors.bend
        case .cut: return Cursors.scissors
        }
    }

    // MARK: Drawing

    func drawPathEditing(_ n: Node, _ ctx: CGContext) {
        guard let v = n.path else { return }
        let t = n.transform
        func s(_ p: CGPoint) -> CGPoint { editor.camera.toScreen(p.applying(t)) }

        ctx.addPath(screenPath(for: n))
        ctx.setStrokeColor(accent)
        ctx.setLineWidth(1)
        ctx.strokePath()

        // The segment under the cursor, and what clicking it would do.
        if let h = pathHover, case .idle = gesture, v.points.indices.contains(h.a), v.points.indices.contains(h.b) {
            let c = v.cubic(h.a, h.b)
            ctx.move(to: s(c.p0))
            if c.isLine { ctx.addLine(to: s(c.p3)) } else { ctx.addCurve(to: s(c.p3), control1: s(c.c1), control2: s(c.c2)) }
            ctx.setStrokeColor(accent)
            ctx.setLineWidth(2)
            ctx.strokePath()
            switch effectivePathTool() {
            case .move:
                // Figma's "add point here" dot at the segment's midpoint.
                let m = editor.camera.toScreen(h.mid)
                drawPathAnchor(m, ctx, radius: h.nearMid ? 4 : 3, filled: false, ghost: !h.nearMid)
            case .cut:
                let p = editor.camera.toScreen(h.point)
                let r: CGFloat = 4
                ctx.setFillColor(NSColor.white.cgColor)
                ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
                ctx.setStrokeColor(NSColor.systemPink.cgColor)
                ctx.setLineWidth(1.5)
                ctx.strokeEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
            case .bend:
                break
            }
        }

        // Handles of the selected anchor and its neighbours.
        for i in pathHandleAnchors(v).sorted() {
            let pt = v.points[i]
            for c in [pt.inC, pt.outC].compactMap({ $0 }) where c.distance(to: pt.p) > 0.001 {
                ctx.move(to: s(pt.p)); ctx.addLine(to: s(c))
                ctx.setStrokeColor(accent.copy(alpha: 0.7) ?? accent)
                ctx.setLineWidth(1)
                ctx.strokePath()
                drawPathAnchor(s(c), ctx, radius: 2.75, filled: false)
            }
        }

        // Anchors: hollow circles, the selected one filled.
        for (i, pt) in v.points.enumerated() {
            drawPathAnchor(s(pt.p), ctx, radius: 3.75, filled: editor.selectedPathPoint == i)
        }
    }

    private func drawPathAnchor(_ p: CGPoint, _ ctx: CGContext, radius: CGFloat, filled: Bool, ghost: Bool = false) {
        let r = CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2)
        ctx.setFillColor(filled ? accent : NSColor.white.cgColor)
        ctx.fillEllipse(in: r)
        ctx.setStrokeColor(ghost ? (accent.copy(alpha: 0.55) ?? accent) : accent)
        ctx.setLineWidth(1.25)
        ctx.strokeEllipse(in: r)
    }
}

extension Cursors {
    private static func iconCursor(_ symbol: String, hotSpot: (NSSize) -> NSPoint) -> NSCursor {
        let base = NSImage(icon: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .medium)) ?? NSImage()
        // A white halo keeps the black glyph readable on any canvas colour.
        let size = NSSize(width: base.size.width + 4, height: base.size.height + 4)
        let image = NSImage(size: size, flipped: false) { rect in
            let tinted = { (color: NSColor) -> NSImage in
                let img = NSImage(size: base.size, flipped: false) { r in
                    base.draw(in: r)
                    color.set()
                    r.fill(using: .sourceAtop)
                    return true
                }
                return img
            }
            let halo = tinted(.white)
            for dx in [-1.0, 0, 1] { for dy in [-1.0, 0, 1] { halo.draw(at: NSPoint(x: 2 + dx, y: 2 + dy), from: .zero, operation: .sourceOver, fraction: 1) } }
            tinted(.black).draw(at: NSPoint(x: 2, y: 2), from: .zero, operation: .sourceOver, fraction: 1)
            return true
        }
        return NSCursor(image: image, hotSpot: hotSpot(size))
    }

    /// Pen with a plus: clicking adds a point on the segment.
    static let penAdd: NSCursor = iconCursor("pencil.tip.crop.circle.badge.plus") { s in NSPoint(x: 3, y: s.height - 3) }
    static let bend: NSCursor = iconCursor("point.topleft.down.to.point.bottomright.curvepath") { s in NSPoint(x: s.width / 2, y: s.height / 2) }
    static let scissors: NSCursor = iconCursor("scissors") { s in NSPoint(x: s.width / 2, y: s.height / 2) }
}
