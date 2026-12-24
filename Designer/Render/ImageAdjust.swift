import AppKit
import CoreImage

/// Applies `ImageAdjustments` and a quarter-turn to a bitmap with Core Image.
nonisolated enum ImageAdjuster {
    private static let context = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
        .outputColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
    ])

    /// The adjusted picture, rotated clockwise by `rotation` (0/90/180/270) and shrunk so its
    /// longer side is at most `maxPixel`. Nil if Core Image fails.
    static func apply(_ image: CGImage, _ adjust: ImageAdjustments, rotation: Int, maxPixel: Int) -> CGImage? {
        var ci = CIImage(cgImage: image)
        let longest = CGFloat(max(image.width, image.height))
        if longest > CGFloat(maxPixel), maxPixel > 0 {
            let k = CGFloat(maxPixel) / longest
            ci = ci.samplingLinear().transformed(by: CGAffineTransform(scaleX: k, y: k))
        }
        ci = rotated(ci, degrees: rotation)
        ci = adjusted(ci, adjust.clamped)
        let extent = ci.extent.integral
        guard extent.width >= 1, extent.height >= 1 else { return nil }
        return context.createCGImage(ci, from: extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }

    private static func rotated(_ ci: CIImage, degrees: Int) -> CIImage {
        // Core Image's y axis points up, so a clockwise quarter turn is a negative rotation.
        let turns = ((degrees / 90) % 4 + 4) % 4
        guard turns != 0 else { return ci }
        let r = CGAffineTransform(rotationAngle: -CGFloat(turns) * .pi / 2)
        let out = ci.transformed(by: r)
        return out.transformed(by: CGAffineTransform(translationX: -out.extent.minX, y: -out.extent.minY))
    }

    /// Exposure and contrast (−1…1) of one encoded channel value (0…1), as Figma shows them.
    ///
    /// Fitted to pictures rendered by Figma at a dozen settings, to within a few 8-bit levels.
    /// Both work on linear light: contrast steepens the picture around a dark grey, and exposure
    /// is worth five stops at full strength. Brightening rolls off towards white rather than
    /// clipping, so highlights keep their shape.
    static func light(_ x: Double, exposure: Double, contrast: Double) -> Double {
        light(x, gain: Gain(exposure: exposure), contrast: contrast)
    }

    private static func light(_ x: Double, gain: Gain, contrast: Double) -> Double {
        let pivot = 0.11
        var v = x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
        if contrast != 0, v > 0 { v = pivot * pow(v / pivot, 1 + contrast) }
        v = min(max(gain.apply(v), 0), 1)
        return v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055
    }

    /// Multiplies linear light. A gain above one follows 1 − e^(−bx), scaled to keep white
    /// white, with `b` chosen so that the darkest tones get the whole gain.
    private struct Gain {
        let factor: Double
        private var b = 0.0

        init(exposure: Double) {
            factor = pow(2, exposure * 5)
            guard factor > 1.0001 else { return }
            var low = 0.0, high = factor + 1
            for _ in 0..<50 {
                let mid = (low + high) / 2
                if mid / (1 - exp(-mid)) < factor { low = mid } else { high = mid }
            }
            b = high
        }

        func apply(_ v: Double) -> Double {
            b > 0 ? (1 - exp(-b * min(v, 1))) / (1 - exp(-b)) : v * factor
        }
    }

    /// The whole curve for every 8-bit level, as `CIColorCurves` wants it: RGB floats.
    /// Highlights and shadows go by the picture's own tones, so they come first.
    private static func lightCurve(_ a: ImageAdjustments) -> Data {
        let gain = Gain(exposure: a.exposure / 100)
        let floats = (0..<256).flatMap { i -> [Float] in
            let toned = tone(Double(i) / 255, highlights: a.highlights / 100, shadows: a.shadows / 100)
            let v = Float(light(toned, gain: gain, contrast: a.contrast / 100))
            return [v, v, v]
        }
        return floats.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// The tone adjustment of one channel value (0…1) for highlights and shadows in −1…1:
    /// shadows lift or sink the darks, highlights the brights, and black and white stay put.
    static func tone(_ x: Double, highlights h: Double, shadows s: Double) -> Double {
        func smooth(_ e0: Double, _ e1: Double, _ v: Double) -> Double {
            let t = min(max((v - e0) / (e1 - e0), 0), 1)
            return t * t * (3 - 2 * t)
        }
        let shadow = s * 0.25 * (1 - x) * (1 - x) * smooth(0, 0.12, x)
        let highlight = h * 0.25 * x * x * x * x * (1 - smooth(0.88, 1, x))
        return min(max(x + shadow + highlight, 0), 1)
    }

    /// The filter chain: tone, contrast and exposure as one curve, then saturation and white balance.
    static func adjusted(_ input: CIImage, _ a: ImageAdjustments) -> CIImage {
        var ci = input
        if a.exposure != 0 || a.contrast != 0 || a.highlights != 0 || a.shadows != 0 {
            ci = ci.applyingFilter("CIColorCurves", parameters: [
                "inputCurvesData": lightCurve(a),
                "inputCurvesDomain": CIVector(x: 0, y: 1),
                "inputColorSpace": CGColorSpace(name: CGColorSpace.sRGB)!,
            ])
        }
        if a.saturation != 0 {
            ci = ci.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1 + a.saturation / 100])
        }
        if a.temperature != 0 || a.tint != 0 {
            // The "neutral" is the light the picture is assumed to be shot in: a hotter source
            // makes the result warmer (+ temperature), a source tinted green makes it magenta (+ tint).
            ci = ci.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: 6500 + a.temperature / 100 * 2500, y: a.tint / 100 * 100),
                "inputTargetNeutral": CIVector(x: 6500, y: 0),
            ])
        }
        return ci
    }
}

/// Adjusted and rotated pictures for image fills, so a frame never re-filters the bitmap.
/// Entries are keyed by asset, adjustments, rotation and a power-of-two size bucket, and charged
/// by pixel count.
nonisolated enum ImageAdjustCache {
    struct Key: Hashable {
        let asset: UUID
        let adjust: ImageAdjustments
        let rotation: Int
        let bucket: Int
    }

    private final class Entry {
        let picture: ImageCache.Picture
        init(_ p: ImageCache.Picture) { picture = p }
    }

    private static let cache: NSCache<KeyBox, Entry> = {
        let cache = NSCache<KeyBox, Entry>()
        cache.totalCostLimit = 128 * 1024 * 1024
        cache.countLimit = 64
        return cache
    }()

    private final class KeyBox: NSObject {
        let key: Key
        init(_ key: Key) { self.key = key }
        override var hash: Int { key.hashValue }
        override func isEqual(_ object: Any?) -> Bool { (object as? KeyBox)?.key == key }
    }

    /// Cache hits and misses since launch (or `resetCounters()`), for tests.
    private static let counterLock = NSLock()
    nonisolated(unsafe) private static var counts = (hits: 0, misses: 0)
    static var hits: Int { counterLock.withLock { counts.hits } }
    static var misses: Int { counterLock.withLock { counts.misses } }
    static func resetCounters() { counterLock.withLock { counts = (0, 0) } }
    static func removeAll() { cache.removeAllObjects() }

    /// The smallest power of two ≥ `pixels`, within 256…`native`, so small zoom changes share an
    /// entry and an upscaled picture is never generated.
    static func bucket(pixels: CGFloat, native: Int) -> Int {
        var b = 256
        while CGFloat(b) < pixels && b < 16384 { b *= 2 }
        return max(1, min(b, native))
    }

    /// The picture for an image fill, adjusted and rotated, large enough for `pixels` on screen.
    /// `size` stays in the unrotated picture's points, turned with it.
    static func picture(_ ref: UUID, adjust: ImageAdjustments, rotation: Int, pixels: CGFloat, in doc: DesignDocument) -> ImageCache.Picture? {
        // Start from a reduced copy when the picture is shown small: no full decode per size.
        guard let base = ImageCache.picture(ref, in: doc, pixels: pixels) else { return nil }
        let native = max(base.image.width, base.image.height)
        let key = Key(asset: ref, adjust: adjust.clamped, rotation: ((rotation / 90) % 4 + 4) % 4 * 90, bucket: bucket(pixels: pixels, native: native))
        let box = KeyBox(key)
        if let hit = cache.object(forKey: box) { counterLock.withLock { counts.hits += 1 }; return hit.picture }
        counterLock.withLock { counts.misses += 1 }
        guard let image = ImageAdjuster.apply(base.image, key.adjust, rotation: key.rotation, maxPixel: key.bucket) else { return nil }
        let turned = key.rotation == 90 || key.rotation == 270
        let size = turned ? CGSize(width: base.size.height, height: base.size.width) : base.size
        let picture = ImageCache.Picture(image: image, size: size)
        cache.setObject(Entry(picture), forKey: box, cost: image.width * image.height * 4)
        return picture
    }
}
