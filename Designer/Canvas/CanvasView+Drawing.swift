import AppKit

extension CanvasView {
    static let defaultPageBackground = RGBA(hex: "F5F5F5")!

    /// The default page colour follows the appearance; this is what it looks like in dark mode.
    static let darkDefaultPageBackground = RGBA(0.118, 0.118, 0.125)

    /// The colour a page background is actually drawn with.
    static func displayedPageBackground(_ bg: RGBA, dark: Bool) -> RGBA {
        bg == defaultPageBackground && dark ? darkDefaultPageBackground : bg
    }

    var canvasBackground: CGColor {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return Self.displayedPageBackground(editor.currentPage.background, dark: dark).cgColor
    }

    var accent: CGColor { NSColor.controlAccentColor.usingColorSpace(.sRGB)?.cgColor ?? CGColor(srgbRed: 0.05, green: 0.6, blue: 1, alpha: 1) }

    func drawQuartz(_ dirtyRect: NSRect, in ctx: CGContext) {
        ctx.setFillColor(canvasBackground)
        ctx.fill(dirtyRect)
        if drawViewMode(in: ctx) { return }

        ctx.saveGState()
        ctx.concatenate(editor.camera.transform)
        var renderer = Renderer(document: editor.document, shadowScale: zoom)
        renderer.index = editor.sceneIndex
        renderer.paths = editor.previewPaths
        renderer.cull = editor.visiblePageRect
        renderer.blur.base = RGBA(nsColor: NSColor(cgColor: canvasBackground) ?? .white)
        if let preview = dragPreview, preview.image != nil { renderer.hidden = preview.ids }
        if let t = hiddenTextID { renderer.hidden.insert(t) }
        renderer.drawPage(editor.pageIndex, in: ctx)
        ctx.restoreGState()
    }

    func drawInteraction(in ctx: CGContext) {
        if editor.showPixelGrid && zoom >= 8 { drawPixelGrid(ctx) }
        drawLayoutGrids(ctx)
        drawComponentSetOutlines(ctx)
        drawGuideLines(ctx)
        drawDragPreview(ctx)
        drawOverlays(ctx)
        drawPrototypeOverlay(ctx)
        drawMeasurement(ctx)
        drawCommentPins(ctx)
        drawRulers(ctx)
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

        // The model stays at the original position until mouse-up during preview drags.
        ctx.saveGState()
        ctx.translateBy(x: dragOffset.x * zoom, y: dragOffset.y * zoom)
        // Selection
        if !editor.selection.isEmpty, !editor.isDraggingColor, editor.tool == .move || editor.tool == .hand, !editor.isPrototyping {
            if let id = editor.editingPathID, let n = doc.nodes[id] {
                drawPathEditing(n, ctx)
            } else if let id = textEditingID, let node = doc.nodes[id] {
                strokeOutline(inlineTextBox(node), ctx, width: 1)
            } else if let line = singleLine {
                strokeOutline(line, ctx, width: 1)
                if let v = line.path {
                    for p in v.points { drawRoundHandle(editor.camera.toScreen(p.p.applying(line.transform)), ctx) }
                }
            } else {
                drawSelection(ctx)
            }
        }

        drawGradientEditor(ctx)
        ctx.restoreGState()

        // Marquee
        if let m = marqueeRect {
            let r = editor.camera.toScreen(m)
            ctx.setFillColor(accent.copy(alpha: 0.08) ?? accent)
            ctx.fill(r)
            ctx.setStrokeColor(accent)
            ctx.setLineWidth(1)
            ctx.stroke(r.insetBy(dx: 0.5, dy: 0.5))
        }

        drawLayoutDrop(ctx)

        drawSnapGuides(ctx, guides)

        if editor.tool == .pen { drawPen(ctx) }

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
            drawArcHandles(ctx)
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

    /// Alignment lines with a cross on every aligned point, and spacing indicators with their gap.
    func drawSnapGuides(_ ctx: CGContext, _ guides: [SnapGuide]) {
        guard !guides.isEmpty else { return }
        let cam = editor.camera
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.systemPink.cgColor)
        ctx.setLineWidth(1 / backingScale)
        var labels: [(CGPoint, String)] = []
        for g in guides {
            func screen(_ along: CGFloat) -> CGPoint {
                let s = cam.toScreen(g.vertical ? CGPoint(x: g.position, y: along) : CGPoint(x: along, y: g.position))
                return CGPoint(x: pixelAligned(s.x), y: pixelAligned(s.y))
            }
            let a = screen(g.start), b = screen(g.end)
            ctx.move(to: a); ctx.addLine(to: b)
            if let gap = g.gap {
                // End caps across the measurement, like ⌥ measuring.
                let cap: CGFloat = 3.5
                for p in [a, b] {
                    if g.vertical { ctx.move(to: CGPoint(x: p.x - cap, y: p.y)); ctx.addLine(to: CGPoint(x: p.x + cap, y: p.y)) }
                    else { ctx.move(to: CGPoint(x: p.x, y: p.y - cap)); ctx.addLine(to: CGPoint(x: p.x, y: p.y + cap)) }
                }
                ctx.strokePath()
                labels.append((CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), formatNumber(Double(gap))))
            } else {
                ctx.strokePath()
                var seen: [CGFloat] = []
                for m in g.marks.isEmpty ? [g.start, g.end] : g.marks where !seen.contains(where: { abs($0 - m) < 0.01 }) {
                    seen.append(m)
                    drawCross(at: screen(m), ctx)
                }
            }
        }
        ctx.restoreGState()
        for (p, text) in labels { drawPinkPill(text, centered: true, at: p, ctx) }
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

    /// Widths of frame names. They are needed for every frame in view on every redraw, and
    /// measuring text costs far more than all else the overlay does.
    private static var titleWidths: [String: CGFloat] = [:]
    private static let titleFont = NSFont.systemFont(ofSize: 11, weight: .medium)

    private static func titleWidth(_ name: String) -> CGFloat {
        if let known = titleWidths[name] { return known }
        let width = (name as NSString).size(withAttributes: [.font: titleFont]).width
        if titleWidths.count >= 4096 { titleWidths.removeAll(keepingCapacity: true) }
        titleWidths[name] = width
        return width
    }

    func frameTitleRect(_ n: Node) -> CGRect {
        let r = editor.camera.toScreen(n.aabb)
        let icon: CGFloat = n.isComponentLike ? 13 : 0
        let width = min(max(r.width, 20), Self.titleWidth(n.name) + 4 + icon)
        return CGRect(x: r.minX, y: r.minY - 18, width: width, height: 16)
    }

    /// The top-level frames whose title can touch `screen`, bottom → top.
    func titledFrames(near screen: CGRect) -> [Node] {
        let area = screen.insetBy(dx: -24, dy: -24)
        let page = CGRect(origin: editor.camera.toPage(area.origin), size: CGSize(width: area.width / zoom, height: area.height / zoom))
        let doc = editor.document
        return editor.sceneIndex.candidates(editor.currentPage.rootIDs, parent: nil, in: page).compactMap { id in
            guard doc.nodes.kind(of: id) == .frame, doc.nodes.isVisible(id) == true else { return nil }
            return doc.nodes[id]
        }
    }

    private func drawFrameTitles(_ ctx: CGContext) {
        let lifted = dragPreview?.ids ?? []
        // Layers being dragged are drawn away from where the document still has them.
        let frames = titledFrames(near: bounds) + lifted.compactMap { id in
            editor.document.nodes[id].flatMap { $0.parentID == nil && $0.kind == .frame && $0.isVisible ? $0 : nil }
        }
        // Titles sit on the page, which can be light in dark mode and the other way round.
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let page = Self.displayedPageBackground(editor.currentPage.background, dark: dark)
        let onLight = 0.2126 * page.r + 0.7152 * page.g + 0.0722 * page.b > 0.5
        let idle = NSColor(white: onLight ? 0 : 1, alpha: 0.5)
        var seen = Set<UUID>()
        for n in frames where seen.insert(n.id).inserted {
            let id = n.id
            var rect = frameTitleRect(n)
            if lifted.contains(id) { rect = rect.offsetBy(dx: dragOffset.x * zoom, dy: dragOffset.y * zoom) }
            guard rect.intersects(bounds) else { continue }
            let active = editor.selection.contains(id) || editor.hoveredID == id
            let color: NSColor = active ? .controlAccentColor : idle
            let para = NSMutableParagraphStyle()
            para.lineBreakMode = .byTruncatingTail
            let attrs: [NSAttributedString.Key: Any] = [.font: Self.titleFont, .foregroundColor: color, .paragraphStyle: para]
            var textX = rect.minX
            if n.isComponentLike {
                // A small diamond: filled for a main component, outlined for an instance.
                let d = CGPath(rect: CGRect(x: -3, y: -3, width: 6, height: 6), transform: nil)
                ctx.saveGState()
                ctx.translateBy(x: rect.minX + 4, y: rect.minY + 7)
                ctx.rotate(by: .pi / 4)
                ctx.addPath(d)
                if n.isMainComponent { ctx.setFillColor(color.cgColor); ctx.fillPath() }
                else { ctx.setStrokeColor(color.cgColor); ctx.setLineWidth(1); ctx.strokePath() }
                ctx.restoreGState()
                textX += 13
            }
            (n.name as NSString).draw(with: CGRect(x: textX, y: rect.minY, width: max(rect.width - (textX - rect.minX), 20), height: 14), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
        }
    }
}
