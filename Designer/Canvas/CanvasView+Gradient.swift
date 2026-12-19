import AppKit

/// What a drag on the gradient editor moves.
enum GradientDragTarget: Equatable {
    case handle(GradientHandle)
    /// A stop, by its index among the paint's sorted stops.
    case stop(Int)
}

struct GradientDragState {
    var nodeID: UUID
    var fill: Int
    var target: GradientDragTarget
}

/// The on-canvas gradient editor, Figma-style: while a gradient fill is being edited its handles
/// sit on the layer. Drag the start, end and width handles; drag a stop dot along the line; click
/// the line to add a stop; Delete removes the selected stop. Every drag is one undo step.
extension CanvasView {
    private enum GradientHit {
        case handle(GradientHandle)
        case stop(Int)
        case line(CGPoint)
    }

    /// The editable gradient while the editor applies: the move tool, no path or text editing.
    private var gradientEditing: (node: Node, paint: Paint, state: GradientEditState)? {
        guard editor.tool == .move, editor.editingPathID == nil, textEditingID == nil,
              let t = editor.gradientTarget, !t.node.isLocked, t.node.width > 0, t.node.height > 0 else { return nil }
        return t
    }

    private func screen(_ n: Node, _ local: CGPoint) -> CGPoint { editor.camera.toScreen(local.applying(n.transform)) }

    /// Positions of stops drawn as sliding dots; stops at the very ends are the handles themselves.
    private func slidingStops(_ paint: Paint) -> [(index: Int, stop: GradientStop)] {
        paint.sortedStops.enumerated().compactMap { i, s in s.position > 0.001 && s.position < 0.999 ? (i, s) : nil }
    }

    private func gradientHit(_ screenPoint: CGPoint, node n: Node, paint: Paint) -> GradientHit? {
        let size = n.localRect.size
        let tol: CGFloat = 8
        for h in [GradientHandle.end, .start] + (paint.kind.hasWidthHandle ? [.width] : []) {
            if screen(n, paint.handlePoint(h, size: size)).distance(to: screenPoint) <= tol { return .handle(h) }
        }
        for (i, s) in slidingStops(paint) where screen(n, GradientMath.stopPoint(paint, at: s.position, size: size)).distance(to: screenPoint) <= tol {
            return .stop(i)
        }
        let page = editor.camera.toPage(screenPoint)
        let local = page.applying(n.transform.inverted())
        if GradientMath.distanceToStopPath(paint, local: local, size: size) * zoom <= 5 { return .line(local) }
        return nil
    }

    func gradientHandleHover(_ screenPoint: CGPoint) -> Bool {
        guard let g = gradientEditing, let hit = gradientHit(screenPoint, node: g.node, paint: g.paint) else { return false }
        if case .line = hit { return false }
        return true
    }

    /// Starts a drag if the press landed on the gradient editor; true when it did.
    func beginGradientDrag(_ screenPoint: CGPoint) -> Bool {
        guard let g = gradientEditing, let hit = gradientHit(screenPoint, node: g.node, paint: g.paint) else { return false }
        let id = g.node.id, fill = g.state.fillIndex
        switch hit {
        case let .handle(h):
            // The end handles are the first and last stops: pressing one also selects its colour.
            let count = g.paint.sortedStops.count
            if h == .start { editor.selectGradientStop(0) } else if h == .end { editor.selectGradientStop(count - 1) }
            editor.beginGesture()
            gesture = .gradient(.init(nodeID: id, fill: fill, target: .handle(h)))
        case let .stop(i):
            editor.selectGradientStop(i)
            editor.beginGesture()
            gesture = .gradient(.init(nodeID: id, fill: fill, target: .stop(i)))
        case let .line(local):
            let t = GradientMath.stopPosition(g.paint, nearLocal: local, size: g.node.localRect.size)
            editor.beginGesture()
            var added = 0
            editor.updateGradientInGesture(id, fill: fill) { added = $0.addStop(at: t) }
            editor.selectGradientStop(added)
            gesture = .gradient(.init(nodeID: id, fill: fill, target: .stop(added)))
        }
        needsDisplay = true
        return true
    }

    func updateGradientDrag(_ st: inout GradientDragState, page: CGPoint, shift: Bool) {
        guard let n = editor.document.nodes[st.nodeID], n.fills.indices.contains(st.fill) else { return }
        let size = n.localRect.size
        var local = page.applying(n.transform.inverted())
        let fill = st.fill, id = st.nodeID
        switch st.target {
        case let .handle(h):
            if shift, h == .end {
                // Snap the direction to 15° steps around the start handle.
                let s = n.fills[fill].handlePoint(.start, size: size)
                let d = CGPoint(x: local.x - s.x, y: local.y - s.y)
                let a = (atan2(d.y, d.x) / (.pi / 12)).rounded() * (.pi / 12), len = hypot(d.x, d.y)
                local = CGPoint(x: s.x + cos(a) * len, y: s.y + sin(a) * len)
            }
            editor.updateGradientInGesture(id, fill: fill) { $0.moveHandle(h, toLocal: local, size: size) }
        case let .stop(i):
            let t = GradientMath.stopPosition(n.fills[fill], nearLocal: local, size: size)
            var moved = i
            editor.updateGradientInGesture(id, fill: fill) { moved = $0.moveStop(at: i, to: t) }
            st.target = .stop(moved)
            editor.selectGradientStop(moved)
        }
        needsDisplay = true
    }

    // MARK: Drawing

    func drawGradientEditor(_ ctx: CGContext) {
        guard let g = gradientEditing else { return }
        let n = g.node, paint = g.paint, size = n.localRect.size
        let pts = GradientMath.localPoints(paint.resolvedHandles(size: size), size: size)
        let start = screen(n, pts.start), end = screen(n, pts.end), width = screen(n, pts.width)

        func stroke(_ body: () -> Void) {
            // A dark keyline under a white line keeps it legible over any fill.
            for (color, w) in [(CGColor(gray: 0, alpha: 0.35), CGFloat(3)), (CGColor(gray: 1, alpha: 1), CGFloat(1.25))] {
                ctx.beginPath()
                body()
                ctx.setStrokeColor(color)
                ctx.setLineWidth(w)
                ctx.setLineCap(.round)
                ctx.strokePath()
            }
        }

        // The extent of the gradient.
        switch paint.kind {
        case .radial, .angular:
            stroke {
                for i in 0...48 {
                    let a = Double(i) / 48 * 2 * .pi
                    let p = screen(n, CGPoint(x: pts.start.x + (pts.end.x - pts.start.x) * cos(a) + (pts.width.x - pts.start.x) * sin(a),
                                              y: pts.start.y + (pts.end.y - pts.start.y) * cos(a) + (pts.width.y - pts.start.y) * sin(a)))
                    i == 0 ? ctx.move(to: p) : ctx.addLine(to: p)
                }
            }
        case .diamond:
            stroke {
                let a = screen(n, CGPoint(x: 2 * pts.start.x - pts.end.x, y: 2 * pts.start.y - pts.end.y))
                let b = screen(n, CGPoint(x: 2 * pts.start.x - pts.width.x, y: 2 * pts.start.y - pts.width.y))
                ctx.move(to: end); ctx.addLine(to: width); ctx.addLine(to: a); ctx.addLine(to: b); ctx.closePath()
            }
        default: break
        }
        if paint.kind.hasStopLine { stroke { ctx.move(to: start); ctx.addLine(to: end) } }
        if paint.kind.hasWidthHandle { stroke { ctx.move(to: start); ctx.addLine(to: width) } }

        // Stops: dots between the ends, then the handles over them.
        for (i, s) in slidingStops(paint) {
            dot(screen(n, GradientMath.stopPoint(paint, at: s.position, size: size)), color: s.color, selected: i == g.state.stop, radius: 5, ctx)
        }
        let stops = paint.sortedStops
        if paint.kind.hasWidthHandle { dot(width, color: nil, selected: false, radius: 4.5, ctx) }
        dot(end, color: stops.last?.color, selected: g.state.stop == stops.count - 1, radius: 6, ctx)
        dot(start, color: paint.kind == .angular ? nil : stops.first?.color, selected: g.state.stop == 0 && paint.kind != .angular, radius: 6, ctx)
    }

    private func dot(_ p: CGPoint, color: RGBA?, selected: Bool, radius r: CGFloat, _ ctx: CGContext) {
        let rect = CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)
        ctx.setShadow(offset: CGSize(width: 0, height: -0.5), blur: 2, color: CGColor(gray: 0, alpha: 0.3))
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fillEllipse(in: rect)
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        if let color {
            ctx.setFillColor(color.opaque.cgColor)
            ctx.fillEllipse(in: rect.insetBy(dx: 2, dy: 2))
        }
        ctx.setStrokeColor(selected ? accent : CGColor(gray: 0, alpha: 0.25))
        ctx.setLineWidth(selected ? 2 : 0.75)
        ctx.strokeEllipse(in: selected ? rect.insetBy(dx: -1, dy: -1) : rect)
    }
}
