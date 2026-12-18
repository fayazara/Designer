import AppKit

extension CanvasView {
    /// Tracks the auto-layout frame under the pointer while layers are dragged.
    func updateLayoutDrop(page: CGPoint, ids: [UUID]) {
        let drop = editor.layoutDrop(at: page, excluding: ids)
        if drop != layoutDrop {
            layoutDrop = drop
            needsDisplay = true
        }
    }

    /// Figma-style insertion line, plus an outline of the receiving frame.
    func drawLayoutDrop(_ ctx: CGContext) {
        guard let drop = layoutDrop, let frame = editor.document.nodes[drop.frame] else { return }
        ctx.addPath(screenPath(for: frame))
        ctx.setStrokeColor(accent)
        ctx.setLineWidth(1.5)
        ctx.strokePath()

        let a = editor.camera.toScreen(drop.line.0), b = editor.camera.toScreen(drop.line.1)
        ctx.setStrokeColor(accent)
        ctx.setLineWidth(2)
        ctx.setLineCap(.round)
        ctx.move(to: a)
        ctx.addLine(to: b)
        ctx.strokePath()
        ctx.setFillColor(accent)
        for p in [a, b] { ctx.fillEllipse(in: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)) }
    }
}
