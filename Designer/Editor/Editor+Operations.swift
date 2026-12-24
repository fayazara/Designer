import AppKit
import UniformTypeIdentifiers

nonisolated enum AlignEdge { case left, hCenter, right, top, vCenter, bottom }
nonisolated enum Axis { case horizontal, vertical }
nonisolated enum DropPosition { case above, below, inside }

extension Editor {
    // MARK: Factory

    /// New frames match the app's appearance: white in light mode, a dark grey (a step above
    /// the dark canvas so the frame stays visible) in dark mode. The colour is fixed once made.
    static var defaultFrameFill: RGBA {
        let dark = NSApp?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return dark ? RGBA(hex: "2C2C2E")! : .white
    }

    func makeNode(_ kind: NodeKind, rect: CGRect) -> Node {
        var n = Node(kind: kind, name: nextName(for: kind), rect: rect)
        switch kind {
        case .frame:
            n.fills = [Paint(Self.defaultFrameFill)]
        case .rectangle, .ellipse, .polygon, .star:
            n.fills = [Paint(.shapeDefault)]
            if kind == .polygon { n.sides = 3 }
        case .line, .arrow:
            n.strokes = [Stroke(color: .black, width: 2, align: .center)]
            if kind == .arrow { n.endMarker = .arrow }
        case .path:
            n.strokes = [Stroke(color: .black, width: 2, align: .center)]
        case .text:
            n.fills = [Paint(.black)]
            n.textStyle = TextStyle()
            n.text = ""
            n.name = "Text"
        case .image, .group:
            break
        }
        return n
    }

    /// Adds a node to the current page under `parent` (or the root), on top of its siblings.
    func insertInGesture(_ node: Node, parent: UUID?) {
        let pi = pageIndex
        updateInGesture(structure: true) { doc in
            doc.insert(node, parent: parent, pageIndex: pi)
            doc.refreshAncestorGroups(of: node.id)
        }
    }

    // MARK: Generic updates

    /// Edits nodes in place; text nodes are re-measured and containing groups refitted.
    func update(_ ids: [UUID], key: String, name: String, structure: Bool = false, _ body: @escaping (inout Node) -> Void) {
        guard !ids.isEmpty else { return }
        let apply: (inout DesignDocument) -> Void = { doc in
            for id in ids {
                guard var n = doc.nodes[id] else { continue }
                body(&n)
                if n.kind == .text { TextLayout.fit(&n) }
                doc.nodes[id] = n
                doc.refreshAncestorGroups(of: id)
            }
        }
        if key.isEmpty { perform(name, structure: structure, apply) } else {
            performCoalesced(key: key + ids.map(\.uuidString).joined(), name: name, structure: structure, apply)
        }
    }

    func updateSelection(key: String, name: String, structure: Bool = false, _ body: @escaping (inout Node) -> Void) {
        update(Array(selection), key: key, name: name, structure: structure, body)
    }

    func rename(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, document.nodes[id]?.name != trimmed else { return }
        update([id], key: "", name: "Rename", structure: true) { $0.name = trimmed }
    }

    // MARK: Geometry edits (inspector)

    func setPosition(x: Double?, y: Double?) {
        guard let box = selectionBounds else { return }
        let single = selection.count == 1 ? selectedNodes.first : nil
        let ox = single?.x ?? box.minX, oy = single?.y ?? box.minY
        let dx = x.map { $0 - ox } ?? 0, dy = y.map { $0 - oy } ?? 0
        guard dx != 0 || dy != 0 else { return }
        let ids = topLevelSelection
        performCoalesced(key: "pos", name: "Move", structure: false) { doc in
            for id in ids {
                doc.translate(id, dx: dx, dy: dy)
                doc.refreshGroups(from: id)
            }
        }
    }

    /// Sets the size of the selection. `applyConstraints: false` resizes a frame without moving
    /// or resizing its children (⌘ while dragging a handle).
    func setSize(width: Double?, height: Double?, applyConstraints: Bool = true) {
        if selection.count == 1, let n = selectedNodes.first, n.kind != .group {
            var w = max(width ?? n.width, 0.01), h = max(height ?? n.height, 0.01)
            if n.lockAspect || n.kind == .image && n.lockAspect {
                if width != nil { h = w * n.height / max(n.width, 0.01) } else if height != nil { w = h * n.width / max(n.height, 0.01) }
            }
            let id = n.id
            performCoalesced(key: "size", name: "Resize", structure: false) { doc in
                guard var m = doc.nodes[id] else { return }
                let before = m
                Editor.resize(&m, width: w, height: h, anchorTopLeft: true)
                doc.nodes[id] = m
                if applyConstraints, m.kind == .frame { ConstraintEngine.reflow(frame: id, from: before, in: &doc) }
                doc.refreshAncestorGroups(of: id)
            }
        } else if let box = selectionBounds {
            let nw = max(width ?? box.width, 0.01), nh = max(height ?? box.height, 0.01)
            let target = CGRect(x: box.minX, y: box.minY, width: nw, height: nh)
            let ids = topLevelSelection
            performCoalesced(key: "size", name: "Resize", structure: false) { doc in
                Editor.scale(ids, from: box, to: target, in: &doc)
            }
        }
    }

    /// Resizes one node keeping its top-left (in its own rotated frame) fixed.
    static func resize(_ n: inout Node, width w: Double, height h: Double, anchorTopLeft: Bool) {
        let oldW = n.width, oldH = n.height
        let sx = oldW > 0.0001 ? w / oldW : 1, sy = oldH > 0.0001 ? h / oldH : 1
        if n.isPathBased, var path = n.path {
            path.points = path.points.map { $0.scaled(sx: sx, sy: sy) }
            n.path = path
        }
        let topLeft = CGPoint(x: n.x, y: n.y)
        let oldCenter = n.center
        n.width = w
        n.height = h
        // Resizing by hand takes over from Hug and Fill on the axes that changed.
        n.pinSize(horizontal: abs(w - oldW) > 1e-6, vertical: abs(h - oldH) > 1e-6)
        if anchorTopLeft && n.rotation != 0 {
            // Keep the rotated top-left corner in place.
            let cornerOld = (topLeft - oldCenter).rotated(by: radians(n.rotation)) + oldCenter
            let half = CGPoint(x: -w / 2, y: -h / 2).rotated(by: radians(n.rotation))
            n.setCenter(cornerOld - half)
        }
        if n.kind == .text {
            if n.textStyle?.sizing != .fixedSize { n.textStyle?.sizing = .fixedWidth }
            TextLayout.fit(&n)
        }
    }

    /// Scales nodes (and their subtrees) from one page box to another — used by multi-selection
    /// and group resizing.
    static func scale(_ ids: [UUID], from old: CGRect, to new: CGRect, in doc: inout DesignDocument, originals: [UUID: Node]? = nil) {
        let sx = old.width > 0.0001 ? new.width / old.width : 1
        let sy = old.height > 0.0001 ? new.height / old.height : 1
        var groups: [UUID] = []
        func apply(_ id: UUID) {
            guard var n = originals?[id] ?? doc.nodes[id] else { return }
            let current = doc.nodes[id]
            n.childIDs = current?.childIDs ?? n.childIDs
            n.parentID = current?.parentID ?? n.parentID
            if n.kind == .group {
                groups.append(id)
            } else {
                let c = n.center
                let nc = CGPoint(x: new.minX + (c.x - old.minX) * sx, y: new.minY + (c.y - old.minY) * sy)
                // Rotated children scale along their own axes as an approximation.
                let rot = radians(n.rotation)
                let lsx = abs(cos(rot)) * sx + abs(sin(rot)) * sy
                let lsy = abs(sin(rot)) * sx + abs(cos(rot)) * sy
                let w = n.width * lsx, h = n.height * lsy
                if n.isPathBased, var path = n.path {
                    let psx = n.width > 0.0001 ? w / n.width : 1, psy = n.height > 0.0001 ? h / n.height : 1
                    path.points = path.points.map { $0.scaled(sx: psx, sy: psy) }
                    n.path = path
                }
                n.width = max(w, 0.01)
                n.height = max(h, 0.01)
                n.pinSize(horizontal: abs(sx - 1) > 1e-9, vertical: abs(sy - 1) > 1e-9)
                n.setCenter(nc)
                if n.kind == .text {
                    if n.textStyle?.sizing != .fixedSize { n.textStyle?.sizing = .fixedWidth }
                    TextLayout.fit(&n)
                }
                doc.nodes[id] = n
            }
            // An instance's layers follow its main, not its size.
            if !n.isInstance { for c in n.childIDs { apply(c) } }
        }
        for id in ids { apply(id) }
        for g in groups.reversed() { doc.fitGroup(g) }
        for id in ids { doc.refreshAncestorGroups(of: id) }
    }

    // MARK: Scale (K)

    /// Current scale of the selection relative to `scaleBase`.
    var scaleFactor: Double {
        guard let base = scaleBase, let now = selectionBounds else { return 1 }
        if base.width > 0.0001 { return now.width / base.width }
        if base.height > 0.0001 { return now.height / base.height }
        return 1
    }

    /// Scales the selection so it is `factor` × its size when the Scale panel opened.
    func setScaleFactor(_ factor: Double) {
        guard factor > 0 else { return }
        scaleSelection(by: factor / max(scaleFactor, 0.0001))
    }

    /// Scales the selection to a new width or height, keeping proportions.
    func setScaledSize(width: Double?, height: Double?) {
        guard let box = selectionBounds else { return }
        if let width, box.width > 0.0001 { scaleSelection(by: width / box.width) }
        else if let height, box.height > 0.0001 { scaleSelection(by: height / box.height) }
    }

    /// Uniformly scales the selection by `k` about `scaleAnchor`.
    func scaleSelection(by k: Double) {
        guard k.isFinite, k > 0, abs(k - 1) > 1e-9, let box = selectionBounds else { return }
        let anchor = CGPoint(x: box.minX + box.width * scaleAnchor.x, y: box.minY + box.height * scaleAnchor.y)
        let ids = topLevelSelection
        performCoalesced(key: "scale", name: "Scale", structure: false) { doc in
            Editor.scaleUniform(ids, by: k, about: anchor, in: &doc)
        }
    }

    /// Scales layers and their subtrees by `k` about a page point. Unlike resizing, everything
    /// with a size scales too: stroke widths and dashes, corner radii, shadow offsets and blur,
    /// font size and letter spacing — so the result looks like a zoomed copy.
    static func scaleUniform(_ ids: [UUID], by k: Double, about anchor: CGPoint, in doc: inout DesignDocument) {
        var groups: [UUID] = []
        func apply(_ id: UUID) {
            guard var n = doc.nodes[id] else { return }
            let c = n.center
            n.width = max(n.width * k, 0.01)
            n.height = max(n.height * k, 0.01)
            n.setCenter(anchor + (c - anchor) * k)
            if n.isPathBased, var path = n.path {
                path.points = path.points.map {
                    var q = $0.scaled(sx: k, sy: k)
                    q.cornerRadius = q.cornerRadius.map { $0 * k }
                    return q
                }
                n.path = path
            }
            n.cornerRadius *= k
            n.cornerRadii = n.cornerRadii?.scaled(by: k)
            n.strokeSides = n.strokeSides?.scaled(by: k)
            n.autoLayout = n.autoLayout?.scaled(by: k)
            n.layoutSizing = n.layoutSizing?.scaled(by: k)
            n.layoutGrids = n.layoutGrids?.map { $0.scaled(by: k) }
            for i in n.strokes.indices {
                n.strokes[i].width *= k
                n.strokes[i].dash *= k
            }
            for i in n.shadows.indices {
                n.shadows[i].x *= k
                n.shadows[i].y *= k
                n.shadows[i].blur *= k
            }
            n.layerBlur = n.layerBlur?.scaled(by: k)
            n.backgroundBlur = n.backgroundBlur?.scaled(by: k)
            n.surfaceEffects = n.surfaceEffects?.scaled(by: k)
            // Scaled values no longer match a shared style, so the layer lets go of it.
            if k != 1 { n.effectStyleID = nil; n.textStyleID = nil }
            if n.kind == .text, var style = n.textStyle {
                style.fontSize *= k
                style.letterSpacing *= k
                style.paragraphSpacing = style.paragraphSpacing.map { $0 * k }
                style.paragraphIndent = style.paragraphIndent.map { $0 * k }
                n.textStyle = style
                n.scaleTextRuns(by: k)
                TextLayout.fit(&n)
            }
            if n.kind == .group { groups.append(id) }
            doc.nodes[id] = n
            if !n.isInstance { for child in n.childIDs { apply(child) } }
        }
        for id in ids { apply(id) }
        for g in groups.reversed() { doc.fitGroup(g) }
        for id in ids { doc.refreshAncestorGroups(of: id) }
    }

    func setRotation(_ degrees: Double) {
        guard selection.count == 1, let n = selectedNodes.first else { return }
        let delta = normalizeDegrees(degrees - n.rotation)
        guard delta != 0 else { return }
        let id = n.id, pivot = n.aabb.center
        performCoalesced(key: "rot", name: "Rotate", structure: false) { doc in
            doc.rotate(id, by: delta, around: pivot)
            doc.refreshAncestorGroups(of: id)
        }
    }

    // MARK: Structure

    func deleteSelection() {
        let ids = topLevelSelection
        guard !ids.isEmpty else { return }
        // Layers of an instance mirror the main, so deleting one hides it instead.
        let mirrored = Set(ids.filter { document.nodes[$0]?.isInstanceLayer == true })
        perform(mirrored.isEmpty ? "Delete" : "Delete (Hide in Instance)") { doc in
            for id in ids {
                if mirrored.contains(id) { doc.nodes[id]?.isVisible = false } else { doc.delete(id) }
            }
        }
        selection = mirrored
    }

    /// Copies the given nodes in place, each directly above its original. Returns the new IDs.
    @discardableResult
    func duplicateInGesture(_ ids: [UUID]) -> [UUID] {
        var newIDs: [UUID] = []
        let pi = pageIndex
        updateInGesture(structure: true) { doc in
            for id in doc.sortedByZ(ids) {
                guard let clone = doc.cloneSubtree(id) else { continue }
                let parent = doc.nodes[id]?.parentID
                let index = (doc.siblings(of: id).firstIndex(of: id) ?? 0) + 1
                for n in clone.nodes { doc.nodes[n.id] = n }
                // Duplicating a main component makes an instance of it.
                Components.instantiateClonedMains(original: id, clone: clone.root, in: &doc)
                doc.insert(doc.nodes[clone.root]!, parent: parent, pageIndex: pi, at: index)
                newIDs.append(clone.root)
            }
        }
        return newIDs
    }

    func duplicateSelection() {
        let ids = topLevelSelection
        guard !ids.isEmpty else { return }
        let repeatDelta = smartDuplicateDelta(for: ids)
        beginGesture()
        let copies = duplicateInGesture(ids)
        updateInGesture { doc in
            for id in copies {
                guard let n = doc.nodes[id] else { continue }
                if let d = repeatDelta {
                    doc.translate(id, dx: d.x, dy: d.y)
                } else if n.kind == .frame && n.parentID == nil {
                    // Root frames go beside the original, like Figma.
                    doc.translate(id, dx: n.aabb.width + 40, dy: 0)
                } else {
                    doc.translate(id, dx: 10, dy: 10)
                }
                doc.refreshAncestorGroups(of: id)
            }
        }
        recordSmartDuplicate(originals: ids, copies: copies)
        selection = Set(copies)
        endGesture("Duplicate")
    }

    func groupSelection() { wrapSelection(kind: .group) }
    func frameSelection() { wrapSelection(kind: .frame) }

    func wrapSelection(kind: NodeKind, component: Bool = false) {
        let ids = document.sortedByZ(topLevelSelection)
        guard let first = ids.last, let box = CGRect.union(ids.compactMap { document.nodes[$0]?.aabb }) else { return }
        // Parent the wrapper where the top-most selected node lives.
        let parent = document.nodes[first]?.parentID
        let pi = pageIndex
        var wrapper = kind == .group ? Node(kind: .group, name: nextName(for: .group), rect: box) : makeNode(.frame, rect: box.integral)
        if kind == .frame { wrapper.fills = [] }
        if component {
            wrapper.isComponent = true
            wrapper.name = nextComponentName()
        }
        let wrapperID = wrapper.id
        perform(component ? "Create Component" : kind == .group ? "Group" : "Frame Selection") { doc in
            let index = doc.siblings(of: first).firstIndex(of: first).map { $0 + 1 }
            doc.insert(wrapper, parent: parent, pageIndex: pi, at: index)
            for id in ids { doc.move(id, toParent: wrapperID, pageIndex: pi, at: nil) }
            doc.refreshGroups(from: wrapperID)
        }
        selection = [wrapperID]
    }

    func ungroupSelection() {
        let groups = topLevelSelection.filter { document.nodes[$0]?.kind == .group || document.nodes[$0]?.kind == .frame }
        guard !groups.isEmpty else { return }
        var released: [UUID] = []
        let pi = pageIndex
        perform("Ungroup") { doc in
            for g in groups {
                guard let n = doc.nodes[g] else { continue }
                // Frames with their own styling keep it; ungrouping a frame simply releases children.
                let parent = n.parentID
                var index = doc.siblings(of: g).firstIndex(of: g) ?? 0
                for c in n.childIDs {
                    doc.detach(c)
                    doc.insert(doc.nodes[c]!, parent: parent, pageIndex: pi, at: index)
                    index += 1
                    released.append(c)
                }
                doc.nodes[g]?.childIDs = []
                doc.detach(g)
                doc.nodes[g] = nil
                for c in released { doc.refreshAncestorGroups(of: c) }
            }
        }
        selection = Set(released)
    }

    enum ArrangeOp { case forward, backward, front, back }

    func arrange(_ op: ArrangeOp) {
        let ids = topLevelSelection
        guard !ids.isEmpty else { return }
        perform("Arrange") { doc in
            // Group by parent so each sibling list is reordered once.
            var byParent: [UUID?: [UUID]] = [:]
            for id in ids { byParent[doc.nodes[id]?.parentID, default: []].append(id) }
            for (parent, moving) in byParent {
                guard let pi = doc.pageIndex(containing: moving[0]) else { continue }
                var list = doc.children(of: parent, pageIndex: pi)
                let set = Set(moving)
                switch op {
                case .front:
                    list = list.filter { !set.contains($0) } + list.filter { set.contains($0) }
                case .back:
                    list = list.filter { set.contains($0) } + list.filter { !set.contains($0) }
                case .forward:
                    for i in stride(from: list.count - 2, through: 0, by: -1) where set.contains(list[i]) && !set.contains(list[i + 1]) {
                        list.swapAt(i, i + 1)
                    }
                case .backward:
                    for i in 1..<max(list.count, 1) where set.contains(list[i]) && !set.contains(list[i - 1]) {
                        list.swapAt(i, i - 1)
                    }
                }
                if let parent { doc.nodes[parent]?.childIDs = list } else { doc.pages[pi].rootIDs = list }
            }
        }
    }

    func align(_ edge: AlignEdge) {
        let ids = topLevelSelection
        guard !ids.isEmpty else { return }
        // A single layer aligns to its parent frame, several align to their combined bounds.
        var target: CGRect?
        if ids.count == 1 {
            guard let p = document.nodes[ids[0]]?.parentID, let parent = document.nodes[p] else { return }
            target = parent.aabb
        } else {
            target = CGRect.union(ids.compactMap { document.nodes[$0]?.aabb })
        }
        guard let t = target else { return }
        perform("Align") { doc in
            for id in ids {
                guard let b = doc.nodes[id]?.aabb else { continue }
                var dx = 0.0, dy = 0.0
                switch edge {
                case .left: dx = t.minX - b.minX
                case .hCenter: dx = t.midX - b.midX
                case .right: dx = t.maxX - b.maxX
                case .top: dy = t.minY - b.minY
                case .vCenter: dy = t.midY - b.midY
                case .bottom: dy = t.maxY - b.maxY
                }
                doc.translate(id, dx: dx.rounded(), dy: dy.rounded())
                doc.refreshAncestorGroups(of: id)
            }
        }
    }

    func distribute(_ axis: Axis) {
        let ids = topLevelSelection
        guard ids.count > 2 else { return }
        let boxes = ids.compactMap { id in document.nodes[id].map { (id, $0.aabb) } }
        let sorted = boxes.sorted { axis == .horizontal ? $0.1.minX < $1.1.minX : $0.1.minY < $1.1.minY }
        let total = sorted.reduce(0) { $0 + (axis == .horizontal ? $1.1.width : $1.1.height) }
        let span = axis == .horizontal ? sorted.last!.1.maxX - sorted.first!.1.minX : sorted.last!.1.maxY - sorted.first!.1.minY
        let gap = (span - total) / CGFloat(sorted.count - 1)
        perform("Distribute") { doc in
            var cursor = axis == .horizontal ? sorted[0].1.minX : sorted[0].1.minY
            for (id, b) in sorted {
                let d = (cursor - (axis == .horizontal ? b.minX : b.minY)).rounded()
                doc.translate(id, dx: axis == .horizontal ? d : 0, dy: axis == .vertical ? d : 0)
                doc.refreshAncestorGroups(of: id)
                cursor += (axis == .horizontal ? b.width : b.height) + gap
            }
        }
    }

    func toggleVisibility(_ ids: [UUID]? = nil) {
        let targets = ids ?? Array(selection)
        guard !targets.isEmpty else { return }
        let show = targets.contains { document.nodes[$0]?.isVisible == false }
        update(targets, key: "", name: show ? "Show" : "Hide", structure: true) { $0.isVisible = show }
    }

    func toggleLock(_ ids: [UUID]? = nil) {
        let targets = ids ?? Array(selection)
        guard !targets.isEmpty else { return }
        let lock = targets.contains { document.nodes[$0]?.isLocked == false }
        update(targets, key: "", name: lock ? "Lock" : "Unlock", structure: true) { $0.isLocked = lock }
        if lock { selection.subtract(targets) }
    }

    func flip(_ axis: Axis) {
        let ids = topLevelSelection
        guard let box = selectionBounds else { return }
        perform(axis == .horizontal ? "Flip Horizontal" : "Flip Vertical") { doc in
            func apply(_ id: UUID) {
                guard var n = doc.nodes[id] else { return }
                if n.kind != .group {
                    var c = n.center
                    if axis == .horizontal { c.x = box.midX * 2 - c.x; n.flipX.toggle() } else { c.y = box.midY * 2 - c.y; n.flipY.toggle() }
                    n.rotation = normalizeDegrees(-n.rotation)
                    n.setCenter(c)
                    doc.nodes[id] = n
                }
                for c in n.childIDs { apply(c) }
                if n.kind == .group { doc.fitGroup(id) }
            }
            for id in ids { apply(id); doc.refreshAncestorGroups(of: id) }
        }
    }

    // MARK: Layers panel drag & drop

    func moveLayers(_ ids: [UUID], relativeTo target: UUID, position: DropPosition) {
        let moving = ids.filter { $0 != target && !document.isAncestor($0, of: target) }
        guard !moving.isEmpty, let t = document.nodes[target], let pi = document.pageIndex(containing: target) else { return }
        perform("Move Layers") { doc in
            for id in doc.sortedByZ(moving) {
                let parent: UUID?
                var index: Int?
                switch position {
                case .inside:
                    parent = target
                    index = nil
                case .above, .below:
                    parent = t.parentID
                    doc.detach(id)
                    let list = doc.children(of: parent, pageIndex: pi)
                    let ti = list.firstIndex(of: target) ?? list.count
                    index = position == .above ? ti + 1 : ti
                }
                doc.move(id, toParent: parent, pageIndex: pi, at: index)
            }
            if t.kind == .group { doc.fitGroup(target) }
        }
        if position == .inside { expandedLayers.insert(target) }
    }

    /// After a drag, moves nodes into the frame under their centre (or out to the page).
    func reparentAfterMove(_ ids: [UUID]) {
        let pi = pageIndex
        for id in ids {
            guard let n = document.nodes[id] else { continue }
            if let p = n.parentID, document.nodes[p]?.kind == .group { continue }
            let excluded = Set([id] + document.descendants(of: id))
            let target = frame(at: n.aabb.center, excluding: excluded)
            guard target != n.parentID else { continue }
            // Only move into a frame that actually contains most of the node.
            if let target, let f = document.nodes[target] {
                let inter = f.aabb.intersection(n.aabb)
                if inter.isNull || inter.width * inter.height < n.aabb.width * n.aabb.height * 0.5 { continue }
            }
            updateInGesture(structure: true) { doc in doc.move(id, toParent: target, pageIndex: pi, at: nil) }
        }
    }

    // MARK: Selection helpers

    func selectAll() {
        let parent = selection.first.flatMap { document.nodes[$0]?.parentID }
        let list = document.children(of: parent, pageIndex: pageIndex)
        selection = Set(list.filter { document.nodes[$0]?.isLocked == false && document.nodes[$0]?.isVisible == true })
    }

    func selectParent() {
        let parents = Set(selection.compactMap { document.nodes[$0]?.parentID })
        selection = parents
    }

    func selectChildren() {
        let kids = selection.flatMap { document.nodes[$0]?.childIDs ?? [] }
        if !kids.isEmpty { selection = Set(kids) }
    }

    // MARK: Images

    func insertImage(data: Data, at point: CGPoint? = nil, name: String = "Image") {
        // SVG files come in as editable vectors, not as a flat picture.
        if let head = String(data: data.prefix(4096), encoding: .utf8), SVGImporter.looksLikeSVG(head),
           let markup = String(data: data, encoding: .utf8), insertSVG(markup, at: point, name: name) {
            return
        }
        guard let image = NSImage(data: data) else { return }
        var size = image.size
        // Retina screenshots report point sizes; cap huge images to a sensible on-canvas size.
        let maxSide: CGFloat = 1200
        if max(size.width, size.height) > maxSide {
            let s = maxSide / max(size.width, size.height)
            size = CGSize(width: size.width * s, height: size.height * s)
        }
        let c = point ?? camera.toPage(CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2))
        let rect = CGRect(x: (c.x - size.width / 2).rounded(), y: (c.y - size.height / 2).rounded(), width: size.width.rounded(), height: size.height.rounded())
        let assetID = UUID()
        var n = makeNode(.image, rect: rect)
        n.name = name
        n.imageRef = assetID
        n.lockAspect = true
        let parent = frame(at: c)
        let pi = pageIndex
        perform("Place Image") { doc in
            doc.assets[assetID] = data
            doc.insert(n, parent: parent, pageIndex: pi)
            doc.refreshAncestorGroups(of: n.id)
        }
        selection = [n.id]
        tool = .move
    }

    /// Imports SVG markup as layers (vectors, shapes, groups) centred on `point` or the
    /// viewport. Several top-level layers arrive in one group. Returns false if nothing in
    /// the markup could be imported.
    @discardableResult
    func insertSVG(_ markup: String, at point: CGPoint? = nil, name: String? = nil) -> Bool {
        guard var result = SVGImporter.parse(markup) else { return false }
        SVGImporter.finalizeText(&result)
        var nodes = result.nodes
        var roots = result.roots
        if roots.count > 1 {
            let title = name ?? result.name?.replacingOccurrences(of: "_", with: " ") ?? "SVG"
            let group = Node(kind: .group, name: title, rect: .zero)
            for i in nodes.indices where nodes[i].parentID == nil { nodes[i].parentID = group.id }
            nodes.insert(group, at: 0)
            roots = [group.id]
        } else if let name, let i = nodes.firstIndex(where: { $0.id == roots[0] }),
                  ["Vector", "Group", "Rectangle", "Ellipse", "Line", "Polygon"].contains(nodes[i].name) {
            nodes[i].name = name
        }
        // Centre the SVG's viewport on the target point.
        let c = point ?? camera.toPage(CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2))
        let dx = (c.x - result.size.width / 2).rounded(), dy = (c.y - result.size.height / 2).rounded()
        for i in nodes.indices { nodes[i].x += dx; nodes[i].y += dy }
        let parent = frame(at: c)
        let pi = pageIndex
        let groups = nodes.filter { $0.kind == .group }.map(\.id)
        perform("Paste SVG") { doc in
            for (id, data) in result.assets { doc.assets[id] = data }
            for var n in nodes {
                let target = n.parentID ?? parent
                n.childIDs = []
                doc.insert(n, parent: target, pageIndex: pi)
            }
            for g in groups.reversed() { doc.fitGroup(g) }
            if let root = roots.first { doc.refreshAncestorGroups(of: root) }
        }
        selection = Set(roots)
        tool = .move
        return true
    }

    func placeImageFromPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        let center = camera.toPage(CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2))
        placeImageFiles(panel.urls, at: center, spacing: 24 / camera.zoom)
    }

    /// Preserve the drop point and stacking order while reading one file at a time.
    @discardableResult
    func placeImageFiles(_ urls: [URL], at point: CGPoint, spacing: CGFloat) -> Task<Void, Never> {
        let page = currentPageID
        return Task { [weak self] in
            var offset: CGFloat = 0
            for url in urls {
                guard !Task.isCancelled, self?.currentPageID == page else { return }
                let data = await Task.detached(priority: .userInitiated) {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    return try? Data(contentsOf: url)
                }.value
                guard !Task.isCancelled, let self, self.currentPageID == page else { return }
                guard let data else { continue }
                self.insertImage(data: data, at: CGPoint(x: point.x + offset, y: point.y + offset),
                                 name: url.deletingPathExtension().lastPathComponent)
                offset += spacing
            }
        }
    }
}
