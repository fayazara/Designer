import CoreGraphics
import Foundation
import QuartzCore

/// Pictures of the layers an edit leaves alone, kept from one refresh to the next.
///
/// Moving one layer means drawing every tile it touches again, along with whatever else is on
/// them: a soft glow over a card with grain and stacked shadows is cheap, the card is not. So
/// while the same layers keep changing, each tile holds on to what lies between them, and only
/// the changing layers and the containers around them are drawn afresh.
nonisolated final class StaticLayers: @unchecked Sendable {
    struct Key: Hashable {
        let ids: [UUID]
        let area: CGRect
        let density: CGFloat
        /// Only coverage matters, so colours may be off.
        var coverage = false
        /// One shadow of a layer, by position, rather than the layers themselves.
        var shadow: Int?
    }
    enum Entry {
        case picture(CGImage, EffectBitmap)
        /// As quick to draw as to copy, or there was no room for a picture.
        case direct
        case empty
    }

    /// Seconds of drawing that a picture has to save.
    static let worthKeeping = 0.0004

    /// The layers being edited and every container around them.
    private let changing: Set<UUID>
    private let hidden: Set<UUID>
    private let assets: Int
    private let budget: Int
    private let lock = NSLock()
    // Accessed only with `lock` held.
    private var entries: [Key: Entry] = [:]
    private var separable: [UUID: Bool] = [:]
    private var bytes = 0

    init(changed: [UUID], hidden: Set<UUID>, in doc: DesignDocument, budget: Int = 256 * 1024 * 1024) {
        changing = Set(changed).union(changed.flatMap { doc.ancestors(of: $0) })
        self.hidden = hidden
        assets = doc.assets.count
        self.budget = budget
    }

    /// Whether the pictures still hold after `changed` were edited.
    func covers(_ changed: [UUID], hidden: Set<UUID>, in doc: DesignDocument) -> Bool {
        hidden == self.hidden && doc.assets.count == assets && changed.allSatisfy(changing.contains)
    }

    var pictures: Int {
        lock.withLock { entries.values.reduce(0) { if case .picture = $1 { $0 + 1 } else { $0 } } }
    }

    subscript(key: Key) -> Entry? { lock.withLock { entries[key] } }

    func store(_ entry: Entry, for key: Key) {
        lock.withLock {
            var entry = entry
            if case .picture(let image, _) = entry {
                let cost = image.bytesPerRow * image.height
                if bytes + cost <= budget { bytes += cost } else { entry = .direct }
            }
            entries[key] = entry
        }
    }

    func isChanging(_ id: UUID) -> Bool { changing.contains(id) }

    /// Whether a layer can be drawn on its own and laid over the rest afterwards: it isn't
    /// changing, and nothing in it depends on the pixels beneath. For `coverage` alone that
    /// never matters: blending changes colours, not how opaque the result is.
    func holds(_ id: UUID, in doc: DesignDocument, coverage: Bool = false) -> Bool {
        if changing.contains(id) { return false }
        if coverage { return true }
        if let known = lock.withLock({ separable[id] }) { return known }
        let result = !Self.usesBackdrop(id, in: doc, isolated: false)
        lock.withLock { separable[id] = result }
        return result
    }

    /// Whether a layer frosts, or blends with, what is under it. Inside an `isolated` container
    /// blending stays among its own content, but a background blur still looks through.
    static func usesBackdrop(_ id: UUID, in doc: DesignDocument, isolated: Bool) -> Bool {
        guard let n = doc.nodes[id], n.isVisible else { return false }
        if n.activeBackgroundBlur != nil { return true }
        func blends(_ mode: BlendMode?) -> Bool { (mode ?? .normal) != .normal }
        if !isolated, blends(n.blendMode) { return true }
        // These draw the layer by itself first.
        let inside = isolated || n.activeLayerBlur != nil || n.activeTexture != nil || (n.kind.isContainer && n.opacity < 0.999)
        if !inside, n.fills.contains(where: { $0.isEnabled && blends($0.blendMode) })
            || n.strokes.contains(where: { $0.isEnabled && blends($0.paint?.blendMode) })
            || n.shadows.contains(where: { $0.isEnabled && blends($0.blendMode) }) { return true }
        guard !n.isBoolean else { return false }
        // A soft mask composites everything above it as one.
        var masked = false
        for child in n.paintsFirstOnTop ? n.childIDs.reversed() : n.childIDs {
            if usesBackdrop(child, in: doc, isolated: inside || masked) { return true }
            if let c = doc.nodes[child], c.isActiveMask, let type = c.maskType, type != .outline { masked = true }
        }
        return false
    }
}

nonisolated extension Renderer {
    /// Draws siblings bottom → top, taking those that aren't being edited from pictures.
    func drawInOrder(_ ids: [UUID], in ctx: CGContext) {
        guard let statics, let cull, !blur.vector else {
            for id in ids { draw(id, in: ctx) }
            return
        }
        var run: [UUID] = []
        func flush() {
            if !run.isEmpty { drawStatic(run, statics, cull, in: ctx) }
            run = []
        }
        for id in ids {
            if statics.holds(id, in: doc, coverage: coverageOnly) { run.append(id); continue }
            flush()
            draw(id, in: ctx)
        }
        flush()
    }

    private func drawStatic(_ ids: [UUID], _ statics: StaticLayers, _ cull: CGRect, in ctx: CGContext) {
        if blur.stop?.reached == true { return }
        var plain = self
        plain.statics = nil
        let key = StaticLayers.Key(ids: ids, area: cull, density: Self.scale(of: ctx), coverage: coverageOnly)
        switch statics[key] {
        case .empty: return
        case .direct: for id in ids { plain.draw(id, in: ctx) }
        case let .picture(image, bitmap): paste(image, bitmap, in: ctx)
        case nil:
            let region = ids.reduce(CGRect.null) { $0.union(doc.visualBounds($1)) }.insetBy(dx: -2, dy: -2).intersection(cull)
            guard !region.isNull, region.width > 0, region.height > 0 else { statics.store(.empty, for: key); return }
            // Only pictures in the destination's own pixel grid look the same as drawing in place.
            guard let bitmap = effectBitmap(covering: region, in: ctx), bitmap.aligned else {
                statics.store(.direct, for: key)
                for id in ids { plain.draw(id, in: ctx) }
                return
            }
            let start = CACurrentMediaTime()
            plain.cull = cull.intersection(bitmap.rect)
            for id in ids { plain.draw(id, in: bitmap.ctx) }
            let slow = CACurrentMediaTime() - start > StaticLayers.worthKeeping
            guard let image = bitmap.ctx.makeImage() else { return }
            statics.store(slow ? .picture(image, bitmap) : .direct, for: key)
            paste(image, bitmap, in: ctx)
        }
    }

    /// A layer that blends with what is under it is drawn in place, but its shadows, the slow part,
    /// can still come from pictures that are blended in. False if there is none to use.
    func drawStaticShadow(_ i: Int, _ s: Shadow, of n: Node, path: CGPath, in ctx: CGContext) -> Bool {
        guard let statics, let cull, !blur.vector, !statics.isChanging(n.id), ctx.width > 0, ctx.height > 0 else { return false }
        let key = StaticLayers.Key(ids: [n.id], area: cull, density: Self.scale(of: ctx), coverage: coverageOnly, shadow: i)
        let whole = CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height)
        let picture: CGImage
        switch statics[key] {
        case .empty: return true
        case .direct: return false
        case .picture(let image, _): picture = image
        case nil:
            // The same pixels as the destination, whatever the layer's rotation.
            guard let bitmap = effectBitmap(covering: whole, in: nil, scale: 1) else { return false }
            let own = bitmap.ctx
            own.concatenate(own.ctm.inverted())
            own.concatenate(ctx.ctm)
            var plain = s
            plain.blendMode = nil
            let start = CACurrentMediaTime()
            drawShadow(plain, of: n, path: path, in: own)
            let slow = CACurrentMediaTime() - start > StaticLayers.worthKeeping
            guard let image = own.makeImage() else { return false }
            statics.store(slow ? .picture(image, bitmap) : .direct, for: key)
            picture = image
        }
        ctx.saveGState()
        if let mode = s.blendMode { ctx.setBlendMode(mode.cgBlendMode) }
        ctx.concatenate(ctx.ctm.inverted())
        ctx.interpolationQuality = .none
        ctx.draw(picture, in: whole)
        ctx.restoreGState()
        return true
    }

    private func paste(_ image: CGImage, _ bitmap: EffectBitmap, in ctx: CGContext) {
        ctx.saveGState()
        ctx.setAlpha(1)
        ctx.setBlendMode(.normal)
        Self.draw(image, in: bitmap, to: ctx)
        ctx.restoreGState()
    }
}
