import CoreGraphics
import Foundation

/// Where a progressive blur gets sharper or softer. A blur with a ramp has its `radius` at the
/// start point and `endRadius` at the end point; both points are fractions of the layer's box
/// (0…1 across and down, in the layer's own space, so they follow rotation and flips).
nonisolated struct BlurRamp: Codable, Equatable, Sendable {
    var endRadius: Double = 24
    var start = CGPoint(x: 0.5, y: 0)
    var end = CGPoint(x: 0.5, y: 1)

    func scaled(by k: Double) -> BlurRamp { var r = self; r.endRadius *= k; return r }
}

/// Grain painted over a layer's fill, inside its shape.
nonisolated struct NoiseEffect: Codable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case mono, duo, multicolor
        var title: String {
            switch self { case .mono: "Mono"; case .duo: "Duo"; case .multicolor: "Multicolor" }
        }
    }
    var kind: Kind = .mono
    /// One grain's edge, in page units.
    var size: Double = 1
    /// The share of grains that are painted, 0…1.
    var density: Double = 0.5
    var opacity: Double = 0.25
    /// Mono's grain, and Duo's first colour.
    var color = RGBA(0, 0, 0)
    /// Duo's second colour.
    var secondColor = RGBA(1, 1, 1)
    /// Different seeds give different, equally deterministic patterns.
    var seed: Int = 1
    var isEnabled = true

    var isActive: Bool { isEnabled && opacity > 0 && density > 0 && size > 0 }
    func scaled(by k: Double) -> NoiseEffect { var n = self; n.size *= k; return n }
}

/// A rough, grainy displacement of the layer's edges and content.
nonisolated struct TextureEffect: Codable, Equatable, Sendable {
    /// The grain of the displacement map, in page units.
    var size: Double = 2
    /// The farthest a pixel moves, in page units.
    var radius: Double = 3
    /// Keep the result inside the layer's own shape, so the edge doesn't grow.
    var clipToShape = true
    var seed: Int = 1
    var isEnabled = true

    var isActive: Bool { isEnabled && radius > 0 && size > 0 }
    /// How far the effect can paint past the shape.
    var reach: CGFloat { isActive && !clipToShape ? CGFloat(radius) + 1 : 0 }
    func scaled(by k: Double) -> TextureEffect { var t = self; t.size *= k; t.radius *= k; return t }
}

/// The effects that shape a layer's surface rather than cast from it. One optional field on
/// `Node` holds them all, so older documents still decode and the copy / style / override code
/// carries a single value.
nonisolated struct SurfaceEffects: Codable, Equatable, Sendable {
    var noise: NoiseEffect?
    var texture: TextureEffect?

    var isEmpty: Bool { noise == nil && texture == nil }
    func scaled(by k: Double) -> SurfaceEffects {
        SurfaceEffects(noise: noise?.scaled(by: k), texture: texture?.scaled(by: k))
    }
}

extension Optional where Wrapped == SurfaceEffects {
    /// Edits one of the effects and drops the container once it is empty.
    nonisolated mutating func edit(_ body: (inout SurfaceEffects) -> Void) {
        var s = self ?? SurfaceEffects()
        body(&s)
        self = s.isEmpty ? nil : s
    }
}

extension Node {
    /// Noise paints over a shape's fill; groups and text have none to paint over.
    nonisolated var supportsNoise: Bool {
        guard kind != .group, kind != .text else { return false }
        return !(isPathBased && !(path?.closed ?? false))
    }
    nonisolated var activeNoise: NoiseEffect? {
        guard supportsNoise, let n = surfaceEffects?.noise, n.isActive else { return nil }
        return n
    }
    nonisolated var activeTexture: TextureEffect? {
        guard let t = surfaceEffects?.texture, t.isActive else { return nil }
        return t
    }
    /// Does the layer need more than a plain vector draw? Metal's fast path leaves these to Quartz.
    nonisolated var hasSurfaceEffects: Bool { activeNoise != nil || activeTexture != nil }
}
