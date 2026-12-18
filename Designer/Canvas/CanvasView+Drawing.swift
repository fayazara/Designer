import AppKit

extension CanvasView {
    static let defaultPageBackground = RGBA(hex: "F5F5F5")!

    var canvasBackground: CGColor {
        let bg = editor.currentPage.background
        if bg == Self.defaultPageBackground {
            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return dark ? CGColor(srgbRed: 0.118, green: 0.118, blue: 0.125, alpha: 1) : bg.cgColor
        }
        return bg.cgColor
    }

    var accent: CGColor { NSColor.controlAccentColor.usingColorSpace(.sRGB)?.cgColor ?? CGColor(srgbRed: 0.05, green: 0.6, blue: 1, alpha: 1) }

    func drawQuartz(_ dirtyRect: NSRect, in ctx: CGContext) {
        ctx.setFillColor(canvasBackground)
        ctx.fill(dirtyRect)

        ctx.saveGState()
        ctx.concatenate(editor.camera.transform)
        var renderer = Renderer(document: editor.document, shadowScale: zoom)
        renderer.index = editor.sceneIndex
        renderer.paths = editor.previewPaths
        renderer.cull = editor.visiblePageRect
        if let t = textEditingID { renderer.hidden = [t] }
        renderer.drawPage(editor.pageIndex, in: ctx)
        ctx.restoreGState()
    }

    func drawInteraction(in ctx: CGContext) {
        if editor.showPixelGrid && zoom >= 8 { drawPixelGrid(ctx) }
        drawOverlays(ctx)
    }

    private func drawPixelGrid(_ ctx: CGContext) {
        let r = editor.visiblePageRect
        let alpha = min(1, (zoom - 8) / 8) * 0.08 + 0.04
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        ctx.setStrokeColor(CGColor(gray: dark ? 1 : 0, alpha: alpha))
        ctx.setLineWidth(1 / (window?.backingScaleFactor ?? 2))
        var segments: [CGPoint] = []
        var x = floor(r.minX)
        while x <= r.maxX {
            let sx = (x - editor.camera.origin.x) * zoom
            segments.append(CGPoint(x: sx, y: 0)); segments.append(CGPoint(x: sx, y: bounds.height))
            x += 1
        }
        var y = floor(r.minY)
        while y <= r.maxY {
            let sy = (y - editor.camera.origin.y) * zoom
            segments.append(CGPoint(x: 0, y: sy)); segments.append(CGPoint(x: bounds.width, y: sy))
            y += 1
        }
        ctx.strokeLineSegments(between: segments)
    }

    // MARK: Overlays

    private func drawOverlays(_ ctx: CGContext) {
        drawFrameTitles(ctx)

        let doc = editor.document
        let isIdle: Bool = { if case .idle = gesture { return true }; if case .pointing = gesture { return true }; return false }()

        // Hover
        if isIdle, let h = editor.hoveredID, !editor.selection.contains(h), let n = doc.nodes[h], textEditingID == nil {
            ctx.addPath(screenPath(for: n))
            ctx.setStrokeColor(accent)
            ctx.setLineWidth(1.5)
            ctx.strokePath()
        }

        // Selection
        if !editor.selection.isEmpty, editor.tool == .move || editor.tool == .hand {
            if let id = editor.editingPathID, let n = doc.nodes[id] {
                drawPathEditing(n, ctx)
            } else if textEditingID != nil {
                for id in editor.selection { if let n = doc.nodes[id] { strokeOutline(n, ctx, width: 1) } }
            } else if let line = singleLine {
                strokeOutline(line, ctx, width: 1)
                if let v = line.path {
                    for p in v.points { drawRoundHandle(editor.camera.toScreen(p.p.applying(line.transform)), ctx) }
                }
            } else {
                drawSelection(ctx)
            }
        }

        // Marquee
        if let m = marqueeRect {
            let r = editor.camera.toScreen(m)
            ctx.setFillColor(accent.copy(alpha: 0.08) ?? accent)
            ctx.fill(r)
            ctx.setStrokeColor(accent)
            ctx.setLineWidth(1)
            ctx.stroke(r.insetBy(dx: 0.5, dy: 0.5))
        }

        // Snap guides
        if !guides.isEmpty {
            ctx.setStrokeColor(NSColor.systemPink.cgColor)
            ctx.setLineWidth(1)
            for g in guides {
                let a = g.vertical ? CGPoint(x: g.position, y: g.start) : CGPoint(x: g.start, y: g.position)
                let b = g.vertical ? CGPoint(x: g.position, y: g.end) : CGPoint(x: g.end, y: g.position)
                let sa = editor.camera.toScreen(a), sb = editor.camera.toScreen(b)
                ctx.move(to: CGPoint(x: round(sa.x) + 0.5, y: round(sa.y) + 0.5))
                ctx.addLine(to: CGPoint(x: round(sb.x) + 0.5, y: round(sb.y) + 0.5))
                ctx.strokePath()
                for p in [sa, sb] { drawCross(at: p, ctx) }
            }
        }

        if pen != nil { drawPen(ctx) }

        if case .pencil = gesture, pencilPoints.count > 1 {
            ctx.setStrokeColor(NSColor.labelColor.cgColor)
            ctx.setLineWidth(2 * zoom)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.addLines(between: pencilPoints.map { editor.camera.toScreen($0) })
            ctx.strokePath()
        }

        if let label = rotationLabel, let p = lastMouseEvent.map({ screenPoint($0) }) {
            drawPill(label, at: CGPoint(x: p.x + 18, y: p.y + 22), ctx, centered: false)
        }
    }

    private func strokeOutline(_ n: Node, _ ctx: CGContext, width: CGFloat) {
        ctx.addPath(screenPath(for: n))
        ctx.setStrokeColor(accent)
        ctx.setLineWidth(width)
        ctx.strokePath()
    }

    private func drawSelection(_ ctx: CGContext) {
        let doc = editor.document
        let nodes = editor.selection.compactMap { doc.nodes[$0] }
        if nodes.count > 1 || nodes.contains(where: { $0.kind != .rectangle && $0.kind != .frame && $0.kind != .image && $0.kind != .text }) {
            for n in nodes { strokeOutline(n, ctx, width: 1) }
        }
        guard let frame = selectionFrame() else { return }
        let corners = frame.corners.map { editor.camera.toScreen($0) }
        ctx.addLines(between: corners + [corners[0]])
        ctx.setStrokeColor(accent)
        ctx.setLineWidth(1.5)
        ctx.strokePath()

        let interacting: Bool = { if case .translating = gesture { return true }; return false }()
        if !interacting && !nodes.allSatisfy({ $0.isLocked }) {
            // Only corners are drawn; edge handles stay live but invisible, like tldraw.
            let handles = corners
            for h in handles { drawSquareHandle(h, ctx, rotation: frame.rotation) }
        }

        // Size label under the selection, Figma-style.
        let aabb = CGRect(points: corners)
        let label = "\(formatNumber(Double(frame.size.width))) × \(formatNumber(Double(frame.size.height)))"
        drawPill(label, at: CGPoint(x: aabb.midX, y: aabb.maxY + 10), ctx, centered: true)
    }

    private func drawSquareHandle(_ p: CGPoint, _ ctx: CGContext, rotation: CGFloat) {
        ctx.saveGState()
        ctx.translateBy(x: p.x, y: p.y)
        ctx.rotate(by: rotation)
        let r = CGRect(x: -4, y: -4, width: 8, height: 8)
        let path = CGPath(roundedRect: r, cornerWidth: 1.5, cornerHeight: 1.5, transform: nil)
        ctx.setShadow(offset: CGSize(width: 0, height: -0.5), blur: 2, color: CGColor(gray: 0, alpha: 0.25))
        ctx.addPath(path)
        ctx.setFillColor(.white)
        ctx.fillPath()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.addPath(path)
        ctx.setStrokeColor(accent)
        ctx.setLineWidth(1.25)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawRoundHandle(_ p: CGPoint, _ ctx: CGContext, filled: Bool = false, radius: CGFloat = 4.5) {
        let r = CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2)
        ctx.setFillColor(filled ? accent : .white)
        ctx.fillEllipse(in: r)
        ctx.setStrokeColor(accent)
        ctx.setLineWidth(1.25)
        ctx.strokeEllipse(in: r)
    }

    private func drawCross(at p: CGPoint, _ ctx: CGContext) {
        let s: CGFloat = 3
        ctx.move(to: CGPoint(x: p.x - s, y: p.y - s)); ctx.addLine(to: CGPoint(x: p.x + s, y: p.y + s))
        ctx.move(to: CGPoint(x: p.x + s, y: p.y - s)); ctx.addLine(to: CGPoint(x: p.x - s, y: p.y + s))
        ctx.strokePath()
    }

    func drawPill(_ text: String, at p: CGPoint, _ ctx: CGContext, centered: Bool) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let s = NSAttributedString(string: text, attributes: attrs)
        let size = s.size()
        let w = ceil(size.width) + 12, h: CGFloat = 18
        let origin = CGPoint(x: centered ? p.x - w / 2 : p.x, y: p.y)
        let rect = CGRect(x: round(origin.x), y: round(origin.y), width: w, height: h)
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 5, cornerHeight: 5, transform: nil))
        ctx.setFillColor(accent)
        ctx.fillPath()
        s.draw(at: CGPoint(x: rect.minX + 6, y: rect.minY + (h - size.height) / 2))
    }

    // MARK: Frame titles

    func frameTitleRect(_ n: Node) -> CGRect {
        let r = editor.camera.toScreen(n.aabb)
        let width = min(max(r.width, 20), (n.name as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium)]).width + 4)
        return CGRect(x: r.minX, y: r.minY - 18, width: width, height: 16)
    }

    private func drawFrameTitles(_ ctx: CGContext) {
        let doc = editor.document
        for id in editor.sceneIndex.frames {
            guard let n = doc.nodes[id], n.kind == .frame, n.isVisible else { continue }
            let rect = frameTitleRect(n)
            guard rect.intersects(bounds) else { continue }
            let active = editor.selection.contains(id) || editor.hoveredID == id
            let color: NSColor = active ? NSColor.controlAccentColor : NSColor.secondaryLabelColor
            let para = NSMutableParagraphStyle()
            para.lineBreakMode = .byTruncatingTail
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: color, .paragraphStyle: para]
            (n.name as NSString).draw(with: CGRect(x: rect.minX, y: rect.minY, width: max(rect.width, 20), height: 14), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
        }
    }

    // MARK: Paths

    private func drawPathEditing(_ n: Node, _ ctx: CGContext) {
        guard let v = n.path else { return }
        strokeOutline(n, ctx, width: 1)
        let t = n.transform
        func s(_ p: CGPoint) -> CGPoint { editor.camera.toScreen(p.applying(t)) }
        ctx.setStrokeColor(accent)
        ctx.setLineWidth(1)
        for (i, pt) in v.points.enumerated() {
            for c in [pt.inC, pt.outC].compactMap({ $0 }) {
                ctx.move(to: s(pt.p)); ctx.addLine(to: s(c)); ctx.strokePath()
                drawRoundHandle(s(c), ctx, radius: 3.5)
            }
            let a = s(pt.p)
            let r = CGRect(x: a.x - 3.5, y: a.y - 3.5, width: 7, height: 7)
            ctx.setFillColor(editor.selectedPathPoint == i ? accent : .white)
            ctx.fill(r)
            ctx.setStrokeColor(accent)
            ctx.setLineWidth(1.25)
            ctx.stroke(r)
        }
    }

    private func drawPen(_ ctx: CGContext) {
        guard let pen, !pen.points.isEmpty else { return }
        let v = VectorPath(points: pen.points, closed: pen.closed)
        var t = editor.camera.transform
        if let path = ShapeGeometry.vector(v).copy(using: &t) {
            ctx.addPath(path)
            ctx.setStrokeColor(accent)
            ctx.setLineWidth(1.5)
            ctx.strokePath()
        }
        // Rubber band to the cursor.
        if !pen.draggingHandle, let cursor = cursorPage, let last = pen.points.last {
            let a = editor.camera.toScreen(last.p)
            let b = editor.camera.toScreen(penTarget(cursor, shift: NSEvent.modifierFlags.contains(.shift)))
            ctx.move(to: a)
            if let c = last.outC { ctx.addQuadCurve(to: b, control: editor.camera.toScreen(c)) } else { ctx.addLine(to: b) }
            ctx.setStrokeColor(accent.copy(alpha: 0.6) ?? accent)
            ctx.setLineWidth(1)
            ctx.strokePath()
        }
        for (i, pt) in pen.points.enumerated() {
            let a = editor.camera.toScreen(pt.p)
            for c in [pt.inC, pt.outC].compactMap({ $0 }) where i == pen.points.count - 1 {
                let sc = editor.camera.toScreen(c)
                ctx.setStrokeColor(accent); ctx.setLineWidth(1)
                ctx.move(to: a); ctx.addLine(to: sc); ctx.strokePath()
                drawRoundHandle(sc, ctx, radius: 3)
            }
            let hoverClose = i == 0 && pen.points.count > 2 && (cursorPage.map { editor.camera.toScreen($0).distance(to: a) < 8 } ?? false)
            let r = CGRect(x: a.x - 3.5, y: a.y - 3.5, width: 7, height: 7)
            ctx.setFillColor(hoverClose || i == pen.points.count - 1 ? accent : .white)
            ctx.fill(r)
            ctx.setStrokeColor(accent)
            ctx.setLineWidth(1.25)
            ctx.stroke(r)
        }
    }
}
