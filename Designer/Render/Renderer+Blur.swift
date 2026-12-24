import Accelerate
import CoreGraphics
import Foundation

/// Where a backdrop render stops. Painting everything beneath a layer means painting the
/// scene in order until the layer comes up; the flag is shared by every copy of the renderer.
nonisolated final class BackdropStop {
    let id: UUID
    var reached = false
    init(_ id: UUID) { self.id = id }
}

/// What blur effects need from the surrounding render.
nonisolated struct BlurOptions {
    var previewBackdrops: PreviewBackdrops?
    /// What lies under the page: the canvas colour on screen, the chosen background of a JPEG
    /// export, white in a PDF or SVG. Nil is transparent, as in a PNG without a background.
    /// A frosted layer's backdrop is built on it, so the layer replaces what it covers instead
    /// of leaving sharp edges showing through a half-transparent backdrop.
    var base: RGBA?
    /// A fixed resolution, in pixels per page unit, for the bitmaps behind blurs. Vector
    /// output sets it since its context has no pixel density of its own.
    var resolution: CGFloat?
    /// The context is a vector page that cannot copy or erase, only paint over.
    var vector = false
    /// The scene's top-level layers in paint order: where a backdrop render starts. Tile and
    /// export renders draw only part of the scene, so the caller names the whole list.
    var roots: [UUID]?
    var stop: BackdropStop?
}

/// A bitmap that covers a page rect at a known density, with the page → pixel transform set.
nonisolated struct EffectBitmap {
    let ctx: CGContext
    let rect: CGRect
    let scale: CGFloat
    /// Pixels line up with the destination's, so drawing it back needs no resampling.
    let aligned: Bool
}

/// A uniform blur suppresses fine detail. Once its deviation reaches ten pixels,
/// keep its sampling grid fixed in page space across tiles and zoom levels.
/// Cache small panels only, and keep huge surfaces local to the visible tile.
nonisolated final class PreviewBackdrops {
    private var panels: [UUID: EffectBitmap] = [:]
    private var bytes = 0

    func bitmap(for node: Node, blur: Blur, visible: CGRect, density: CGFloat,
                render: (CGRect, CGFloat?) -> EffectBitmap?) -> EffectBitmap? {
        guard !blur.isProgressive, blur.sigma * density >= 10 else { return render(visible, nil) }
        if let cached = panels[node.id] { return cached }
        let scale = 10 / blur.sigma
        let bounds = node.aabb
        let padded = bounds.insetBy(dx: -blur.reach, dy: -blur.reach)
        guard padded.width * padded.height * scale * scale <= 512 * 512 else {
            return render(visible, scale)
        }
        guard let bitmap = render(bounds, scale) else { return nil }
        let cost = bitmap.ctx.bytesPerRow * bitmap.ctx.height
        if bytes + cost <= 8 * 1024 * 1024 {
            panels[node.id] = bitmap
            bytes += cost
        }
        return bitmap
    }
}

nonisolated extension Renderer {
    /// Bitmaps beyond this many pixels are rendered at a lower density. The blurs they carry
    /// are too soft to show the difference.
    private static let maxEffectPixels: CGFloat = 24_000_000

    // MARK: Layer blur

    /// Renders the layer on its own, blurs it, then composites it with the layer's opacity and
    /// blend mode. Blur comes first, as in Figma, so a blurred layer fades and blends as a whole.
    func drawLayerBlurred(_ n: Node, _ b: Blur, in ctx: CGContext) {
        var region = doc.visualBounds(n.id)
        // A tile needs only the layer's reach beyond itself, not the whole of a huge frame.
        if let cull { region = region.intersection(cull.insetBy(dx: -b.reach, dy: -b.reach)) }
        guard !region.isNull, region.width > 0, region.height > 0,
              let bitmap = effectBitmap(covering: region, in: ctx, scale: reducedScale(for: b, of: n, in: ctx)) else { return }

        var plain = n
        plain.layerBlur = nil
        plain.backgroundBlur = nil
        plain.opacity = 1
        plain.blendMode = .normal
        var layer = self
        layer.shadowScale = bitmap.scale
        layer.cull = bitmap.rect
        layer.draw(plain, in: bitmap.ctx)
        Self.blur(bitmap, b, for: n)

        guard let image = bitmap.ctx.makeImage() else { return }
        ctx.saveGState()
        ctx.setAlpha(CGFloat(n.opacity))
        if n.blendMode != .normal { ctx.setBlendMode(n.blendMode.cgBlendMode) }
        Self.draw(image, in: bitmap, to: ctx)
        ctx.restoreGState()
    }

    // MARK: Content shadows

    /// Groups and unfilled layers have no outline to cast a shadow: what they paint casts it,
    /// whatever its shape. Spread needs an outline to grow, so it doesn't apply. Draws in page space.
    func drawContentShadows(_ n: Node, inner: Bool, in ctx: CGContext) {
        // The layer as it paints by itself: a frame's strokes and clipping shape the shadow too.
        var plain = n
        plain.shadows = []
        plain.layerBlur = nil
        plain.backgroundBlur = nil
        plain.surfaceEffects = nil
        plain.opacity = 1
        plain.blendMode = .normal
        // Nothing painted, nothing cast.
        guard n.kind.isContainer && !n.isBoolean || n.hasVisibleStroke else { return }
        for s in n.shadows where s.isEnabled && s.isInner == inner && s.color.a > 0 {
            let soft = Blur(radius: s.blur), offset = n.pageOffset(for: s)
            let isGroup = n.kind == .group && !n.isBoolean
            var region = isGroup ? .null : n.aabb.insetBy(dx: -plain.visualOutset, dy: -plain.visualOutset)
            if isGroup || (n.kind == .frame && !n.clipsContent) { region = n.childIDs.reduce(region) { $0.union(doc.visualBounds($1)) } }
            if let cull {
                let reach = n.reach(of: s) + 1
                region = region.intersection(cull.insetBy(dx: -reach, dy: -reach))
            }
            // Room for the blur to fade out in.
            region = region.insetBy(dx: -soft.reach, dy: -soft.reach)
            let scale = inner ? nil : reducedScale(for: soft, of: n, in: ctx)
            guard !region.isNull, let bitmap = effectBitmap(covering: region, in: ctx, scale: scale) else { continue }
            var content = self
            content.shadowScale = bitmap.scale
            content.cull = bitmap.rect
            // Only the coverage matters: no backdrops, and all of the group even when the
            // surrounding render stops inside it.
            content.blur.stop = nil
            content.blur.roots = nil
            content.coverageOnly = true
            content.draw(plain, in: bitmap.ctx)
            let shape = inner ? bitmap.ctx.makeImage() : nil
            Self.tint(bitmap, inner ? CGColor(gray: 0, alpha: 1) : s.color.cgColor)
            Self.gaussianBlur(bitmap.ctx, sigma: soft.sigma * bitmap.scale)
            guard var image = bitmap.ctx.makeImage() else { continue }
            var delta = offset
            if inner {
                // What the moved, blurred content leaves uncovered inside the content itself.
                guard let shape, let cut = effectBitmap(covering: region, in: ctx) else { continue }
                Self.draw(shape, in: bitmap, to: cut.ctx)
                cut.ctx.saveGState()
                cut.ctx.setBlendMode(.destinationOut)
                cut.ctx.translateBy(x: offset.width, y: offset.height)
                Self.draw(image, in: bitmap, to: cut.ctx)
                cut.ctx.restoreGState()
                Self.tint(cut, s.color.cgColor)
                guard let result = cut.ctx.makeImage() else { continue }
                image = result
                delta = .zero
            }
            ctx.saveGState()
            if let mode = s.blendMode { ctx.setBlendMode(mode.cgBlendMode) }
            ctx.translateBy(x: delta.width, y: delta.height)
            Self.draw(image, in: bitmap, to: ctx)
            ctx.restoreGState()
        }
    }

    /// Replaces the colour of what a bitmap holds, keeping its coverage.
    private static func tint(_ bitmap: EffectBitmap, _ color: CGColor) {
        bitmap.ctx.saveGState()
        bitmap.ctx.setBlendMode(.sourceIn)
        bitmap.ctx.setFillColor(color)
        bitmap.ctx.fill(bitmap.rect)
        bitmap.ctx.restoreGState()
    }

    // MARK: Background blur

    /// Replaces what lies behind the layer, inside its shape, with a blurred copy of it.
    func drawBackdropBlur(_ n: Node, _ b: Blur, in ctx: CGContext) {
        var visible = n.aabb
        if let cull { visible = visible.intersection(cull) }
        guard blur.roots != nil, !visible.isNull, visible.width > 0, visible.height > 0 else { return }
        let backdrop: EffectBitmap?
        if let cache = blur.previewBackdrops {
            backdrop = cache.bitmap(for: n, blur: b, visible: visible, density: shadowScale) { rect, scale in
                blurredBackdrop(of: n, b, visible: rect, in: ctx, scale: scale)
            }
        } else {
            backdrop = blurredBackdrop(of: n, b, visible: visible, in: ctx)
        }
        guard let bitmap = backdrop, let image = bitmap.ctx.makeImage() else { return }

        ctx.saveGState()
        var t = n.transform
        let local = n.isBoolean ? BooleanGeometry.localPath(for: n, in: doc) : ShapeGeometry.path(for: n)
        if let shape = local.copy(using: &t) {
            ctx.addPath(shape)
            ctx.clip()
        }
        let opacity = CGFloat(n.opacity)
        if blur.vector || (blur.base?.a ?? 0) >= 1 {
            // The backdrop is opaque, so painting it over the page replaces what is there.
            ctx.setAlpha(opacity)
        } else if opacity >= 0.999 {
            ctx.setBlendMode(.copy)
        } else {
            // Keep (1 - opacity) of what is there, then add opacity × the backdrop.
            ctx.setBlendMode(.destinationOut)
            ctx.setFillColor(CGColor(gray: 0, alpha: opacity))
            ctx.fill(bitmap.rect)
            ctx.setBlendMode(.normal)
            ctx.setAlpha(opacity)
        }
        Self.draw(image, in: bitmap, to: ctx)
        ctx.restoreGState()
    }

    /// The scene beneath `n` over the blur's reach, blurred. Render it in `ctx`'s pixel grid, or
    /// pass `scale` for a fixed density when there is no destination context.
    func blurredBackdrop(of n: Node, _ b: Blur, visible: CGRect, in ctx: CGContext?, scale: CGFloat? = nil) -> EffectBitmap? {
        guard let roots = blur.roots else { return nil }
        let region = visible.insetBy(dx: -b.reach, dy: -b.reach)
        guard let bitmap = effectBitmap(covering: region, in: ctx, scale: scale ?? reducedScale(for: b, of: n, in: ctx)) else { return nil }
        if let base = blur.base {
            bitmap.ctx.setFillColor(base.cgColor)
            bitmap.ctx.fill(bitmap.rect)
        }
        var below = self
        below.shadowScale = bitmap.scale
        below.cull = bitmap.rect
        below.blur.stop = BackdropStop(n.id)
        below.drawSiblings(roots, parent: nil, uniform: false, in: bitmap.ctx)
        Self.blur(bitmap, b, for: n)
        return bitmap
    }

    /// A wide blur keeps no fine detail, so it is drawn and blurred where its deviation is about
    /// sixteen pixels, then scaled up: the same picture for a fraction of the work. A 200-point
    /// blur on a Retina canvas otherwise filters a full-resolution bitmap hundreds of pixels wide
    /// on every tile it touches. The layer itself stays at least 32 pixels across, so a small
    /// shape under a huge blur keeps its weight. Nil keeps the destination's own resolution.
    func reducedScale(for b: Blur, of n: Node, in ctx: CGContext?) -> CGFloat? {
        guard blur.resolution == nil, let ctx else { return nil }
        let density = Self.scale(of: ctx)
        let sigma = CGFloat(min(b.radius, b.ramp?.endRadius ?? b.radius)) / 2
        let scale = max(16 / max(sigma, 0.001), 32 / max(min(n.width, n.height), 1))
        return scale < density * 0.75 ? scale : nil
    }

    // MARK: Bitmaps

    /// A transparent bitmap covering `region`, grown outward to whole pixels. It matches the
    /// destination's pixel grid when it can, so a blurred layer lands on the pixels it would
    /// have drawn on and the canvas agrees with an export at the same scale.
    func effectBitmap(covering region: CGRect, in ctx: CGContext?, scale fixed: CGFloat? = nil) -> EffectBitmap? {
        guard region.width.isFinite, region.height.isFinite, region.width > 0, region.height > 0 else { return nil }
        var scale = fixed ?? 1
        var device: CGAffineTransform?
        if fixed == nil, let ctx {
            let m = ctx.userSpaceToDeviceSpaceTransform
            let density = sqrt(abs(m.a * m.d - m.b * m.c))
            scale = max(density, blur.resolution ?? 0)
            if scale == density, m.b == 0, m.c == 0, density > 0 { device = m }
        }
        guard scale > 0 else { return nil }
        var rect = region
        var width = 0, height = 0
        func fit() -> Bool {
            if let m = device {
                // Snap in device space, where pixel edges are whole numbers.
                let d = region.applying(m)
                let snapped = CGRect(x: floor(d.minX), y: floor(d.minY),
                                     width: ceil(d.maxX) - floor(d.minX), height: ceil(d.maxY) - floor(d.minY))
                rect = snapped.applying(m.inverted())
                width = Int(snapped.width.rounded())
                height = Int(snapped.height.rounded())
            } else {
                let x0 = floor(region.minX * scale) / scale, y0 = floor(region.minY * scale) / scale
                let x1 = ceil(region.maxX * scale) / scale, y1 = ceil(region.maxY * scale) / scale
                rect = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
                width = Int(((x1 - x0) * scale).rounded())
                height = Int(((y1 - y0) * scale).rounded())
            }
            return width > 0 && height > 0
        }
        guard fit() else { return nil }
        var aligned = device != nil
        let pixels = CGFloat(width) * CGFloat(height)
        if pixels > Self.maxEffectPixels {
            scale *= sqrt(Self.maxEffectPixels / pixels)
            device = nil
            aligned = false
            guard fit() else { return nil }
        }
        guard let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        bitmap.translateBy(x: 0, y: CGFloat(height))
        bitmap.scaleBy(x: CGFloat(width) / rect.width, y: -CGFloat(height) / rect.height)
        bitmap.translateBy(x: -rect.minX, y: -rect.minY)
        bitmap.interpolationQuality = .high
        return EffectBitmap(ctx: bitmap, rect: rect, scale: CGFloat(width) / rect.width, aligned: aligned)
    }

    /// Draws a bitmap made by `effectBitmap` into page space. The page's y axis points down,
    /// so the image is flipped to stand upright.
    static func draw(_ image: CGImage, in bitmap: EffectBitmap, to ctx: CGContext) {
        ctx.saveGState()
        ctx.interpolationQuality = bitmap.aligned ? .none : .high
        ctx.translateBy(x: bitmap.rect.minX, y: bitmap.rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(origin: .zero, size: bitmap.rect.size))
        ctx.restoreGState()
    }

    // MARK: Gaussian blur

    /// Box widths whose repeated passes approximate a Gaussian of the given deviation, in pixels
    /// (three boxes land within about 3% of the true curve). Every width is odd.
    static func boxWidths(sigma: CGFloat, passes: Int = 3) -> [Int] {
        let n = CGFloat(passes)
        let ideal = sqrt(12 * sigma * sigma / n + 1)
        var lower = Int(floor(ideal))
        if lower % 2 == 0 { lower -= 1 }
        lower = max(lower, 1)
        let l = CGFloat(lower)
        let wide = Int(((12 * sigma * sigma - n * l * l - 4 * n * l - 3 * n) / (-4 * l - 4)).rounded())
        return (0..<passes).map { $0 < wide ? lower : lower + 2 }
    }

    /// Blurs a bitmap in place. Premultiplied channels blur independently, so alpha spreads
    /// without darkening the colour at the edges.
    static func gaussianBlur(_ ctx: CGContext, sigma: CGFloat) {
        guard sigma >= 0.3, let data = ctx.data else { return }
        let width = ctx.width, height = ctx.height, rowBytes = ctx.bytesPerRow
        guard let scratch = malloc(height * rowBytes) else { return }
        defer { free(scratch) }
        var a = vImage_Buffer(data: data, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: rowBytes)
        var b = vImage_Buffer(data: scratch, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: rowBytes)
        let clear: [UInt8] = [0, 0, 0, 0]
        // Tiles are already drawn in parallel; more threads per blur only compete with them.
        // Only a big export gains from that: a tile's bitmap is one of several.
        let tiles = width * height > 4_000_000 ? kvImageNoFlags : kvImageDoNotTile
        let flags = vImage_Flags(kvImageBackgroundColorFill | tiles)
        for w in boxWidths(sigma: sigma) where w > 1 {
            // A box wider than the bitmap sees only empty edges beyond it.
            let size = UInt32(w)
            vImageBoxConvolve_ARGB8888(&a, &b, nil, 0, 0, 1, size, clear, flags)
            vImageBoxConvolve_ARGB8888(&b, &a, nil, 0, 0, size, 1, clear, flags)
        }
    }
}
