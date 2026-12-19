import AppKit

/// Bitmaps of frames for the Present window, painted by the same `Renderer` the canvas and
/// exports use. A frame is rendered once per scale and kept as an image; the window then moves
/// layers around instead of redrawing, so hovering and transitions stay cheap.
enum PresentRenderer {
    /// Largest bitmap we will allocate (pixels).
    static let maxPixels = 120_000_000

    private static func context(width: Int, height: Int) -> CGContext? {
        guard width > 0, height > 0, width * height < maxPixels else { return nil }
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    /// Paints `region` (page space) at `scale` pixels per unit, y down.
    private static func bitmap(_ region: CGRect, scale: CGFloat, _ draw: (CGContext) -> Void) -> CGImage? {
        let w = max(1, Int(ceil(region.width * scale))), h = max(1, Int(ceil(region.height * scale)))
        guard let ctx = context(width: w, height: h) else { return nil }
        ctx.interpolationQuality = .high
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: scale, y: -scale)
        ctx.translateBy(x: -region.minX, y: -region.minY)
        draw(ctx)
        return ctx.makeImage()
    }

    // MARK: Frames

    /// The frame as designed. `hiding` lists layers to leave out: a container then loses only its
    /// own paint, so children that are not hidden still show (smart animate renders the part of a
    /// frame that does not move separately from the layers that do).
    static func frameImage(_ doc: DesignDocument, frame: UUID, scale: CGFloat, hiding: Set<UUID> = []) -> CGImage? {
        guard let f = doc.nodes[frame] else { return nil }
        let d = hiding.isEmpty ? doc : stripped(doc, hiding: hiding)
        var renderer = Renderer(document: d, shadowScale: scale)
        renderer.blur.roots = [frame]
        return bitmap(f.aabb, scale: scale) { ctx in
            renderer.draw(frame, in: ctx)
        }
    }

    /// A frame that scrolls: its own paint without the children (the chrome that stays put).
    static func scrollChrome(_ doc: DesignDocument, frame: UUID, scale: CGFloat) -> CGImage? {
        guard let f = doc.nodes[frame] else { return nil }
        var renderer = Renderer(document: doc, shadowScale: scale)
        renderer.hidden = Set(f.childIDs)
        renderer.blur.roots = [frame]
        return bitmap(f.aabb, scale: scale) { renderer.draw(frame, in: $0) }
    }

    /// The part of a scrolling frame that moves: its children, unclipped, over `region`.
    static func scrollContent(_ doc: DesignDocument, frame: UUID, region: CGRect, scale: CGFloat) -> CGImage? {
        guard let f = doc.nodes[frame] else { return nil }
        var renderer = Renderer(document: doc, shadowScale: scale)
        renderer.blur.roots = f.childIDs
        return bitmap(region, scale: scale) { ctx in
            renderer.drawSiblings(f.childIDs, parent: frame, uniform: true, firstOnTop: f.paintsFirstOnTop, in: ctx)
        }
    }

    /// The area a scrolling frame's content covers (frame included), in page space.
    static func contentRegion(_ doc: DesignDocument, frame: UUID) -> CGRect {
        guard let f = doc.nodes[frame] else { return .zero }
        let b = ScrollBounds.of(frame, in: doc)
        var r = f.aabb
        r.origin.x += b.min.x; r.size.width += b.max.x - b.min.x
        r.origin.y += b.min.y; r.size.height += b.max.y - b.min.y
        return r
    }

    // MARK: Single layers (smart animate)

    /// One layer on its own, upright and unrotated, with room around it for strokes and shadows.
    /// Returns the image and the margin added on every side.
    static func nodeImage(_ doc: DesignDocument, node id: UUID, scale: CGFloat) -> (image: CGImage, margin: CGFloat)? {
        guard var n = doc.nodes[id] else { return nil }
        let margin = ceil(n.visualOutset) + 2
        n.rotation = 0
        n.x = margin; n.y = margin
        n.childIDs = []
        n.opacity = 1
        n.isMask = nil
        var renderer = Renderer(document: doc, shadowScale: scale)
        renderer.blur.roots = [id]
        let region = CGRect(x: 0, y: 0, width: n.width + margin * 2, height: n.height + margin * 2)
        guard let image = bitmap(region, scale: scale, { renderer.draw(n, in: $0) }) else { return nil }
        return (image, margin)
    }

    // MARK: Stripping

    /// The document with `hiding` left out: containers lose their own paint (their children stay),
    /// anything else is hidden.
    static func stripped(_ doc: DesignDocument, hiding: Set<UUID>) -> DesignDocument {
        var d = doc
        for id in hiding {
            guard var n = d.nodes[id] else { continue }
            if n.kind == .frame || (n.kind == .group && !n.isBoolean) {
                n.fills = []; n.strokes = []; n.shadows = []
                n.layerBlur = nil; n.backgroundBlur = nil; n.surfaceEffects = nil
            } else {
                n.isVisible = false
            }
            d.nodes[id] = n
        }
        return d
    }

    /// Everything under `frame` (the frame included) except `keep`: what to hide to show only `keep`.
    static func everything(under frame: UUID, in doc: DesignDocument, except keep: Set<UUID>) -> Set<UUID> {
        Set([frame] + doc.descendants(of: frame)).subtracting(keep)
    }
}
