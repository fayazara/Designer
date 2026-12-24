import AppKit

extension CanvasView {
    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        stopCameraAnimation()
        lastMouseEvent = event
        if textView != nil {
            endTextEditing()
            if editor.tool == .text { return }
        }
        window?.makeFirstResponder(self)

        let screen = screenPoint(event)
        let page = editor.camera.toPage(screen)
        let flags = event.modifierFlags

        if spaceHeld || editor.tool == .hand {
            gesture = .panning(last: screen)
            NSCursor.closedHand.set()
            return
        }
        if beginGuideInteraction(screen: screen) { return }
        if editor.isPrototyping, editor.tool == .move, prototypeMouseDown(event, screen: screen, page: page) { return }

        if editor.tool == .move || editor.tool == .comment, let pin = commentPin(at: screen) {
            editor.tool = .move
            editor.openCommentID = editor.openCommentID == pin ? nil : pin
            return
        }

        switch editor.tool {
        case .comment:
            editor.beginComment(at: page, on: editor.hitChain(at: page, tolerance: 4 / zoom)?.last)
        case .move:
            selectDown(event, screen: screen, page: page, flags: flags)
        case .pen:
            penDown(screen: screen, flags: flags, clickCount: event.clickCount)
        case .pencil:
            pencilPoints = [page]
            gesture = .pencil
        case .hand:
            break
        default:
            guard let kind = editor.tool.nodeKind else { return }
            let snap = SnapEngine(editor: editor, excluding: [])
            var start = snapPoint(page, snap: snap)
            if editor.snapToPixels { start = start.rounded }
            gesture = .creating(.init(kind: kind, start: start, startScreen: screen, nodeID: nil, parent: editor.frame(at: start), snap: snap))
        }
    }

    override func mouseDragged(with event: NSEvent) {
        lastMouseEvent = event
        let screen = screenPoint(event)
        let page = editor.camera.toPage(screen)
        let flags = event.modifierFlags
        if rulers.drag != nil { updateGuideDrag(screen: screen); return }
        if protoDrag != nil { prototypeMouseDragged(page: page); return }
        autoscrollIfNeeded(event)

        switch gesture {
        case .idle:
            break
        case let .panning(last):
            editor.panBy(screen - last)
            gesture = .panning(last: screen)
        case let .pointing(start, startScreen, hit, _, _, alt):
            guard screen.distance(to: startScreen) > 3 else { return }
            if hit != nil, !editor.selection.isEmpty {
                beginTranslate(from: start, alt: alt)
                mouseDragged(with: event)
            }
        case var .translating(st):
            updateTranslate(&st, page: page, shift: flags.contains(.shift), noSnap: flags.contains(.control))
            gesture = .translating(st)
        case let .marquee(start, base, context):
            updateMarquee(start: start, current: page, base: base, context: context)
        case let .resizing(st):
            updateResize(st, page: page, shift: flags.contains(.shift), alt: flags.contains(.option), noSnap: flags.contains(.control),
                         constraints: !flags.contains(.command))
        case var .rotating(st):
            updateRotate(&st, page: page, shift: flags.contains(.shift))
            gesture = .rotating(st)
            updateCursor()
        case var .creating(st):
            updateCreate(&st, page: page, screen: screen, shift: flags.contains(.shift), alt: flags.contains(.option))
            gesture = .creating(st)
        case .pencil:
            if let last = pencilPoints.last, last.distance(to: page) * zoom > 1 { pencilPoints.append(page) }
            needsDisplay = true
        case let .pathPoint(st):
            updatePathPoint(st, page: page, flags: flags)
        case let .pathBend(st):
            updateBend(st, page: page)
        case let .pathMarquee(st):
            updatePathMarquee(st, page: page, screen: screen)
        case .penHandle:
            penDrag(page: page, flags: flags)
        case var .arc(st):
            updateArcDrag(&st, page: page, shift: flags.contains(.shift))
            gesture = .arc(st)
        case var .gradient(st):
            updateGradientDrag(&st, page: page, shift: flags.contains(.shift))
            gesture = .gradient(st)
        }
    }

    override func mouseUp(with event: NSEvent) {
        lastMouseEvent = event
        if rulers.drag != nil {
            finishGuideDrag()
            updateHover(event)
            updateCursor()
            return
        }
        if protoDrag != nil { prototypeMouseUp(event); return }
        let page = pagePoint(event)
        switch gesture {
        case .panning:
            if editor.tool == .pen { trackPen(event) }
        case let .pointing(_, _, hit, wasSelected, shift, _):
            if let hit, wasSelected, !shift, editor.selection.count > 1 { editor.selection = [hit] }
        case let .translating(st):
            if st.preview != nil, st.applied != .zero { translate(st.ids, by: st.applied) }
            editor.finishTranslate(st.ids, drop: layoutDrop)
            layoutDrop = nil
            editor.endGesture("Move")
        case .marquee:
            marqueeRect = nil
        case .resizing:
            editor.endGesture("Resize")
        case .rotating:
            rotationLabel = nil
            editor.endGesture("Rotate")
        case let .creating(st):
            finishCreate(st, page: page)
        case .pencil:
            finishPencil()
        case let .pathPoint(st):
            if st.collapseOnClick, editor.document.nodes[st.nodeID]?.path == st.original.path {
                editor.selectedPathPoints = [st.index]
            }
            editor.endGesture(st.undoName)
        case .pathBend:
            editor.endGesture("Bend Path")
        case let .pathMarquee(st):
            finishPathMarquee(st)
        case .arc:
            rotationLabel = nil
            editor.endGesture("Edit Arc", structure: false)
        case .gradient:
            editor.endGesture("Edit Gradient", structure: false)
        case .penHandle:
            pen?.draggingHandle = false
            penPointer = nil
            if pen?.closed == true { commitPen() }
        case .idle:
            break
        }
        gesture = .idle
        guides = []
        layoutDrop = nil
        needsDisplay = true
        if editor.editingPathID != nil { updatePathHover(screen: screenPoint(event)) }
        updateHover(event)
        updateCursor()
    }

    override func rightMouseDown(with event: NSEvent) {
        if textView != nil { endTextEditing() }
        let page = pagePoint(event)
        if let hit = editor.selectableHit(at: page, deep: false), !editor.selection.contains(hit) {
            editor.selection = [hit]
        }
        super.rightMouseDown(with: event)
    }

    override func otherMouseDown(with event: NSEvent) {
        gesture = .panning(last: screenPoint(event))
        NSCursor.closedHand.set()
    }

    override func otherMouseDragged(with event: NSEvent) {
        if case let .panning(last) = gesture {
            let s = screenPoint(event)
            editor.panBy(s - last)
            gesture = .panning(last: s)
        }
    }

    override func otherMouseUp(with event: NSEvent) {
        gesture = .idle
        updateCursor()
    }

    override func mouseMoved(with event: NSEvent) {
        lastMouseEvent = event
        if editor.tool == .pen { trackPen(event) }
        if editor.editingPathID != nil || pathHover != nil || pathControlHover != nil { updatePathHover(screen: screenPoint(event)) }
        updateHover(event)
        updateCursor()
    }

    override func mouseExited(with event: NSEvent) {
        editor.hoveredID = nil
        rulers.hoveredGuide = nil
        rulers.measureTarget = nil
        penPointer = nil
        pathHover = nil
        pathControlHover = nil
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func cursorUpdate(with event: NSEvent) { updateCursor() }

    private func autoscrollIfNeeded(_ event: NSEvent) {
        switch gesture {
        case .translating, .marquee, .resizing, .creating: break
        default: return
        }
        let p = screenPoint(event)
        let edge: CGFloat = 24
        var d = CGPoint.zero
        if p.x < edge { d.x = edge - p.x } else if p.x > bounds.width - edge { d.x = bounds.width - edge - p.x }
        if p.y < edge { d.y = edge - p.y } else if p.y > bounds.height - edge { d.y = bounds.height - edge - p.y }
        if d != .zero { editor.panBy(d * 0.5) }
    }

    func updateHover(_ event: NSEvent) {
        updateRulerHover()
        guard editor.tool == .move, textView == nil, case .idle = gesture else {
            if editor.hoveredID != nil { editor.hoveredID = nil }
            return
        }
        let screen = screenPoint(event)
        if let title = frameTitleHit(screen) { editor.hoveredID = title; return }
        let page = editor.camera.toPage(screen)
        var hit = editor.selectableHit(at: page, deep: event.modifierFlags.contains(.command))
        if let h = hit, editor.isRootFrame(h), editor.document.nodes[h]?.childIDs.isEmpty == false { hit = nil }
        editor.hoveredID = hit
    }

    func frameTitleHit(_ screen: CGPoint) -> UUID? {
        titledFrames(near: CGRect(origin: screen, size: CGSize(width: 1, height: 1)))
            .last { !$0.isLocked && frameTitleRect($0).insetBy(dx: -2, dy: -2).contains(screen) }?.id
    }

    // MARK: Select tool

    private func selectDown(_ event: NSEvent, screen: CGPoint, page: CGPoint, flags: NSEvent.ModifierFlags) {
        // Path editing takes precedence.
        if let n = editor.editingPathNode {
            if pathEditMouseDown(n, event: event, screen: screen, page: page) { return }
            editor.editingPathID = nil
            pathHover = nil
            pathControlHover = nil
        }

        if beginGradientDrag(screen) { return }

        if let line = singleLine, let v = line.path {
            for (i, p) in v.points.enumerated() where editor.camera.toScreen(p.p.applying(line.transform)).distance(to: screen) < 8 {
                editor.beginGesture()
                gesture = .pathPoint(.init(nodeID: line.id, index: i, part: .anchor, original: line))
                return
            }
        }

        // AppKit counts uninterrupted clicks 1, 2, 3, 4… Enter once per pair.
        let doubleClick = event.clickCount > 0 && event.clickCount.isMultiple(of: 2)
        // Double-clicking the selected path edits it, even where its outline runs under a
        // resize handle (a path's bounding box always touches its outermost segments).
        if doubleClick, editor.selection.count == 1, let sel = editor.selection.first,
           let n = editor.document.nodes[sel], n.isPathBased, !n.isLocked, editor.nodeContains(n, page, tolerance: 4 / zoom) {
            if case .resizing = gesture { editor.cancelGesture() }
            gesture = .idle
            editor.editingPathID = sel
            needsDisplay = true
            return
        }

        // Small nested layers can be entirely covered by their resize handles.
        if doubleClick, handleDoubleClick(page: page, screen: screen) { return }
        if let arcHandle = arcHandleHit(screen), beginArcDrag(arcHandle) { return }

        if let handle = handleHit(screen) {
            switch handle {
            case .resize: beginResize(handle, page: page)
            case let .rotate(x, y): beginRotate(page: page, cornerAngle: atan2(CGFloat(y), CGFloat(x)))
            }
            return
        }

        var hit: UUID? = frameTitleHit(screen)
        if hit == nil { hit = editor.selectableHit(at: page, deep: flags.contains(.command)) }

        // A root frame with content behaves like empty canvas (marquee) unless already selected.
        if let h = hit, frameTitleHit(screen) == nil, editor.isRootFrame(h), editor.document.nodes[h]?.childIDs.isEmpty == false,
           !editor.selection.contains(h), !flags.contains(.command) {
            hit = nil
        }

        let shift = flags.contains(.shift)
        if let hit {
            let wasSelected = editor.selection.contains(hit)
            if shift {
                if wasSelected { editor.selection.remove(hit) } else { editor.selection.insert(hit) }
            } else if !wasSelected {
                editor.selection = [hit]
            }
            gesture = .pointing(start: page, startScreen: screen, hit: editor.selection.contains(hit) ? hit : nil, wasSelected: wasSelected, shift: shift, alt: flags.contains(.option))
            needsDisplay = true
        } else {
            let base = shift ? editor.selection : []
            if !shift { editor.selection = [] }
            // Marquee inside a root frame selects that frame's children.
            var context: UUID?
            if let chain = editor.hitChain(at: page, tolerance: 0), let root = chain.first, editor.isRootFrame(root) { context = root }
            gesture = .marquee(start: page, base: base, context: context)
        }
    }

    private func handleDoubleClick(page: CGPoint, screen: CGPoint) -> Bool {
        if let title = frameTitleHit(screen) {
            editor.renamingLayerID = title
            return true
        }
        // Double-click inside a selected group enters it.
        if let sel = editor.selection.first, editor.selection.count == 1, let n = editor.document.nodes[sel], n.kind.isContainer,
           let child = editor.childHit(at: page, inside: sel) {
            editor.selection = [child]
            if editor.document.nodes[child]?.kind == .text { editor.beginTextEditing(child) }
            return true
        }
        guard let hit = editor.selectableHit(at: page, deep: false), let n = editor.document.nodes[hit] else {
            return false
        }
        switch n.kind {
        case .text:
            editor.beginTextEditing(hit)
            return true
        case .path, .line, .arrow:
            editor.selection = [hit]
            editor.editingPathID = hit
            return true
        case .group, .frame:
            if let child = editor.childHit(at: page, inside: hit) { editor.selection = [child]; return true }
            return false
        default:
            return false
        }
    }

    func handleHit(_ screen: CGPoint) -> Handle? {
        guard editor.tool == .move, editor.editingPathID == nil, singleLine == nil,
              let frame = selectionFrame(), !editor.selection.contains(where: { editor.document.nodes[$0]?.isLocked == true }) else { return nil }
        let size = frame.size
        let screenW = size.width * zoom, screenH = size.height * zoom
        func s(_ x: Int, _ y: Int) -> CGPoint {
            editor.camera.toScreen(frame.toPage(CGPoint(x: CGFloat(x) * size.width / 2, y: CGFloat(y) * size.height / 2)))
        }
        let corners = [(-1, -1), (1, -1), (1, 1), (-1, 1)]
        for (x, y) in corners where s(x, y).distance(to: screen) < 7 { return .resize(x: x, y: y) }

        // Edges stay live but invisible.
        let local = frame.toLocal(editor.camera.toPage(screen)) * zoom
        let hw = screenW / 2, hh = screenH / 2
        let edge: CGFloat = 5
        if screenW > 12 && screenH > 12 {
            if abs(local.y) < hh - 6 {
                if abs(local.x + hw) < edge { return .resize(x: -1, y: 0) }
                if abs(local.x - hw) < edge { return .resize(x: 1, y: 0) }
            }
            if abs(local.x) < hw - 6 {
                if abs(local.y + hh) < edge { return .resize(x: 0, y: -1) }
                if abs(local.y - hh) < edge { return .resize(x: 0, y: 1) }
            }
        } else if screenH <= 12, abs(local.y) < edge + 2 {
            if abs(local.x + hw) < edge { return .resize(x: -1, y: 0) }
            if abs(local.x - hw) < edge { return .resize(x: 1, y: 0) }
        }

        // Rotation zones just outside each corner.
        for (x, y) in corners {
            let d = s(x, y).distance(to: screen)
            let outside = abs(local.x) > hw || abs(local.y) > hh
            if d >= 7 && d < 22 && outside { return .rotate(x: x, y: y) }
        }
        return nil
    }

    // MARK: Translate

    private func beginTranslate(from start: CGPoint, alt: Bool) {
        editor.beginGesture()
        // Dragged layers float free of auto layout until they're dropped.
        editor.suspendsAutoLayout = true
        var ids = editor.topLevelSelection.filter { !editor.document.isEffectivelyLocked($0) }
        if alt {
            ids = editor.duplicateInGesture(ids)
            editor.selection = Set(ids)
        }
        let box = CGRect.union(ids.compactMap { editor.document.nodes[$0]?.aabb }) ?? .zero
        gesture = .translating(.init(start: start, ids: ids, startBox: box,
                                     snap: SnapEngine(editor: editor, excluding: Set(ids)),
                                     preview: DragPreview(canvas: self, ids: ids)))
    }

    private func updateTranslate(_ st: inout CanvasGesture.TranslateState, page: CGPoint, shift: Bool, noSnap: Bool) {
        updateLayoutDrop(page: page, ids: st.ids)
        var d = page - st.start
        if shift { if abs(d.x) > abs(d.y) { d.y = 0 } else { d.x = 0 } }
        guides = []
        if !noSnap {
            let r = st.snap.snap(st.startBox.offsetBy(dx: d.x, dy: d.y), threshold: 6 / zoom,
                                 xs: shift && d.x == 0 ? [] : [0, 1, 2], ys: shift && d.y == 0 ? [] : [0, 1, 2])
            d.x += r.dx; d.y += r.dy
            guides = r.guides
        }
        if editor.snapToPixels {
            d.x = (st.startBox.minX + d.x).rounded() - st.startBox.minX
            d.y = (st.startBox.minY + d.y).rounded() - st.startBox.minY
        }
        let inc = d - st.applied
        guard inc != .zero else { return }
        if st.preview != nil { needsDisplay = true }
        else { translate(st.ids, by: inc) }
        st.applied = d
    }

    private func translate(_ ids: [UUID], by inc: CGPoint) {
        editor.updateInGesture { doc in
            for id in ids {
                doc.translate(id, dx: inc.x, dy: inc.y)
                doc.refreshAncestorGroups(of: id)
            }
        }
    }

    // MARK: Marquee

    private func updateMarquee(start: CGPoint, current: CGPoint, base: Set<UUID>, context: UUID?) {
        let rect = CGRect(from: start, to: current)
        marqueeRect = rect
        let doc = editor.document
        let candidates = context.flatMap { doc.nodes[$0]?.childIDs } ?? editor.currentPage.rootIDs
        var hits = base
        for id in candidates {
            guard let n = doc.nodes[id], n.isVisible, !n.isLocked else { continue }
            let box = n.aabb
            // Root frames need to be fully enclosed so you can marquee inside them.
            let selected = (n.kind == .frame && context == nil && !n.childIDs.isEmpty) ? rect.contains(box) : rect.intersects(box)
            if selected { hits.insert(id) }
        }
        if hits != editor.selection { editor.selection = hits }
        needsDisplay = true
    }

    // MARK: Resize

    private func beginResize(_ handle: Handle, page: CGPoint) {
        guard let frame = selectionFrame() else { return }
        editor.beginGesture()
        let ids = editor.topLevelSelection
        var originals: [UUID: Node] = [:]
        for id in ids {
            originals[id] = editor.document.nodes[id]
            for d in editor.document.descendants(of: id) { originals[d] = editor.document.nodes[d] }
        }
        let single = ids.count == 1 && editor.document.nodes[ids[0]]?.kind != .group ? ids[0] : nil
        let lock = single.flatMap { editor.document.nodes[$0]?.lockAspect } ?? false
        let grab = frame.toLocal(page) - handle.local(in: frame.size)
        gesture = .resizing(.init(handle: handle, frame: frame, grab: grab, ids: ids, single: single, originals: originals,
                                  snap: SnapEngine(editor: editor, excluding: Set(ids)), lockAspect: lock))
    }

    private func updateResize(_ st: CanvasGesture.ResizeState, page: CGPoint, shift: Bool, alt: Bool, noSnap: Bool, constraints: Bool = true) {
        let f = st.frame
        let w0 = max(f.size.width, 0.0001), h0 = max(f.size.height, 0.0001)
        guard case let .resize(hx, hy) = st.handle else { return }
        var q = f.toLocal(page) - st.grab
        guides = []

        if f.rotation == 0 {
            if !noSnap {
                let pagePoint = q + f.center
                let r = st.snap.snapPoint(pagePoint, threshold: 6 / zoom)
                if hx != 0 { q.x = r.0.x - f.center.x }
                if hy != 0 { q.y = r.0.y - f.center.y }
                guides = r.1.filter { ($0.vertical && hx != 0) || (!$0.vertical && hy != 0) }
            }
            if editor.snapToPixels {
                q.x = (f.center.x + q.x).rounded() - f.center.x
                q.y = (f.center.y + q.y).rounded() - f.center.y
            }
        }

        var l = -w0 / 2, r = w0 / 2, t = -h0 / 2, b = h0 / 2
        if hx == -1 { l = q.x } else if hx == 1 { r = q.x }
        if hy == -1 { t = q.y } else if hy == 1 { b = q.y }
        if alt {
            if hx == -1 { r = -l } else if hx == 1 { l = -r }
            if hy == -1 { b = -t } else if hy == 1 { t = -b }
        }
        if shift || st.lockAspect {
            let aspect = w0 / h0
            var nw = max(r - l, 1), nh = max(b - t, 1)
            if hx != 0 && hy != 0 {
                if nw / w0 > nh / h0 { nh = nw / aspect } else { nw = nh * aspect }
                if alt { l = -nw / 2; r = nw / 2; t = -nh / 2; b = nh / 2 } else {
                    if hx == -1 { l = r - nw } else { r = l + nw }
                    if hy == -1 { t = b - nh } else { b = t + nh }
                }
            } else if hx != 0 {
                nh = nw / aspect
                t = -nh / 2; b = nh / 2
            } else if hy != 0 {
                nw = nh * aspect
                l = -nw / 2; r = nw / 2
            }
        }
        if r - l < 1 { if hx == -1 { l = r - 1 } else { r = l + 1 } }
        if b - t < 1 { if hy == -1 { t = b - 1 } else { b = t + 1 } }

        let nw = r - l, nh = b - t
        let nc = f.toPage(CGPoint(x: (l + r) / 2, y: (t + b) / 2))

        if let id = st.single, let orig = st.originals[id] {
            editor.updateInGesture { doc in
                var n = orig
                n.childIDs = doc.nodes[id]?.childIDs ?? orig.childIDs
                n.parentID = doc.nodes[id]?.parentID
                Editor.resize(&n, width: nw, height: nh, anchorTopLeft: false)
                if n.kind == .text {
                    // Text height follows its content; keep the top edge where it was.
                    n.setCenter(f.toPage(CGPoint(x: (l + r) / 2, y: t + n.height / 2)))
                } else {
                    n.setCenter(nc)
                }
                doc.nodes[id] = n
                if n.kind == .frame {
                    ConstraintEngine.reflow(frame: id, from: orig, in: &doc, originals: st.originals, apply: constraints)
                }
                doc.refreshAncestorGroups(of: id)
            }
        } else {
            let old = CGRect(x: f.center.x - w0 / 2, y: f.center.y - h0 / 2, width: w0, height: h0)
            let new = CGRect(x: nc.x - nw / 2, y: nc.y - nh / 2, width: nw, height: nh)
            let ids = st.ids, originals = st.originals
            editor.updateInGesture { doc in Editor.scale(ids, from: old, to: new, in: &doc, originals: originals) }
        }
    }

    // MARK: Rotate

    private func beginRotate(page: CGPoint, cornerAngle: CGFloat) {
        guard let frame = selectionFrame() else { return }
        editor.beginGesture()
        let ids = editor.topLevelSelection
        var originals: [UUID: Node] = [:]
        for id in ids {
            originals[id] = editor.document.nodes[id]
            for d in editor.document.descendants(of: id) { originals[d] = editor.document.nodes[d] }
        }
        let a = atan2(page.y - frame.center.y, page.x - frame.center.x)
        gesture = .rotating(.init(pivot: frame.center, startAngle: a, base: degrees(frame.rotation),
                                  cornerAngle: cornerAngle, ids: ids, originals: originals))
    }

    private func updateRotate(_ st: inout CanvasGesture.RotateState, page: CGPoint, shift: Bool) {
        let a = atan2(page.y - st.pivot.y, page.x - st.pivot.x)
        var delta = degrees(a - st.startAngle)
        if shift {
            let total = ((st.base + delta) / 15).rounded() * 15
            delta = total - st.base
        }
        st.delta = delta
        rotationLabel = "\(formatNumber(normalizeDegrees(st.base + delta), decimals: 1))°"
        let originals = st.originals, pivot = st.pivot, ids = st.ids
        editor.updateInGesture { doc in
            var groups: [UUID] = []
            for (id, orig) in originals {
                if orig.kind == .group { groups.append(id); continue }
                guard var n = doc.nodes[id] else { continue }
                n.rotation = normalizeDegrees(orig.rotation + delta)
                n.setCenter(orig.center.rotated(by: radians(delta), around: pivot))
                doc.nodes[id] = n
            }
            for g in groups.sorted(by: { doc.depth(of: $0) > doc.depth(of: $1) }) { doc.fitGroup(g) }
            for id in ids { doc.refreshAncestorGroups(of: id) }
        }
    }

    // MARK: Create

    private func snapPoint(_ p: CGPoint, snap: SnapEngine) -> CGPoint {
        let r = snap.snapPoint(p, threshold: 6 / zoom)
        guides = r.1
        return r.0
    }

    private func updateCreate(_ st: inout CanvasGesture.CreateState, page: CGPoint, screen: CGPoint, shift: Bool, alt: Bool) {
        var end = snapPoint(page, snap: st.snap)
        if editor.snapToPixels { end = end.rounded }

        if st.nodeID == nil {
            guard screen.distance(to: st.startScreen) > 3 else { return }
            editor.beginGesture()
            var n = editor.makeNode(st.kind, rect: CGRect(origin: st.start, size: .zero))
            if st.kind == .text { n.textStyle?.sizing = .fixedWidth }
            st.nodeID = n.id
            editor.insertInGesture(n, parent: st.parent)
            editor.selection = [n.id]
        }
        guard let id = st.nodeID else { return }
        let start = st.start, kind = st.kind

        if kind == .line || kind == .arrow {
            if shift { end = end.constrained45(from: start) }
            editor.updateInGesture { doc in
                guard var n = doc.nodes[id] else { return }
                let r = CGRect(from: start, to: end)
                n.x = r.minX; n.y = r.minY; n.width = r.width; n.height = r.height
                n.path = VectorPath(points: [PathPoint(start - r.origin), PathPoint(end - r.origin)])
                doc.nodes[id] = n
                doc.refreshAncestorGroups(of: id)
            }
            return
        }

        var d = end - start
        if shift {
            let s = max(abs(d.x), abs(d.y))
            d = CGPoint(x: d.x < 0 ? -s : s, y: d.y < 0 ? -s : s)
        }
        var rect = alt ? CGRect(x: start.x - abs(d.x), y: start.y - abs(d.y), width: abs(d.x) * 2, height: abs(d.y) * 2)
                       : CGRect(from: start, to: start + d)
        if editor.snapToPixels { rect = rect.integral }
        editor.updateInGesture { doc in
            guard var n = doc.nodes[id] else { return }
            n.x = rect.minX; n.y = rect.minY
            n.width = max(rect.width, kind == .text ? 8 : 0.01)
            n.height = max(rect.height, 0.01)
            if n.kind == .text { TextLayout.fit(&n) }
            doc.nodes[id] = n
            doc.refreshAncestorGroups(of: id)
        }
    }

    private func finishCreate(_ st: CanvasGesture.CreateState, page: CGPoint) {
        var id = st.nodeID
        if id == nil {
            // A click without dragging creates a default-sized layer.
            editor.beginGesture()
            var n: Node
            switch st.kind {
            case .text:
                n = editor.makeNode(.text, rect: CGRect(x: st.start.x, y: st.start.y - 10, width: 10, height: 20))
                TextLayout.fit(&n)
            case .line, .arrow:
                n = editor.makeNode(st.kind, rect: CGRect(x: st.start.x, y: st.start.y, width: 100, height: 0))
                n.path = VectorPath(points: [PathPoint(.zero), PathPoint(CGPoint(x: 100, y: 0))])
            default:
                n = editor.makeNode(st.kind, rect: CGRect(x: st.start.x, y: st.start.y, width: 100, height: 100))
            }
            editor.insertInGesture(n, parent: st.parent)
            id = n.id
        }
        guard let id else { return }
        editor.selection = [id]
        editor.tool = .move
        if st.kind == .text {
            editor.beginTextEditing(id, isNew: true)
        } else {
            editor.endGesture("Add \(st.kind.displayName)")
        }
    }

    // MARK: Pencil

    private func finishPencil() {
        defer { pencilPoints = [] }
        guard pencilPoints.count > 1 else { return }
        let pts = ShapeGeometry.smoothPath(from: pencilPoints, tolerance: 1.5 / zoom)
        var n = editor.makeNode(.path, rect: .zero)
        n.name = editor.nextName(for: .path)
        n.path = VectorPath(points: pts)
        n.strokes = [Stroke(color: .black, width: 2, align: .center)]
        n.x = 0; n.y = 0; n.width = 0; n.height = 0
        Editor.normalizePath(&n)
        let parent = editor.frame(at: pencilPoints[0])
        editor.beginGesture()
        editor.insertInGesture(n, parent: parent)
        editor.endGesture("Draw")
    }

    // MARK: Scroll & zoom

    override func scrollWheel(with event: NSEvent) {
        stopCameraAnimation()
        let p = screenPoint(event)
        let flags = event.modifierFlags
        if flags.contains(.command) || flags.contains(.control) {
            let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 8
            editor.zoomBy(exp(dy * 0.01), around: p)
        } else if event.hasPreciseScrollingDeltas {
            editor.panBy(CGPoint(x: event.scrollingDeltaX, y: event.scrollingDeltaY))
        } else {
            // Classic mouse wheel: line deltas.
            editor.panBy(CGPoint(x: event.scrollingDeltaX * 16, y: event.scrollingDeltaY * 16))
        }
        if editor.tool == .pen { trackPen(event); updateCursor() }
        if let e = lastMouseEvent, case .translating = gesture { mouseDragged(with: e) }
        if event.phase == .ended || event.momentumPhase == .ended { surface.cameraDidRest() }
    }

    override func magnify(with event: NSEvent) {
        stopCameraAnimation()
        editor.zoomBy(1 + event.magnification, around: screenPoint(event))
        if editor.tool == .pen { trackPen(event); updateCursor() }
        if event.phase == .ended || event.phase == .cancelled { surface.cameraDidRest() }
    }

    override func smartMagnify(with event: NSEvent) {
        if abs(editor.camera.zoom - 1) > 0.01 { editor.zoom(to: 1, around: screenPoint(event)) } else { editor.zoomToFit() }
    }

    // MARK: Cursor

    func updateCursor() {
        if case .panning = gesture { NSCursor.closedHand.set(); return }
        if case let .rotating(st) = gesture {
            Cursors.rotate(angle: st.cornerAngle + radians(st.base + st.delta)).set()
            return
        }
        if spaceHeld || editor.tool == .hand { NSCursor.openHand.set(); return }
        switch editor.tool {
        case .move:
            guard let e = lastMouseEvent ?? NSApp.currentEvent, window != nil else { NSCursor.arrow.set(); return }
            if let cursor = guideHoverCursor { cursor.set(); return }
            let screen = convert(e.locationInWindow, from: nil)
            if commentPin(at: screen) != nil { NSCursor.pointingHand.set(); return }
            if let cursor = pathEditCursor(screen: screen) { cursor.set(); return }
            if arcHandleHit(screen) != nil || gradientHandleHover(screen) { NSCursor.pointingHand.set(); return }
            if let handle = handleHit(screen), let frame = selectionFrame() {
                switch handle {
                case let .resize(x, y):
                    let base = atan2(CGFloat(y), CGFloat(x))
                    Cursors.resize(angle: base + frame.rotation).set()
                case let .rotate(x, y):
                    Cursors.rotate(angle: atan2(CGFloat(y), CGFloat(x)) + frame.rotation).set()
                }
                return
            }
            NSCursor.arrow.set()
        case .text:
            NSCursor.iBeam.set()
        case .pen:
            (penDestination?.closes == true ? Cursors.penClose : Cursors.pen).set()
        default:
            NSCursor.crosshair.set()
        }
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let code = event.keyCode

        if code == 49 {  // space
            if !event.isARepeat { spaceHeld = true; needsDisplay = true; updateCursor() }
            return
        }
        if editor.isPrototyping, flags.isDisjoint(with: [.command, .option, .control]), prototypeKeyDown(event) { return }

        if pen != nil {
            switch code {
            case 36, 76, 53: commitPen(); return
            case 51, 117:
                removePenPoint()
                return
            default: break
            }
        }

        switch code {
        case 53:  // escape
            if case .idle = gesture, editor.gradientEdit != nil { editor.endGradientEdit(); needsDisplay = true; return }
            if rulers.drag != nil { rulers.drag = nil; needsDisplay = true; return }
            if case .idle = gesture {} else { editor.cancelGesture(); gesture = .idle; guides = []; layoutDrop = nil; marqueeRect = nil; needsDisplay = true; return }
            if editor.editingPathID != nil { editor.editingPathID = nil; return }
            if editor.tool != .move { editor.tool = .move; return }
            let parents = Set(editor.selection.compactMap { editor.document.nodes[$0]?.parentID })
            editor.selection = parents.isEmpty ? [] : parents
            return
        case 48:  // tab
            if editor.editingPathID == nil, !flags.contains(.command), !flags.contains(.option) {
                editor.selectSibling(forward: !flags.contains(.shift))
                return
            }
        case 36, 76:  // return
            if flags.contains(.shift) { editor.selectParent(); return }
            if editor.selection.count == 1, let n = editor.selectedNodes.first {
                switch n.kind {
                case .text: editor.beginTextEditing(n.id); return
                case .path, .line, .arrow: editor.editingPathID = editor.editingPathID == nil ? n.id : nil; return
                default: break
                }
            }
            editor.selectChildren()
            return
        case 51, 117:  // delete
            if editor.removeSelectedGradientStop() { needsDisplay = true; return }
            if editor.editingPathID != nil, editor.deleteSelectedPathPoints() { needsDisplay = true; return }
            editor.deleteSelection()
            return
        case 123, 124, 125, 126:
            let step: CGFloat = flags.contains(.shift) ? 10 : 1
            let d: CGPoint = code == 123 ? CGPoint(x: -step, y: 0) : code == 124 ? CGPoint(x: step, y: 0) : code == 125 ? CGPoint(x: 0, y: step) : CGPoint(x: 0, y: -step)
            if editor.editingPathID != nil, !editor.validSelectedPathPoints.isEmpty {
                editor.movePathPoints(by: d)
                return
            }
            nudge(d)
            return
        default:
            break
        }

        if flags.contains(.command) { super.keyDown(with: event); return }

        // Vector edit bar: V move, B bend, X cut.
        if editor.editingPathID != nil, !flags.contains(.option), !flags.contains(.shift) {
            switch chars {
            case "v": editor.pathEditTool = .move; updateCursor(); return
            case "b": editor.pathEditTool = .bend; updateCursor(); return
            case "x": editor.pathEditTool = .cut; updateCursor(); return
            default: break
            }
        }

        // Boolean operations (Figma's shortcuts). Checked before the ⌥ alignment keys, which
        // would otherwise take ⌥⇧S as "align bottom".
        if flags.contains(.option), flags.contains(.shift) {
            switch chars {
            case "u": editor.applyBoolean(.union); return
            case "s": editor.applyBoolean(.subtract); return
            case "i": editor.applyBoolean(.intersect); return
            case "x": editor.applyBoolean(.exclude); return
            default: break
            }
        }

        if flags.contains(.option) {
            if flags.contains(.shift), chars == "a" { editor.removeAutoLayout(); return }
            switch chars {
            case "a": editor.align(.left); return
            case "d": editor.align(.right); return
            case "w": editor.align(.top); return
            case "s": editor.align(.bottom); return
            case "h": flags.contains(.shift) ? editor.distribute(.horizontal) : editor.align(.hCenter); return
            case "v": flags.contains(.shift) ? editor.distribute(.vertical) : editor.align(.vCenter); return
            default: break
            }
        }

        if flags.contains(.shift) {
            switch code {
            case 18: editor.zoomToFit(); return          // 1
            case 19: editor.zoomToSelection(); return    // 2
            case 29: editor.zoom(to: 1); return          // 0
            default: break
            }
            switch chars {
            case "h": editor.flip(.horizontal); return
            case "v": editor.flip(.vertical); return
            case "l": editor.tool = .arrow; return
            case "p": editor.tool = .pencil; return
            case "a": editor.addAutoLayout(); return
            case "r": editor.showRulers.toggle(); return
            case "n": editor.stepFrame(forward: false); return
            default: break
            }
        }

        switch chars {
        case "v": editor.tool = .move
        case "h": editor.tool = .hand
        case "f": editor.tool = .frame
        case "a": editor.tool = .arrow
        case "r": editor.tool = .rectangle
        case "o": editor.tool = .ellipse
        case "l": editor.tool = .line
        case "p": editor.tool = .pen
        case "t": editor.tool = .text
        case "c": editor.tool = .comment
        case "k": if !editor.selection.isEmpty { editor.isScalePanelOpen.toggle() }
        case "n" where flags.isDisjoint(with: [.option, .control]): editor.stepFrame(forward: true)
        case "=", "+": editor.zoomIn()
        case "-": editor.zoomOut()
        default: super.keyDown(with: event)
        }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 {
            spaceHeld = false
            needsDisplay = true
            if case .panning = gesture { gesture = .idle }
            updateCursor()
            return
        }
        super.keyUp(with: event)
    }

    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        if editor.tool == .pen { penFlags = event.modifierFlags; needsDisplay = true; updateCursor() }
        if editor.editingPathID != nil { needsDisplay = true; updateCursor() }   // ⌘ turns Move into Bend.
        if case .translating = gesture { needsDisplay = true }   // ⌥ shows distances to the frame edges.
        if let e = lastMouseEvent, NSEvent.pressedMouseButtons & 1 == 1 {
            // Re-run the drag with the new modifiers (shift-constrain, alt-from-centre…).
            if let synthetic = NSEvent.mouseEvent(with: .leftMouseDragged, location: e.locationInWindow, modifierFlags: event.modifierFlags,
                                                  timestamp: event.timestamp, windowNumber: e.windowNumber, context: nil,
                                                  eventNumber: 0, clickCount: 1, pressure: 1) {
                mouseDragged(with: synthetic)
            }
        } else if let e = lastMouseEvent {
            updateHover(e)
        }
    }

    private func nudge(_ d: CGPoint) {
        let ids = editor.topLevelSelection
        guard !ids.isEmpty else { return }
        editor.performCoalesced(key: "nudge", name: "Nudge") { doc in
            for id in ids {
                doc.translate(id, dx: d.x, dy: d.y)
                doc.refreshAncestorGroups(of: id)
            }
        }
    }

    // MARK: Responder actions (Edit menu)

    @objc func copy(_ sender: Any?) { editor.copySelection() }
    @objc func cut(_ sender: Any?) { editor.copySelection(); editor.deleteSelection() }
    @objc func paste(_ sender: Any?) { editor.paste() }
    @objc func delete(_ sender: Any?) { editor.deleteSelection() }
    @objc override func selectAll(_ sender: Any?) {
        if editor.editingPathID != nil { editor.selectAllPathPoints(); needsDisplay = true; return }
        editor.selectAll()
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)), #selector(cut(_:)), #selector(delete(_:)): !editor.selection.isEmpty
        default: true
        }
    }

    // MARK: Context menu

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        func add(_ title: String, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command, _ action: @escaping () -> Void) {
            let item = ClosureMenuItem(title: title, keyEquivalent: key, action: action)
            item.keyEquivalentModifierMask = mods
            menu.addItem(item)
        }
        let has = !editor.selection.isEmpty
        if has {
            add("Copy", "c") { [weak self] in self?.editor.copySelection() }
            add("Cut", "x") { [weak self] in self?.cut(nil) }
        }
        add("Paste", "v") { [weak self] in self?.editor.paste() }
        add("Paste in Place", "v", [.command, .shift]) { [weak self] in self?.editor.pasteInPlace() }
        if has {
            add("Paste to Replace", "r", [.command, .shift]) { [weak self] in self?.editor.pasteToReplace() }
            add("Copy Properties", "c", [.command, .option]) { [weak self] in self?.editor.copyProperties() }
            add("Paste Properties", "v", [.command, .option]) { [weak self] in self?.editor.pasteProperties() }
        }
        guard has else {
            menu.addItem(.separator())
            add("Select All", "a") { [weak self] in self?.editor.selectAll() }
            add("Zoom to Fit", "1", .shift) { [weak self] in self?.editor.zoomToFit() }
            return menu
        }
        add("Duplicate", "d") { [weak self] in self?.editor.duplicateSelection() }
        add("Delete", "\u{8}", []) { [weak self] in self?.editor.deleteSelection() }
        menu.addItem(.separator())
        add("Copy as PNG", "c", [.command, .shift]) { [weak self] in self?.editor.copyAsPNG() }
        add("Copy as SVG") { [weak self] in self?.editor.copyAsSVG() }
        add("Export…", "e", [.command, .shift]) { [weak self] in self?.editor.isExportSheetPresented = true }
        menu.addItem(.separator())
        add("Bring to Front", "]", [.command, .option]) { [weak self] in self?.editor.arrange(.front) }
        add("Bring Forward", "]") { [weak self] in self?.editor.arrange(.forward) }
        add("Send Backward", "[") { [weak self] in self?.editor.arrange(.backward) }
        add("Send to Back", "[", [.command, .option]) { [weak self] in self?.editor.arrange(.back) }
        menu.addItem(.separator())
        add("Group Selection", "g") { [weak self] in self?.editor.groupSelection() }
        add("Frame Selection", "g", [.command, .option]) { [weak self] in self?.editor.frameSelection() }
        if editor.canCreateComponent { add("Create Component", "k", [.command, .option]) { [weak self] in self?.editor.createComponent() } }
        if editor.canDetachInstance {
            add("Go to Main Component") { [weak self] in self?.editor.goToMainComponent() }
            if editor.selectionHasOverrides {
                let item = NSMenuItem(title: "Reset", action: nil, keyEquivalent: "")
                let sub = NSMenu()
                for p in editor.resettableProperties {
                    sub.addItem(ClosureMenuItem(title: "Reset \(p.title)", keyEquivalent: "") { [weak self] in self?.editor.resetOverrides(p.keys) })
                }
                if !sub.items.isEmpty { sub.addItem(.separator()) }
                sub.addItem(ClosureMenuItem(title: "Reset All Changes", keyEquivalent: "") { [weak self] in self?.editor.resetAllOverrides() })
                item.submenu = sub
                menu.addItem(item)
            }
            if editor.canPushOverrides { add("Push Changes to Main Component") { [weak self] in self?.editor.pushOverrides() } }
            add("Detach Instance", "b", [.command, .option]) { [weak self] in self?.editor.detachInstance() }
        }
        add("Add Auto Layout", "a", .shift) { [weak self] in self?.editor.addAutoLayout() }
        if editor.selectedNodes.contains(where: { $0.isAutoLayoutFrame }) {
            add("Remove Auto Layout", "a", [.shift, .option]) { [weak self] in self?.editor.removeAutoLayout() }
        }
        if editor.selectedNodes.contains(where: { $0.kind.isContainer }) {
            add("Ungroup", "g", [.command, .shift]) { [weak self] in self?.editor.ungroupSelection() }
        }
        menu.addItem(.separator())
        if editor.canDuplicateAsOption { add("Duplicate as Option") { [weak self] in self?.editor.duplicateAsOption() } }
        if editor.selectedOption != nil { add("Keep This Option") { [weak self] in self?.editor.keepSelectedOption() } }
        let targets = editor.optionTargets
        if !targets.isEmpty {
            let item = NSMenuItem(title: "Use in", action: nil, keyEquivalent: "")
            let sub = NSMenu()
            for t in targets { sub.addItem(ClosureMenuItem(title: t.name, keyEquivalent: "") { [weak self] in self?.editor.useSelection(in: t.id) }) }
            item.submenu = sub
            menu.addItem(item)
        }
        add("Apply Last Change to Similar") { [weak self] in self?.editor.applyLastChangeToSimilar() }
        if editor.canStressTest { add("Stress Test…") { [weak self] in self?.editor.beginStressTest() } }
        add("Add Comment", "c", []) { [weak self] in self?.editor.commentOnSelection() }
        if editor.canCreateBoolean || editor.selectionIsBoolean {
            menu.addItem(.separator())
            for (op, key) in [(BooleanOp.union, "u"), (.subtract, "s"), (.intersect, "i"), (.exclude, "x")] {
                add(op.title + (editor.canCreateBoolean ? " Selection" : ""), key, [.option, .shift]) { [weak self] in self?.editor.applyBoolean(op) }
            }
        }
        if editor.canFlatten { add("Flatten", "e") { [weak self] in self?.editor.flattenSelection() } }
        if editor.canOutlineStroke { add("Outline Stroke", "o", [.command, .option]) { [weak self] in self?.editor.outlineStroke() } }
        menu.addItem(.separator())
        add("Flip Horizontal", "h", .shift) { [weak self] in self?.editor.flip(.horizontal) }
        add("Flip Vertical", "v", .shift) { [weak self] in self?.editor.flip(.vertical) }
        add("Show/Hide", "h", [.command, .shift]) { [weak self] in self?.editor.toggleVisibility() }
        add("Lock/Unlock", "l", [.command, .shift]) { [weak self] in self?.editor.toggleLock() }
        return menu
    }
}

/// NSMenuItem that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, keyEquivalent: String, action: @escaping () -> Void) {
        handler = action
        super.init(title: title, action: #selector(run), keyEquivalent: keyEquivalent)
        target = self
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func run() { handler() }
}

/// Cursors drawn on demand and cached per angle step.
enum Cursors {
    private static var resizeCache: [Int: NSCursor] = [:]
    private static var rotateCache: [Int: NSCursor] = [:]

    static func resize(angle: CGFloat) -> NSCursor {
        let key = ((Int((angle / (.pi / 8)).rounded()) % 8) + 8) % 8
        if let c = resizeCache[key] { return c }
        let theta = CGFloat(key) * .pi / 8
        let image = NSImage(size: NSSize(width: 24, height: 24), flipped: true) { _ in
            let u = CGPoint(x: cos(theta), y: sin(theta)), v = CGPoint(x: -u.y, y: u.x)
            let c = CGPoint(x: 12, y: 12)
            let a = c - u * 7.5, b = c + u * 7.5
            let path = NSBezierPath()
            path.move(to: a); path.line(to: b)
            for (p, dir) in [(a, CGFloat(1)), (b, CGFloat(-1))] {
                path.move(to: p + u * (dir * 4) + v * 3.5)
                path.line(to: p)
                path.line(to: p + u * (dir * 4) - v * 3.5)
            }
            path.lineCapStyle = .round; path.lineJoinStyle = .round
            NSColor.white.setStroke(); path.lineWidth = 4; path.stroke()
            NSColor.black.setStroke(); path.lineWidth = 1.6; path.stroke()
            return true
        }
        let cursor = NSCursor(image: image, hotSpot: NSPoint(x: 12, y: 12))
        resizeCache[key] = cursor
        return cursor
    }

    static func rotate(angle: CGFloat) -> NSCursor {
        let degrees = angle * 180 / .pi
        let key = ((Int(degrees.rounded()) % 360) + 360) % 360
        if let c = rotateCache[key] { return c }
        let theta = CGFloat(key) * .pi / 180
        let image = NSImage(size: NSSize(width: 24, height: 24), flipped: true) { _ in
            let c = CGPoint(x: 12, y: 12)
            let path = NSBezierPath()
            // A quarter arc facing outward from the corner, with arrowheads.
            let start = theta - .pi * 0.3, end = theta + .pi * 0.3
            let r: CGFloat = 6
            let center = c - CGPoint(x: cos(theta), y: sin(theta)) * 3
            path.appendArc(withCenter: center, radius: r, startAngle: start * 180 / .pi, endAngle: end * 180 / .pi)
            for ang in [start, end] {
                let p = center + CGPoint(x: cos(ang), y: sin(ang)) * r
                let tangent = CGPoint(x: -sin(ang), y: cos(ang)) * (ang == start ? -1 : 1)
                let normal = CGPoint(x: cos(ang), y: sin(ang))
                // Tip sits just past the arc's end; the barbs sweep back along the arc.
                let tip = p + tangent * 2.5
                path.move(to: tip - tangent * 3.5 + normal * 2.8)
                path.line(to: tip)
                path.line(to: tip - tangent * 3.5 - normal * 2.8)
            }
            path.lineCapStyle = .round; path.lineJoinStyle = .round
            NSColor.white.setStroke(); path.lineWidth = 4; path.stroke()
            NSColor.black.setStroke(); path.lineWidth = 1.6; path.stroke()
            return true
        }
        let cursor = NSCursor(image: image, hotSpot: NSPoint(x: 12, y: 12))
        rotateCache[key] = cursor
        return cursor
    }

}
