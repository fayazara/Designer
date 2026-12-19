import AppKit
import CoreGraphics

/// AppKit and Quartz share one evictable entry per asset. Charge by decoded
/// dimensions, since a small compressed file can hold a very large bitmap.
enum ImageCache {
    struct Picture {
        let image: CGImage
        let size: CGSize
    }

    private final class Entry {
        let source: NSImage
        var picture: Picture?
        init(_ source: NSImage) { self.source = source }
    }

    private static let cache: NSCache<NSUUID, Entry> = {
        let cache = NSCache<NSUUID, Entry>()
        cache.totalCostLimit = 192 * 1024 * 1024
        cache.countLimit = 256
        return cache
    }()

    static func remove(_ ref: UUID) { cache.removeObject(forKey: ref as NSUUID) }

    private static func entry(_ ref: UUID?, in doc: DesignDocument) -> Entry? {
        guard let ref, let data = doc.assets[ref] else { return nil }
        if let hit = cache.object(forKey: ref as NSUUID) { return hit }
        guard let image = NSImage(data: data) else { return nil }
        let entry = Entry(image)
        let pixels = image.representations.map { max(0, $0.pixelsWide) * max(0, $0.pixelsHigh) }.max() ?? 0
        cache.setObject(entry, forKey: ref as NSUUID, cost: max(data.count, pixels * 4))
        return entry
    }

    static func picture(_ ref: UUID?, in doc: DesignDocument) -> Picture? {
        guard let entry = entry(ref, in: doc) else { return nil }
        if let picture = entry.picture { return picture }
        guard let cg = entry.source.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let picture = Picture(image: cg, size: entry.source.size)
        entry.picture = picture
        return picture
    }

    static func image(_ ref: UUID?, in doc: DesignDocument) -> NSImage? {
        entry(ref, in: doc)?.source
    }
}

/// Paints document nodes into any CGContext whose user space is page space with y pointing down.
/// The same code drives the canvas, raster export, PDF export and clipboard images.
struct Renderer {
    let doc: DesignDocument
    var hidden: Set<UUID> = []
    /// Page-space rect; nodes entirely outside are skipped.
    var cull: CGRect?
    var index: SceneIndex?
    var paths: PreviewPaths?
    /// What blurs need to find the pixels beneath a layer; see `BlurOptions`.
    var blur = BlurOptions()

    func visible(_ ids: [UUID], parent: UUID?) -> [UUID] {
        guard let cull, let index else { return ids }
        return index.candidates(ids, parent: parent, in: cull)
    }

    // Quartz shadows use base-space units. AppKit already applies the display's
    // backing scale, while bitmap exports use one base unit per output pixel.
    var shadowScale: CGFloat

    init(document: DesignDocument, shadowScale: CGFloat) {
        doc = document
        self.shadowScale = shadowScale
    }

    private func applyShadow(_ shadow: Shadow, of node: Node, in ctx: CGContext) {
        // Quartz shadow Y points up even in a flipped AppKit view.
        let delta = node.pageOffset(for: shadow)
        let offset = CGSize(width: delta.width * shadowScale, height: -delta.height * shadowScale)
        ctx.setShadow(offset: offset, blur: shadow.blur * shadowScale, color: shadow.color.cgColor)
    }

    func drawPage(_ pageIndex: Int, in ctx: CGContext) {
        let roots = doc.pages[pageIndex].rootIDs
        var renderer = self
        if renderer.blur.roots == nil { renderer.blur.roots = roots }
        renderer.drawSiblings(roots, parent: nil, uniform: true, in: ctx)
    }

    /// Draws the given layers bottom → top, which may come from different parents.
    func drawNodes(_ ids: [UUID], in ctx: CGContext) {
        var renderer = self
        if renderer.blur.roots == nil { renderer.blur.roots = ids }
        renderer.drawSiblings(ids, parent: nil, uniform: false, in: ctx)
    }

    /// Draws a list of layers, applying any masks in it: each visible mask clips the layers
    /// above it (with the same parent) and is not painted itself. `uniform` means `ids` is
    /// one complete child list of `parent`, so it can be culled through the scene index.
    func drawSiblings(_ ids: [UUID], parent: UUID?, uniform: Bool, firstOnTop: Bool = false, in ctx: CGContext) {
        guard Masks.containsMask(ids, in: doc) else {
            let shown = uniform ? visible(ids, parent: parent) : ids
            for id in firstOnTop ? shown.reversed() : shown { draw(id, in: ctx) }
            return
        }
        let ids = firstOnTop ? ids.reversed() : ids
        // A mask outside the culled area still clips what is inside it, so cull the layers
        // but never the masks.
        let shown: Set<UUID>? = uniform && cull != nil ? Set(visible(ids, parent: parent)) : nil
        func reaches(_ box: CGRect) -> Bool { !box.isNull && (cull.map { box.intersects($0) } ?? true) }
        if uniform {
            ctx.saveGState()
            defer { ctx.restoreGState() }
            for id in ids {
                guard let n = doc.nodes[id] else { continue }
                if n.isActiveMask {
                    let path = Masks.path(for: id, in: doc)
                    // Nothing above an empty or off-screen mask can show.
                    guard reaches(path.boundingBoxOfPath) else { return }
                    ctx.addPath(path)
                    ctx.clip()
                } else if shown?.contains(id) ?? true {
                    draw(id, in: ctx)
                }
            }
            return
        }
        var masks: [(parent: UUID?, path: CGPath)] = []
        for id in ids {
            guard let n = doc.nodes[id] else { continue }
            if n.isActiveMask { masks.append((n.parentID, Masks.path(for: id, in: doc))); continue }
            let applicable = masks.filter { $0.parent == n.parentID }.map(\.path)
            if applicable.isEmpty { draw(id, in: ctx); continue }
            if applicable.contains(where: { $0.boundingBoxOfPath.isNull }) { continue }
            ctx.saveGState()
            for path in applicable { ctx.addPath(path); ctx.clip() }
            draw(id, in: ctx)
            ctx.restoreGState()
        }
    }

    func draw(_ id: UUID, in ctx: CGContext) {
        guard let n = doc.nodes[id], n.isVisible, !hidden.contains(id) else { return }
        // A backdrop render paints everything beneath one layer, then stops at it.
        if let stop = blur.stop {
            if stop.reached { return }
            if stop.id == id { stop.reached = true; return }
        }
        draw(n, in: ctx)
    }

    func draw(_ n: Node, in ctx: CGContext) {
        let id = n.id
        if let cull {
            let isOpenContainer = (n.kind == .group && !n.isBoolean) || (n.kind == .frame && !n.clipsContent)
            if !isOpenContainer {
                let o = n.visualOutset + 1
                if !n.aabb.insetBy(dx: -o, dy: -o).intersects(cull) { return }
            }
        }

        if let b = n.activeBackgroundBlur { drawBackdropBlur(n, b, in: ctx) }
        if let b = n.activeLayerBlur { drawLayerBlurred(n, b, in: ctx); return }
        if let t = n.activeTexture { drawTextured(n, t, in: ctx); return }

        ctx.saveGState()
        defer { ctx.restoreGState() }

        let enabledPaints = n.fills.filter(\.isEnabled).count + n.strokes.filter(\.isEnabled).count
        let hasShadow = n.shadows.contains(where: \.isEnabled)
        let simpleLeaf = !n.kind.isContainer && enabledPaints <= 1 && !hasShadow
        let needsLayer = (n.opacity < 0.999 && !simpleLeaf) || (n.blendMode != .normal && n.kind.isContainer)

        ctx.setAlpha(CGFloat(n.opacity))
        if n.blendMode != .normal { ctx.setBlendMode(n.blendMode.cgBlendMode) }
        let noise = n.activeNoise
        let noiseAlpha: CGFloat = needsLayer ? 1 : CGFloat(n.opacity)
        if needsLayer {
            ctx.beginTransparencyLayer(in: doc.visualBounds(id).insetBy(dx: -2, dy: -2), auxiliaryInfo: nil)
            ctx.setAlpha(1)
            ctx.setBlendMode(.normal)
        }
        defer { if needsLayer { ctx.endTransparencyLayer() } }

        // A boolean is drawn below as one shape; its children only define the outline.
        if n.kind == .group && !n.isBoolean {
            drawSiblings(n.childIDs, parent: n.id, uniform: true, firstOnTop: n.paintsFirstOnTop, in: ctx)
            return
        }

        ctx.saveGState()
        ctx.concatenate(n.transform)
        let path = n.isBoolean ? BooleanGeometry.localPath(for: n, in: doc) : (paths?.path(n) ?? ShapeGeometry.path(for: n))
        let local = n.localRect

        switch n.kind {
        case .text:
            drawText(n, in: ctx)
        case .image:
            drawShadows(n, path: path, inner: false, in: ctx)
            drawImage(n, path: path, in: ctx)
            for f in n.fills where f.isEnabled { fill(f, path: path, rect: local, in: ctx) }
            drawShadows(n, path: path, inner: true, in: ctx)
            for s in n.strokes where s.isEnabled && !drawSideStroke(n, s, in: ctx) { stroke(s, path: path, open: false, in: ctx) }
            if let noise { drawNoise(noise, path: path, alpha: noiseAlpha, in: ctx) }
        case .frame:
            drawShadows(n, path: path, inner: false, in: ctx)
            for f in n.fills where f.isEnabled { fill(f, path: path, rect: local, in: ctx) }
            if let noise { drawNoise(noise, path: path, alpha: noiseAlpha, in: ctx) }
            ctx.restoreGState()
            ctx.saveGState()
            if n.clipsContent {
                ctx.concatenate(n.transform)
                ctx.addPath(path)
                ctx.clip()
                ctx.concatenate(n.transform.inverted())
            }
            drawSiblings(n.childIDs, parent: n.id, uniform: true, firstOnTop: n.paintsFirstOnTop, in: ctx)
            ctx.restoreGState()
            ctx.saveGState()
            ctx.concatenate(n.transform)
            // A backdrop render ends inside the children: what paints over them is above the layer.
            if blur.stop?.reached != true {
                drawShadows(n, path: path, inner: true, in: ctx)
                for s in n.strokes where s.isEnabled && !drawSideStroke(n, s, in: ctx) { stroke(s, path: path, open: false, in: ctx) }
            }
        default:
            let open = n.isPathBased && !(n.path?.closed ?? false)
            let silhouette = open && hasShadow ? strokeOutline(n, path) : path
            drawShadows(n, path: silhouette, inner: false, in: ctx)
            if !open || n.kind == .path {
                for f in n.fills where f.isEnabled { fill(f, path: path, rect: local, in: ctx) }
            }
            if !open { drawShadows(n, path: silhouette, inner: true, in: ctx) }
            for s in n.strokes where s.isEnabled && !drawSideStroke(n, s, in: ctx) { stroke(s, path: path, open: open, in: ctx, pathBased: n.isPathBased) }
            if open { drawShadows(n, path: silhouette, inner: true, in: ctx) }
            if n.isPathBased { drawMarkers(n, in: ctx) }
            if let noise, !open || n.kind == .path { drawNoise(noise, path: path, alpha: noiseAlpha, in: ctx) }
        }
        ctx.restoreGState()
    }

    // MARK: Paint

    private func fill(_ paint: Paint, path: CGPath, rect: CGRect, in ctx: CGContext) {
        switch paint.kind {
        case .solid:
            ctx.addPath(path)
            ctx.setFillColor(paint.color.cgColor)
            ctx.fillPath()
        case .image:
            drawImageFill(paint, path: path, rect: rect, in: ctx)
        case .linear, .radial:
            guard let gradient = Self.gradient(paint.gradientStops) else { return }
            ctx.saveGState()
            ctx.addPath(path)
            ctx.clip()
            if paint.kind == .linear {
                let (a, b) = Self.linearPoints(paint, rect: rect)
                ctx.drawLinearGradient(gradient, start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            } else if let m = GradientMath.matrix(paint.resolvedHandles(size: rect.size), size: rect.size) {
                ctx.translateBy(x: rect.minX, y: rect.minY)
                ctx.concatenate(m)
                ctx.drawRadialGradient(gradient, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 1, options: .drawsAfterEndLocation)
            }
            ctx.restoreGState()
        case .angular, .diamond:
            drawRasterGradient(paint, path: path, rect: rect, in: ctx)
        }
    }

    /// Angular and diamond gradients: a cached bitmap of the layer's rect (see `GradientRaster`).
    private func drawRasterGradient(_ paint: Paint, path: CGPath, rect: CGRect, in ctx: CGContext) {
        guard rect.width > 0, rect.height > 0 else { return }
        let bucket = GradientRaster.bucket(pixels: max(rect.width, rect.height) * Self.scale(of: ctx))
        guard let image = GradientRaster.image(paint, size: rect.size, bucket: bucket) else { return }
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        ctx.interpolationQuality = .high
        Self.draw(image, in: rect, ctx)
        ctx.restoreGState()
    }

    /// Device pixels per user-space unit, so bitmaps are generated at the size they are shown.
    static func scale(of ctx: CGContext) -> CGFloat {
        let t = ctx.ctm
        let s = sqrt(abs(t.a * t.d - t.b * t.c))
        return s.isFinite && s > 0 ? s : 1
    }

    /// A linear gradient's start and end in the layer's local space: its handles, or the axis
    /// implied by `angle`.
    static func linearPoints(_ paint: Paint, rect: CGRect) -> (CGPoint, CGPoint) {
        guard let h = paint.handles else { return gradientPoints(angle: paint.angle, rect: rect) }
        let (s, e, _) = GradientMath.localPoints(h, size: rect.size)
        return (CGPoint(x: rect.minX + s.x, y: rect.minY + s.y), CGPoint(x: rect.minX + e.x, y: rect.minY + e.y))
    }

    private func drawImageFill(_ paint: Paint, path: CGPath, rect: CGRect, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.addPath(path)
        ctx.clip()
        guard let base = ImageCache.picture(paint.imageRef, in: doc), let ref = paint.imageRef else {
            // The asset is missing or unreadable: show a neutral placeholder.
            ctx.setFillColor(CGColor(gray: 0.85, alpha: 1))
            ctx.fill(rect)
            return
        }
        ctx.interpolationQuality = .high
        let turns = paint.rotationDegrees
        let logical = turns == 90 || turns == 270 ? CGSize(width: base.size.height, height: base.size.width) : base.size
        let layout = ImageFillLayout.layout(mode: paint.fillMode, imageSize: logical, in: rect, scale: paint.tileScale)
        // Adjusted or turned pictures come from a cache, sized for what is shown.
        var picture = base
        if paint.needsProcessedImage {
            let shown: CGSize
            switch layout {
            case .single(let r): shown = r.size
            case .tiled(let size, _): shown = size
            }
            let pixels = max(shown.width, shown.height) * Self.scale(of: ctx)
            picture = ImageAdjustCache.picture(ref, adjust: paint.adjustments, rotation: turns, pixels: pixels, in: doc) ?? base
        }
        let faded = paint.imageAlpha < 0.999
        if faded {
            // Composite with the layer's own alpha, then fade the picture inside it.
            ctx.beginTransparencyLayer(in: ctx.boundingBoxOfClipPath.intersection(rect.insetBy(dx: -1, dy: -1)), auxiliaryInfo: nil)
            ctx.setAlpha(CGFloat(paint.imageAlpha))
        }
        defer { if faded { ctx.endTransparencyLayer() } }
        switch layout {
        case .single(let r):
            Self.draw(picture.image, in: r, ctx)
        case let .tiled(size, origin):
            let area = ctx.boundingBoxOfClipPath.intersection(rect)
            for o in ImageFillLayout.tileOrigins(size: size, origin: origin, covering: area) {
                Self.draw(picture.image, in: CGRect(origin: o, size: size), ctx)
            }
        }
    }

    /// Draws a bitmap upright into a rect of the y-down page space.
    private static func draw(_ image: CGImage, in r: CGRect, _ ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: r.minX, y: r.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: r.width, height: r.height))
        ctx.restoreGState()
    }

    static func gradient(_ stops: [GradientStop]) -> CGGradient? {
        let sorted = stops.sorted { $0.position < $1.position }
        return CGGradient(
            colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
            colors: sorted.map(\.color.cgColor) as CFArray,
            locations: sorted.map { CGFloat($0.position) }
        )
    }

    static func gradientPoints(angle: Double, rect: CGRect) -> (CGPoint, CGPoint) {
        let a = radians(angle)
        let u = CGPoint(x: cos(a), y: sin(a))
        let half = abs(rect.width / 2 * u.x) + abs(rect.height / 2 * u.y)
        return (rect.center - u * half, rect.center + u * half)
    }

    private func stroke(_ s: Stroke, path: CGPath, open: Bool, in ctx: CGContext, pathBased: Bool = false) {
        guard s.width > 0 else { return }
        ctx.saveGState()
        ctx.setStrokeColor(s.color.cgColor)
        if s.dash > 0 { ctx.setLineDash(phase: 0, lengths: [CGFloat(s.dash), CGFloat(s.dash)]) }
        ctx.setLineCap(s.resolvedCap(pathBased: pathBased).cg)
        ctx.setLineJoin(s.resolvedJoin(pathBased: pathBased).cg)
        ctx.setMiterLimit(4)
        let w = CGFloat(s.width)
        if open || s.align == .center {
            ctx.setLineWidth(w)
        } else if s.align == .inside {
            ctx.addPath(path)
            ctx.clip()
            ctx.setLineWidth(w * 2)
        } else {
            let box = path.boundingBoxOfPath.insetBy(dx: -w * 2 - 2, dy: -w * 2 - 2)
            ctx.addRect(box)
            ctx.addPath(path)
            ctx.clip(using: .evenOdd)
            ctx.setLineWidth(w * 2)
        }
        ctx.addPath(path)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func strokeOutline(_ n: Node, _ path: CGPath) -> CGPath {
        let s = n.strokes.first { $0.isEnabled }
        let w = CGFloat(s?.width ?? 1)
        return path.copy(strokingWithWidth: max(w, 0.5), lineCap: s?.resolvedCap(pathBased: true).cg ?? .round,
                         lineJoin: s?.resolvedJoin(pathBased: true).cg ?? .round, miterLimit: 4)
    }

    private func drawMarkers(_ n: Node, in ctx: CGContext) {
        guard n.startMarker != .none || n.endMarker != .none,
              let v = n.path, !v.closed, let t = ShapeGeometry.endTangents(v),
              let s = n.strokes.first(where: \.isEnabled) else { return }
        let w = CGFloat(s.width)
        for (marker, end) in [(n.startMarker, t.start), (n.endMarker, t.end)] {
            guard let m = ShapeGeometry.marker(marker, tip: end.0, from: end.1, strokeWidth: w) else { continue }
            ctx.addPath(m.path)
            if m.filled {
                ctx.setFillColor(s.color.cgColor)
                ctx.fillPath()
            } else {
                ctx.setStrokeColor(s.color.cgColor)
                ctx.setLineWidth(w)
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                ctx.strokePath()
            }
        }
    }

    // MARK: Effects

    private func drawShadows(_ n: Node, path: CGPath, inner: Bool, in ctx: CGContext) {
        for s in n.shadows where s.isEnabled && s.isInner == inner {
            let reach = CGFloat(s.blur) * 3 + CGFloat(max(abs(s.x), abs(s.y))) + 4
            let box = path.boundingBoxOfPath.insetBy(dx: -reach, dy: -reach)
            ctx.saveGState()
            applyShadow(s, of: n, in: ctx)
            if s.isInner {
                // Clip to the shape, then fill everything *outside* it so its shadow falls inward.
                ctx.addPath(path)
                ctx.clip()
                ctx.addRect(box)
                ctx.addPath(path)
                ctx.setFillColor(CGColor(gray: 0, alpha: 1))
                ctx.fillPath(using: .evenOdd)
            } else {
                // Clip the shape out so only the shadow lands (Figma's default behaviour) and
                // translucent fills don't darken.
                ctx.addRect(box)
                ctx.addPath(path)
                ctx.clip(using: .evenOdd)
                ctx.addPath(path)
                ctx.setFillColor(CGColor(gray: 0, alpha: 1))
                ctx.fillPath()
            }
            ctx.restoreGState()
        }
    }

    // MARK: Content

    private func drawImage(_ n: Node, path: CGPath, in ctx: CGContext) {
        let rect = n.localRect
        guard let image = ImageCache.image(n.imageRef, in: doc) else {
            ctx.addPath(path)
            ctx.setFillColor(CGColor(gray: 0.85, alpha: 1))
            ctx.fillPath()
            return
        }
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        let size = image.size
        let scale = max(rect.width / max(size.width, 1), rect.height / max(size.height, 1))
        let drawSize = CGSize(width: size.width * scale, height: size.height * scale)
        let drawRect = CGRect(x: rect.midX - drawSize.width / 2, y: rect.midY - drawSize.height / 2, width: drawSize.width, height: drawSize.height)
        withAppKitContext(ctx) {
            image.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
        }
        ctx.restoreGState()
    }

    private func drawText(_ n: Node, in ctx: CGContext) {
        let style = n.textStyle ?? TextStyle()
        let width = TextLayout.layoutWidth(n)
        if let s = n.shadows.first(where: { $0.isEnabled && !$0.isInner }) {
            applyShadow(s, of: n, in: ctx)
        }
        withAppKitContext(ctx) {
            // NSString drawing compresses custom line heights with baseline offsets, and knows
            // nothing of lists, truncation or vertical alignment.
            if n.needsLineLayout {
                let layout = paths?.lineLayout(n) ?? TextLayout.layout(n)
                layout.draw()
                return
            }
            TextLayout.attributed(n).draw(with: CGRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude),
                      options: [.usesLineFragmentOrigin, .usesFontLeading])
        }
    }

    private func withAppKitContext(_ ctx: CGContext, _ body: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        body()
        NSGraphicsContext.restoreGraphicsState()
    }
}
