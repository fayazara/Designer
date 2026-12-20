import CoreGraphics
import Foundation

// Noise, texture and progressive blur.
//
// Noise and the texture's displacement map come from small cached tiles (`NoiseTexture`,
// `DisplacementMap`): a tile is generated once per seed / kind / colour and then only tiled,
// never recomputed per frame or per draw.

// MARK: - Noise tile

/// A 128 × 128 tile of grain, one pixel per grain. Generated from a seeded SplitMix64, so the
/// same effect always gives the same pixels, and cached by what shapes them (kind, density,
/// colours, seed): opacity and size are applied when the tile is drawn.
nonisolated enum NoiseTexture {
    static let side = 128

    struct Key: Hashable {
        var kind: NoiseEffect.Kind
        var density: Int
        var color: RGBA
        var second: RGBA
        var seed: Int
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [Key: CGImage] = [:]
    nonisolated(unsafe) private static var generated = 0
    private static let capacity = 32

    /// How many tiles have been generated since launch (the cache absorbs repeats).
    static var generatedCount: Int { lock.withLock { generated } }

    static func key(for e: NoiseEffect) -> Key {
        Key(kind: e.kind, density: Int((min(max(e.density, 0), 1) * 1000).rounded()),
            color: e.color, second: e.kind == .duo ? e.secondColor : RGBA(0, 0, 0, 0), seed: e.seed)
    }

    static func tile(for e: NoiseEffect) -> CGImage? {
        let k = key(for: e)
        if let hit = lock.withLock({ cache[k] }) { return hit }
        var bytes = pixels(for: k)
        let image: CGImage? = bytes.withUnsafeMutableBytes { raw in
            CGContext(data: raw.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        }
        guard let image else { return nil }
        lock.withLock {
            generated += 1
            if cache.count >= capacity { cache.removeAll() }
            cache[k] = image
        }
        return image
    }

    /// Premultiplied RGBA bytes of the tile. Pure: depends only on the key.
    static func pixels(for k: Key) -> [UInt8] {
        var rng = SplitMix64(seed: UInt64(bitPattern: Int64(k.seed)) &* 0x9E37_79B9_7F4A_7C15 &+ 0x1234_5678)
        let density = Double(k.density) / 1000
        var out = [UInt8](repeating: 0, count: side * side * 4)
        func put(_ i: Int, _ c: RGBA, _ strength: Double) {
            let a = min(max(c.a * strength, 0), 1)
            out[i] = UInt8((min(max(c.r, 0), 1) * a * 255).rounded())
            out[i + 1] = UInt8((min(max(c.g, 0), 1) * a * 255).rounded())
            out[i + 2] = UInt8((min(max(c.b, 0), 1) * a * 255).rounded())
            out[i + 3] = UInt8((a * 255).rounded())
        }
        for cell in 0..<(side * side) {
            // Draw every random number for every cell, so a higher density only adds grains.
            let pick = rng.unit(), strength = 0.35 + 0.65 * rng.unit(), choice = rng.unit()
            let r = rng.unit(), g = rng.unit(), b = rng.unit()
            guard pick < density else { continue }
            switch k.kind {
            case .mono: put(cell * 4, k.color, strength)
            case .duo: put(cell * 4, choice < 0.5 ? k.color : k.second, strength)
            case .multicolor: put(cell * 4, RGBA(r, g, b, 1), strength)
            }
        }
        return out
    }
}

/// A seeded displacement field for the texture effect: a signed (dx, dy) pair in -1…1 per grain.
nonisolated enum DisplacementMap {
    static let side = 128
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [Int: [Int8]] = [:]
    nonisolated(unsafe) private static var generated = 0
    static var generatedCount: Int { lock.withLock { generated } }

    static func field(seed: Int) -> [Int8] {
        if let hit = lock.withLock({ cache[seed] }) { return hit }
        var rng = SplitMix64(seed: UInt64(bitPattern: Int64(seed)) &* 0xD1B5_4A32_D192_ED03 &+ 77)
        var out = [Int8](repeating: 0, count: side * side * 2)
        for i in out.indices { out[i] = Int8(clamping: Int((rng.unit() * 2 - 1) * 127)) }
        lock.withLock {
            generated += 1
            if cache.count >= 16 { cache.removeAll() }
            cache[seed] = out
        }
        return out
    }
}

nonisolated struct SplitMix64 {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    /// A value in 0..<1.
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}

// MARK: - Noise drawing

nonisolated extension Renderer {
    /// Paints noise inside `path`. `ctx` is in the layer's own space, so the grain moves with
    /// the layer. `alpha` is the layer's own opacity where it is not applied by a group.
    func drawNoise(_ e: NoiseEffect, path: CGPath, alpha: CGFloat, in ctx: CGContext) {
        guard let tile = NoiseTexture.tile(for: e) else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.addPath(path)
        ctx.clip()
        ctx.setAlpha(alpha * CGFloat(min(max(e.opacity, 0), 1)))
        let m = ctx.userSpaceToDeviceSpaceTransform
        let density = sqrt(abs(m.a * m.d - m.b * m.c))
        // Grains smaller than a pixel are filtered; larger ones stay crisp when zoomed in.
        ctx.interpolationQuality = CGFloat(e.size) * density >= 1 ? .none : .high
        let edge = CGFloat(NoiseTexture.side) * CGFloat(e.size)
        let area = ctx.boundingBoxOfClipPath
        guard !area.isNull, area.width.isFinite, area.height.isFinite else { return }
        var y = floor(area.minY / edge) * edge
        while y < area.maxY {
            var x = floor(area.minX / edge) * edge
            while x < area.maxX {
                ctx.draw(tile, in: CGRect(x: x, y: y, width: edge, height: edge))
                x += edge
            }
            y += edge
        }
    }
}

// MARK: - Texture

nonisolated extension Renderer {
    /// Roughens the layer: it is drawn into a bitmap, every pixel of which is then fetched from a
    /// nearby position chosen by a cached noise field (an approximation of Figma's Texture; the
    /// displacement runs on the CPU rather than through a Core Image filter, so the result is
    /// the same on screen and in every export). The grain is anchored to the layer, so it moves
    /// with it.
    func drawTextured(_ n: Node, _ t: TextureEffect, in ctx: CGContext) {
        let r = CGFloat(t.radius) + 2
        var region = doc.visualBounds(n.id).insetBy(dx: -r, dy: -r)
        if let cull { region = region.intersection(cull.insetBy(dx: -r, dy: -r)) }
        guard !region.isNull, region.width > 0, region.height > 0,
              let bitmap = effectBitmap(covering: region, in: ctx) else { return }

        var plain = n
        plain.surfaceEffects.edit { $0.texture = nil }
        plain.layerBlur = nil
        plain.backgroundBlur = nil
        plain.opacity = 1
        plain.blendMode = .normal
        var layer = self
        layer.shadowScale = bitmap.scale
        layer.cull = bitmap.rect
        layer.draw(plain, in: bitmap.ctx)
        Self.displace(bitmap, t, pageToLocal: n.transform.inverted())

        guard let image = bitmap.ctx.makeImage() else { return }
        ctx.saveGState()
        if t.clipToShape, n.kind != .group, n.kind != .text {
            var m = n.transform
            let local = n.isBoolean ? BooleanGeometry.localPath(for: n, in: doc) : ShapeGeometry.path(for: n)
            if let shape = local.copy(using: &m) { ctx.addPath(shape); ctx.clip() }
        }
        ctx.setAlpha(CGFloat(n.opacity))
        if n.blendMode != .normal { ctx.setBlendMode(n.blendMode.cgBlendMode) }
        Self.draw(image, in: bitmap, to: ctx)
        ctx.restoreGState()
    }

    /// Moves every pixel of `bitmap` by the seeded field. `pageToLocal` places the grain in the
    /// layer's own space.
    static func displace(_ bitmap: EffectBitmap, _ t: TextureEffect, pageToLocal: CGAffineTransform) {
        guard let data = bitmap.ctx.data else { return }
        let w = bitmap.ctx.width, h = bitmap.ctx.height, rowBytes = bitmap.ctx.bytesPerRow
        guard let copy = malloc(h * rowBytes) else { return }
        defer { free(copy) }
        memcpy(copy, data, h * rowBytes)
        let field = DisplacementMap.field(seed: t.seed)
        let side = DisplacementMap.side
        let sx = CGFloat(w) / bitmap.rect.width, sy = CGFloat(h) / bitmap.rect.height
        let cell = 1 / CGFloat(max(t.size, 0.05))
        let reachX = CGFloat(t.radius) * sx / 127, reachY = CGFloat(t.radius) * sy / 127
        let src = copy.assumingMemoryBound(to: UInt32.self)
        let dst = data.assumingMemoryBound(to: UInt32.self)
        let stride = rowBytes / 4
        let origin = bitmap.rect.origin
        field.withUnsafeBufferPointer { f in
            DispatchQueue.concurrentPerform(iterations: h) { y in
                let py = origin.y + (CGFloat(y) + 0.5) / sy
                for x in 0..<w {
                    let px = origin.x + (CGFloat(x) + 0.5) / sx
                    let q = CGPoint(x: px, y: py).applying(pageToLocal)
                    let cx = Int((q.x * cell).rounded(.down)), cy = Int((q.y * cell).rounded(.down))
                    let i = (((cy % side) + side) % side) * side + (((cx % side) + side) % side)
                    let ox = Int((CGFloat(f[i * 2]) * reachX).rounded()), oy = Int((CGFloat(f[i * 2 + 1]) * reachY).rounded())
                    let fx = x + ox, fy = y + oy
                    dst[y * stride + x] = fx >= 0 && fx < w && fy >= 0 && fy < h ? src[fy * stride + fx] : 0
                }
            }
        }
    }
}

// MARK: - Blur dispatch and progressive blur

nonisolated extension Renderer {
    /// The most blur levels a progressive blur mixes. Cost is that many Gaussian blurs of the
    /// bitmap plus one pass per level, however far apart the two radii are.
    static let maxBlurLevels = 6

    /// Blurs the bitmap in place: uniformly, or along the blur's ramp.
    static func blur(_ bitmap: EffectBitmap, _ b: Blur, for n: Node) {
        guard let ramp = b.ramp else {
            gaussianBlur(bitmap.ctx, sigma: b.sigma * bitmap.scale)
            return
        }
        let t = n.transform
        let from = CGPoint(x: ramp.start.x * n.width, y: ramp.start.y * n.height).applying(t)
        let to = CGPoint(x: ramp.end.x * n.width, y: ramp.end.y * n.height).applying(t)
        progressiveBlur(bitmap, from: b.radius, to: ramp.endRadius, startPoint: from, endPoint: to)
    }

    /// How many blur levels a ramp between two radii uses: about one per 4 units of blur.
    static func blurLevelCount(from r0: Double, to r1: Double) -> Int {
        min(maxBlurLevels, max(2, Int((abs(r1 - r0) / 4).rounded(.up)) + 1))
    }

    /// A blur whose radius ramps from `r0` at `startPoint` to `r1` at `endPoint` (page space;
    /// clamped beyond either end). The bitmap is blurred at a few evenly spaced radii and each
    /// pixel is mixed from the two levels around its own radius, so cost is bounded by
    /// `maxBlurLevels` blurs whatever the ramp.
    static func progressiveBlur(_ bitmap: EffectBitmap, from r0: Double, to r1: Double, startPoint: CGPoint, endPoint: CGPoint) {
        let ctx = bitmap.ctx
        guard let data = ctx.data else { return }
        let w = ctx.width, h = ctx.height, rowBytes = ctx.bytesPerRow
        let levels = blurLevelCount(from: r0, to: r1)
        guard let source = malloc(h * rowBytes), let scratch = malloc(h * rowBytes) else { return }
        defer { free(source); free(scratch) }
        memcpy(source, data, h * rowBytes)
        guard let level = CGContext(data: scratch, width: w, height: h, bitsPerComponent: 8, bytesPerRow: rowBytes,
                                    space: ctx.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: ctx.bitmapInfo.rawValue)
        else { return }

        // t runs 0…1 along the ramp; per pixel it is linear in (x, y).
        let sx = CGFloat(w) / bitmap.rect.width, sy = CGFloat(h) / bitmap.rect.height
        let dx = endPoint.x - startPoint.x, dy = endPoint.y - startPoint.y
        let len2 = dx * dx + dy * dy
        func position(_ x: Int, _ y: Int) -> CGFloat {
            guard len2 > 1e-9 else { return 0 }
            let px = bitmap.rect.minX + (CGFloat(x) + 0.5) / sx - startPoint.x
            let py = bitmap.rect.minY + (CGFloat(y) + 0.5) / sy - startPoint.y
            return min(max((px * dx + py * dy) / len2, 0), 1) * CGFloat(levels - 1)
        }
        let lvl = scratch.assumingMemoryBound(to: UInt8.self)
        let dst = data.assumingMemoryBound(to: UInt8.self)
        for i in 0..<levels {
            let radius = r0 + (r1 - r0) * Double(i) / Double(levels - 1)
            memcpy(scratch, source, h * rowBytes)
            gaussianBlur(level, sigma: CGFloat(radius) / 2 * bitmap.scale)
            DispatchQueue.concurrentPerform(iterations: h) { y in
                let row = y * rowBytes
                for x in 0..<w {
                    let u = position(x, y)
                    let lo = min(Int(u), levels - 2)
                    let f = u - CGFloat(lo)
                    let o = row + x * 4
                    if lo == i {
                        // The lower of this pixel's two levels: keep it until the upper one arrives.
                        for c in 0..<4 { dst[o + c] = lvl[o + c] }
                    } else if lo + 1 == i {
                        for c in 0..<4 { dst[o + c] = UInt8((CGFloat(dst[o + c]) * (1 - f) + CGFloat(lvl[o + c]) * f).rounded()) }
                    }
                }
            }
        }
    }
}
