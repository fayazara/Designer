import AppKit

/// Content drawing for the View menu's modes, in place of the normal render (and of the Metal tiles).
extension CanvasView {
    private var isDarkAppearance: Bool { effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }

    /// Draws outline mode or pixel preview over the already filled background. False means the
    /// normal render should run.
    func drawViewMode(in ctx: CGContext) -> Bool {
        let mode = editor.viewMode
        let backing = window?.backingScaleFactor ?? 2
        if mode.outline {
            drawOutlines(in: ctx)
            return true
        }
        if mode.pixelPreviewActive(zoom: zoom, backing: backing), let scale = mode.pixelPreview.scale {
            drawPixelPreview(scale: scale, backing: backing, in: ctx)
            return true
        }
        return false
    }

    private func drawOutlines(in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.concatenate(editor.camera.transform)
        var outline = OutlineRenderer(doc: editor.document)
        outline.index = editor.sceneIndex
        outline.paths = editor.previewPaths
        outline.cull = editor.visiblePageRect
        outline.zoom = zoom
        if let t = textEditingID { outline.hidden = [t] }
        let color = isDarkAppearance ? CGColor(gray: 1, alpha: 0.78) : CGColor(gray: 0, alpha: 0.72)
        outline.draw(page: editor.pageIndex, color: color, lineWidth: 1 / zoom, in: ctx)
    }

    private func drawPixelPreview(scale: CGFloat, backing: CGFloat, in ctx: CGContext) {
        let bg = RGBA(nsColor: NSColor(cgColor: canvasBackground) ?? .white)
        let key = PixelPreviewCache.Key(contentVersion: editor.contentVersion, page: editor.currentPageID,
                                        background: bg, scale: scale, hidden: textEditingID)
        editor.pixelPreviewCache.draw(document: editor.document, page: editor.pageIndex, camera: editor.camera,
                                      viewport: bounds.size, backing: backing, key: key, background: bg, scale: scale,
                                      hidden: textEditingID.map { [$0] } ?? [], index: editor.sceneIndex,
                                      paths: editor.previewPaths, in: ctx)
    }
}
