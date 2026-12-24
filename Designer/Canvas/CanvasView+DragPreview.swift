import AppKit

/// During large-document moves the tile workers see one immutable scene. Only the
/// overlay follows the pointer. Commit the final page-space displacement once.
final class DragPreview {
    let ids: Set<UUID>
    let area: CGRect
    private(set) var image: CGImage?

    init?(canvas: CanvasView, ids: [UUID]) {
        let doc = canvas.editor.document
        guard doc.nodes.count >= 2000, !ids.isEmpty, !canvas.editor.viewMode.bypassesMetal(zoom: canvas.zoom, backing: canvas.backingScale),
              !ids.contains(where: { doc.nodes[$0]?.isActiveMask == true ||
                  doc.ancestors(of: $0).contains { doc.nodes[$0]?.isBoolean == true } }),
              let box = CGRect.union(ids.map { doc.visualBounds($0) }), !box.isEmpty else { return nil }
        self.ids = Set(ids)
        let pad = 2 / canvas.zoom
        let area = box.insetBy(dx: -pad, dy: -pad)
        self.area = area
        let scale = min(canvas.zoom * canvas.backingScale, 2048 / max(area.width, area.height))
        guard scale.isFinite, scale > 0 else { return nil }

        // Until the image arrives the selection outline already tracks the pointer.
        RasterWorkers.drag.submit { [weak self, weak canvas] paths in
            guard self != nil else { return }
            let image = Self.raster(doc, ids: ids, area: area, scale: scale, paths: paths)
            DispatchQueue.main.async { [weak self, weak canvas] in
                guard let self, let canvas, canvas.dragPreview === self, let image else { return }
                self.image = image
                canvas.needsDisplay = true
            }
        }
    }

    nonisolated static func raster(_ doc: DesignDocument, ids: [UUID], area: CGRect, scale: CGFloat, paths: PreviewPaths) -> CGImage? {
        let width = ceil(area.width * scale), height = ceil(area.height * scale)
        guard width > 0, height > 0, width <= 2049, height <= 2049,
              let ctx = CGContext(data: nil, width: Int(width), height: Int(height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.translateBy(x: 0, y: height)
        ctx.scaleBy(x: width / area.width, y: -height / area.height)
        ctx.translateBy(x: -area.minX, y: -area.minY)
        var renderer = Renderer(document: doc, shadowScale: scale)
        renderer.paths = paths
        renderer.drawNodes(ids.count == 1 ? ids : doc.sortedByZ(ids), in: ctx)
        return ctx.makeImage()
    }
}

extension CanvasView {
    var dragPreview: DragPreview? {
        if case let .translating(state) = gesture { return state.preview }
        return nil
    }

    var dragOffset: CGPoint {
        if case let .translating(state) = gesture, state.preview != nil { return state.applied }
        return .zero
    }

    func drawDragPreview(_ ctx: CGContext) {
        let preview = surface.presenting ? surface.displayedDrag : dragPreview
        let offset = surface.presenting ? surface.displayedOffset : dragOffset
        guard let preview, let image = preview.image else { return }
        let box = editor.camera.toScreen(preview.area.offsetBy(dx: offset.x, dy: offset.y))
        ctx.saveGState()
        ctx.translateBy(x: box.minX, y: box.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(origin: .zero, size: box.size))
        ctx.restoreGState()
    }
}
