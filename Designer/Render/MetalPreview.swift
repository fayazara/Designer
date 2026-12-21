import AppKit
import Metal
import QuartzCore
import os

/// Page-space tiles stay anchored while the camera moves. Two extra texels per
/// edge allow filtering across tile boundaries without seams during a pinch.
nonisolated struct PreviewTile: Hashable, Sendable {
    static let side = 512
    static let border = 2
    static let pixels = side + 2 * border
    let x, y: Int
    let scale: CGFloat

    var rect: CGRect {
        let width = CGFloat(Self.side) / scale
        return CGRect(x: CGFloat(x) * width, y: CGFloat(y) * width, width: width, height: width)
    }

    var padded: CGRect {
        let pad = CGFloat(Self.border) / scale
        return rect.insetBy(dx: -pad, dy: -pad)
    }

    static func covering(_ rect: CGRect, scale: CGFloat) -> [Self] {
        let f = scale / CGFloat(side)
        guard rect.width > 0, rect.height > 0, f > 0,
              abs(rect.minX * f) < 1e15, abs(rect.minY * f) < 1e15,
              abs(rect.maxX * f) < 1e15, abs(rect.maxY * f) < 1e15 else { return [] }
        let x0 = Int(floor(rect.minX * f)), y0 = Int(floor(rect.minY * f))
        let x1 = Int(ceil(rect.maxX * f)), y1 = Int(ceil(rect.maxY * f))
        guard x1 > x0, y1 > y0, x1 - x0 <= 128, y1 - y0 <= 128 else { return [] }
        var keys: [Self] = []
        for y in y0..<y1 { for x in x0..<x1 { keys.append(Self(x: x, y: y, scale: scale)) } }
        return keys
    }
}

struct PreviewFrame {
    let document: DesignDocument
    let page: Int
    let index: SceneIndex
    let paths: PreviewPaths
    let hidden: UUID?
    let background: RGBA
    let origin: CGPoint
    let pixelsPerPoint: CGFloat
    let viewport: CGSize
    var lifted: Set<UUID> = []

    var bounds: CGRect {
        CGRect(origin: origin, size: CGSize(width: viewport.width / pixelsPerPoint, height: viewport.height / pixelsPerPoint))
    }
}

final class MetalPreview {
    struct Stats {
        var hits = 0, rasterized = 0, native = 0, evictions = 0, submissions = 0
    }
    private struct Entry {
        let texture: MTLTexture
        var lastUse: Int
    }
    private static let log = OSLog(subsystem: "com.fayazahmed.Designer", category: .pointsOfInterest)
    let device: MTLDevice
    let queue: MTLCommandQueue
    private let composite: MTLRenderPipelineState
    private let shapes: MetalShapes?
    private var cache: [PreviewTile: Entry] = [:]
    // Keep one visible composition through a scene change. These are references
    // to immutable textures, never cache hits for the replacement scene.
    private var displayed: [(PreviewTile, MTLTexture)] = []
    private var refreshing = false
    private(set) var holdingPreviousFrame = false

    private func discardDisplay() {
        displayed.removeAll()
        refreshing = false
        holdingPreviousFrame = false
    }
    private var backdrops = PreviewBackdrops()
    private var scale: CGFloat?
    private var generation = 0
    private var checkAssets = false
    private var background: RGBA?
    private var page: UUID?
    private var hidden: UUID?
    /// A low-resolution level covering the whole page (at most `overviewPixels` across), kept
    /// until other levels have been evicted. It covers gaps while sharper tiles are drawn.
    private var overview: CGFloat?
    private var overviewArea: CGRect = .null
    static let overviewPixels: CGFloat = 2048
    /// How long a tile has recently taken to draw, in seconds: whether another fits a frame.
    private var tileCost: Double = 0
    /// The last frame left visible tiles undrawn; `fillMissing` draws them.
    private(set) var incomplete = false
    var photoUploads: Int { shapes?.photos.uploads ?? 0 }
    var onPhotoReady: ((CGRect) -> Void)? {
        didSet { shapes?.photos.onReady = onPhotoReady }
    }
    private(set) var stats = Stats()
    private(set) var byteCount = 0
    let budget: Int

    init?(budget: Int = 128 * 1024 * 1024) {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
        self.budget = budget
        do {
            let library = try device.makeLibrary(source: Self.shader, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "tileVertex")
            descriptor.fragmentFunction = library.makeFunction(name: "tileFragment")
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            composite = try device.makeRenderPipelineState(descriptor: descriptor)
            shapes = MetalShapes(queue: queue)
        } catch {
            NSLog("Metal preview unavailable: %@", error.localizedDescription)
            return nil
        }
    }

    func invalidate(_ regions: [CGRect]? = nil) {
        guard regions?.isEmpty != true else { return }
        if onTileReady != nil && !displayed.isEmpty { refreshing = true }
        revision &+= 1
        backdrops = PreviewBackdrops()
        guard let regions, regions.count < 128 else {
            checkAssets = true
            cache.removeAll()
            byteCount = 0
            overview = nil
            return
        }
        let dirty = cache.keys.filter { key in regions.contains { $0.intersects(key.padded) } }
        for key in dirty { remove(key) }
    }

    /// Draws one tile the last frame had to stand in for: the visible ones first, then the page
    /// overview. False once there is nothing left to draw.
    func fillMissing(_ frame: PreviewFrame) -> Bool {
        guard !frame.document.pages[frame.page].rootIDs.isEmpty, let scale else { return false }
        let visible = PreviewTile.covering(frame.bounds, scale: scale)
        if visible.count * 2 * 1024 * 1024 < budget, let key = visible.first(where: { cache[$0] == nil }) {
            return prepare(key, frame: frame)
        }
        guard let level = overview,
              let key = PreviewTile.covering(overviewArea, scale: level).first(where: { cache[$0] == nil }) else { return false }
        return prepare(key, frame: frame)
    }

    /// The overview level for this page: a power of two so its tiles are found again.
    private func setUpOverview(_ frame: PreviewFrame) {
        guard overview == nil else { return }
        let roots = frame.document.pages[frame.page].rootIDs
        let area = roots.reduce(CGRect.null) { $0.union(frame.document.visualBounds($1)) }
        guard !area.isNull, area.width > 0 || area.height > 0 else { return }
        overview = exp2(floor(log2(Self.overviewPixels / max(area.width, area.height, 1))))
        overviewArea = area
    }

    private func prepare(_ key: PreviewTile, frame: PreviewFrame) -> Bool {
        if onTileReady != nil { return enqueue(key, frame: frame) }
        generation &+= 1
        guard let command = queue.makeCommandBuffer(), tile(key, frame: frame, command: command) != nil else { return false }
        command.addCompletedHandler { [weak self] completed in
            if completed.status == .error {
                DispatchQueue.main.async { self?.purge() }
            }
        }
        command.commit()
        trim()
        return true
    }

    func isAtScale(_ value: CGFloat) -> Bool { scale == value }

    func purge() {
        discardDisplay()
        invalidate()
        shapes?.purge()
    }

    private func remove(_ key: PreviewTile) {
        if let old = cache.removeValue(forKey: key) { byteCount -= old.texture.allocatedSize }
    }

    /// Least recently used first; the overview only when nothing else is left to give up.
    private func trim() {
        guard byteCount > budget else { return }
        let order = cache.sorted { ($0.key.scale == overview ? 1 : 0, $0.value.lastUse) < ($1.key.scale == overview ? 1 : 0, $1.value.lastUse) }
        for (key, _) in order {
            if byteCount <= budget { break }
            remove(key)
            stats.evictions += 1
        }
    }

    // A transition must be able to finish even on a display larger than the
    // cache. Account for Metal alignment and the overview retained by trim().
    private func canHoldVisibleTiles(_ count: Int) -> Bool {
        guard let texture = displayed.first?.1 else { return false }
        let reserved = scale == overview ? 0 : cache.keys.lazy.filter { $0.scale == self.overview }.count
        return (count + reserved) * texture.allocatedSize <= budget
    }

    private func makeTexture() -> MTLTexture? {
        let size = PreviewTile.pixels
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: size, height: size, mipmapped: false)
        desc.usage = [.shaderRead, .renderTarget]
        return device.makeTexture(descriptor: desc)
    }

    private func tile(_ key: PreviewTile, frame: PreviewFrame, command: MTLCommandBuffer) -> MTLTexture? {
        if let entry = cache[key] {
            cache[key]?.lastUse = generation
            stats.hits += 1
            return entry.texture
        }
        if onTileReady != nil && pending.count >= 3 { return nil }
        guard let texture = makeTexture() else { return nil }
        let start = CACurrentMediaTime()
        // Rises at once, falls slowly: one expensive tile keeps the next ones out of moving frames.
        defer { tileCost = max(CACurrentMediaTime() - start, tileCost * 0.7) }
        let ids = frame.index.candidates(frame.document.pages[frame.page].rootIDs, parent: nil, in: key.padded)
        if shapes?.encode(ids, frame: frame, tile: key, target: texture, generation: generation, command: command, primitivesOnly: onTileReady != nil) == true {
            stats.native += 1
        } else {
            if onTileReady != nil {
                _ = enqueue(key, frame: frame, target: texture)
                return nil
            }
            guard RasterJob(frame, key).draw(into: texture, paths: frame.paths, backdrops: backdrops) else { return nil }
            stats.rasterized += 1
        }
        cache[key] = Entry(texture: texture, lastUse: generation)
        byteCount += texture.allocatedSize
        return texture
    }

    /// Immutable scene data only. The editor's mutable paths, text layouts and backdrop
    /// contexts never cross queues. A worker owns its texture until the upload completes.
    private nonisolated struct RasterJob: Sendable {
        let document: DesignDocument
        let page: Int
        let index: SceneIndex.Snapshot
        let hidden: Set<UUID>
        let background: RGBA
        let key: PreviewTile

        @MainActor init(_ frame: PreviewFrame, _ key: PreviewTile) {
            document = frame.document
            page = frame.page
            index = frame.index.snapshot
            hidden = frame.hidden.map { frame.lifted.union([$0]) } ?? frame.lifted
            background = frame.background
            self.key = key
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
            // Whole page, so a mask outside this tile still clips what is inside it.
            renderer.drawPage(page, in: ctx)
            guard let data = ctx.data else { return false }
            texture.replace(region: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0, withBytes: data, bytesPerRow: ctx.bytesPerRow)
            return true
        }
    }

    /// Limit outstanding work even across rapid edits. A stale completion frees its slot
    /// and requests a new frame, but cannot repopulate a region that was invalidated.
    private var pending = Set<PreviewTile>()
    private var revision = 0
    var onTileReady: (() -> Void)?

    private func enqueue(_ key: PreviewTile, frame: PreviewFrame, target: MTLTexture? = nil) -> Bool {
        guard pending.count < 3, !pending.contains(key), let texture = target ?? makeTexture() else { return false }
        pending.insert(key)
        let job = RasterJob(frame, key)
        let version = revision
        RasterWorkers.tiles.submit { [weak self] in
            guard self != nil else { return }
            let ok = job.draw(into: texture, paths: PreviewPaths(), backdrops: PreviewBackdrops())
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pending.remove(key)
                if ok && version == self.revision && self.cache[key] == nil {
                    self.cache[key] = Entry(texture: texture, lastUse: self.generation)
                    self.byteCount += texture.allocatedSize
                    self.stats.rasterized += 1
                    self.trim()
                }
                self.onTileReady?()
            }
        }
        return true
    }

    /// Keep the previous resolution during short zoom bursts. At rest every
    /// backing pixel maps to one tile texel, even at fractional document zoom.
    ///
    /// `budget` caps the seconds spent drawing new tiles. Tiles that don't fit are stood in for
    /// by any cached level, stretched (the overview at worst), and `incomplete` asks the caller
    /// to come back through `fillMissing`. Big documents stay fluid while zooming: like a
    /// browser scaling an already-composited layer, the pixels move now and sharpen after.
    func encode(_ frame: PreviewFrame, into target: MTLTexture, command: MTLCommandBuffer, settled: Bool,
                budget seconds: Double = .infinity) -> Bool {
        os_signpost(.begin, log: Self.log, name: "Preview")
        defer { os_signpost(.end, log: Self.log, name: "Preview") }
        let pageID = frame.document.pages[frame.page].id
        if page != pageID { shapes?.photos.purge() }
        let sceneChanged = page != pageID || frame.background != background
        if sceneChanged || frame.hidden != hidden {
            // Inline text editing changes which layer the canvas draws. Keep the
            // current page visible until the replacement tiles are ready.
            if sceneChanged { discardDisplay() }
            invalidate()
            page = pageID
            background = frame.background
            hidden = frame.hidden
        }
        // A blank page only needs a clear pass. Drop the previous page's
        // textures and skip building a viewport (and idle margin) of solid tiles.
        if frame.document.pages[frame.page].rootIDs.isEmpty {
            purge()
            incomplete = false
            frame.paths.purge()
            scale = frame.pixelsPerPoint
            let pass = MTLRenderPassDescriptor()
            let bg = frame.background
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColorMake(bg.r, bg.g, bg.b, bg.a)
            pass.colorAttachments[0].storeAction = .store
            guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return false }
            encoder.endEncoding()
            stats.submissions += 1
            return true
        }
        if checkAssets {
            shapes?.photos.discardMissing(in: frame.document)
            checkAssets = false
        }
        let ratio = frame.pixelsPerPoint / (scale ?? frame.pixelsPerPoint)
        if settled || scale == nil {
            scale = frame.pixelsPerPoint
        } else if ratio > 2.5 || ratio < 0.8 {
            // Step through reusable levels during a pinch. Drawing fewer tiles
            // leaves time for input, and reversing direction reuses the same keys.
            // CanvasSurface prepares the exact resolution once movement stops.
            let step = floor(log2(ratio > 1 ? ratio / 1.25 : ratio))
            scale = scale! * exp2(step)
        }
        let keys = PreviewTile.covering(frame.bounds, scale: scale!)
        guard !keys.isEmpty else { return false }
        setUpOverview(frame)
        generation &+= 1
        let start = CACurrentMediaTime()
        var tiles: [(PreviewTile, MTLTexture)] = []
        var missing = false
        for key in keys {
            if cache[key] == nil, CACurrentMediaTime() - start + (onTileReady == nil ? tileCost : 0) > seconds {
                missing = true
                continue
            }
            if pending.contains(key) { missing = true; continue }
            guard let texture = tile(key, frame: frame, command: command) else {
                if onTileReady != nil { missing = true; continue }
                purge()
                return false
            }
            tiles.append((key, texture))
        }
        incomplete = missing
        if missing {
            // Stand-ins beneath: every other cached level in view, farthest resolution first so
            // the closest one wins. Tiles are opaque, so the current level covers them where drawn.
            let view = frame.bounds
            let current = scale!
            let others = cache.filter { $0.key.scale != current && $0.key.rect.intersects(view) }
                .sorted { abs(log2($0.key.scale / current)) > abs(log2($1.key.scale / current)) }
            tiles = others.map { ($0.key, $0.value.texture) } + tiles
        }
        // Lifting a layer and dropping it can each invalidate a whole screen of
        // slow tiles. Composite the previous scene above partial replacements
        // until the new visible set is complete. Page coordinates keep it aligned
        // during auto-scroll, while newly exposed regions can still fill in.
        holdingPreviousFrame = false
        if refreshing && missing && canHoldVisibleTiles(keys.count) {
            let prior = displayed.filter { $0.0.rect.intersects(frame.bounds) }
            if !prior.isEmpty {
                tiles += prior
                holdingPreviousFrame = true
            }
        }
        if !holdingPreviousFrame {
            refreshing = false
            displayed = onTileReady == nil ? [] : tiles
        }
        trim()
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        // Stand-ins may not cover everything; what nothing covers shows the page background.
        pass.colorAttachments[0].loadAction = missing ? .clear : .dontCare
        let bg = frame.background
        pass.colorAttachments[0].clearColor = MTLClearColorMake(bg.r, bg.g, bg.b, bg.a)
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { purge(); return false }
        encoder.setRenderPipelineState(composite)
        for (key, texture) in tiles {
            let r = key.rect
            let sx = 2 * frame.pixelsPerPoint / CGFloat(target.width)
            let sy = 2 * frame.pixelsPerPoint / CGFloat(target.height)
            var edges = SIMD4<Float>(Float((r.minX - frame.origin.x) * sx - 1), Float(1 - (r.minY - frame.origin.y) * sy),
                                     Float((r.maxX - frame.origin.x) * sx - 1), Float(1 - (r.maxY - frame.origin.y) * sy))
            encoder.setVertexBytes(&edges, length: MemoryLayout.size(ofValue: edges), index: 0)
            encoder.setFragmentTexture(texture, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        encoder.endEncoding()
        stats.submissions += 1
        return true
    }

    /// One speculative tile per idle callback. Never evict visible content to prefetch.
    func prefetch(_ frame: PreviewFrame) -> Bool {
        guard !frame.document.pages[frame.page].rootIDs.isEmpty,
              scale == frame.pixelsPerPoint, byteCount + 2 * 1024 * 1024 <= budget else { return false }
        let margin = CGFloat(PreviewTile.side) / frame.pixelsPerPoint
        let keys = PreviewTile.covering(frame.bounds.insetBy(dx: -margin, dy: -margin), scale: frame.pixelsPerPoint)
        guard let key = keys.first(where: { cache[$0] == nil }) else { return false }
        return prepare(key, frame: frame)
    }

    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct Vertex { float4 position [[position]]; float2 uv; };
    vertex Vertex tileVertex(uint id [[vertex_id]], constant float4& edges [[buffer(0)]]) {
        float2 t = float2(id & 1, id >> 1);
        float2 uv = (t * \(PreviewTile.side).0 + \(PreviewTile.border).0) / \(PreviewTile.pixels).0;
        return {float4(mix(edges.xy, edges.zw, t), 0, 1), uv};
    }
    fragment float4 tileFragment(Vertex in [[stage_in]], texture2d<float> tile [[texture(0)]]) {
        constexpr sampler linearFilter(filter::linear, address::clamp_to_edge);
        return tile.sample(linearFilter, in.uv);
    }
    """
}
