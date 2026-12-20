import AppKit

extension CanvasView {
    /// The layer ⌥-hover measures to: the deepest layer under the pointer that isn't part of
    /// the selection (a containing frame counts, which gives distances to the frame's edges).
    func measureTargetID(at page: CGPoint) -> UUID? {
        guard let leaf = editor.hitChain(at: page, tolerance: 2 / zoom)?.last else { return nil }
        let doc = editor.document
        if editor.selection.contains(leaf) || doc.ancestors(of: leaf).contains(where: { editor.selection.contains($0) }) { return nil }
        return leaf
    }

    /// The pair of rectangles to measure right now, if any.
    private func measuredRects() -> (from: CGRect, to: CGRect)? {
        guard NSEvent.modifierFlags.contains(.option), let sel = editor.selectionBounds else { return nil }
        let doc = editor.document
        switch gesture {
        case .idle:
            guard let id = rulers.measureTarget, let n = doc.nodes[id] else { return nil }
            return (sel, n.aabb)
        case .translating:
            // Moving with ⌥ held: distances to the edges of the enclosing frame.
            guard let first = editor.selection.first,
                  let frame = doc.ancestors(of: first).lazy.compactMap({ doc.nodes[$0] }).first(where: { $0.kind == .frame }) else { return nil }
            return (sel.offsetBy(dx: dragOffset.x, dy: dragOffset.y), frame.aabb)
        default:
            return nil
        }
    }

    func drawMeasurement(_ ctx: CGContext) {
        guard let (from, to) = measuredRects() else { return }
        let cam = editor.camera
        let pink = NSColor.systemPink.cgColor
        let hair = 1 / backingScale
        ctx.saveGState()
        ctx.setStrokeColor(pink)
        ctx.setLineWidth(hair)

        // The measured layer, outlined.
        let outline = cam.toScreen(to)
        ctx.stroke(CGRect(x: pixelAligned(outline.minX), y: pixelAligned(outline.minY),
                          width: round(outline.width), height: round(outline.height)))

        let segments = Measure.segments(from: from, to: to)
        var labels: [(CGPoint, String)] = []
        for s in segments {
            let a = cam.toScreen(s.start), b = cam.toScreen(s.end)
            let pa = CGPoint(x: pixelAligned(a.x), y: pixelAligned(a.y)), pb = CGPoint(x: pixelAligned(b.x), y: pixelAligned(b.y))
            ctx.move(to: pa); ctx.addLine(to: pb)
            // End caps across the line.
            let cap: CGFloat = 3.5
            for p in [pa, pb] {
                if s.vertical { ctx.move(to: CGPoint(x: p.x - cap, y: p.y)); ctx.addLine(to: CGPoint(x: p.x + cap, y: p.y)) }
                else { ctx.move(to: CGPoint(x: p.x, y: p.y - cap)); ctx.addLine(to: CGPoint(x: p.x, y: p.y + cap)) }
            }
            ctx.strokePath()
            if !s.leaders.isEmpty {
                ctx.setLineDash(phase: 0, lengths: [3, 3])
                for l in s.leaders {
                    let la = cam.toScreen(l.from), lb = cam.toScreen(l.to)
                    ctx.move(to: CGPoint(x: pixelAligned(la.x), y: pixelAligned(la.y)))
                    ctx.addLine(to: CGPoint(x: pixelAligned(lb.x), y: pixelAligned(lb.y)))
                }
                ctx.strokePath()
                ctx.setLineDash(phase: 0, lengths: [])
            }
            labels.append((CGPoint(x: (pa.x + pb.x) / 2, y: (pa.y + pb.y) / 2), formatNumber(Double(s.distance))))
        }
        ctx.restoreGState()
        for (p, text) in labels { drawPinkPill(text, centered: true, at: p, ctx) }
    }
}
