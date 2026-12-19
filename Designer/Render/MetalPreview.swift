import AppKit
import Metal
import QuartzCore
import os

/// Page-space tiles stay anchored while the camera moves. Two extra texels per
/// edge allow filtering across tile boundaries without seams during a pinch.
struct PreviewTile: Hashable {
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
    private var backdrops = PreviewBackdrops()
    private var scale: CGFloat?
    private var generation = 0
    private var checkAssets = false
    private var background: RGBA?
    private var page: UUID?
    private var hidden: UUID?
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
        if regions?.isEmpty != true { backdrops = PreviewBackdrops() }
        guard let regions, regions.count < 128 else {
            checkAssets = true
            cache.removeAll()
            byteCount = 0
            return
        }
        guard !regions.isEmpty else { return }
        let dirty = cache.keys.filter { key in regions.contains { $0.intersects(key.padded) } }
        for key in dirty { remove(key) }
    }

    // Prepare the next resolution a tile at a time while the previous level
    // remains visible. Swap only once the full viewport is ready.
    func prepareResolution(_ frame: PreviewFrame) -> Bool {
        guard !frame.document.pages[frame.page].rootIDs.isEmpty, scale != frame.pixelsPerPoint else { return false }
        let keys = PreviewTile.covering(frame.bounds, scale: frame.pixelsPerPoint)
        guard keys.count * 2 * 1024 * 1024 < budget,
              let key = keys.first(where: { cache[$0] == nil }) else { return false }
        return prepare(key, frame: frame)
    }

    private func prepare(_ key: PreviewTile, frame: PreviewFrame) -> Bool {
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
        invalidate()
        shapes?.purge()
    }

    private func remove(_ key: PreviewTile) {
        if let old = cache.removeValue(forKey: key) { byteCount -= old.texture.allocatedSize }
    }

    private func trim() {
        guard byteCount > budget else { return }
        for (key, _) in cache.sorted(by: { $0.value.lastUse < $1.value.lastUse }) {
            if byteCount <= budget { break }
            remove(key)
            stats.evictions += 1
        }
    }

    private func tile(_ key: PreviewTile, frame: PreviewFrame, command: MTLCommandBuffer) -> MTLTexture? {
        if let entry = cache[key] {
            cache[key]?.lastUse = generation
            stats.hits += 1
            return entry.texture
        }
        let size = PreviewTile.pixels
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: size, height: size, mipmapped: false)
        desc.usage = [.shaderRead, .renderTarget]
        guard let texture = device.makeTexture(descriptor: desc) else { return nil }
        let ids = frame.index.candidates(frame.document.pages[frame.page].rootIDs, parent: nil, in: key.padded)
        if shapes?.encode(ids, frame: frame, tile: key, target: texture, generation: generation, command: command) == true {
            stats.native += 1
        } else {
            guard rasterize(ids, frame: frame, key: key, into: texture) else { return nil }
            stats.rasterized += 1
        }
        cache[key] = Entry(texture: texture, lastUse: generation)
        byteCount += texture.allocatedSize
        return texture
    }

    private func rasterize(_ ids: [UUID], frame: PreviewFrame, key: PreviewTile, into texture: MTLTexture) -> Bool {
        let size = PreviewTile.pixels
        guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return false }
        ctx.setFillColor(frame.background.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
        ctx.translateBy(x: 0, y: CGFloat(size))
        ctx.scaleBy(x: key.scale, y: -key.scale)
        ctx.translateBy(x: -key.padded.minX, y: -key.padded.minY)
        var renderer = Renderer(document: frame.document, shadowScale: key.scale)
        renderer.index = frame.index
        renderer.paths = frame.paths
        renderer.cull = key.padded
        renderer.blur = BlurOptions(previewBackdrops: backdrops, base: frame.background, roots: frame.document.pages[frame.page].rootIDs)
        if let id = frame.hidden { renderer.hidden = [id] }
        // Whole page, so a mask outside this tile still clips what is inside it.
        renderer.drawPage(frame.page, in: ctx)
        guard let data = ctx.data else { return false }
        texture.replace(region: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0, withBytes: data, bytesPerRow: ctx.bytesPerRow)
        return true
    }

    /// Keep the previous resolution during short zoom bursts. At rest every
    /// backing pixel maps to one tile texel, even at fractional document zoom.
    func encode(_ frame: PreviewFrame, into target: MTLTexture, command: MTLCommandBuffer, settled: Bool) -> Bool {
        os_signpost(.begin, log: Self.log, name: "Preview")
        defer { os_signpost(.end, log: Self.log, name: "Preview") }
        let pageID = frame.document.pages[frame.page].id
        if page != pageID { shapes?.photos.purge() }
        if page != pageID || frame.background != background || frame.hidden != hidden {
            invalidate()
            page = pageID
            background = frame.background
            hidden = frame.hidden
        }
        // A blank page only needs a clear pass. Drop the previous page's
        // textures and skip building a viewport (and idle margin) of solid tiles.
        if frame.document.pages[frame.page].rootIDs.isEmpty {
            purge()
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
        generation &+= 1
        var tiles: [(PreviewTile, MTLTexture)] = []
        for key in keys {
            guard let texture = tile(key, frame: frame, command: command) else { purge(); return false }
            tiles.append((key, texture))
        }
        trim()
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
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
