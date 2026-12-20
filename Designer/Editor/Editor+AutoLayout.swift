import AppKit

/// Where a dragged layer would land inside an auto-layout frame, with the insertion line to draw.
struct AutoLayoutDrop: Equatable {
    var frame: UUID
    /// Index in the frame's `childIDs` (counted without the dragged layers).
    var index: Int
    /// The insertion line's end points in page space.
    var line: (CGPoint, CGPoint)

    static func == (a: AutoLayoutDrop, b: AutoLayoutDrop) -> Bool {
        a.frame == b.frame && a.index == b.index && a.line.0 == b.line.0 && a.line.1 == b.line.1
    }
}

extension Editor {
    // MARK: Add / remove (⇧A, ⌥⇧A)

    /// ⇧A: a selected frame gains auto layout in place; anything else is wrapped in a new
    /// auto-layout frame. Direction and gap are read off the current arrangement.
    func addAutoLayout() {
        let ids = document.sortedByZ(topLevelSelection).filter { document.nodes[$0] != nil }
        guard let top = ids.last else { return }
        if ids.count == 1, let n = document.nodes[top], n.kind == .frame {
            guard n.autoLayout == nil else { return }
            perform("Add Auto Layout") { doc in Editor.addLayout(toFrame: top, in: &doc) }
            return
        }
        guard let box = CGRect.union(ids.compactMap { document.nodes[$0]?.aabb }) else { return }
        let (layout, order) = AutoLayout.inferred(from: ids.compactMap { document.nodes[$0]?.aabb })
        let ordered = order.map { ids[$0] }
        let parent = document.nodes[top]?.parentID
        let pi = pageIndex
        var wrapper = makeNode(.frame, rect: box)
        wrapper.fills = []
        wrapper.autoLayout = layout
        wrapper.layoutSizing = LayoutSizing(horizontal: .hug, vertical: .hug)
        let wrapperID = wrapper.id
        perform("Add Auto Layout") { doc in
            let siblings = doc.siblings(of: top)
            // Inside another auto layout the wrapper takes the place of the first selected layer.
            let inLayout = parent.flatMap { doc.nodes[$0]?.isAutoLayoutFrame } == true
            let slot = inLayout
                ? ids.compactMap { siblings.firstIndex(of: $0) }.min() : siblings.firstIndex(of: top).map { $0 + 1 }
            doc.insert(wrapper, parent: parent, pageIndex: pi, at: slot)
            for id in ordered {
                doc.move(id, toParent: wrapperID, pageIndex: pi, at: nil)
                // Fill and absolute only meant something in the old parent.
                if var s = doc.nodes[id]?.layoutSizing {
                    if s.horizontal == .fill { s.horizontal = .fixed }
                    if s.vertical == .fill { s.vertical = .fixed }
                    s.absolute = false
                    doc.nodes[id]?.layoutSizing = s
                }
            }
            doc.refreshGroups(from: wrapperID)
        }
        selection = [wrapperID]
    }

    /// Turns a frame into an auto-layout frame without moving or resizing it.
    static func addLayout(toFrame id: UUID, in doc: inout DesignDocument) {
        guard var f = doc.nodes[id] else { return }
        let visible = f.childIDs.filter { doc.nodes[$0]?.isVisible == true }
        let hidden = f.childIDs.filter { !visible.contains($0) }
        let (layout, order) = AutoLayout.inferred(from: visible.compactMap { doc.nodes[$0]?.aabb }, container: f.aabb)
        f.autoLayout = layout
        f.childIDs = order.map { visible[$0] } + hidden
        doc.nodes[id] = f
    }

    /// ⌥⇧A: removes auto layout from the selected frames; children stay where they are.
    func removeAutoLayout() {
        let frames = selection.filter { document.nodes[$0]?.isAutoLayoutFrame == true }
        guard !frames.isEmpty else { return }
        perform("Remove Auto Layout") { doc in
            for id in frames {
                guard var f = doc.nodes[id] else { continue }
                f.autoLayout = nil
                if var s = f.layoutSizing {
                    if s.horizontal == .hug { s.horizontal = .fixed }
                    if s.vertical == .hug { s.vertical = .fixed }
                    f.layoutSizing = s
                }
                doc.nodes[id] = f
                for c in f.childIDs { doc.nodes[c]?.layoutSizing = nil }
            }
        }
    }

    // MARK: Inspector edits

    /// Edits the layout settings of every selected auto-layout frame.
    func updateAutoLayout(key: String, name: String, _ body: @escaping (inout AutoLayout) -> Void) {
        let ids = selection.filter { document.nodes[$0]?.isAutoLayoutFrame == true }
        update(Array(ids), key: key, name: name) { n in
            guard var l = n.autoLayout else { return }
            body(&l)
            n.autoLayout = l
        }
    }

    /// Fixed / Hug / Fill for the selection along an axis; layers the mode doesn't apply to are skipped.
    func setLayoutSizing(_ axis: Axis, _ mode: LayoutSizeMode) {
        let ids = selection.filter { id in
            guard let n = document.nodes[id] else { return false }
            return AutoLayoutEngine.availableModes(for: n, axis, inFlow: AutoLayoutEngine.isInFlow(id, in: document)).contains(mode)
        }
        update(Array(ids), key: "", name: "Resizing") { n in
            var s = n.layoutSizing ?? LayoutSizing()
            s[axis] = mode
            n.layoutSizing = s
            if n.kind == .text, axis == .horizontal {
                let keepsBox = n.textStyle?.sizing == .fixedSize
                n.textStyle?.sizing = mode == .hug ? .autoWidth : (keepsBox ? .fixedSize : .fixedWidth)
            }
        }
    }

    // MARK: Min / max size

    /// The selected layers that can carry min / max sizes.
    var limitTargets: [UUID] {
        selection.filter { id in
            document.nodes[id].map { AutoLayoutEngine.supportsLimits($0, inFlow: AutoLayoutEngine.isInFlow(id, in: document)) } ?? false
        }
    }

    /// Adds a min or max size starting at each layer's current size (Figma's "Add min width…").
    func addSizeLimit(_ axis: Axis, maximum: Bool) {
        update(limitTargets, key: "", name: maximum ? "Add Max Size" : "Add Min Size") { n in
            var s = n.layoutSizing ?? LayoutSizing()
            let v = n.ownSize(axis).rounded()
            if maximum { s.setMaximum(axis, v) } else { s.setMinimum(axis, v) }
            n.layoutSizing = s
        }
    }

    /// Sets (or with nil removes) a min or max size.
    func setSizeLimit(_ axis: Axis, maximum: Bool, _ value: Double?) {
        update(limitTargets, key: value == nil ? "" : "limit\(axis)\(maximum)", name: value == nil ? "Remove Size Limit" : "Size Limit") { n in
            var s = n.layoutSizing ?? LayoutSizing()
            if maximum { s.setMaximum(axis, value) } else { s.setMinimum(axis, value) }
            n.layoutSizing = s
        }
    }

    /// Absolute position: the layer ignores its parent's auto layout.
    func toggleAbsolutePosition() {
        let ids = selection.filter { document.nodes[$0]?.parentID.flatMap { document.nodes[$0]?.isAutoLayoutFrame } == true }
        guard !ids.isEmpty else { return }
        let on = !ids.allSatisfy { document.nodes[$0]?.layoutSizing?.absolute == true }
        update(Array(ids), key: "", name: "Absolute Position", structure: true) { n in
            var s = n.layoutSizing ?? LayoutSizing()
            s.absolute = on
            n.layoutSizing = s
        }
    }

    // MARK: Dragging

    /// The auto-layout frame under `page` and where dragged layers would be inserted in it.
    func layoutDrop(at page: CGPoint, excluding ids: [UUID]) -> AutoLayoutDrop? {
        // frame(at:) skips an excluded subtree at its root.
        let excluded = Set(ids)
        guard let fid = frame(at: page, excluding: excluded), let f = document.nodes[fid], let layout = f.autoLayout else { return nil }
        let horizontal = layout.direction == .horizontal
        let inverse = f.transform.inverted()
        let local = page.applying(inverse)
        let flow = AutoLayoutEngine.flowChildren(of: f, in: document).filter { !excluded.contains($0) }
        let boxes = flow.map { CGRect(points: (document.nodes[$0]?.pageCorners ?? []).map { $0.applying(inverse) }) }
        let wrapped = layout.wraps && !boxes.isEmpty
        // Wrapped layouts insert within the row nearest the pointer; others along the single axis.
        let rows = wrapped ? Self.rowRanges(of: boxes) : [boxes.startIndex..<boxes.endIndex]
        let band = wrapped ? Self.row(at: local.y, in: rows, boxes: boxes) : rows[0]
        let pointer = horizontal ? local.x : local.y
        let index = band.lowerBound + boxes[band].filter { (horizontal ? $0.midX : $0.midY) < pointer }.count

        let siblings = f.childIDs.filter { !excluded.contains($0) }
        let insertion: Int
        if flow.isEmpty { insertion = siblings.count }
        else if index < flow.count { insertion = siblings.firstIndex(of: flow[index]) ?? siblings.count }
        else { insertion = (siblings.firstIndex(of: flow[flow.count - 1]) ?? siblings.count - 1) + 1 }

        // Along the stacking axis: halfway through the gap, or just outside the first / last item
        // of the row.
        let length = horizontal ? f.width : f.height
        let half = max(abs(layout.gap), 4) / 2
        let near: (CGRect) -> Double = { horizontal ? $0.minX : $0.minY }
        let far: (CGRect) -> Double = { horizontal ? $0.maxX : $0.maxY }
        var p: Double
        switch (index > band.lowerBound ? boxes[index - 1] : nil, index < band.upperBound ? boxes[index] : nil) {
        case let (prev?, next?): p = (far(prev) + near(next)) / 2
        case let (nil, next?): p = near(next) - half
        case let (prev?, nil): p = far(prev) + half
        default: p = length / 2
        }
        p = min(max(p, 1), max(length - 1, 1))
        // Across it: the frame's inner box, or the height of the row being inserted into.
        let crossLength = horizontal ? f.height : f.width
        let padStart = horizontal ? layout.paddingTop : layout.paddingLeft
        let padEnd = horizontal ? layout.paddingBottom : layout.paddingRight
        var c0 = padStart, c1 = crossLength - padEnd
        if wrapped, let rowBox = CGRect.union(Array(boxes[band])) { c0 = rowBox.minY; c1 = rowBox.maxY }
        if c1 - c0 < 8 { c0 = 0; c1 = crossLength }
        let a = horizontal ? CGPoint(x: p, y: c0) : CGPoint(x: c0, y: p)
        let b = horizontal ? CGPoint(x: p, y: c1) : CGPoint(x: c1, y: p)
        return AutoLayoutDrop(frame: fid, index: insertion, line: (a.applying(f.transform), b.applying(f.transform)))
    }

    /// Splits boxes (in flow order) into the rows of a wrapped layout: a box starts a new row
    /// when it sits below everything in the current one.
    static func rowRanges(of boxes: [CGRect]) -> [Range<Int>] {
        guard !boxes.isEmpty else { return [] }
        var rows: [Range<Int>] = []
        var first = 0
        var bottom = boxes[0].maxY
        for i in boxes.indices.dropFirst() {
            if boxes[i].minY >= bottom - 0.5 {
                rows.append(first..<i)
                first = i
                bottom = boxes[i].maxY
            } else {
                bottom = max(bottom, boxes[i].maxY)
            }
        }
        rows.append(first..<boxes.count)
        return rows
    }

    /// The row a pointer at `y` is nearest to: rows own the gaps halfway to their neighbours.
    static func row(at y: Double, in rows: [Range<Int>], boxes: [CGRect]) -> Range<Int> {
        for (i, r) in rows.enumerated().dropLast() {
            let bottom = boxes[r].map(\.maxY).max() ?? 0
            let nextTop = boxes[rows[i + 1]].map(\.minY).min() ?? bottom
            if y < (bottom + nextTop) / 2 { return r }
        }
        return rows[rows.count - 1]
    }

    /// Ends a layer drag: inserts into the indicated auto-layout frame, or reparents as usual,
    /// then lets the affected layouts settle.
    func finishTranslate(_ ids: [UUID], drop: AutoLayoutDrop?) {
        suspendsAutoLayout = false
        if let drop, let frame = document.nodes[drop.frame] {
            if ids.count == 1, let id = ids.first, frame.childIDs.firstIndex(of: id) == drop.index,
               document.nodes[id]?.layoutSizing?.absolute != true {
                // Returning to the same slot only needs to settle that layout.
                updateInGesture(affecting: ids) { _ in }
            } else {
                dropIntoAutoLayout(ids, drop)
            }
        } else {
            reparentAfterMove(ids)
            // Reparenting already solves layout. A same-parent drop only needs
            // to put flow children back into their enclosing layout.
            if !AutoLayoutEngine.affectedFrames(for: ids, in: document).isEmpty {
                updateInGesture(structure: true, affecting: ids) { _ in }
            }
        }
    }

    private func dropIntoAutoLayout(_ ids: [UUID], _ drop: AutoLayoutDrop) {
        let pi = pageIndex
        updateInGesture(structure: true) { doc in
            let moving = doc.sortedByZ(ids)
            var groups: [UUID] = []
            for id in moving {
                if let p = doc.nodes[id]?.parentID, doc.nodes[p]?.kind == .group, !groups.contains(p) { groups.append(p) }
                doc.detach(id)
            }
            for (k, id) in moving.enumerated() {
                guard var n = doc.nodes[id] else { continue }
                if var s = n.layoutSizing { s.absolute = false; n.layoutSizing = s }
                doc.insert(n, parent: drop.frame, pageIndex: pi, at: drop.index + k)
            }
            for g in groups where doc.nodes[g] != nil {
                if doc.nodes[g]?.childIDs.isEmpty == true { doc.delete(g) } else { doc.refreshGroups(from: g) }
            }
        }
    }
}
