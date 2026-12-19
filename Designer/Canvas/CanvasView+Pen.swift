import AppKit

struct PenDestination {
    let point: PathPoint
    let closes: Bool
    var guides: [SnapGuide] = []
}

extension CanvasView {
    func trackPen(_ event: NSEvent) {
        penPointer = screenPoint(event)
        penFlags = event.modifierFlags
        needsDisplay = true
    }

    /// Store the pointer in view coordinates so zooming never leaves the preview behind.
    var penDestination: PenDestination? {
        guard let screen = penPointer, !spaceHeld, case .idle = gesture else { return nil }
        return destination(at: screen, flags: penFlags)
    }

    private func destination(at screen: CGPoint, flags: NSEvent.ModifierFlags) -> PenDestination {
        let camera = editor.camera
        if let pen, pen.points.count >= 3, let first = pen.points.first,
           camera.toScreen(first.p).distance(to: screen) <= 8 {
            return PenDestination(point: first, closes: true)
        }
        var p = camera.toPage(screen)
        var guides: [SnapGuide] = []
        if flags.contains(.shift), let last = pen?.points.last {
            p = p.constrained45(from: last.p)
        } else if !flags.contains(.control) {
            (p, guides) = penSnapEngine().snapPoint(p, threshold: 6 / zoom)
        }
        if editor.snapToPixels && guides.isEmpty { p = p.rounded }
        return PenDestination(point: PathPoint(p), closes: false, guides: guides)
    }

    /// Layers' edges and centres plus the anchors already placed, so new points line up with both.
    func penSnapEngine() -> SnapEngine {
        let cam = editor.camera, size = editor.viewportSize
        let points = pen?.points.map(\.p) ?? []
        let key = [cam.origin.x, cam.origin.y, cam.zoom, size.width, size.height] + points.flatMap { [$0.x, $0.y] }
        if let cache = penSnapCache, cache.key == key { return cache.engine }
        var engine = SnapEngine(editor: editor, excluding: [])
        engine.addPoints(points)
        penSnapCache = (key, engine)
        return engine
    }

    func penDown(screen: CGPoint, flags: NSEvent.ModifierFlags, clickCount: Int) {
        let target = destination(at: screen, flags: flags)
        penPointer = nil
        if target.closes {
            // While held, pull the incoming tangent of the closing segment.
            pen?.originalIncoming = target.point.inC
            pen?.closed = true
        } else if pen != nil && clickCount == 2 {
            commitPen()
            return
        } else if let last = pen?.points.last {
            if last.p.distance(to: target.point.p) * zoom < 2 {
                // A second press on the endpoint breaks the outgoing tangent.
                let index = (pen?.points.count ?? 1) - 1
                pen?.points[index].outC = nil
                needsDisplay = true
                return
            }
            pen?.points.append(target.point)
        } else {
            pen = PenState(points: [target.point], parent: editor.frame(at: target.point.p))
            editor.selection = []
        }
        pen?.draggingHandle = true
        gesture = .penHandle
        updateCursor()
        needsDisplay = true
    }

    func penDrag(page: CGPoint, flags: NSEvent.ModifierFlags) {
        guard let count = pen?.points.count, count > 0 else { return }
        let closing = pen?.closed == true
        let index = closing ? 0 : count - 1
        guard var point = pen?.points[index] else { return }
        var end = page
        guides = []
        if flags.contains(.shift) {
            end = end.constrained45(from: point.p)
        } else if !flags.contains(.control),
                  case let (snapped, g) = penSnapEngine().snapPoint(page, threshold: 6 / zoom), !g.isEmpty {
            // Handles line up with layers and other anchors too.
            end = snapped
            guides = g
        } else if !flags.contains(.option) {
            // A small screen-space detent makes level tangents easy at any zoom.
            let d = (page - point.p) * zoom
            let tolerance = min(2, d.length * 0.05)
            if abs(d.x) < tolerance { end.x = point.p.x }
            if abs(d.y) < tolerance { end.y = point.p.y }
        }
        let pulled = point.p.distance(to: end) * zoom >= 2
        if closing {
            point.inC = pulled ? end : pen?.originalIncoming
        } else {
            point.outC = pulled ? end : nil
            if !flags.contains(.option) {
                point.inC = pulled ? point.p * 2 - end : nil
            }
        }
        pen?.points[index] = point
        needsDisplay = true
    }

    func removePenPoint() {
        guard let count = pen?.points.count, count > 0 else { return }
        if case .penHandle = gesture { gesture = .idle }
        if let state = pen, state.closed {
            pen?.points[0].inC = state.originalIncoming
        } else {
            pen?.points.removeLast()
        }
        pen?.draggingHandle = false
        pen?.closed = false
        if count == 1 { pen = nil }
        updateCursor()
        needsDisplay = true
    }

    func commitPen() {
        guard let state = pen else { return }
        if case .penHandle = gesture { gesture = .idle }
        pen = nil
        penPointer = nil
        needsDisplay = true
        guard state.points.count >= 2 else { return }
        var points = state.points
        if !state.closed, var last = points.last {
            points[0].inC = nil
            last.outC = nil
            points[points.count - 1] = last
        }
        var n = editor.makeNode(.path, rect: .zero)
        n.path = VectorPath(points: points, closed: state.closed)
        n.strokes = [Stroke(color: .black, width: 1, align: .center)]
        n.x = 0; n.y = 0; n.width = 0; n.height = 0
        Editor.normalizePath(&n)
        editor.beginGesture()
        editor.insertInGesture(n, parent: state.parent)
        editor.selection = [n.id]
        editor.endGesture("Add Path")
        if editor.tool == .pen { editor.tool = .move }
    }

    // MARK: Drawing

    /// Both the rubber band and the finished path use the same cubic controls.
    func previewSegment(to target: PenDestination) -> Cubic? {
        guard let last = pen?.points.last, last.p != target.point.p || target.closes else { return nil }
        return Cubic(from: last, to: target.point)
    }

    func drawPen(_ ctx: CGContext) {
        let camera = editor.camera
        let target = penDestination
        if let target, !target.closes { drawSnapGuides(ctx, target.guides) }
        guard let pen, let last = pen.points.last else {
            if let target { drawAnchor(camera.toScreen(target.point.p), in: ctx) }
            return
        }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let path = CGMutablePath()
        let transform = camera.transform
        path.addPath(ShapeGeometry.vector(VectorPath(points: pen.points, closed: pen.closed)), transform: transform)
        if let target, let c = previewSegment(to: target) {
            if c.isLine { path.addLine(to: camera.toScreen(c.p3)) }
            else { path.addCurve(to: camera.toScreen(c.p3), control1: camera.toScreen(c.c1), control2: camera.toScreen(c.c2)) }
        }
        strokeConstruction(path, in: ctx, width: 1.25)
        // Keep the controls of the segment being shaped visible together.
        if pen.draggingHandle, !pen.closed, pen.points.count > 1, let out = pen.points[pen.points.count - 2].outC {
            drawTangent(from: camera.toScreen(pen.points[pen.points.count - 2].p),
                        to: camera.toScreen(out), active: false, in: ctx)
        }
        let active = pen.closed ? pen.points[0] : last
        for (control, incoming) in [(active.inC, true), (active.outC, false)] {
            if let control, !incoming || pen.draggingHandle {
                drawTangent(from: camera.toScreen(active.p), to: camera.toScreen(control),
                            active: incoming == pen.closed, in: ctx)
            }
        }
        if pen.closed || target?.closes == true {
            let endpoint = pen.closed ? last : pen.points[0]
            if let handle = pen.closed ? endpoint.outC : endpoint.inC {
                drawTangent(from: camera.toScreen(endpoint.p), to: camera.toScreen(handle), active: false, in: ctx)
            }
        }
        for (i, pt) in pen.points.enumerated() {
            let first = i == 0 && (pen.closed || target?.closes == true)
            let selected = i == pen.points.count - 1 && pt.outC == nil && !pen.closed && target?.closes != true
            drawAnchor(camera.toScreen(pt.p), in: ctx, active: selected || first, highlighted: first)
        }
        if let target, !target.closes, last.p.distance(to: target.point.p) * zoom > 5 {
            drawAnchor(camera.toScreen(target.point.p), in: ctx)
        }
    }

    /// A light keyline retains contrast over imagery and dark fills.
    private func strokeConstruction(_ path: CGPath, in ctx: CGContext, width: CGFloat) {
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.addPath(path)
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.65))
        ctx.setLineWidth(width + 1.25)
        ctx.strokePath()
        ctx.addPath(path)
        ctx.setStrokeColor(CGColor(gray: 0.16, alpha: 0.86))
        ctx.setLineWidth(width)
        ctx.strokePath()
    }

    func drawTangent(from p: CGPoint, to q: CGPoint, active: Bool, in ctx: CGContext) {
        guard p.distance(to: q) > 3 else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let line = CGMutablePath()
        line.move(to: p)
        line.addLine(to: q)
        strokeConstruction(line, in: ctx, width: 1)
        ctx.translateBy(x: q.x, y: q.y)
        ctx.rotate(by: .pi / 4)
        let r: CGFloat = active ? 3.65 : 3.25
        let box = CGRect(x: -r, y: -r, width: r * 2, height: r * 2)
        let diamond = CGPath(roundedRect: box, cornerWidth: 1, cornerHeight: 1, transform: nil)
        drawControl(diamond, active: active, in: ctx)
    }

    func drawAnchor(_ p: CGPoint, in ctx: CGContext, active: Bool = false, highlighted: Bool = false,
                    radius: CGFloat = 3.6) {
        let r = highlighted ? radius + 0.7 : radius
        if highlighted {
            ctx.setFillColor(accent.copy(alpha: 0.17) ?? accent)
            ctx.fillEllipse(in: CGRect(x: p.x - 8, y: p.y - 8, width: 16, height: 16))
        }
        drawControl(CGPath(ellipseIn: CGRect(x: p.x-r, y: p.y-r, width: 2*r, height: 2*r), transform: nil),
                    active: active, in: ctx)
    }

    private func drawControl(_ shape: CGPath, active: Bool, in ctx: CGContext) {
        ctx.addPath(shape)
        ctx.setLineWidth(active ? 2.5 : 3)
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.strokePath()
        ctx.addPath(shape)
        ctx.setFillColor(active ? accent : NSColor.white.cgColor)
        ctx.setStrokeColor(accent)
        ctx.setLineWidth(active ? 0.5 : 1.4)
        ctx.drawPath(using: .fillStroke)
    }
}

extension Cursors {
    static let pen = nib(closing: false)
    static let penClose = nib(closing: true)

    /// Leave room above the nib for the target ring at the hot spot.
    private static func nib(closing: Bool) -> NSCursor {
        let image = NSImage(size: NSSize(width: 26, height: 26), flipped: false) { _ in
            let nib = NSBezierPath()
            nib.move(to: NSPoint(x: 10, y: 20))
            nib.line(to: NSPoint(x: 3.5, y: 9))
            nib.line(to: NSPoint(x: 6, y: 5))
            nib.line(to: NSPoint(x: 14, y: 5))
            nib.line(to: NSPoint(x: 16.5, y: 9))
            nib.close()
            nib.appendRoundedRect(NSRect(x: 5, y: 2, width: 10, height: 3), xRadius: 1, yRadius: 1)
            nib.lineJoinStyle = .round
            nib.lineWidth = 2.5
            NSColor.white.set()
            nib.stroke()
            NSColor.black.set()
            nib.fill()
            NSColor.white.set()
            NSBezierPath.strokeLine(from: NSPoint(x: 10, y: 20), to: NSPoint(x: 10, y: 11))
            NSBezierPath(ovalIn: NSRect(x: 8.5, y: 9.5, width: 3, height: 3)).fill()
            NSBezierPath.strokeLine(from: NSPoint(x: 6, y: 5), to: NSPoint(x: 14, y: 5))
            let badge = NSBezierPath()
            if closing {
                badge.appendOval(in: NSRect(x: 16, y: 16, width: 6, height: 6))
            } else {
                badge.move(to: NSPoint(x: 16, y: 19))
                badge.line(to: NSPoint(x: 22, y: 19))
                badge.move(to: NSPoint(x: 19, y: 16))
                badge.line(to: NSPoint(x: 19, y: 22))
            }
            badge.lineCapStyle = .round
            badge.lineWidth = 3.5
            badge.stroke()
            NSColor.black.set()
            badge.lineWidth = 1.5
            badge.stroke()
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: 10, y: 1))
    }
}
