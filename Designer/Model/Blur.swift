import CoreGraphics
import Foundation

/// A Figma-style blur. A layer carries at most one of each kind, so `Node` stores them as two
/// optional fields: older documents, which lack the keys, still decode, and "at most one" needs
/// no runtime check.
nonisolated struct Blur: Codable, Equatable, Sendable {
    /// Figma's blur amount. The Gaussian's standard deviation is half of it, which is also how
    /// `Shadow.blur` is interpreted, so a blur and a shadow of the same value spread equally.
    var radius: Double = 4
    var isEnabled = true
    /// A progressive blur: `radius` at the ramp's start point, `endRadius` at its end point.
    /// Nil is a uniform blur. Optional so older documents still decode.
    var ramp: BlurRamp?

    /// The larger of the two ends of a progressive blur.
    var maxRadius: Double { max(radius, ramp?.endRadius ?? 0) }
    var isProgressive: Bool { ramp != nil }
    func scaled(by k: Double) -> Blur { var b = self; b.radius *= k; b.ramp = ramp?.scaled(by: k); return b }

    /// Standard deviation in page units.
    var sigma: CGFloat { CGFloat(radius) / 2 }
    /// How far the blur reaches past the shape: three standard deviations.
    var reach: CGFloat { CGFloat(maxRadius) * 1.5 }
    var isActive: Bool { isEnabled && maxRadius > 0 }
}

extension Node {
    /// Blurs the whole layer: fill, stroke, shadows and, for containers, their content.
    nonisolated var activeLayerBlur: Blur? {
        guard let b = layerBlur, b.isActive else { return nil }
        return b
    }

    /// Blurs what lies behind the layer, inside its shape.
    nonisolated var activeBackgroundBlur: Blur? {
        guard supportsBackgroundBlur, let b = backgroundBlur, b.isActive else { return nil }
        return b
    }

    /// The backdrop is clipped to the layer's shape, so the layer needs an area: groups have no
    /// shape of their own and open lines and paths enclose nothing.
    nonisolated var supportsBackgroundBlur: Bool {
        guard kind != .group else { return false }
        return !(isPathBased && !(path?.closed ?? false))
    }

    nonisolated var blurReach: CGFloat {
        max(activeLayerBlur?.reach ?? 0, activeBackgroundBlur?.reach ?? 0, activeTexture?.reach ?? 0, contentShadowReach)
    }

    /// The shadows of a group or unfilled frame are cast by what is in it, so a change to a child shows up
    /// wherever its shadow falls.
    nonisolated private var contentShadowReach: CGFloat {
        guard kind.isContainer, !isBoolean, shadowsFollowContent else { return 0 }
        return shadows.reduce(0) { $1.isEnabled ? max($0, reach(of: $1)) : $0 }
    }

    /// How far from its caster a shadow can land.
    nonisolated func reach(of s: Shadow) -> CGFloat {
        let d = pageOffset(for: s)
        return Blur(radius: s.blur).reach + max(abs(d.width), abs(d.height))
    }

    nonisolated var hasBlur: Bool { activeLayerBlur != nil || activeBackgroundBlur != nil }
}

extension DesignDocument {
    /// The widest blur reach of any layer. A change can alter pixels this far from itself, as
    /// the content of a blurred container or the backdrop of a frosted layer, so damage
    /// regions are grown by it.
    nonisolated var blurReach: CGFloat {
        nodes.values.reduce(0) { max($0, $1.blurReach) }
    }
}
