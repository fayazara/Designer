import CoreGraphics
import Foundation

/// A (possibly elliptical) corner: horizontal and vertical radius.
nonisolated struct CornerArc: Equatable, Sendable {
    var rx: CGFloat
    var ry: CGFloat
    init(_ r: CGFloat) { rx = r; ry = r }
    init(rx: CGFloat, ry: CGFloat) { self.rx = rx; self.ry = ry }
    var isSharp: Bool { rx <= 0.001 || ry <= 0.001 }
}

nonisolated extension ShapeGeometry {
    /// The outline of a rectangle, frame or image: corners with Apple-style continuous
    /// smoothing, each with its own radius. Radii that don't fit shrink proportionally.
    /// `smoothing` (0–1) picks Figma-style corner smoothing; nil is the Apple-style curve.
    static func roundedRect(_ rect: CGRect, radii: CornerRadii, smoothing: Double? = nil) -> CGPath {
        let r = radii.clamped(toWidth: Double(rect.width), height: Double(rect.height))
        if r.isZero { return CGPath(rect: rect, transform: nil) }
        let corners = r.all.map { CornerArc(CGFloat($0)) }
        return roundedRect(rect, corners: corners, smooth: true, smoothing: smoothing.map { CGFloat($0) }, uniformFallback: r.isUniform)
    }

    /// Four corners in reading order (top-left, top-right, bottom-right, bottom-left). Radii are
    /// clamped to the rectangle first. `smooth` uses continuous corners: with `smoothing` nil, the
    /// Apple-style curve where it fits and circular/elliptical arcs for the whole shape otherwise;
    /// with a `smoothing` value, Figma-style smoothing that eases off per corner when space runs out.
    static func roundedRect(_ rect: CGRect, corners input: [CornerArc], smooth: Bool, smoothing: CGFloat? = nil,
                            uniformFallback: Bool = false) -> CGPath {
        guard input.count == 4, rect.width > 0, rect.height > 0 else { return CGPath(rect: rect, transform: nil) }
        var c = input.map { $0.isSharp ? CornerArc(0) : $0 }
        // CSS-style clamping, per axis.
        var f: CGFloat = 1
        func limit(_ length: CGFloat, _ sum: CGFloat) { if sum > length && sum > 0 { f = min(f, length / sum) } }
        limit(rect.width, c[0].rx + c[1].rx)
        limit(rect.width, c[3].rx + c[2].rx)
        limit(rect.height, c[0].ry + c[3].ry)
        limit(rect.height, c[1].ry + c[2].ry)
        if f < 1 { c = c.map { CornerArc(rx: $0.rx * f, ry: $0.ry * f) } }
        if c.allSatisfy({ $0.rx == 0 }) { return CGPath(rect: rect, transform: nil) }
        if smooth, let smoothing {
            let s = min(max(smoothing, 0), 1)
            return s <= 0.0001 ? circularRoundedRect(rect, c) : figmaSmoothedRect(rect, c, smoothing: s)
        }

        let reach: CGFloat = 1.528665
        let fits = reach * (c[0].rx + c[1].rx) <= rect.width && reach * (c[3].rx + c[2].rx) <= rect.width &&
            reach * (c[0].ry + c[3].ry) <= rect.height && reach * (c[1].ry + c[2].ry) <= rect.height
        if !(smooth && fits) {
            if uniformFallback { return CGPath(roundedRect: rect, cornerWidth: c[0].rx, cornerHeight: c[0].ry, transform: nil) }
            return circularRoundedRect(rect, c)
        }

        let path = CGMutablePath()
        // (dx1, dy1) points back along the incoming edge, (dx2, dy2) along the outgoing one.
        // l1 / l2 are the radii measured along those two edges.
        func corner(_ origin: CGPoint, _ dx1: CGFloat, _ dy1: CGFloat, _ dx2: CGFloat, _ dy2: CGFloat, _ l1: CGFloat, _ l2: CGFloat) {
            func p(_ a: CGFloat, _ b: CGFloat) -> CGPoint {
                CGPoint(x: origin.x + dx1 * a * l1 + dx2 * b * l2, y: origin.y + dy1 * a * l1 + dy2 * b * l2)
            }
            guard l1 > 0, l2 > 0 else { path.addLine(to: origin); return }
            path.addLine(to: p(reach, 0))
            path.addCurve(to: p(0.63149379, 0.07491139), control1: p(1.08849296, 0), control2: p(0.86840694, 0))
            path.addCurve(to: p(0.07491139, 0.63149379), control1: p(0.37282383, 0.16905956), control2: p(0.16905956, 0.37282383))
            path.addCurve(to: p(0, reach), control1: p(0, 0.86840694), control2: p(0, 1.08849296))
        }
        path.move(to: CGPoint(x: rect.minX + reach * c[0].rx, y: rect.minY))
        corner(CGPoint(x: rect.maxX, y: rect.minY), -1, 0, 0, 1, c[1].rx, c[1].ry)
        corner(CGPoint(x: rect.maxX, y: rect.maxY), 0, -1, -1, 0, c[2].ry, c[2].rx)
        corner(CGPoint(x: rect.minX, y: rect.maxY), 1, 0, 0, -1, c[3].rx, c[3].ry)
        corner(CGPoint(x: rect.minX, y: rect.minY), 0, 1, 1, 0, c[0].ry, c[0].rx)
        path.closeSubpath()
        return path
    }

    /// Figma's corner smoothing ("Desperately seeking squircles"): each corner is a circular arc
    /// of `90° × (1 − s)` between two cubics that stretch the curve to `(1 + s) × radius` along each
    /// edge. A corner whose stretch doesn't fit its share of an edge gets less smoothing, so the
    /// radius itself is always kept. `c` is already clamped so the radii fit.
    private static func figmaSmoothedRect(_ rect: CGRect, _ c: [CornerArc], smoothing s: CGFloat) -> CGPath {
        // How far a corner may reach along an edge of `length` it shares with a corner of radius `other`.
        func budget(_ r: CGFloat, _ other: CGFloat, _ length: CGFloat) -> CGFloat {
            guard r > 0 else { return 0 }
            return max(length * r / (r + other), length - (1 + s) * other)
        }
        func fit(_ l1: CGFloat, _ b1: CGFloat, _ l2: CGFloat, _ b2: CGFloat) -> CGFloat {
            guard l1 > 0, l2 > 0 else { return 0 }
            return max(0, min(s, b1 / l1 - 1, b2 / l2 - 1))
        }
        let w = rect.width, h = rect.height
        // Smoothing per corner, reading order; incoming edge first (as the corners are drawn).
        let k = [
            fit(c[0].ry, budget(c[0].ry, c[3].ry, h), c[0].rx, budget(c[0].rx, c[1].rx, w)),
            fit(c[1].rx, budget(c[1].rx, c[0].rx, w), c[1].ry, budget(c[1].ry, c[2].ry, h)),
            fit(c[2].ry, budget(c[2].ry, c[1].ry, h), c[2].rx, budget(c[2].rx, c[3].rx, w)),
            fit(c[3].rx, budget(c[3].rx, c[2].rx, w), c[3].ry, budget(c[3].ry, c[0].ry, h)),
        ]

        let path = CGMutablePath()
        // Same frame as the Apple curve: (dx1, dy1) points back along the incoming edge, (dx2, dy2)
        // along the outgoing one; l1 / l2 are the radii measured along those edges. The curve is
        // built for a unit radius and stretched by l1 / l2, so elliptical corners work too.
        func corner(_ origin: CGPoint, _ dx1: CGFloat, _ dy1: CGFloat, _ dx2: CGFloat, _ dy2: CGFloat,
                    _ l1: CGFloat, _ l2: CGFloat, _ s: CGFloat) {
            func p(_ a: CGFloat, _ b: CGFloat) -> CGPoint {
                CGPoint(x: origin.x + dx1 * a * l1 + dx2 * b * l2, y: origin.y + dy1 * a * l1 + dy2 * b * l2)
            }
            guard l1 > 0, l2 > 0 else { path.addLine(to: origin); return }
            let reach = 1 + s
            let arcAngle = CGFloat.pi / 2 * (1 - s)
            let arcChord = sin(arcAngle / 2) * sqrt(2)          // per axis, from one arc end to the other
            let alpha = (CGFloat.pi / 2 - arcAngle) / 2
            let beta = CGFloat.pi / 4 * s
            let cc = tan(alpha / 2) * cos(beta)
            let d = cc * tan(beta)
            let b = max(0, (reach - arcChord - cc - d) / 3)
            let a = 2 * b
            let arcStart = (a: arcChord + d, b: d), arcEnd = (a: d, b: arcChord + d)

            path.addLine(to: p(reach, 0))
            if s > 0.0001 { path.addCurve(to: p(arcStart.a, arcStart.b), control1: p(reach - a, 0), control2: p(reach - a - b, 0)) }
            if arcAngle > 0.0001 {
                // The arc is centred on (1, 1); one cubic is plenty for at most 90°.
                let handle = 4 / 3 * tan(arcAngle / 4)
                // Unit tangents in the direction of travel (the radius turned a quarter turn).
                let t1 = (a: arcStart.b - 1, b: 1 - arcStart.a)
                let t2 = (a: arcEnd.b - 1, b: 1 - arcEnd.a)
                path.addCurve(to: p(arcEnd.a, arcEnd.b),
                              control1: p(arcStart.a + t1.a * handle, arcStart.b + t1.b * handle),
                              control2: p(arcEnd.a - t2.a * handle, arcEnd.b - t2.b * handle))
            }
            if s > 0.0001 { path.addCurve(to: p(0, reach), control1: p(0, reach - a - b), control2: p(0, reach - a)) }
        }
        path.move(to: CGPoint(x: rect.minX + (1 + k[0]) * c[0].rx, y: rect.minY))
        corner(CGPoint(x: rect.maxX, y: rect.minY), -1, 0, 0, 1, c[1].rx, c[1].ry, k[1])
        corner(CGPoint(x: rect.maxX, y: rect.maxY), 0, -1, -1, 0, c[2].ry, c[2].rx, k[2])
        corner(CGPoint(x: rect.minX, y: rect.maxY), 1, 0, 0, -1, c[3].rx, c[3].ry, k[3])
        corner(CGPoint(x: rect.minX, y: rect.minY), 0, 1, 1, 0, c[0].ry, c[0].rx, k[0])
        path.closeSubpath()
        return path
    }

    /// Plain (non-continuous) rounded corners; used when the smooth curve doesn't fit.
    private static func circularRoundedRect(_ rect: CGRect, _ c: [CornerArc]) -> CGPath {
        let k: CGFloat = 0.5522847498
        let path = CGMutablePath()
        path.move(to: CGPoint(x: rect.minX + c[0].rx, y: rect.minY))
        // top-right
        path.addLine(to: CGPoint(x: rect.maxX - c[1].rx, y: rect.minY))
        if c[1].rx > 0 {
            path.addCurve(to: CGPoint(x: rect.maxX, y: rect.minY + c[1].ry),
                          control1: CGPoint(x: rect.maxX - c[1].rx * (1 - k), y: rect.minY),
                          control2: CGPoint(x: rect.maxX, y: rect.minY + c[1].ry * (1 - k)))
        }
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - c[2].ry))
        if c[2].rx > 0 {
            path.addCurve(to: CGPoint(x: rect.maxX - c[2].rx, y: rect.maxY),
                          control1: CGPoint(x: rect.maxX, y: rect.maxY - c[2].ry * (1 - k)),
                          control2: CGPoint(x: rect.maxX - c[2].rx * (1 - k), y: rect.maxY))
        }
        path.addLine(to: CGPoint(x: rect.minX + c[3].rx, y: rect.maxY))
        if c[3].rx > 0 {
            path.addCurve(to: CGPoint(x: rect.minX, y: rect.maxY - c[3].ry),
                          control1: CGPoint(x: rect.minX + c[3].rx * (1 - k), y: rect.maxY),
                          control2: CGPoint(x: rect.minX, y: rect.maxY - c[3].ry * (1 - k)))
        }
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + c[0].ry))
        if c[0].rx > 0 {
            path.addCurve(to: CGPoint(x: rect.minX + c[0].rx, y: rect.minY),
                          control1: CGPoint(x: rect.minX, y: rect.minY + c[0].ry * (1 - k)),
                          control2: CGPoint(x: rect.minX + c[0].rx * (1 - k), y: rect.minY))
        }
        path.closeSubpath()
        return path
    }
}
