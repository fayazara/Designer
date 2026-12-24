import CoreGraphics
import Metal
import MetalPerformanceShaders

/// Stacks the pictures of a `LiveScene` for one frame of a drag, entirely on the GPU.
final class LiveCompositor {
    private let device: MTLDevice
    private let layer: MTLRenderPipelineState
    private let copy: MTLRenderPipelineState
    private let clear: MTLTexture
    /// Render targets, reused as soon as the last pass to read them is written. The GPU runs
    /// passes in order, so an earlier one never sees a later one's pixels.
    private var spare: [SIMD2<Int>: [MTLTexture]] = [:]
    private var filters: [Float: MPSImageGaussianBlur] = [:]

    init?(device: MTLDevice, library: MTLLibrary) {
        self.device = device
        func pipeline(_ fragment: String) -> MTLRenderPipelineState? {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "liveVertex")
            descriptor.fragmentFunction = library.makeFunction(name: fragment)
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            return try? device.makeRenderPipelineState(descriptor: descriptor)
        }
        let one = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 1, height: 1, mipmapped: false)
        guard let layer = pipeline("liveLayer"), let copy = pipeline("liveCopy"), let clear = device.makeTexture(descriptor: one) else { return nil }
        self.layer = layer
        self.copy = copy
        self.clear = clear
        clear.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: [UInt8](repeating: 0, count: 4), bytesPerRow: 4)
    }

    func purge() {
        spare = [:]
        filters = [:]
    }

    /// Where a texture lies: from its unit square to target pixels.
    private struct Place {
        var origin: SIMD2<Float>, right: SIMD2<Float>, down: SIMD2<Float>

        init(_ x: Float, _ y: Float, _ width: Float, _ height: Float) {
            origin = SIMD2(x, y)
            right = SIMD2(width, 0)
            down = SIMD2(0, height)
        }

        init(_ r: CGRect, _ t: CGAffineTransform) {
            let a = CGPoint(x: r.minX, y: r.minY).applying(t), b = CGPoint(x: r.maxX, y: r.minY).applying(t), c = CGPoint(x: r.minX, y: r.maxY).applying(t)
            origin = SIMD2(Float(a.x), Float(a.y))
            right = SIMD2(Float(b.x - a.x), Float(b.y - a.y))
            down = SIMD2(Float(c.x - a.x), Float(c.y - a.y))
        }

        /// The way back, for sampling: two rows of a 3 × 2 matrix.
        var inverse: (SIMD4<Float>, SIMD4<Float>) {
            let d = right.x * down.y - right.y * down.x
            let u = SIMD2(down.y, -down.x) / d, v = SIMD2(-right.y, right.x) / d
            return (SIMD4(u.x, u.y, -(u * origin).sum(), 0), SIMD4(v.x, v.y, -(v * origin).sum(), 0))
        }
    }

    /// Matches `LiveLayer` in the shader.
    private struct Uniforms {
        var origin: SIMD4<Float>, sides: SIMD4<Float>
        var picture: (SIMD4<Float>, SIMD4<Float>)
        var second = (SIMD4<Float>.zero, SIMD4<Float>.zero)
        var stillClip = (SIMD4<Float>.zero, SIMD4<Float>.zero)
        var movingClip = (SIMD4<Float>.zero, SIMD4<Float>.zero)
        var tint = SIMD4<Float>(0, 0, 0, 0)
        var target: SIMD2<Float>
        var alpha: Float = 1
        var blend: Int32 = 0
        var mode: Int32 = 0
        var clips: Int32 = 0

        init(_ place: Place, target: SIMD2<Float>) {
            origin = SIMD4(place.origin.x, place.origin.y, 0, 0)
            sides = SIMD4(place.right.x, place.right.y, place.down.x, place.down.y)
            picture = place.inverse
            self.target = target
        }
    }
    private enum Mode: Int32 { case picture, shadow, cutShadow, backdrop }

    private func target(_ width: Int, _ height: Int) -> MTLTexture? {
        let size = SIMD2(width, height)
        if let texture = spare[size]?.popLast() { return texture }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead, .shaderWrite]
        desc.storageMode = .private
        return device.makeTexture(descriptor: desc)
    }

    private func recycle(_ texture: MTLTexture) { spare[SIMD2(texture.width, texture.height), default: []].append(texture) }

    /// Draws `scene` as seen by `frame`, its moving layers taken from where they were drawn by
    /// `motion`, in page units. False if the GPU ran out of something.
    func encode(_ scene: LiveScene, motion: CGAffineTransform, frame: PreviewFrame, into drawable: MTLTexture, command: MTLCommandBuffer) -> Bool {
        let pad = scene.reach
        // Halving for wide blurs comes out even.
        func even(_ v: Int) -> Int { (v + 63) / 64 * 64 }
        let width = even(drawable.width + 2 * pad), height = even(drawable.height + 2 * pad)
        let whole = Place(0, 0, Float(width), Float(height))
        let size = SIMD2(Float(width), Float(height))
        let scale = scene.scale

        let toTarget = CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: -frame.origin.x * scale + CGFloat(pad), ty: -frame.origin.y * scale + CGFloat(pad))
        func place(_ p: LiveScene.Picture) -> Place { Place(p.bounds, p.moves ? motion.concatenating(toTarget) : toTarget) }

        guard let root = target(width, height) else { return false }
        // Those that are done with once the pass being written is over.
        var layers: [MTLTexture] = [root], done: [MTLTexture] = []
        defer { (layers + done).forEach(recycle) }
        var encoder: MTLRenderCommandEncoder?
        func close() {
            encoder?.endEncoding()
            encoder = nil
            done.forEach(recycle)
            done = []
        }
        func open(_ load: MTLLoadAction) -> Bool {
            if encoder != nil { return true }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = layers.last
            pass.colorAttachments[0].loadAction = load
            // Where the bottom picture ends, the page goes on.
            let bg = scene.background
            pass.colorAttachments[0].clearColor = layers.count > 1 ? MTLClearColorMake(0, 0, 0, 0) : MTLClearColorMake(bg.r, bg.g, bg.b, bg.a)
            pass.colorAttachments[0].storeAction = .store
            encoder = command.makeRenderCommandEncoder(descriptor: pass)
            encoder?.setRenderPipelineState(layer)
            return encoder != nil
        }

        func draw(_ op: LiveScene.Op, _ mode: Mode, _ texture: MTLTexture, at rect: Place, second: MTLTexture? = nil,
                  secondAt: Place? = nil, tint: RGBA? = nil) -> Bool {
            var u = Uniforms(rect, target: size)
            u.alpha = Float(op.alpha)
            u.blend = Int32(BlendMode.allCases.firstIndex(of: op.blend) ?? 0)
            u.mode = mode.rawValue
            if let secondAt { u.second = secondAt.inverse }
            if let tint { u.tint = SIMD4(Float(tint.r), Float(tint.g), Float(tint.b), Float(tint.a)) }
            // An empty clip lets nothing through.
            for clip in [op.stillClip, op.movingClip].compactMap({ $0 }) where clip.texture == nil { return true }
            if let clip = op.stillClip { u.stillClip = place(clip).inverse; u.clips |= 1 }
            if let clip = op.movingClip { u.movingClip = place(clip).inverse; u.clips |= 2 }
            guard open(.load), let encoder else { return false }
            encoder.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            encoder.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            encoder.setFragmentTexture(texture, index: 0)
            encoder.setFragmentTexture(second ?? clear, index: 1)
            encoder.setFragmentTexture(op.stillClip?.texture ?? clear, index: 2)
            encoder.setFragmentTexture(op.movingClip?.texture ?? clear, index: 3)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            return true
        }

        guard open(.clear) else { return false }
        for op in scene.ops {
            switch op.kind {
            case .picture(let p):
                guard let texture = p.texture else { continue }
                guard draw(op, .picture, texture, at: place(p)) else { return false }
            case .begin:
                close()
                guard let texture = target(width, height) else { return false }
                layers.append(texture)
                guard open(.clear) else { return false }
            case .end(let shows):
                close()
                guard layers.count > 1 else { return false }
                let texture = layers.removeLast()
                done.append(texture)
                guard !shows || draw(op, .picture, texture, at: whole) else { return false }
            case .blur(let sigma):
                close()
                guard let blurred = blur(layers[layers.count - 1], sigma: Float(sigma * scale), edges: .zero, command) else { return false }
                if blurred !== layers[layers.count - 1] { recycle(layers[layers.count - 1]) }
                layers[layers.count - 1] = blurred
            case let .shadow(sigma, color, offset, turns, inner, shape):
                close()
                guard layers.count > 1, let blurred = blur(layers[layers.count - 1], sigma: Float(sigma * scale), edges: .zero, command) else { return false }
                let content = layers.removeLast()
                defer { layers.append(content) }
                if blurred !== content { done.append(blurred) }
                let delta = turns ? CGSize(width: offset.width * motion.a + offset.height * motion.c, height: offset.width * motion.b + offset.height * motion.d) : offset
                let moved = Place(Float(delta.width * scale), Float(delta.height * scale), Float(width), Float(height))
                let drawn = switch (inner, shape) {
                case (true, nil): draw(op, .cutShadow, content, at: whole, second: blurred, secondAt: moved, tint: color)
                // Outside of the shape there is nothing to see, or nothing but the shadow.
                case (true, let shape?): shape.texture.map { draw(op, .cutShadow, $0, at: place(shape), second: blurred, secondAt: moved, tint: color) } ?? true
                case (false, nil): draw(op, .shadow, blurred, at: moved, tint: color)
                case (false, let shape?): draw(op, .cutShadow, blurred, at: moved, second: shape.texture, secondAt: shape.texture == nil ? whole : place(shape), tint: color)
                }
                guard drawn else { return false }
                close()
            case let .backdrop(shape, sigma):
                close()
                guard let mask = shape.texture else { continue }
                guard let blurred = blur(layers[layers.count - 1], sigma: Float(sigma * scale), edges: .clamp, command) else { return false }
                if blurred !== layers[layers.count - 1] { done.append(blurred) }
                guard draw(op, .backdrop, mask, at: place(shape), second: blurred, secondAt: whole) else { return false }
            }
        }
        close()

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let last = command.makeRenderCommandEncoder(descriptor: pass) else { return false }
        var u = Uniforms(Place(0, 0, Float(drawable.width), Float(drawable.height)), target: SIMD2(Float(drawable.width), Float(drawable.height)))
        u.tint = SIMD4(Float(pad), Float(pad), 0, 0)
        last.setRenderPipelineState(copy)
        last.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        last.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        last.setFragmentTexture(root, index: 0)
        last.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        last.endEncoding()
        return true
    }

    /// A wide blur keeps no detail, so it is done at half the size, or half of that, and so on.
    private func blur(_ source: MTLTexture, sigma: Float, edges: MPSImageEdgeMode, _ command: MTLCommandBuffer) -> MTLTexture? {
        guard sigma >= 0.3 else { return source }
        let whole = source
        var source = source, sigma = sigma, halvings = 0
        while sigma > 12, halvings < 5 {
            guard let half = target(source.width / 2, source.height / 2) else { return nil }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = half
            pass.colorAttachments[0].loadAction = .dontCare
            pass.colorAttachments[0].storeAction = .store
            guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return nil }
            var u = Uniforms(Place(0, 0, Float(half.width), Float(half.height)), target: SIMD2(Float(half.width), Float(half.height)))
            u.mode = 1
            encoder.setRenderPipelineState(copy)
            encoder.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            encoder.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            encoder.setFragmentTexture(source, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            encoder.endEncoding()
            if source !== whole { recycle(source) }
            source = half
            sigma /= 2
            halvings += 1
        }
        guard let out = target(source.width, source.height) else { return nil }
        defer { if source !== whole { recycle(source) } }
        let filter = filters[sigma] ?? MPSImageGaussianBlur(device: device, sigma: sigma)
        if filters.count > 32 { filters = [:] }
        filters[sigma] = filter
        filter.edgeMode = edges
        filter.encode(commandBuffer: command, sourceTexture: source, destinationTexture: out)
        return out
    }

    /// Blending reads what is already there, so every mode is worked out here just as Quartz does.
    static let shader = """
    struct LiveLayer {
        float4 origin, sides;
        float4 picture[2], second[2], stillClip[2], movingClip[2];
        float4 tint;
        float2 target;
        float alpha;
        int blend, mode, clips;
    };
    struct LiveVertex { float4 position [[position]]; };
    vertex LiveVertex liveVertex(uint id [[vertex_id]], constant LiveLayer& u [[buffer(0)]]) {
        float2 p = u.origin.xy + float(id & 1) * u.sides.xy + float(id >> 1) * u.sides.zw;
        return {float4(p.x / u.target.x * 2 - 1, 1 - p.y / u.target.y * 2, 0, 1)};
    }
    static float4 liveSample(texture2d<float> t, constant float4* m, float2 p) {
        constexpr sampler s(filter::linear, address::clamp_to_zero);
        return t.sample(s, float2(dot(m[0].xyz, float3(p, 1)), dot(m[1].xyz, float3(p, 1))));
    }
    static float liveLum(float3 c) { return dot(c, float3(0.3, 0.59, 0.11)); }
    static float3 liveSetLum(float3 c, float l) {
        c += l - liveLum(c);
        float n = min3(c.r, c.g, c.b), x = max3(c.r, c.g, c.b);
        if (n < 0) c = l + (c - l) * l / (l - n);
        if (x > 1) c = l + (c - l) * (1 - l) / (x - l);
        return c;
    }
    static float liveSat(float3 c) { return max3(c.r, c.g, c.b) - min3(c.r, c.g, c.b); }
    static float3 liveSetSat(float3 c, float s) {
        float n = min3(c.r, c.g, c.b), x = max3(c.r, c.g, c.b);
        return x > n ? (c - n) * s / (x - n) : float3(0);
    }
    static float3 liveHard(float3 b, float3 s) { return select(1 - 2 * (1 - b) * (1 - s), 2 * b * s, s <= 0.5); }
    static float3 liveMix(int mode, float3 b, float3 s) {
        switch (mode) {
        case 1: return b * s;
        case 2: return b + s - b * s;
        case 3: return liveHard(s, b);
        case 4: return min(b, s);
        case 5: return max(b, s);
        // Not held to 0...1 until composited.
        case 6: return select(b / max(1 - s, 1e-6), float3(0), b <= 0);
        case 7: return select(1 - (1 - b) / max(s, 1e-6), float3(1), b >= 1);
        case 8: return (1 - 2 * s) * b * b + 2 * b * s;
        case 9: return liveHard(b, s);
        case 10: return abs(b - s);
        case 11: return b + s - 2 * b * s;
        case 12: return liveSetLum(liveSetSat(s, liveSat(b)), liveLum(b));
        case 13: return liveSetLum(liveSetSat(b, liveSat(s)), liveLum(b));
        case 14: return liveSetLum(s, liveLum(b));
        case 15: return liveSetLum(b, liveLum(s));
        default: return s;
        }
    }
    /// Colours are premultiplied throughout.
    static float4 liveBlend(int mode, float4 b, float4 s) {
        if (mode == 0) return s + b * (1 - s.a);
        if (mode == 16) return min(b + s, 1);
        if (mode == 17) {
            float a = min(b.a + s.a, 1.0);
            return float4(max(a - ((b.a - b.rgb) + (s.a - s.rgb)), 0), a);
        }
        float3 cb = b.a > 0 ? min(b.rgb / b.a, 1) : float3(0), cs = s.a > 0 ? min(s.rgb / s.a, 1) : float3(0);
        float3 c = (1 - s.a) * b.rgb + (1 - b.a) * s.rgb + s.a * b.a * liveMix(mode, cb, cs);
        float a = s.a + b.a - s.a * b.a;
        return float4(clamp(c, 0.0, a), a);
    }
    fragment float4 liveLayer(LiveVertex in [[stage_in]], float4 below [[color(0)]], constant LiveLayer& u [[buffer(0)]],
                              texture2d<float> picture [[texture(0)]], texture2d<float> second [[texture(1)]],
                              texture2d<float> stillClip [[texture(2)]], texture2d<float> movingClip [[texture(3)]]) {
        float2 p = in.position.xy;
        float k = u.alpha;
        if (u.clips & 1) k *= liveSample(stillClip, u.stillClip, p).a;
        if (u.clips & 2) k *= liveSample(movingClip, u.movingClip, p).a;
        float4 c = liveSample(picture, u.picture, p);
        if (u.mode == 3) {
            float a = c.a * k;
            return mix(below, liveSample(second, u.second, p), a);
        }
        if (u.mode == 1) c = float4(u.tint.rgb, 1) * u.tint.a * c.a;
        if (u.mode == 2) c = float4(u.tint.rgb, 1) * u.tint.a * c.a * (1 - liveSample(second, u.second, p).a);
        return liveBlend(u.blend, below, c * k);
    }
    fragment float4 liveCopy(LiveVertex in [[stage_in]], constant LiveLayer& u [[buffer(0)]], texture2d<float> picture [[texture(0)]]) {
        if (u.mode == 1) {
            constexpr sampler s(filter::linear, address::clamp_to_edge);
            return picture.sample(s, in.position.xy / u.target);
        }
        return picture.read(uint2(in.position.xy + u.tint.xy));
    }
    """
}
