import AppKit

/// Transient state of the rulers, guides and ⌥ measuring.
struct RulerState {
    /// A guide being created or moved. The document only changes when the drag ends.
    var drag: GuideDrag?
    var hoveredGuide: UUID?
    /// The layer under the pointer while ⌥ is held (measured from the selection).
    var measureTarget: UUID?
}

struct GuideDrag {
    var id: UUID
    var vertical: Bool
    var position: CGFloat
    /// Position before the drag; nil for a guide that doesn't exist yet.
    var original: CGFloat?
    /// The pointer is back over the ruler: releasing deletes the guide (or never creates it).
    var deleting: Bool
    /// Guide position minus pointer position at the press, so grabbing a guide a pixel off
    /// its line doesn't make it jump.
    var grabOffset: CGFloat = 0
}

enum RulerStrip { case top, left, corner }

extension CanvasView {
    static let rulerThickness: CGFloat = 20
    private static let guideGrabRadius: CGFloat = 3

    private static let labelAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular),
        .foregroundColor: NSColor.secondaryLabelColor,
    ]
    private static let pillAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold),
        .foregroundColor: NSColor.white,
    ]

    var backingScale: CGFloat { window?.backingScaleFactor ?? 2 }

    /// Snaps a screen coordinate to the centre of a device pixel so 1-pixel lines stay crisp.
    func pixelAligned(_ v: CGFloat) -> CGFloat {
        let s = backingScale
        return (floor(v * s) + 0.5) / s
    }

    // MARK: Hit testing

    func rulerStrip(at screen: CGPoint) -> RulerStrip? {
        guard editor.showRulers else { return nil }
        let t = Self.rulerThickness
        if screen.x < t && screen.y < t { return .corner }
        if screen.y < t { return .top }
        if screen.x < t { return .left }
        return nil
    }

    func guideHit(_ screen: CGPoint) -> UUID? {
        guard editor.showRulers, rulerStrip(at: screen) == nil else { return nil }
        for g in editor.pageGuides.reversed() {
            let s = g.vertical ? editor.camera.toScreen(CGPoint(x: g.position, y: 0)).x : editor.camera.toScreen(CGPoint(x: 0, y: g.position)).y
            if abs((g.vertical ? screen.x : screen.y) - s) <= Self.guideGrabRadius { return g.id }
        }
        return nil
    }

    /// Resize cursor while hovering a guide.
    var guideHoverCursor: NSCursor? {
        guard let id = rulers.hoveredGuide, let g = editor.pageGuides.first(where: { $0.id == id }) else { return nil }
        return g.vertical ? .resizeLeftRight : .resizeUpDown
    }

    /// Refreshes what the pointer is over: a guide to grab, or a layer to measure to (⌥).
    func updateRulerHover() {
        var guide: UUID?
        var target: UUID?
        if let window, rulers.drag == nil, textView == nil, editor.tool == .move, !spaceHeld, case .idle = gesture {
            let screen = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            if bounds.contains(screen), rulerStrip(at: screen) == nil {
                guide = guideHit(screen)
                if guide == nil, NSEvent.modifierFlags.contains(.option), !editor.selection.isEmpty, editor.editingPathID == nil {
                    target = measureTargetID(at: editor.camera.toPage(screen))
                }
            }
        }
        guard guide != rulers.hoveredGuide || target != rulers.measureTarget else { return }
        rulers.hoveredGuide = guide
        rulers.measureTarget = target
        needsDisplay = true
    }

    // MARK: Guide dragging

    /// Starts a guide gesture for a press on a ruler (new guide) or on a guide (move). Returns
    /// true when the press was consumed.
    func beginGuideInteraction(screen: CGPoint) -> Bool {
        guard editor.showRulers else { return false }
        switch rulerStrip(at: screen) {
        case .corner:
            return true
        case .left:
            rulers.drag = GuideDrag(id: UUID(), vertical: true, position: editor.camera.toPage(screen).x, original: nil, deleting: true)
        case .top:
            rulers.drag = GuideDrag(id: UUID(), vertical: false, position: editor.camera.toPage(screen).y, original: nil, deleting: true)
        case nil:
            guard editor.tool == .move, let id = guideHit(screen), let g = editor.pageGuides.first(where: { $0.id == id }) else { return false }
            rulers.drag = GuideDrag(id: id, vertical: g.vertical, position: g.position, original: g.position, deleting: false,
                                   grabOffset: g.position - (g.vertical ? editor.camera.toPage(screen).x : editor.camera.toPage(screen).y))
        }
        rulers.hoveredGuide = nil
        rulers.measureTarget = nil
        updateGuideDrag(screen: screen)
        return true
    }

    func updateGuideDrag(screen: CGPoint) {
        guard var d = rulers.drag else { return }
        let page = editor.camera.toPage(screen)
        var p = (d.vertical ? page.x : page.y) + d.grabOffset
        if editor.snapToPixels { p = p.rounded() }
        d.position = p
        let t = Self.rulerThickness
        let overRuler = d.vertical ? screen.x < t : screen.y < t
        // A guide that was just pressed out of the ruler stays unplaced until it leaves it.
        d.deleting = overRuler
        rulers.drag = d
        (d.vertical ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).set()
        needsDisplay = true
    }

    func finishGuideDrag() {
        guard let d = rulers.drag else { return }
        rulers.drag = nil
        needsDisplay = true
        if d.deleting {
            if d.original != nil { editor.removeGuide(d.id) }
        } else if d.original == nil {
            editor.addGuide(vertical: d.vertical, position: d.position)
        } else {
            editor.moveGuide(d.id, to: d.position)
        }
    }

    // MARK: Guide drawing

    func drawGuideLines(_ ctx: CGContext) {
        guard editor.showRulers else { return }
        let guides = editor.pageGuides
        let drag = rulers.drag
        guard !guides.isEmpty || drag != nil else { return }
        let pink = NSColor.systemPink.cgColor
        ctx.saveGState()
        ctx.setLineWidth(1 / backingScale)
        func stroke(vertical: Bool, position: CGFloat, alpha: CGFloat) {
            let s = editor.camera.toScreen(vertical ? CGPoint(x: position, y: 0) : CGPoint(x: 0, y: position))
            let v = pixelAligned(vertical ? s.x : s.y)
            ctx.setStrokeColor(pink.copy(alpha: alpha) ?? pink)
            ctx.move(to: vertical ? CGPoint(x: v, y: 0) : CGPoint(x: 0, y: v))
            ctx.addLine(to: vertical ? CGPoint(x: v, y: bounds.height) : CGPoint(x: bounds.width, y: v))
            ctx.strokePath()
        }
        for g in guides where g.id != drag?.id {
            stroke(vertical: g.vertical, position: g.position, alpha: g.id == rulers.hoveredGuide ? 1 : 0.7)
        }
        ctx.restoreGState()
        if let d = drag, !d.deleting {
            ctx.saveGState()
            ctx.setLineWidth(1 / backingScale)
            stroke(vertical: d.vertical, position: d.position, alpha: 1)
            ctx.restoreGState()
            if let p = lastMouseEvent.map({ screenPoint($0) }) {
                drawPinkPill(formatNumber(Double(d.position)), centered: false, at: CGPoint(x: p.x + 14, y: p.y + 16), ctx)
            }
        }
    }

    /// Distance and position pills share the guide colour so they read as one system.
    func drawPinkPill(_ text: String, centered: Bool, at p: CGPoint, _ ctx: CGContext) {
        let s = NSAttributedString(string: text, attributes: Self.pillAttributes)
        let size = s.size()
        let w = ceil(size.width) + 12, h: CGFloat = 18
        let rect = CGRect(x: round(centered ? p.x - w / 2 : p.x), y: round(centered ? p.y - h / 2 : p.y), width: w, height: h)
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 5, cornerHeight: 5, transform: nil))
        ctx.setFillColor(NSColor.systemPink.cgColor)
        ctx.fillPath()
        s.draw(at: CGPoint(x: rect.minX + 6, y: rect.minY + (h - size.height) / 2))
    }

    // MARK: Ruler drawing

    func drawRulers(_ ctx: CGContext) {
        guard editor.showRulers else { return }
        let t = Self.rulerThickness
        let hair = 1 / backingScale
        let cam = editor.camera
        let spacing = RulerScale.spacing(zoom: cam.zoom)
        let width = bounds.width, height = bounds.height

        ctx.saveGState()
        // Background and edges.
        ctx.setFillColor(NSColor.windowBackgroundColor.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: t))
        ctx.fill(CGRect(x: 0, y: t, width: t, height: height - t))
        ctx.setStrokeColor(NSColor.separatorColor.cgColor)
        ctx.setLineWidth(hair)
        let edge = pixelAligned(t - 1)
        ctx.move(to: CGPoint(x: 0, y: edge)); ctx.addLine(to: CGPoint(x: width, y: edge))
        ctx.move(to: CGPoint(x: edge, y: 0)); ctx.addLine(to: CGPoint(x: edge, y: height))
        ctx.strokePath()

        // The selection's extent.
        if let box = editor.selectionBounds {
            let r = cam.toScreen(box)
            ctx.setFillColor(accent.copy(alpha: 0.22) ?? accent)
            let xs = max(r.minX, t), xe = min(r.maxX, width)
            if xe > xs { ctx.fill(CGRect(x: xs, y: 0, width: xe - xs, height: t - 1)) }
            let ys = max(r.minY, t), ye = min(r.maxY, height)
            if ye > ys { ctx.fill(CGRect(x: 0, y: ys, width: t - 1, height: ye - ys)) }
        }

        // Ticks, then labels.
        ctx.setStrokeColor(NSColor.tertiaryLabelColor.cgColor)
        ctx.setLineWidth(hair)
        let top = RulerScale.ticks(from: cam.toPage(CGPoint(x: t, y: 0)).x, to: cam.toPage(CGPoint(x: width, y: 0)).x, spacing: spacing)
        let left = RulerScale.ticks(from: cam.toPage(CGPoint(x: 0, y: t)).y, to: cam.toPage(CGPoint(x: 0, y: height)).y, spacing: spacing)
        for tick in top {
            let x = pixelAligned(cam.toScreen(CGPoint(x: tick.value, y: 0)).x)
            ctx.move(to: CGPoint(x: x, y: t - 1)); ctx.addLine(to: CGPoint(x: x, y: t - 1 - (tick.isMajor ? 8 : 4)))
        }
        for tick in left {
            let y = pixelAligned(cam.toScreen(CGPoint(x: 0, y: tick.value)).y)
            ctx.move(to: CGPoint(x: t - 1, y: y)); ctx.addLine(to: CGPoint(x: t - 1 - (tick.isMajor ? 8 : 4), y: y))
        }
        ctx.strokePath()

        ctx.saveGState()
        ctx.clip(to: CGRect(x: t, y: 0, width: width - t, height: t))
        for tick in top where tick.isMajor {
            let x = cam.toScreen(CGPoint(x: tick.value, y: 0)).x
            (RulerScale.label(tick.value) as NSString).draw(at: CGPoint(x: round(x) + 3, y: 2), withAttributes: Self.labelAttributes)
        }
        ctx.restoreGState()

        ctx.saveGState()
        ctx.clip(to: CGRect(x: 0, y: t, width: t, height: height - t))
        for tick in left where tick.isMajor {
            let y = cam.toScreen(CGPoint(x: 0, y: tick.value)).y
            let label = RulerScale.label(tick.value) as NSString
            let w = label.size(withAttributes: Self.labelAttributes).width
            // Rotated so it reads bottom to top, starting just after the tick.
            ctx.saveGState()
            ctx.translateBy(x: 2, y: round(y) + 3 + w)
            ctx.rotate(by: -.pi / 2)
            label.draw(at: .zero, withAttributes: Self.labelAttributes)
            ctx.restoreGState()
        }
        ctx.restoreGState()
        ctx.restoreGState()
    }
}
