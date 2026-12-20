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
        let inv = m.inverted()
        let kind = paint.kind
        let sx = size.width / CGFloat(width), sy = size.height / CGFloat(height)
        for j in 0..<height {
            let y = (CGFloat(j) + 0.5) * sy
            for i in 0..<width {
                let p = CGPoint(x: (CGFloat(i) + 0.5) * sx, y: y).applying(inv)
                let t = GradientMath.parameter(kind, unit: p)
                out[j * width + i] = lut[min(max(Int((t * Double(lutSize - 1)).rounded()), 0), lutSize - 1)]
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
        let rectWidth: Double, rectHeight: Double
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
                      width: w, height: h, rectWidth: size.width, rectHeight: size.height)
        let box = KeyBox(key)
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
