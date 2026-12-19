import AppKit

extension CanvasView {
    /// Draws every visible layout grid above the content, clipped to its frame. The overlay is
    /// screen-space work only: nothing here reaches exports or thumbnails.
    func drawLayoutGrids(_ ctx: CGContext) {
        let view = editor.visiblePageRect
        let frames = editor.gridFrames().filter { $0.aabb.insetBy(dx: -1, dy: -1).intersects(view) }
        guard !frames.isEmpty else { return }
        for frame in frames {
            ctx.saveGState()
            ctx.addPath(screenPath(for: frame))
            ctx.clip()
            let m = frame.transform.concatenating(editor.camera.transform)
            // Local-space rectangle the screen shows: grids never loop over what is off screen.
            let screen = CGRect(origin: .zero, size: bounds.size)
            let shown = screen.applying(m.inverted()).intersection(frame.localRect)
            if !shown.isNull, !shown.isEmpty {
                for grid in frame.visibleLayoutGrids { drawLayoutGrid(grid, in: frame, visible: shown, transform: m, ctx) }
            }
            ctx.restoreGState()
        }
    }

    private func drawLayoutGrid(_ grid: LayoutGrid, in frame: Node, visible: CGRect, transform m: CGAffineTransform, _ ctx: CGContext) {
        let aligned = m.b == 0 && m.c == 0 || m.a == 0 && m.d == 0
        let scale = backingScale
        let color = grid.color.nsColor.cgColor
        ctx.setFillColor(color)
        ctx.setStrokeColor(color)

        // Local rectangle -> device-aligned screen rectangle (axis-aligned frames), else a polygon.
        func fill(_ r: CGRect) {
            if aligned {
                let s = r.applying(m)
                let x0 = (s.minX * scale).rounded() / scale, x1 = (s.maxX * scale).rounded() / scale
                let y0 = (s.minY * scale).rounded() / scale, y1 = (s.maxY * scale).rounded() / scale
                ctx.fill(CGRect(x: x0, y: y0, width: max(x1 - x0, 1 / scale), height: max(y1 - y0, 1 / scale)))
            } else {
                ctx.addPath(CGPath(rect: r, transform: [m]))
                ctx.fillPath()
            }
        }

        switch grid.kind {
        case .columns:
            for b in grid.bands(length: frame.width) where b.end >= visible.minX && b.start <= visible.maxX {
                fill(CGRect(x: b.start, y: visible.minY, width: b.length, height: visible.height))
            }
        case .rows:
            for b in grid.bands(length: frame.height) where b.end >= visible.minY && b.start <= visible.maxY {
                fill(CGRect(x: visible.minX, y: b.start, width: visible.width, height: b.length))
            }
        case .grid:
            let step = max(grid.size, 0.01)
            // Too dense to be useful: hide it rather than paint a wash.
            guard step * zoom >= 4 else { return }
            let hair = 1 / scale
            ctx.setLineWidth(hair)
            func line(_ a: CGPoint, _ b: CGPoint) {
                var p = a.applying(m), q = b.applying(m)
                if aligned {
                    // Snap the line onto a device pixel centre so it stays crisp.
                    func snap(_ v: CGFloat) -> CGFloat { ((v * scale).rounded(.down) + 0.5) / scale }
                    if abs(p.x - q.x) < 0.001 { p.x = snap(p.x); q.x = p.x } else { p.y = snap(p.y); q.y = p.y }
                }
                ctx.move(to: p)
                ctx.addLine(to: q)
            }
            var i = Int((visible.minX / step).rounded(.up))
            while CGFloat(i) * step <= visible.maxX {
                let x = CGFloat(i) * step
                line(CGPoint(x: x, y: visible.minY), CGPoint(x: x, y: visible.maxY))
                i += 1
            }
            i = Int((visible.minY / step).rounded(.up))
            while CGFloat(i) * step <= visible.maxY {
                let y = CGFloat(i) * step
                line(CGPoint(x: visible.minX, y: y), CGPoint(x: visible.maxX, y: y))
                i += 1
            }
            ctx.strokePath()
        }
    }
}

extension CanvasView {
    /// Figma's dashed purple outline around component sets: canvas chrome, never content.
    func drawComponentSetOutlines(_ ctx: CGContext) {
        let view = editor.visiblePageRect
        let sets = editor.componentSetFrames().filter { $0.aabb.intersects(view) }
        guard !sets.isEmpty else { return }
        ctx.saveGState()
        ctx.setStrokeColor(NSColor(srgbRed: 0.59, green: 0.36, blue: 0.98, alpha: 0.75).cgColor)
        ctx.setLineWidth(1)
        ctx.setLineDash(phase: 0, lengths: [4, 3])
        for set in sets {
            ctx.addPath(screenPath(for: set))
            ctx.strokePath()
        }
        ctx.restoreGState()
    }
}
