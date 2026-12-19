import AppKit

/// An arrow being dragged out of a layer's handle, or by its end to retarget it.
struct PrototypeDrag {
    var source: UUID
    /// Set when an existing arrow's end is being moved.
    var existing: ConnectionRef?
    var current: CGPoint
    var target: (id: UUID, action: InteractionActionKind)?
}

/// Prototype mode on the canvas: the "+" handle on the selected layer, arrows ("noodles") to
/// their target frames, flow starting points. Arrows come from `Editor.prototypeConnections`,
/// which is cached per document version.
extension CanvasView {
    private var protoColor: NSColor { .systemBlue }
    private static let handleRadius: CGFloat = 8

    // MARK: Geometry

    private func handleScreenPoint(_ n: Node) -> CGPoint { editor.camera.toScreen(PrototypeGeometry.handlePoint(of: n)) }

    /// The single selected layer that shows a "+" handle.
    private var handleNode: Node? {
        guard editor.selection.count == 1, let id = editor.selection.first, let n = editor.document.nodes[id], n.isVisible else { return nil }
        return n
    }

    // MARK: Mouse

    /// Mouse-down in Prototype mode. Selecting still works; moving and resizing do not.
    func prototypeMouseDown(_ event: NSEvent, screen: CGPoint, page: CGPoint) -> Bool {
        let doc = editor.document
        // Drag out of the "+" handle.
        if let n = handleNode, handleScreenPoint(n).distance(to: screen) <= Self.handleRadius + 4 {
            protoDrag = PrototypeDrag(source: n.id, existing: nil, current: page, target: nil)
            needsDisplay = true
            return true
        }
        // Drag the end of the selected arrow to retarget it.
        if let ref = editor.selectedConnection, let c = editor.connection(ref), c.isNoodle,
           editor.camera.toScreen(c.end).distance(to: screen) <= 9 {
            protoDrag = PrototypeDrag(source: ref.node, existing: ref, current: page, target: nil)
            needsDisplay = true
            return true
        }
        // Pick an arrow.
        if let c = PrototypeGeometry.hit(editor.prototypeConnections, at: page, tolerance: 6 / zoom, zoom: zoom) {
            editor.selection = [c.source]
            editor.selectedConnection = ConnectionRef(node: c.source, interaction: c.interaction)
            needsDisplay = true
            return true
        }
        // Otherwise select a layer, like the select tool.
        var hit: UUID? = frameTitleHit(screen)
        if hit == nil { hit = editor.selectableHit(at: page, deep: event.modifierFlags.contains(.command)) }
        if let h = hit, frameTitleHit(screen) == nil, editor.isRootFrame(h), doc.nodes[h]?.childIDs.isEmpty == false,
           !editor.selection.contains(h), !event.modifierFlags.contains(.command) {
            hit = nil
        }
        editor.selectedConnection = nil
        if let hit {
            if event.modifierFlags.contains(.shift) {
                if editor.selection.contains(hit) { editor.selection.remove(hit) } else { editor.selection.insert(hit) }
            } else if !editor.selection.contains(hit) || editor.selection.count > 1 {
                editor.selection = [hit]
            }
        } else if !event.modifierFlags.contains(.shift) {
            editor.selection = []
        }
        needsDisplay = true
        return true
    }

    func prototypeMouseDragged(page: CGPoint) {
        guard var drag = protoDrag else { return }
        drag.current = page
        drag.target = editor.prototypeTarget(at: page, source: drag.source)
        protoDrag = drag
        needsDisplay = true
    }

    func prototypeMouseUp(_ event: NSEvent) {
        guard let drag = protoDrag else { return }
        protoDrag = nil
        defer { needsDisplay = true; updateHover(event); updateCursor() }
        if let target = drag.target {
            if let existing = drag.existing {
                editor.retarget(existing, to: target.id, action: target.action)
            } else {
                editor.connect(drag.source, to: target.id, action: target.action)
            }
            return
        }
        // Released over nothing: offer the actions that need no destination frame.
        guard drag.existing == nil, let source = editor.document.nodes[drag.source],
              screenPoint(event).distance(to: handleScreenPoint(source)) > 12 else { return }
        let menu = NSMenu()
        let items: [(String, InteractionActionKind)] = [("Back", .back), ("Close Overlay", .closeOverlay)]
        for (title, action) in items {
            let item = NSMenuItem(title: title, action: #selector(protoMenuPicked(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = PrototypeMenuChoice(source: drag.source, action: action)
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let cancel = NSMenuItem(title: "Cancel", action: nil, keyEquivalent: "")
        menu.addItem(cancel)
        menu.popUp(positioning: nil, at: screenPoint(event), in: self)
    }

    @objc private func protoMenuPicked(_ item: NSMenuItem) {
        guard let choice = item.representedObject as? PrototypeMenuChoice else { return }
        editor.connectWithoutTarget(choice.source, action: choice.action)
    }

    /// Keys in Prototype mode. Layers cannot be edited here, so delete and the arrows never touch them.
    func prototypeKeyDown(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 51, 117:
            _ = editor.deleteSelectedConnection()
            needsDisplay = true
            return true
        case 53:
            if protoDrag != nil { protoDrag = nil; needsDisplay = true; return true }
            if editor.selectedConnection != nil { editor.selectedConnection = nil; return true }
            return false
        case 123, 124, 125, 126:
            return true
        default:
            return false
        }
    }

    // MARK: Drawing

    func drawPrototypeOverlay(_ ctx: CGContext) {
        guard editor.isPrototyping else { return }
        let doc = editor.document
        let blue = protoColor.cgColor

        drawFlowBadges(ctx, color: protoColor)

        for id in editor.selection {
            guard let n = doc.nodes[id] else { continue }
            ctx.addPath(screenPath(for: n))
            ctx.setStrokeColor(blue)
            ctx.setLineWidth(1.5)
            ctx.strokePath()
        }

        let view = editor.visiblePageRect.insetBy(dx: -200, dy: -200)
        for c in editor.prototypeConnections {
            let box = CGRect(points: [c.start, c.c1, c.c2, c.end])
            guard box.insetBy(dx: -40, dy: -40).intersects(view) else { continue }
            let selected = editor.selectedConnection == ConnectionRef(node: c.source, interaction: c.interaction)
            if protoDrag?.existing == ConnectionRef(node: c.source, interaction: c.interaction) { continue }
            drawConnection(c, selected: selected, ctx)
        }

        if let n = handleNode, protoDrag == nil { drawPlusHandle(at: handleScreenPoint(n), ctx) }
        if let drag = protoDrag { drawDrag(drag, ctx) }
    }

    private func curve(_ c: PrototypeConnection, _ ctx: CGContext) {
        let cam = editor.camera
        ctx.move(to: cam.toScreen(c.start))
        ctx.addCurve(to: cam.toScreen(c.end), control1: cam.toScreen(c.c1), control2: cam.toScreen(c.c2))
    }

    private func drawConnection(_ c: PrototypeConnection, selected: Bool, _ ctx: CGContext) {
        let color = protoColor
        let start = editor.camera.toScreen(c.start)
        guard c.isNoodle else {
            guard let pill = c.pillRect(zoom: zoom) else { return }
            let r = editor.camera.toScreen(pill)
            ctx.setStrokeColor(color.withAlphaComponent(0.7).cgColor)
            ctx.setLineWidth(1.5)
            ctx.move(to: start)
            ctx.addLine(to: CGPoint(x: r.minX, y: r.midY))
            ctx.strokePath()
            drawLabelPill(c.label ?? "", in: r, selected: selected, ctx)
            drawDot(at: start, ctx)
            return
        }
        ctx.saveGState()
        ctx.setStrokeColor(color.withAlphaComponent(selected ? 1 : 0.7).cgColor)
        ctx.setLineWidth(selected ? 2.25 : 1.5)
        ctx.setLineCap(.round)
        curve(c, ctx)
        ctx.strokePath()
        ctx.restoreGState()
        drawArrowhead(at: editor.camera.toScreen(c.end), direction: c.arrival, color: color.withAlphaComponent(selected ? 1 : 0.85), ctx)
        drawDot(at: start, ctx)
        if selected { drawRoundEnd(at: editor.camera.toScreen(c.end), ctx) }
    }

    private func drawDot(at p: CGPoint, _ ctx: CGContext) {
        ctx.setFillColor(protoColor.cgColor)
        ctx.fillEllipse(in: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6))
    }

    private func drawArrowhead(at p: CGPoint, direction d: CGVector, color: NSColor, _ ctx: CGContext) {
        let len = hypot(d.dx, d.dy)
        guard len > 0 else { return }
        let ux = d.dx / len, uy = d.dy / len
        let size: CGFloat = 7
        let tip = p
        let base = CGPoint(x: tip.x - ux * size, y: tip.y - uy * size)
        let a = CGPoint(x: base.x - uy * size * 0.55, y: base.y + ux * size * 0.55)
        let b = CGPoint(x: base.x + uy * size * 0.55, y: base.y - ux * size * 0.55)
        ctx.setFillColor(color.cgColor)
        ctx.move(to: tip); ctx.addLine(to: a); ctx.addLine(to: b); ctx.closePath()
        ctx.fillPath()
    }

    /// The grabbable end of the selected arrow.
    private func drawRoundEnd(at p: CGPoint, _ ctx: CGContext) {
        let r = CGRect(x: p.x - 4.5, y: p.y - 4.5, width: 9, height: 9)
        ctx.setFillColor(.white)
        ctx.fillEllipse(in: r)
        ctx.setStrokeColor(protoColor.cgColor)
        ctx.setLineWidth(1.5)
        ctx.strokeEllipse(in: r)
    }

    private func drawLabelPill(_ text: String, in rect: CGRect, selected: Bool, _ ctx: CGContext) {
        let path = CGPath(roundedRect: rect, cornerWidth: rect.height / 2, cornerHeight: rect.height / 2, transform: nil)
        ctx.addPath(path)
        ctx.setFillColor(protoColor.withAlphaComponent(selected ? 1 : 0.85).cgColor)
        ctx.fillPath()
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10.5, weight: .medium), .foregroundColor: NSColor.white]
        let s = NSAttributedString(string: text, attributes: attrs)
        let size = s.size()
        s.draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
    }

    private func drawPlusHandle(at p: CGPoint, _ ctx: CGContext) {
        let r = Self.handleRadius
        let rect = CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -0.5), blur: 2, color: CGColor(gray: 0, alpha: 0.25))
        ctx.setFillColor(.white)
        ctx.fillEllipse(in: rect)
        ctx.restoreGState()
        ctx.setStrokeColor(protoColor.cgColor)
        ctx.setLineWidth(1.5)
        ctx.strokeEllipse(in: rect)
        ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: p.x - 3.5, y: p.y)); ctx.addLine(to: CGPoint(x: p.x + 3.5, y: p.y))
        ctx.move(to: CGPoint(x: p.x, y: p.y - 3.5)); ctx.addLine(to: CGPoint(x: p.x, y: p.y + 3.5))
        ctx.strokePath()
    }

    private func drawDrag(_ drag: PrototypeDrag, _ ctx: CGContext) {
        let doc = editor.document
        guard let source = doc.nodes[drag.source] else { return }
        // Highlight where it would land.
        if let t = drag.target, let node = doc.nodes[t.id] {
            let r = editor.camera.toScreen(node.aabb)
            ctx.setFillColor(protoColor.withAlphaComponent(0.07).cgColor)
            ctx.fill(r)
            ctx.setStrokeColor(protoColor.cgColor)
            ctx.setLineWidth(2)
            ctx.stroke(r)
        }
        var conn: PrototypeConnection
        if let t = drag.target, let c = PrototypeGeometry.connection(for: Interaction(target: t.id), from: source, in: doc) {
            conn = c
        } else {
            let s = PrototypeGeometry.handlePoint(of: source)
            let k = clamp(hypot(drag.current.x - s.x, drag.current.y - s.y) * 0.5, 20, 260)
            conn = PrototypeConnection(source: source.id, interaction: UUID(), target: nil, start: s,
                                       c1: CGPoint(x: s.x + k, y: s.y), c2: CGPoint(x: drag.current.x - k, y: drag.current.y),
                                       end: drag.current, arrival: CGVector(dx: 1, dy: 0), label: nil)
        }
        ctx.saveGState()
        ctx.setStrokeColor(protoColor.cgColor)
        ctx.setLineWidth(2)
        ctx.setLineCap(.round)
        curve(conn, ctx)
        ctx.strokePath()
        ctx.restoreGState()
        drawArrowhead(at: editor.camera.toScreen(conn.end), direction: conn.arrival, color: protoColor, ctx)
        drawDot(at: editor.camera.toScreen(conn.start), ctx)
    }

    /// A play mark and the flow's name above each flow starting point.
    private func drawFlowBadges(_ ctx: CGContext, color: NSColor) {
        let doc = editor.document
        for id in editor.sceneIndex.frames {
            guard let n = doc.nodes[id], n.kind == .frame, n.isVisible, let name = n.flowStart else { continue }
            let title = frameTitleRect(n)
            let origin = CGPoint(x: title.minX, y: title.minY - 20)
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10.5, weight: .medium), .foregroundColor: color]
            let s = NSAttributedString(string: name, attributes: attrs)
            let w = min(s.size().width, max(40, title.width + 60))
            let box = CGRect(x: origin.x, y: origin.y, width: w + 22, height: 16)
            guard box.intersects(bounds) else { continue }
            ctx.move(to: CGPoint(x: box.minX + 3, y: box.midY - 4.5))
            ctx.addLine(to: CGPoint(x: box.minX + 3, y: box.midY + 4.5))
            ctx.addLine(to: CGPoint(x: box.minX + 11, y: box.midY))
            ctx.closePath()
            ctx.setFillColor(color.cgColor)
            ctx.fillPath()
            s.draw(with: CGRect(x: box.minX + 16, y: box.minY + 1, width: w + 4, height: 14), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }
}

final class PrototypeMenuChoice: NSObject {
    let source: UUID
    let action: InteractionActionKind
    init(source: UUID, action: InteractionActionKind) { self.source = source; self.action = action }
}
