import MetalPerformanceShaders
import AppKit
import Foundation

/// Fast path for ordinary vectors and pictures. Keep the entire tile on Quartz if a
/// blend, clipped subtree or stroke would require different compositing rules.
final class MetalShapes {
    private struct MaskKey: Hashable {
        let id: UUID
        let scale, padding: CGFloat
    }
    private final class Mask {
        let node: Node
        let alpha: MTLTexture
        var blurred: [Float: MTLTexture] = [:]
        var bytes: Int { blurred.values.reduce(alpha.allocatedSize) { $0 + $1.allocatedSize } }
        init(_ node: Node, _ alpha: MTLTexture) {
            self.node = node
            self.alpha = alpha
        }
        func matches(_ n: Node) -> Bool {
            node.kind == n.kind && node.width == n.width && node.height == n.height &&
            node.cornerRadius == n.cornerRadius && node.sides == n.sides && node.innerRadius == n.innerRadius && node.arc == n.arc &&
            node.text == n.text && node.textStyle == n.textStyle && node.textRuns == n.textRuns
        }
    }

    private let device: MTLDevice
    private let pipeline: MTLRenderPipelineState
    private let dummy: MTLTexture
    private var masks: [MaskKey: Mask] = [:]
    private var filters: [Float: MPSImageGaussianBlur] = [:]
    private var bytes = 0
    private let capacity = 32 * 1024 * 1024

    init?(device: MTLDevice) {
        guard MPSSupportsMTLDevice(device) else { return nil }
        self.device = device
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: 1, height: 1, mipmapped: false)
        guard let dummy = device.makeTexture(descriptor: desc) else { return nil }
        self.dummy = dummy
        do {
            let library = try device.makeLibrary(source: Self.shader, options: nil)
            let spec = MTLRenderPipelineDescriptor()
            spec.vertexFunction = library.makeFunction(name: "shapeVertex")
            spec.fragmentFunction = library.makeFunction(name: "shade")
            let color = spec.colorAttachments[0]!
            color.pixelFormat = .bgra8Unorm
            color.isBlendingEnabled = true
            color.sourceRGBBlendFactor = .one
            color.sourceAlphaBlendFactor = .one
            color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            pipeline = try device.makeRenderPipelineState(descriptor: spec)
        } catch {
            NSLog("Using Quartz tile rasterization: %@", error.localizedDescription)
            return nil
        }
    }

    // Asset IDs are immutable. Keep the source independent of tile resolution so
    // rebuilding a zoom level only samples existing mipmaps.
    private struct Photo {
        let texture: MTLTexture
        let size: CGSize
        var lastUse: Int
    }
    private var photos: [UUID: Photo] = [:]
    private var photoBytes = 0
    private let photoBudget = 512 * 1024 * 1024
    private(set) var photoUploads = 0

    private func photo(_ id: UUID, document: DesignDocument, generation: Int,
                       command: MTLCommandBuffer) -> Photo? {
        if photos[id] != nil {
            photos[id]?.lastUse = generation
            return photos[id]
        }
        guard let picture = ImageCache.picture(id, in: document) else { return nil }
        let w = picture.image.width, h = picture.image.height
        guard max(w, h) <= 16384, w * h * 4 <= photoBudget else { return nil }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: true)
        desc.usage = .shaderRead
        let required = device.heapTextureSizeAndAlign(descriptor: desc).size
        guard required <= photoBudget else { return nil }
        // Never evict and re-upload the same photo across tiles in one frame.
        while photoBytes + required > photoBudget {
            guard let oldest = photos.min(by: { $0.value.lastUse < $1.value.lastUse }),
                  oldest.value.lastUse < generation else { return nil }
            photoBytes -= oldest.value.texture.allocatedSize
            photos.removeValue(forKey: oldest.key)
        }
        guard let texture = device.makeTexture(descriptor: desc),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
              let pixels = ctx.data else { return nil }
        ctx.draw(picture.image, in: CGRect(x: 0, y: 0, width: w, height: h))
        texture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: pixels, bytesPerRow: ctx.bytesPerRow)
        if texture.mipmapLevelCount > 1 {
            guard let blit = command.makeBlitCommandEncoder() else { return nil }
            blit.generateMipmaps(for: texture)
            blit.endEncoding()
        }
        let result = Photo(texture: texture, size: picture.size, lastUse: generation)
        photos[id] = result
        photoBytes += texture.allocatedSize
        photoUploads += 1
        return result
    }

    func purge() {
        photos.removeAll()
        photoBytes = 0
        purgeMasks()
    }

    private func purgeMasks() {
        masks.removeAll()
        filters.removeAll()
        bytes = 0
    }

    private func mask(_ node: Node, scale: CGFloat, padding: CGFloat, paths: PreviewPaths,
                      command: MTLCommandBuffer) -> Mask? {
        let key = MaskKey(id: node.id, scale: scale, padding: padding)
        let w = Int(ceil(node.width * scale + 2 * padding))
        let h = Int(ceil(node.height * scale + 2 * padding))
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: w, height: h, mipmapped: false)
        desc.usage = [.shaderRead, .shaderWrite]
        let result: Mask
        if let cached = masks[key], cached.matches(node) {
            result = cached
        } else {
            if let old = masks.removeValue(forKey: key) { bytes -= old.bytes }
            guard let texture = device.makeTexture(descriptor: desc),
                  let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return nil }
            ctx.translateBy(x: padding, y: CGFloat(h) - padding)
            ctx.scaleBy(x: scale, y: -scale)
            if node.kind == .text {
                var glyphs = node
                glyphs.fills = [Paint(.white)]
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
                let text = TextLayout.attributed(glyphs)
                let width = TextLayout.layoutWidth(glyphs)
                if (node.textStyle?.lineHeight ?? 0) > 0 {
                    TextLayout.LineLayout(text, width: width).draw()
                } else {
                    text.draw(with: CGRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude),
                              options: [.usesLineFragmentOrigin, .usesFontLeading])
                }
                NSGraphicsContext.restoreGraphicsState()
            } else {
                ctx.setFillColor(gray: 1, alpha: 1)
                ctx.addPath(paths.path(node))
                ctx.fillPath()
            }
            guard let data = ctx.data else { return nil }
            texture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: data, bytesPerRow: ctx.bytesPerRow)
            result = Mask(node, texture)
            masks[key] = result
            bytes += texture.allocatedSize
        }
        for shadow in node.shadows where shadow.isEnabled && shadow.blur > 0 {
            let sigma = Float(shadow.blur * scale / 2)
            if result.blurred[sigma] != nil { continue }
            guard let output = device.makeTexture(descriptor: desc) else { return nil }
            if filters.count > 64 { filters.removeAll() }
            let filter = filters[sigma] ?? MPSImageGaussianBlur(device: device, sigma: sigma)
            filters[sigma] = filter
            filter.encode(commandBuffer: command, sourceTexture: result.alpha, destinationTexture: output)
            result.blurred[sigma] = output
            bytes += output.allocatedSize
        }
        if bytes > capacity { purgeMasks() }
        return result
    }

    private struct Item {
        var node: Node
        var fill: Paint?
        var effects: [Shadow]
        var padding: CGFloat
        var clip: CGRect
        var mask: Mask?
        var photo: Photo?
    }

    func encode(_ ids: [UUID], frame: PreviewFrame, tile: PreviewTile, target: MTLTexture, generation: Int,
                command: MTLCommandBuffer) -> Bool {
        // Masks clip with arbitrary outlines; leave such pages to Quartz.
        guard !frame.index.hasMasks else { return false }
        let scale = tile.scale
        let bounds = tile.padded
        var items: [Item] = []
        var estimatedBytes: CGFloat = 0
        func collect(_ ids: [UUID], clip: CGRect) -> Bool {
            for id in ids {
                guard id != frame.hidden, let n = frame.document.nodes[id], n.isVisible else { continue }
                // Blurs sample whole layers and the pixels beneath them: the entire tile stays on Quartz.
                if n.hasBlur { return false }
                if n.kind == .group || (n.kind == .frame && !n.clipsContent) { return false }
                guard n.previewBounds.intersects(clip) else { continue }
                guard n.blendMode == .normal, !n.hasVisibleStroke, n.opacity == 1,
                      n.width > 0, n.height > 0, n.kind == .rectangle || n.kind == .ellipse ||
                      n.kind == .polygon || n.kind == .star || n.kind == .frame || n.kind == .text || n.kind == .image else { return false }
                var paints = n.fills.filter(\.isEnabled)
                if n.kind == .image {
                    guard paints.isEmpty, let ref = n.imageRef else { return false }
                    paints = [.image(ref)]
                }
                let effects = n.shadows.filter(\.isEnabled)
                guard paints.count <= 1, effects.count <= 4 else { return false }
                // A monochrome mask cannot represent color emoji, multi-paint text
                // or the full range of font fallback. Keep those on AppKit.
                if n.kind == .text {
                    guard !n.hasColorRuns, paints.first?.kind == .solid, paints.first?.color.a == 1,
                          effects.count <= 1, effects.first?.isInner != true,
                          n.text?.unicodeScalars.allSatisfy({ $0.value < 0x2000 || $0.value == 0x2022 }) == true
                    else { return false }
                }
                if let paint = paints.first, paint.kind == .image {
                    guard paint.fillMode == .fill, paint.imageRef != nil else { return false }
                } else if let paint = paints.first, paint.kind != .solid {
                    let stops = paint.gradientStops
                    guard stops.count <= 4, stops.allSatisfy({ $0.color.a == 1 }) else { return false }
                }
                let regular = (n.kind == .star || n.kind == .polygon) && (3...32).contains(n.sides)
                let plainEllipse = n.kind == .ellipse && n.arc?.isFullEllipse ?? true
                let primitive = (regular || n.kind == .image || n.kind == .rectangle || n.kind == .frame || plainEllipse) &&
                    n.cornerRadius == 0 && effects.isEmpty
                let overhang = n.kind == .text ? n.maxFontSize * scale : 0
                if !primitive && max(n.width, n.height) * scale < 64 && effects.isEmpty { return false }
                let pad = primitive ? 0 : ceil((effects.map(\.blur).max() ?? 0) * 1.5 * scale + overhang) + 2
                // Avoid creating a texture per tiny polygon, or a viewport-sized
                // mask for a highly magnified shape.
                if !primitive && (items.count > 96 || max(n.width, n.height) * scale + pad * 2 > 2048) { return false }
                if !primitive {
                    estimatedBytes += (n.width * scale + 2 * pad) * (n.height * scale + 2 * pad) * CGFloat(effects.count + 1)
                    guard estimatedBytes < CGFloat(capacity) else { return false }
                }
                if !paints.isEmpty || !effects.isEmpty {
                    items.append(Item(node: n, fill: paints.first, effects: effects, padding: pad, clip: clip))
                }
                if n.kind == .frame && !n.childIDs.isEmpty {
                    guard n.rotation == 0, n.cornerRadius == 0, effects.isEmpty else { return false }
                    let inner = n.aabb.intersection(clip)
                    if inner.isEmpty { continue }
                    guard collect(frame.index.candidates(n.childIDs, parent: id, in: inner), clip: inner) else { return false }
                }
            }
            return true
        }
        guard collect(ids, clip: bounds) else { return false }
        for i in items.indices where items[i].padding > 0 {
            guard let result = mask(items[i].node, scale: scale, padding: items[i].padding,
                                    paths: frame.paths, command: command) else { return false }
            items[i].mask = result
        }
        for i in items.indices where items[i].fill?.kind == .image {
            guard let ref = items[i].fill?.imageRef,
                  let source = photo(ref, document: frame.document, generation: generation, command: command)
            else { return false }
            items[i].photo = source
        }
        let pass = MTLRenderPassDescriptor()
        let bg = frame.background
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].clearColor = MTLClearColorMake(bg.r, bg.g, bg.b, bg.a)
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return false }
        encoder.setRenderPipelineState(pipeline)
        for item in items { draw(item, tile: tile, encoder: encoder) }
        encoder.endEncoding()
        return true
    }

    private typealias V = SIMD4<Float>
    private func color(_ c: RGBA) -> V { V(Float(c.r), Float(c.g), Float(c.b), Float(c.a)) }

    private func draw(_ item: Item, tile: PreviewTile, encoder: MTLRenderCommandEncoder) {
        let n = item.node, m = n.transform, scale = tile.scale
        let origin = tile.padded.origin
        let alpha = item.mask?.alpha ?? dummy
        let shape: Float = item.mask != nil ? 2 : n.kind == .ellipse ? 1 : n.kind == .star || n.kind == .polygon ? 3 : 0
        let w = Float(n.width * scale), h = Float(n.height * scale)
        let pad = Float(item.padding)
        var data = [V](repeating: .zero, count: 12)
        let clip = item.clip.offsetBy(dx: -origin.x, dy: -origin.y)
        data[11] = V(Float(clip.minX * scale), Float(clip.minY * scale), Float(clip.maxX * scale), Float(clip.maxY * scale))
        data[0] = V(Float(m.a), Float(m.b), Float(m.c), Float(m.d))
        data[1] = V(Float((m.tx-origin.x)*scale), Float((m.ty-origin.y)*scale), w, h)
        data[2] = V(pad, shape, Float(alpha.width), Float(alpha.height))
        if shape == 3 {
            let step = Float.pi / Float(n.sides)
            let inner = n.kind == .star ? Float(clamp(n.innerRadius, 0.05, 1)) : cos(step)
            data[10] = V(step, inner * sin(step), 1 - inner * cos(step), 0)
        }
        encoder.setFragmentTexture(alpha, index: 0)
        func emit(_ texture: MTLTexture) {
            encoder.setFragmentTexture(texture, index: 1)
            data.withUnsafeBytes { buffer in
                encoder.setVertexBytes(buffer.baseAddress!, length: buffer.count, index: 0)
                encoder.setFragmentBytes(buffer.baseAddress!, length: buffer.count, index: 0)
            }
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        func shadow(_ s: Shadow) {
            data[3] = V(Float(s.x * scale), Float(s.y * scale), s.isInner ? -2 : -1, 0)
            data[4] = color(s.color)
            emit(item.mask?.blurred[Float(s.blur * scale / 2)] ?? alpha)
        }
        for s in item.effects where !s.isInner { shadow(s) }
        if let photo = item.photo,
           case let .single(rect) = ImageFillLayout.layout(mode: .fill, imageSize: photo.size, in: n.localRect) {
            data[3] = V(0, 0, 3, 0)
            data[9] = V(Float(rect.minX * scale), Float(rect.minY * scale), Float(rect.width * scale), Float(rect.height * scale))
            emit(photo.texture)
        } else if let paint = item.fill {
            data[3] = .zero
            data[4] = color(paint.color)
            if paint.kind != .solid {
                let stops = paint.gradientStops.sorted { $0.position < $1.position }
                data[3].z = paint.kind == .linear ? 1 : 2
                data[3].w = Float(stops.count)
                for (i, stop) in stops.enumerated() {
                    data[4+i] = color(stop.color)
                    data[8][i] = Float(stop.position)
                }
                let (a, b) = Renderer.gradientPoints(angle: paint.angle, rect: n.localRect)
                data[9] = V(Float(a.x*scale), Float(a.y*scale), Float((b.x-a.x)*scale), Float((b.y-a.y)*scale))
            }
            emit(alpha)
        }
        for s in item.effects where s.isInner { shadow(s) }
    }

    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct Point { float4 position [[position]]; float2 local; };
    vertex Point shapeVertex(uint id [[vertex_id]], constant float4 *d [[buffer(0)]]) {
        float2 t = float2(id & 1, id >> 1);
        float2 margin = max(1.0, d[2].x) + abs(d[3].xy);
        float2 p = mix(-margin, d[1].zw + margin, t);
        float2 pos = d[1].xy + p.x * d[0].xy + p.y * d[0].zw;
        return {float4(pos * float2(2,-2) / \(PreviewTile.pixels).0 + float2(-1,1), 0, 1), p};
    }
    // Fold a regular polygon or star into one half-sector. Its boundary
    // there is a single segment from the tip to the adjacent valley.
    float edgeDistance(float2 q, float2 size, float3 sector) {
        float2 p = q / size;
        float a = all(p == 0) ? 0 : atan2(p.x, -p.y);
        float angle = 2 * sector.x * round(a / (2 * sector.x));
        float co;
        float si = sincos(angle, co);
        float across = dot(p, float2(co, si));
        float2 normal = float2(co, si) * copysign(sector.z, across) + float2(si, -co) * sector.y;
        return (dot(p, normal) - sector.y) / length(normal / size);
    }
    fragment float4 shade(Point in [[stage_in]], constant float4 *d [[buffer(0)]],
                          texture2d<float> mask [[texture(0)]], texture2d<float> source [[texture(1)]]) {
        constexpr sampler smp(filter::linear, address::clamp_to_zero);
        float2 p = in.local, extent = d[1].zw, halfSize = extent * 0.5;
        float2 q = p - halfSize;
        float coverage;
        if (d[2].y == 3) {
            float distance = edgeDistance(q, halfSize, d[10].xyz);
            coverage = distance <= 0 ? 1 : 0;
            if (abs(distance) < 0.8) {
                coverage = 0;
                for (int y = 0; y < 4; ++y) {
                    for (int x = 0; x < 4; ++x) {
                        float2 offset = (float2(x, y) - 1.5) * 0.25;
                        float2 local = float2(dot(d[0].xy, offset), dot(d[0].zw, offset));
                        coverage += edgeDistance(q + local, halfSize, d[10].xyz) <= 0 ? 0.0625 : 0;
                    }
                }
            }
        } else if (d[2].y == 2) {
            coverage = mask.sample(smp, (p + d[2].x) / d[2].zw).r;
        } else if (d[2].y == 1) {
            float dist = length(q / halfSize) - 1;
            coverage = saturate(0.5 - dist / max(length(float2(dfdx(dist),dfdy(dist))), 0.000001));
        } else {
            float2 a = saturate(halfSize - abs(q) + 0.5);
            coverage = a.x * a.y;
        }
        float4 c = d[4];
        float mode = d[3].z;
        float2 clip = saturate(min(in.position.xy - d[11].xy, d[11].zw - in.position.xy) + 0.5);
        if (mode == 3) {
            constexpr sampler photo(filter::linear, mip_filter::linear, address::clamp_to_edge);
            float2 uv = (p - d[9].xy) / d[9].zw;
            // The uploaded BGRA pixels are already premultiplied.
            return source.sample(photo, uv) * (coverage * clip.x * clip.y);
        }
        if (mode < 0) {
            float b = source.sample(smp, (p - d[3].xy + d[2].x) / d[2].zw).r;
            coverage = mode == -1 ? b * (1 - coverage) : (1 - b) * coverage;
        } else if (mode > 0) {
            float2 axis = d[9].zw;
            float t = mode == 1 ? dot(p - d[9].xy, axis) / max(dot(axis,axis), 1e-8) : length(q / halfSize);
            for (int i = 1; i < int(d[3].w); ++i) {
                float a = d[8][i-1], b = d[8][i];
                c = mix(c, d[4+i], b == a ? step(b,t) : saturate((t-a)/(b-a)));
            }
        }
        return float4(c.rgb, 1) * (coverage * c.a * clip.x * clip.y);
    }
    """
}
