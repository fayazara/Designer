import CoreGraphics
import Foundation

/// The four corner radii of a rectangle, frame or image. Nodes store this only when the
/// corners differ (`Node.cornerRadii`); otherwise `Node.cornerRadius` alone describes them,
/// which keeps old documents and every uniform-radius code path unchanged.
nonisolated struct CornerRadii: Codable, Equatable, Sendable {
    var topLeft: Double
    var topRight: Double
    var bottomRight: Double
    var bottomLeft: Double

    init(topLeft: Double, topRight: Double, bottomRight: Double, bottomLeft: Double) {
        self.topLeft = topLeft; self.topRight = topRight
        self.bottomRight = bottomRight; self.bottomLeft = bottomLeft
    }

    init(_ all: Double) { self.init(topLeft: all, topRight: all, bottomRight: all, bottomLeft: all) }

    /// The corner smoothing that matches Apple's continuous corners (the "iOS" mark).
    static let iOSSmoothing = 0.6

    var isUniform: Bool { topLeft == topRight && topRight == bottomRight && bottomRight == bottomLeft }
    var maxValue: Double { max(max(topLeft, topRight), max(bottomRight, bottomLeft)) }
    var isZero: Bool { maxValue <= 0 }

    /// In reading order: top-left, top-right, bottom-right, bottom-left.
    var all: [Double] { [topLeft, topRight, bottomRight, bottomLeft] }

    func scaled(by k: Double) -> CornerRadii {
        CornerRadii(topLeft: topLeft * k, topRight: topRight * k, bottomRight: bottomRight * k, bottomLeft: bottomLeft * k)
    }

    /// Figma-style clamping (the CSS rule): when two radii on one side add up to more than the
    /// side is long, every radius shrinks by the same factor, so shapes keep their proportions.
    /// A single radius therefore tops out at half the shorter side.
    func clamped(toWidth w: Double, height h: Double) -> CornerRadii {
        let r = CornerRadii(topLeft: max(0, topLeft.isFinite ? topLeft : 0), topRight: max(0, topRight.isFinite ? topRight : 0),
                            bottomRight: max(0, bottomRight.isFinite ? bottomRight : 0), bottomLeft: max(0, bottomLeft.isFinite ? bottomLeft : 0))
        var f = 1.0
        func limit(_ length: Double, _ sum: Double) { if sum > length && sum > 0 { f = min(f, length / sum) } }
        limit(w, r.topLeft + r.topRight)
        limit(w, r.bottomLeft + r.bottomRight)
        limit(h, r.topLeft + r.bottomLeft)
        limit(h, r.topRight + r.bottomRight)
        return f < 1 ? r.scaled(by: max(f, 0)) : r
    }
}

/// Stroke widths of the four sides of a rectangle, frame or image, in Figma's "individual
/// strokes". Stored on the node (`Node.strokeSides`), shared by all of its strokes.
nonisolated struct StrokeSides: Codable, Equatable, Sendable {
    var top: Double
    var right: Double
    var bottom: Double
    var left: Double

    init(top: Double, right: Double, bottom: Double, left: Double) {
        self.top = top; self.right = right; self.bottom = bottom; self.left = left
    }

    init(_ all: Double) { self.init(top: all, right: all, bottom: all, left: all) }

    var maxValue: Double { max(max(top, right), max(bottom, left)) }
    var isUniform: Bool { top == right && right == bottom && bottom == left }
    var isZero: Bool { maxValue <= 0 }

    func scaled(by k: Double) -> StrokeSides {
        StrokeSides(top: top * k, right: right * k, bottom: bottom * k, left: left * k)
    }

    /// The preset the inspector shows: which sides are on, when they all share one width.
    enum Preset: String, CaseIterable, Sendable {
        case all, top, bottom, left, right, custom

        var title: String {
            switch self {
            case .all: "All sides"
            case .top: "Top"
            case .bottom: "Bottom"
            case .left: "Left"
            case .right: "Right"
            case .custom: "Custom"
            }
        }
    }

    /// `width` on the named sides, nothing on the others.
    static func preset(_ preset: Preset, width: Double) -> StrokeSides {
        switch preset {
        case .all, .custom: StrokeSides(width)
        case .top: StrokeSides(top: width, right: 0, bottom: 0, left: 0)
        case .bottom: StrokeSides(top: 0, right: 0, bottom: width, left: 0)
        case .left: StrokeSides(top: 0, right: 0, bottom: 0, left: width)
        case .right: StrokeSides(top: 0, right: width, bottom: 0, left: 0)
        }
    }

    var preset: Preset {
        if isUniform { return .all }
        let on = [top > 0, right > 0, bottom > 0, left > 0]
        guard on.filter({ $0 }).count == 1, isOneWidth else { return .custom }
        return top > 0 ? .top : bottom > 0 ? .bottom : left > 0 ? .left : .right
    }

    private var isOneWidth: Bool { [top, right, bottom, left].filter { $0 > 0 }.allSatisfy { $0 == maxValue } }

    /// Sets the width of every side that is on, keeping the others off.
    func withActiveWidth(_ w: Double) -> StrokeSides {
        StrokeSides(top: top > 0 ? w : 0, right: right > 0 ? w : 0, bottom: bottom > 0 ? w : 0, left: left > 0 ? w : 0)
    }
}

extension NodeKind {
    /// Rectangles, frames and images can have their own corner radii and per-side strokes.
    nonisolated var supportsIndependentCorners: Bool { self == .rectangle || self == .frame || self == .image }
}

extension Node {
    /// The radii of the four corners (all equal unless `cornerRadii` is set).
    nonisolated var radii: CornerRadii {
        guard kind.supportsIndependentCorners, let r = cornerRadii else { return CornerRadii(cornerRadius) }
        return r
    }

    /// The corners clamped to the node's size, as they are drawn.
    nonisolated var effectiveRadii: CornerRadii { radii.clamped(toWidth: width, height: height) }

    /// Corner smoothing in effect, 0–1 (nil means the default Apple-style curve, shown as 60%).
    nonisolated var smoothing: Double { cornerSmoothing ?? CornerRadii.iOSSmoothing }

    /// Sets corner smoothing; the iOS value goes back to the default curve.
    nonisolated mutating func setCornerSmoothing(_ s: Double) {
        let v = min(max(s, 0), 1)
        cornerSmoothing = abs(v - CornerRadii.iOSSmoothing) < 0.005 ? nil : v
    }

    nonisolated var hasIndependentCorners: Bool { kind.supportsIndependentCorners && cornerRadii != nil }

    /// Whether the corners differ, on a box or along a path, so no single radius describes them.
    nonisolated var hasMixedCorners: Bool { hasIndependentCorners || (kind == .path && path?.hasPointRadii == true) }

    /// Sets one radius for every corner.
    nonisolated mutating func setCornerRadius(_ r: Double) {
        cornerRadius = r
        cornerRadii = nil
        if path?.hasPointRadii == true {
            for i in path!.points.indices { path!.points[i].cornerRadius = nil }
        }
    }

    /// Sets the four corners. Equal corners collapse to the plain uniform radius; otherwise
    /// `cornerRadius` follows the largest corner so "has any rounding" checks keep working.
    nonisolated mutating func setCornerRadii(_ r: CornerRadii) {
        if r.isUniform {
            setCornerRadius(r.topLeft)
        } else {
            cornerRadii = r
            cornerRadius = r.maxValue
        }
    }

    /// Per-side stroke widths in effect (only for the shapes that support them).
    nonisolated var activeStrokeSides: StrokeSides? {
        guard kind.supportsIndependentCorners, !isBoolean, let s = strokeSides else { return nil }
        return s
    }

    /// Sets per-side widths (nil goes back to one width). Every stroke's `width` follows the
    /// widest side, so outsets, hit areas and "has a stroke" checks stay right.
    nonisolated mutating func setStrokeSides(_ sides: StrokeSides?) {
        guard let sides else { strokeSides = nil; return }
        if sides.isUniform {
            strokeSides = nil
            for i in strokes.indices { strokes[i].width = sides.top }
        } else {
            strokeSides = sides
            for i in strokes.indices { strokes[i].width = sides.maxValue }
        }
    }
}
