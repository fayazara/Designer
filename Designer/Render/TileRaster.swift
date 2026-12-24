import AppKit
import Metal

/// Everything one tile needs to be drawn by Quartz away from the main thread: an immutable
/// scene, never the editor's own caches. The texture belongs to the worker until it is done.
nonisolated struct TileRaster: Sendable {
    let document: DesignDocument
    let page: Int
    let index: SceneIndex.Snapshot
    let hidden: Set<UUID>
    let background: RGBA
    let key: PreviewTile
    let statics: StaticLayers?

    @MainActor init(_ frame: PreviewFrame, _ key: PreviewTile, statics: StaticLayers? = nil) {
        document = frame.document
        page = frame.page
        index = frame.index.snapshot
        hidden = frame.leftOut
        background = frame.background
        self.key = key
        self.statics = statics
    }

    func draw(into texture: MTLTexture, paths: PreviewPaths, backdrops: PreviewBackdrops) -> Bool {
        let size = PreviewTile.pixels
        guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return false }
        ctx.setFillColor(background.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
        ctx.translateBy(x: 0, y: CGFloat(size))
        ctx.scaleBy(x: key.scale, y: -key.scale)
        ctx.translateBy(x: -key.padded.minX, y: -key.padded.minY)
        var renderer = Renderer(document: document, shadowScale: key.scale)
        renderer.snapshot = index
        renderer.paths = paths
        renderer.cull = key.padded
        renderer.blur = BlurOptions(previewBackdrops: backdrops, base: background, roots: document.pages[page].rootIDs)
        renderer.hidden = hidden
        renderer.statics = statics
        // Whole page, so a mask outside this tile still clips what is inside it.
        renderer.drawPage(page, in: ctx)
        guard let data = ctx.data else { return false }
        texture.replace(region: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0, withBytes: data, bytesPerRow: ctx.bytesPerRow)
        return true
    }
}
