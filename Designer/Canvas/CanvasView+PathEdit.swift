import AppKit

struct PathControl: Equatable {
    let index: Int
    let part: PathPart
}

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
    /// The tool in effect, with ⌘ temporarily turning Move into Bend.
    func effectivePathTool(_ flags: NSEvent.ModifierFlags = NSEvent.modifierFlags) -> PathEditTool {
        if editor.pathEditTool == .move && flags.contains(.command) { return .bend }
        return editor.pathEditTool
    }

    /// Anchors whose handles are shown: the selected anchor and its neighbours, plus the ends
    /// of a segment being bent.
    func pathHandleAnchors(_ v: VectorPath) -> Set<Int> {
        var out: Set<Int> = []
        for i in editor.selectedPathPoints where v.points.indices.contains(i) {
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
        var best: (Int, PathPart, CGFloat)?
        func consider(_ i: Int, _ part: PathPart, _ p: CGPoint, radius: CGFloat) {
            let distance = p.distance(to: screen)
            if distance < radius, distance < (best?.2 ?? .infinity) { best = (i, part, distance) }
        }
        for (i, p) in v.points.enumerated() {
            consider(i, .anchor, s(p.p), radius: 7)
        }
        for i in pathHandleAnchors(v).sorted() {
            let p = v.points[i]
            for (part, c) in [(PathPart.outC, p.outC), (.inC, p.inC)] {
                if let c, s(c).distance(to: s(p.p)) > 3 { consider(i, part, s(c), radius: 6) }
            }
        }
        return best.map { ($0.0, $0.1) }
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
        var control: PathControl?
        if case .idle = gesture, let n = editor.editingPathNode {
            if let (i, part) = pathHandleHit(n, screen: screen) {
                control = PathControl(index: i, part: part)
            } else {
                h = pathSegmentHit(n, screen: screen)
            }
        }
        guard h != pathHover || control != pathControlHover else { return false }
        pathControlHover = control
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
            let shift = event.modifierFlags.contains(.shift)
            let wasSelected = editor.selectedPathPoints.contains(i)
            if part == .anchor && shift {
                // Shift-click toggles the anchor; a newly added one can be dragged right away.
                if wasSelected {
                    editor.selectedPathPoints.remove(i)
                    needsDisplay = true
                    return true
                }
                editor.selectedPathPoints.insert(i)
            } else if !wasSelected {
                editor.selectedPathPoints = [i]
            }
            let moving = part == .anchor ? editor.validSelectedPathPoints : [i]
            editor.beginGesture()
            gesture = .pathPoint(.init(nodeID: n.id, index: i, part: part, original: n, moving: moving,
                                       snap: pathSnapEngine(n, excluding: Set(moving + [i])),
                                       collapseOnClick: part == .anchor && wasSelected && !shift && moving.count > 1))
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
        // Elsewhere: drag a selection rectangle over the anchors. Pressing on another layer
        // leaves edit mode instead (the enclosing frame and the path's groups don't count).
        let inside = editor.nodeContains(n, page, tolerance: 4 / zoom)
        if !inside, let other = editor.selectableHit(at: page, deep: false), other != n.id,
           !editor.document.ancestors(of: n.id).contains(other) {
            return false
        }
        let shift = event.modifierFlags.contains(.shift)
        let base = shift ? editor.selectedPathPoints : []
        gesture = .pathMarquee(.init(start: page, startScreen: screen, base: base, inside: inside))
        if !shift { editor.selectedPathPoints = [] }
        needsDisplay = true
        return true
    }

    /// Snap targets for dragging part of `n`: other layers, plus the path's own anchors
    /// except `excluding` (the ones that move).
    func pathSnapEngine(_ n: Node, excluding: Set<Int>) -> SnapEngine {
        var snap = SnapEngine(editor: editor, excluding: [n.id])
        if let v = n.path {
            snap.addPoints(v.points.indices.filter { !excluding.contains($0) }.map { v.points[$0].p.applying(n.transform) })
        }
        return snap
    }

    /// Drags an anchor (with the rest of the point selection) or a handle.
    func updatePathPoint(_ st: CanvasGesture.PathDragState, page: CGPoint, flags: NSEvent.ModifierFlags) {
        let orig = st.original
        guard var v = orig.path, v.points.indices.contains(st.index) else { return }
        let shift = flags.contains(.shift), alt = flags.contains(.option), noSnap = flags.contains(.control)
        let t = orig.transform, inv = t.inverted()
        let start = v.points[st.index]
        var target = page
        guides = []
        func snapped(_ p: CGPoint) -> CGPoint {
            guard !noSnap, let snap = st.snap else { return p }
            let r = snap.snapPoint(p, threshold: 6 / zoom)
            guides = r.1
            return r.0
        }
        switch st.part {
        case .anchor:
            if shift {
                // Constrain to 45° steps: from the other end of a two-point line, otherwise
                // from where the drag started.
                let from = v.points.count == 2 ? v.points[1 - st.index].p : start.p
                target = target.constrained45(from: from.applying(t))
            } else {
                target = snapped(target)
            }
            if editor.snapToPixels && guides.isEmpty { target = target.rounded }
            let d = target.applying(inv) - start.p
            for i in Set(st.moving + [st.index]) where v.points.indices.contains(i) {
                v.points[i] = v.points[i].offset(by: d)
            }
        case .inC, .outC:
            target = shift ? target.constrained45(from: start.p.applying(t)) : snapped(target)
            var pt = start
            // ⌥ breaks the mirroring for good, like Figma.
            let breaking = alt && start.inC != nil && start.outC != nil
            pt.setHandle(st.part, to: target.applying(inv), mode: alt ? .none : start.effectiveMirror)
            if breaking { pt.mirror = PathMirror.none }
            v.points[st.index] = pt
        }
        var m = orig
        m.path = v
        Editor.normalizePath(&m)
        replaceInGesture(m)
    }

    func updatePathMarquee(_ st: CanvasGesture.PathMarqueeState, page: CGPoint, screen: CGPoint) {
        guard marqueeRect != nil || screen.distance(to: st.startScreen) > 3,
              let n = editor.editingPathNode, let v = n.path else { return }
        let rect = CGRect(x: min(st.start.x, page.x), y: min(st.start.y, page.y),
                          width: abs(page.x - st.start.x), height: abs(page.y - st.start.y))
        marqueeRect = rect
        var sel = st.base
        for (i, p) in v.points.enumerated() where rect.contains(p.p.applying(n.transform)) { sel.insert(i) }
        if sel != editor.selectedPathPoints { editor.selectedPathPoints = sel }
        needsDisplay = true
    }

    func finishPathMarquee(_ st: CanvasGesture.PathMarqueeState) {
        let dragged = marqueeRect != nil
        marqueeRect = nil
        // A plain click outside the shape leaves edit mode (and deselects, like clicking
        // empty canvas); inside it only clears the point selection.
        if !dragged, !st.inside, st.base.isEmpty {
            editor.selection = []
        }
    }

    /// Writes `m` back during a gesture, keeping its place in the tree.
    func replaceInGesture(_ m: Node) {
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
        gesture = .pathPoint(.init(nodeID: n.id, index: index, part: .anchor, original: m, undoName: "Add Point",
                                   snap: pathSnapEngine(m, excluding: [index])))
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
        pt.mirror = nil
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

    // MARK: Cursor

    /// The cursor for the current spot while editing a path, or nil to fall through.
    func pathEditCursor(screen: CGPoint) -> NSCursor? {
        guard let n = editor.editingPathNode else { return nil }
        let tool = effectivePathTool()
        if case .pathBend = gesture { return Cursors.bend }
        if pathHandleHit(n, screen: screen) != nil { return tool == .cut ? Cursors.scissors : .arrow }
        guard pathHover != nil || pathSegmentHit(n, screen: screen) != nil else { return .arrow }
        switch tool {
        case .move: return Cursors.pen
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
                drawAnchor(editor.camera.toScreen(h.point), in: ctx, highlighted: h.nearMid, radius: 3.2)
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

        let focused: PathControl?
        switch gesture {
        case .pathPoint(let drag): focused = PathControl(index: drag.index, part: drag.part)
        case .idle: focused = pathControlHover
        default: focused = nil
        }
        for i in pathHandleAnchors(v).sorted() {
            let pt = v.points[i]
            for (part, c) in [(PathPart.inC, pt.inC), (.outC, pt.outC)] {
                if let c {
                    drawTangent(from: s(pt.p), to: s(c),
                                active: focused == PathControl(index: i, part: part), in: ctx)
                }
            }
        }
        for (i, pt) in v.points.enumerated() {
            drawAnchor(s(pt.p), in: ctx, active: editor.selectedPathPoints.contains(i),
                       highlighted: focused == PathControl(index: i, part: .anchor))
        }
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

    static let bend: NSCursor = iconCursor("point.topleft.down.to.point.bottomright.curvepath") { s in NSPoint(x: s.width / 2, y: s.height / 2) }
    static let scissors: NSCursor = iconCursor("scissors") { s in NSPoint(x: s.width / 2, y: s.height / 2) }
}
