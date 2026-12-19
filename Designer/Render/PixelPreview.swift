import AppKit
import CoreGraphics

/// Where and how large the pixel preview bitmap is. A pure value, so the maths is testable.
///
/// The bitmap covers the visible page rect plus a margin (so small pans reuse it), snapped
/// outward to whole bitmap pixels so its pixel boundaries line up with the page's pixel grid.
nonisolated struct PixelPreviewPlan: Equatable, Sendable {
    /// Page-space rect the bitmap covers; its edges are multiples of `1 / scale`.
    var region: CGRect
    /// Bitmap pixels per page point. Below the requested scale only when the region was too big.
    var scale: CGFloat
    var width: Int
    var height: Int

    static let marginFraction: CGFloat = 0.25
    static let maxPixels = 16_000_000

    static func make(visible: CGRect, scale target: CGFloat, margin: CGFloat = marginFraction,
                     maxPixels: Int = maxPixels) -> PixelPreviewPlan? {
        guard !visible.isNull, !visible.isInfinite, visible.width > 0, visible.height > 0, target > 0 else { return nil }
        func plan(_ margin: CGFloat, _ s: CGFloat) -> PixelPreviewPlan {
            let r = visible.insetBy(dx: -visible.width * margin, dy: -visible.height * margin)
            let x0 = floor(r.minX * s), y0 = floor(r.minY * s)
            let x1 = ceil(r.maxX * s), y1 = ceil(r.maxY * s)
            return PixelPreviewPlan(region: CGRect(x: x0 / s, y: y0 / s, width: (x1 - x0) / s, height: (y1 - y0) / s),
                                    scale: s, width: Int(x1 - x0), height: Int(y1 - y0))
        }
        var result = plan(margin, target)
        if result.width * result.height > maxPixels { result = plan(0, target) }
        if result.width * result.height > maxPixels {
            // Very large region: render fewer pixels per point rather than fail.
            let s = target * (CGFloat(maxPixels) / CGFloat(result.width * result.height)).squareRoot() * 0.98
            result = plan(0, s)
        }
        return result.width > 0 && result.height > 0 ? result : nil
    }

    /// The bitmap can serve `visible` without re-rendering.
    func covers(_ visible: CGRect) -> Bool { region.contains(visible) }

    /// Whether a bitmap pixel spans more than a screen pixel, so it should be drawn without smoothing.
    func isMagnified(zoom: CGFloat, backing: CGFloat) -> Bool { zoom * backing > scale + 0.0001 }
}

/// Renders the visible region at 1× or 2× into a bitmap and keeps it until the content, page,
/// background or requested scale changes, or the view scrolls outside it.
final class PixelPreviewCache {
    struct Key: Equatable {
        var contentVersion: Int
        var page: UUID
        var background: RGBA
        var scale: CGFloat
        var hidden: UUID?
    }

    private(set) var plan: PixelPreviewPlan?
    private(set) var image: CGImage?
    private var key: Key?
    /// Renders so far, so tests and statistics can see cache hits.
    private(set) var renders = 0

    /// True when the cached bitmap is still right for these inputs.
    func isValid(_ key: Key, visible: CGRect) -> Bool {
        self.key == key && image != nil && plan?.covers(visible) == true
    }

    func invalidate() { image = nil; plan = nil; key = nil }

    /// Draws the pixel-previewed page into `ctx` (screen space, y down) for the given camera.
    func draw(document: DesignDocument, page: Int, camera: Camera, viewport: CGSize, backing: CGFloat,
              key: Key, background: RGBA, scale: CGFloat, hidden: Set<UUID>,
              index: SceneIndex, paths: PreviewPaths, in ctx: CGContext) {
        let visible = CGRect(origin: camera.origin, size: CGSize(width: viewport.width / camera.zoom, height: viewport.height / camera.zoom))
        if !isValid(key, visible: visible) { render(document, page, visible, key, background, scale, hidden, index, paths) }
        guard let image, let plan else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.interpolationQuality = plan.isMagnified(zoom: camera.zoom, backing: backing) ? .none : .high
        // Bitmap pixel (0,0) is the region's top left; ctx.draw is y-up inside its rect.
        let rect = camera.toScreen(plan.region)
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height))
    }

    private func render(_ doc: DesignDocument, _ page: Int, _ visible: CGRect, _ key: Key, _ background: RGBA,
                        _ scale: CGFloat, _ hidden: Set<UUID>, _ index: SceneIndex, _ paths: PreviewPaths) {
        image = nil; plan = nil; self.key = nil
        guard let plan = PixelPreviewPlan.make(visible: visible, scale: scale),
              let ctx = CGContext(data: nil, width: plan.width, height: plan.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return }
        ctx.setFillColor(background.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: plan.width, height: plan.height))
        ctx.interpolationQuality = .high
        // Page space (y down) → bitmap pixels.
        ctx.translateBy(x: 0, y: CGFloat(plan.height))
        ctx.scaleBy(x: plan.scale, y: -plan.scale)
        ctx.translateBy(x: -plan.region.minX, y: -plan.region.minY)
        var renderer = Renderer(document: doc, shadowScale: plan.scale)
        renderer.index = index
        renderer.paths = paths
        renderer.cull = plan.region
        renderer.blur.base = background
        renderer.hidden = hidden
        renderer.drawPage(page, in: ctx)
        guard let image = ctx.makeImage() else { return }
        self.image = image
        self.plan = plan
        self.key = key
        renders += 1
    }
}
