import Accelerate
import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Angular and diamond gradients have no Quartz shading, so they are generated as a bitmap of the
/// layer's local rect and drawn into it. The bitmap is cached per paint, rect and size bucket, so
/// a frame costs one image draw; PDF embeds it and SVG export wraps it in a `<pattern>`.
nonisolated enum GradientRaster {
    /// A fixed-size ramp of the stops, premultiplied RGBA, so each pixel is a table lookup.
    static let lutSize = 1024

    static func lookupTable(_ stops: [GradientStop]) -> [UInt32] {
        let sorted = stops.sorted { $0.position < $1.position }
        return (0..<lutSize).map { i in
            let c = GradientMath.color(sorted, at: Double(i) / Double(lutSize - 1))
            func byte(_ v: Double) -> UInt32 { UInt32((min(max(v, 0), 1) * 255).rounded()) }
            let a = c.a
            // Little-endian RGBA bytes in a UInt32: red is the lowest byte.
            return byte(c.r * a) | byte(c.g * a) << 8 | byte(c.b * a) << 16 | byte(a) << 24
        }
    }

    /// Premultiplied RGBA pixels of the paint over a layer of `size`, `width × height` pixels,
    /// rows from the top.
    static func pixels(_ paint: Paint, size: CGSize, width: Int, height: Int) -> [UInt32] {
        var out = [UInt32](repeating: 0, count: width * height)
        let lut = lookupTable(paint.gradientStops)
        guard let m = GradientMath.matrix(paint.resolvedHandles(size: size), size: size) else {
            let last = lut[lut.count - 1]
            return out.map { _ in last }
        }
        let inv = m.inverted(), sx = size.width / CGFloat(width), sy = size.height / CGFloat(height)
        let n = vDSP_Length(width)
        var count = Int32(width)
        // Row by row: positions in the gradient's unit space, then along the ramp, then colours.
        var x = [Float](repeating: 0, count: width), y = x, t = x
        var stepX = Float(inv.a * sx), stepY = Float(inv.b * sx)
        lut.withUnsafeBytes { ramp in
            out.withUnsafeMutableBytes { pixels in
                let ramp = ramp.bindMemory(to: Float.self).baseAddress!, pixels = pixels.bindMemory(to: Float.self).baseAddress!
                for j in 0..<height {
                    let first = CGPoint(x: 0.5 * sx, y: (CGFloat(j) + 0.5) * sy).applying(inv)
                    var startX = Float(first.x), startY = Float(first.y)
                    vDSP_vramp(&startX, &stepX, &x, 1, n)
                    vDSP_vramp(&startY, &stepY, &y, 1, n)
                    switch paint.kind {
                    case .angular:
                        vvatan2f(&t, y, x, &count)
                        var turn = Float(1 / (2 * Double.pi))
                        vDSP_vsmul(t, 1, &turn, &t, 1, n)
                        // Counted from 0, not from half a turn back.
                        vvfloorf(&x, t, &count)
                        vDSP_vsub(x, 1, t, 1, &t, 1, n)
                    case .diamond:
                        vDSP_vabs(x, 1, &x, 1, n)
                        vDSP_vabs(y, 1, &y, 1, n)
                        vDSP_vadd(x, 1, y, 1, &t, 1, n)
                    default:
                        vDSP_vdist(x, 1, y, 1, &t, 1, n)
                    }
                    // The nearest entry of the ramp. Looking it up only copies, whatever the type.
                    var last = Float(lutSize - 1), half: Float = 0.5, low: Float = 0, high = Float(lutSize) - 0.5
                    vDSP_vsmsa(t, 1, &last, &half, &t, 1, n)
                    vDSP_vclip(t, 1, &low, &high, &t, 1, n)
                    vDSP_vindex(ramp, t, 1, pixels + j * width, 1, n)
                }
            }
        }
        return out
    }

    // MARK: Cache

    private struct Key: Hashable {
        let kind: PaintKind
        let stops: [StopKey]
        let handles: GradientHandles
        let width: Int, height: Int
    }

    private struct StopKey: Hashable {
        let p: Double, r: Double, g: Double, b: Double, a: Double
        init(_ s: GradientStop) { p = s.position; r = s.color.r; g = s.color.g; b = s.color.b; a = s.color.a }
    }

    private final class KeyBox: NSObject {
        let key: Key
        init(_ key: Key) { self.key = key }
        override var hash: Int { key.hashValue }
        override func isEqual(_ object: Any?) -> Bool { (object as? KeyBox)?.key == key }
    }

    private static let cache: NSCache<KeyBox, CGImage> = {
        let cache = NSCache<KeyBox, CGImage>()
        cache.totalCostLimit = 96 * 1024 * 1024
        cache.countLimit = 48
        return cache
    }()

    /// What some thread is generating right now. The tiles of a layer are drawn side by side and
    /// all need the same bitmap.
    private static let making = NSCondition()
    nonisolated(unsafe) private static var pending = Set<Key>()

    private static let counterLock = NSLock()
    nonisolated(unsafe) private static var counts = (hits: 0, misses: 0)
    static var hits: Int { counterLock.withLock { counts.hits } }
    static var misses: Int { counterLock.withLock { counts.misses } }
    static func resetCounters() { counterLock.withLock { counts = (0, 0) } }
    static func removeAll() { cache.removeAllObjects() }

    /// The longer side, in pixels, to generate for a layer shown at `pixels` on screen: a power of
    /// two from 64 to 1024.
    static func bucket(pixels: CGFloat) -> Int {
        var b = 64
        while CGFloat(b) < pixels && b < 1024 { b *= 2 }
        return b
    }

    /// The bitmap for a gradient paint over a layer of `size`, whose longer side is `bucket` pixels.
    static func image(_ paint: Paint, size: CGSize, bucket: Int) -> CGImage? {
        guard paint.kind.isRasterGradient, size.width > 0, size.height > 0 else { return nil }
        let long = max(size.width, size.height)
        let w = max(2, Int((size.width / long * CGFloat(bucket)).rounded()))
        let h = max(2, Int((size.height / long * CGFloat(bucket)).rounded()))
        let key = Key(kind: paint.kind, stops: paint.sortedStops.map(StopKey.init), handles: paint.resolvedHandles(size: size),
                      width: w, height: h)
        let box = KeyBox(key)
        making.withLock {
            while pending.contains(key) { making.wait() }
            if cache.object(forKey: box) == nil { pending.insert(key) }
        }
        defer {
            making.withLock {
                if pending.remove(key) != nil { making.broadcast() }
            }
        }
        if let hit = cache.object(forKey: box) { counterLock.withLock { counts.hits += 1 }; return hit }
        counterLock.withLock { counts.misses += 1 }
        let px = pixels(paint, size: size, width: w, height: h)
        let data = px.withUnsafeBufferPointer { Data(buffer: $0) }
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        cache.setObject(image, forKey: box, cost: w * h * 4)
        return image
    }

    /// PNG bytes of a bitmap (for SVG).
    static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
}
