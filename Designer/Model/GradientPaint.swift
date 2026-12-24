import CoreGraphics
import Foundation

/// A point in a layer's local rect, 0…1 across each axis.
nonisolated struct GradientPoint: Codable, Equatable, Hashable, Sendable {
    var x: Double
    var y: Double
    init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
}

/// Where a gradient sits on its layer, Figma-style: three handles in the layer's local rect
/// (0…1 on each axis).
///
/// - Linear: `start` → `end` is the gradient line; `width` is unused.
/// - Radial, diamond: `start` is the centre, `end` the tip of the first axis and `width` the tip
///   of the second, so the gradient fills an ellipse (or diamond) of those half-axes.
/// - Angular: `start` is the centre; the sweep begins towards `end` and runs clockwise; `width`
///   shapes the ellipse the angle is measured on.
///
/// Paints without handles use the defaults for their kind, so old documents render as before.
nonisolated struct GradientHandles: Codable, Equatable, Hashable, Sendable {
    var start: GradientPoint
    var end: GradientPoint
    var width: GradientPoint
}

nonisolated enum GradientHandle: Equatable, Sendable {
    case start, end, width
}

nonisolated extension PaintKind {
    /// Every kind that blends between colour stops.
    var isGradient: Bool { self != .solid && self != .image }
    /// Gradients Quartz can't draw as a shading: they are generated as a bitmap.
    var isRasterGradient: Bool { self == .angular || self == .diamond }
    /// Gradients whose stops lie along the start → end line (angular ones lie on a ring).
    var hasStopLine: Bool { self == .linear || self == .radial || self == .diamond }
    /// Kinds with a third, width handle.
    var hasWidthHandle: Bool { self == .radial || self == .angular || self == .diamond }
}

// MARK: Geometry

nonisolated enum GradientMath {
    /// The handles a paint of this kind uses before they are edited.
    static func defaultHandles(kind: PaintKind, angle: Double, size: CGSize) -> GradientHandles {
        switch kind {
        case .linear:
            // The same axis `Renderer.gradientPoints` draws: through the centre, reaching the corners.
            let r = radians(angle), u = CGPoint(x: cos(r), y: sin(r))
            let half = abs(size.width / 2 * u.x) + abs(size.height / 2 * u.y)
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            let a = CGPoint(x: c.x - u.x * half, y: c.y - u.y * half), b = CGPoint(x: c.x + u.x * half, y: c.y + u.y * half)
            let w = max(size.width, 0.0001), h = max(size.height, 0.0001)
            let start = GradientPoint(a.x / w, a.y / h), end = GradientPoint(b.x / w, b.y / h)
            // A perpendicular third handle, kept so the geometry survives a change of kind.
            let wx = end.x - start.x, wy = end.y - start.y
            return GradientHandles(start: start, end: end, width: GradientPoint(start.x - wy, start.y + wx))
        case .angular:
            return GradientHandles(start: GradientPoint(0.5, 0.5), end: GradientPoint(0.5, 0), width: GradientPoint(1, 0.5))
        default:
            return GradientHandles(start: GradientPoint(0.5, 0.5), end: GradientPoint(1, 0.5), width: GradientPoint(0.5, 1))
        }
    }

    /// The handles in a layer's local points.
    static func localPoints(_ h: GradientHandles, size: CGSize) -> (start: CGPoint, end: CGPoint, width: CGPoint) {
        func p(_ g: GradientPoint) -> CGPoint { CGPoint(x: g.x * size.width, y: g.y * size.height) }
        return (p(h.start), p(h.end), p(h.width))
    }

    /// Handles for a linear gradient whose bands need not cross its line at a right angle, as when
    /// a gradient was stretched along with its layer. Designer's bands always do, so the end moves
    /// to where the same colours fall. `side` is any other point on the band through `start`.
    static func linearHandles(start: GradientPoint, end: GradientPoint, side: GradientPoint, size: CGSize) -> GradientHandles {
        let w = Double(size.width), h = Double(size.height)
        // The normal of the band, and the line's travel across it, in the layer's points.
        let nx = -(side.y - start.y) * h, ny = (side.x - start.x) * w
        let length2 = nx * nx + ny * ny
        var end = end
        if w > 1e-9, h > 1e-9, length2 > 1e-18 {
            let t = ((end.x - start.x) * w * nx + (end.y - start.y) * h * ny) / length2
            if abs(t) > 1e-9 { end = GradientPoint(start.x + nx * t / w, start.y + ny * t / h) }
        }
        return GradientHandles(start: start, end: end, width: GradientPoint(start.x - (end.y - start.y), start.y + (end.x - start.x)))
    }

    /// Maps the gradient's unit space (centre at 0, first axis (1,0), second axis (0,1)) to the
    /// layer's local space; nil when the axes are collinear.
    static func matrix(_ h: GradientHandles, size: CGSize) -> CGAffineTransform? {
        let (c, e, w) = localPoints(h, size: size)
        let t = CGAffineTransform(a: e.x - c.x, b: e.y - c.y, c: w.x - c.x, d: w.y - c.y, tx: c.x, ty: c.y)
        let det = t.a * t.d - t.b * t.c
        return abs(det) > 1e-9 ? t : nil
    }

    /// Where a unit-space point falls along the gradient, 0 at the centre and 1 at the stop at the
    /// end of the ramp; angular gradients wrap around instead (0…1 a full turn, clockwise).
    static func parameter(_ kind: PaintKind, unit p: CGPoint) -> Double {
        switch kind {
        case .diamond: return Double(abs(p.x) + abs(p.y))
        case .angular:
            var f = Double(atan2(p.y, p.x)) / (2 * .pi)
            if f < 0 { f += 1 }
            return f >= 1 ? 0 : f
        default: return Double(hypot(p.x, p.y))
        }
    }

    /// The gradient parameter at a local point of a layer of this size.
    static func parameter(of paint: Paint, atLocal point: CGPoint, size: CGSize) -> Double {
        let h = paint.resolvedHandles(size: size)
        if paint.kind == .linear {
            let (s, e, _) = localPoints(h, size: size)
            let d = CGPoint(x: e.x - s.x, y: e.y - s.y)
            let len2 = d.x * d.x + d.y * d.y
            guard len2 > 1e-12 else { return 0 }
            return Double(((point.x - s.x) * d.x + (point.y - s.y) * d.y) / len2)
        }
        guard let m = matrix(h, size: size) else { return 0 }
        return parameter(paint.kind, unit: point.applying(m.inverted()))
    }

    /// The colour at position `t` along sorted stops; flat beyond the first and last stop.
    static func color(_ stops: [GradientStop], at t: Double) -> RGBA {
        let s = stops.sorted { $0.position < $1.position }
        guard let first = s.first, let last = s.last else { return .black }
        if t <= first.position { return first.color }
        if t >= last.position { return last.color }
        for i in 1..<s.count where t <= s[i].position {
            let a = s[i - 1], b = s[i]
            let span = b.position - a.position
            let f = span > 1e-12 ? (t - a.position) / span : 1
            return RGBA(a.color.r + (b.color.r - a.color.r) * f, a.color.g + (b.color.g - a.color.g) * f,
                        a.color.b + (b.color.b - a.color.b) * f, a.color.a + (b.color.a - a.color.a) * f)
        }
        return last.color
    }

    /// The colour a paint shows at a local point (for angular and diamond fills; linear and
    /// radial use the same maths).
    static func color(of paint: Paint, atLocal point: CGPoint, size: CGSize) -> RGBA {
        color(paint.ringStops, at: parameter(of: paint, atLocal: point, size: size))
    }

    // MARK: Handle editing

    /// The local position of stop parameter `t`: along the start → end line, or on the ring for
    /// angular gradients.
    static func stopPoint(_ paint: Paint, at t: Double, size: CGSize) -> CGPoint {
        let h = paint.resolvedHandles(size: size)
        let (s, e, w) = localPoints(h, size: size)
        if paint.kind == .angular {
            let a = 2 * Double.pi * t
            return CGPoint(x: s.x + (e.x - s.x) * cos(a) + (w.x - s.x) * sin(a),
                           y: s.y + (e.y - s.y) * cos(a) + (w.y - s.y) * sin(a))
        }
        return CGPoint(x: s.x + (e.x - s.x) * t, y: s.y + (e.y - s.y) * t)
    }

    /// The stop position closest to a local point: its projection on the line, or its angle on
    /// the ring. Clamped to 0…1.
    static func stopPosition(_ paint: Paint, nearLocal point: CGPoint, size: CGSize) -> Double {
        let h = paint.resolvedHandles(size: size)
        if paint.kind == .angular { return parameter(of: paint, atLocal: point, size: size) }
        let (s, e, _) = localPoints(h, size: size)
        let d = CGPoint(x: e.x - s.x, y: e.y - s.y)
        let len2 = d.x * d.x + d.y * d.y
        guard len2 > 1e-12 else { return 0 }
        return min(max(Double(((point.x - s.x) * d.x + (point.y - s.y) * d.y) / len2), 0), 1)
    }

    /// Distance from a local point to the stop line (a segment), or to the ring for angular.
    static func distanceToStopPath(_ paint: Paint, local point: CGPoint, size: CGSize) -> CGFloat {
        if paint.kind == .angular {
            // Sample the ring by angle: the nearest sample is within a few percent of the true distance.
            var best = CGFloat.infinity
            for i in 0..<72 {
                let q = stopPoint(paint, at: Double(i) / 72, size: size)
                best = min(best, hypot(q.x - point.x, q.y - point.y))
            }
            return best
        }
        let t = stopPosition(paint, nearLocal: point, size: size)
        let q = stopPoint(paint, at: t, size: size)
        return hypot(q.x - point.x, q.y - point.y)
    }
}

// MARK: Paint

nonisolated extension Paint {
    func resolvedHandles(size: CGSize) -> GradientHandles {
        handles ?? GradientMath.defaultHandles(kind: kind, angle: angle, size: size)
    }

    /// The paint's stops, sorted by position (the two defaults when it has fewer than two).
    var sortedStops: [GradientStop] { gradientStops.sorted { $0.position < $1.position } }

    /// The sorted stops with the ends of the ramp filled in. An angular ramp is a closed ring, so
    /// the last stop blends on into the first across the seam, as in Figma; unless stops sit at
    /// both 0 and 1, the seam needs a colour of its own. Other kinds stay flat past their ends.
    var ringStops: [GradientStop] {
        let s = sortedStops
        guard kind == .angular, let first = s.first, let last = s.last else { return s }
        let before = 1 - last.position, gap = before + first.position
        guard gap > 1e-9 else { return s }
        let f = before / gap, a = last.color, b = first.color
        let seam = RGBA(a.r + (b.r - a.r) * f, a.g + (b.g - a.g) * f, a.b + (b.b - a.b) * f, a.a + (b.a - a.a) * f)
        return (first.position > 0 ? [GradientStop(position: 0, color: seam)] : []) + s
            + (last.position < 1 ? [GradientStop(position: 1, color: seam)] : [])
    }

    /// Writes edited stops back in order.
    mutating func setStops(_ new: [GradientStop]) {
        stops = new.sorted { $0.position < $1.position }
        if let first = stops.first { color = first.color.withAlpha(1) }
    }

    /// Adds a stop at `position` showing the colour already there; returns its index.
    @discardableResult
    mutating func addStop(at position: Double) -> Int {
        var s = sortedStops
        let p = min(max(position, 0), 1)
        let new = GradientStop(position: p, color: GradientMath.color(ringStops, at: p))
        let index = s.firstIndex { $0.position > p } ?? s.count
        s.insert(new, at: index)
        stops = s
        return index
    }

    /// Removes a stop; a gradient always keeps at least two. Returns whether it did.
    @discardableResult
    mutating func removeStop(at index: Int) -> Bool {
        var s = sortedStops
        guard s.count > 2, s.indices.contains(index) else { return false }
        s.remove(at: index)
        stops = s
        return true
    }

    /// Moves a stop, keeping the list sorted; returns the stop's new index.
    @discardableResult
    mutating func moveStop(at index: Int, to position: Double) -> Int {
        var s = sortedStops
        guard s.indices.contains(index) else { return index }
        var stop = s.remove(at: index)
        stop.position = min(max(position, 0), 1)
        let new = s.firstIndex { $0.position > stop.position } ?? s.count
        s.insert(stop, at: new)
        stops = s
        return new
    }

    mutating func setStopColor(at index: Int, _ c: RGBA) {
        var s = sortedStops
        guard s.indices.contains(index) else { return }
        s[index].color = c
        stops = s
    }

    /// Mirrors the ramp end to end.
    mutating func reverseStops() {
        stops = sortedStops.reversed().map { GradientStop(position: 1 - $0.position, color: $0.color) }
    }

    /// Moves one handle to a local point of the layer (`size`), the way Figma's editor does:
    /// the centre carries the other handles with it, and the end handle of a radial, angular or
    /// diamond gradient turns and scales the width handle with it. Linear gradients keep `angle`
    /// in step so the inspector field stays right.
    mutating func moveHandle(_ handle: GradientHandle, toLocal p: CGPoint, size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        var h = resolvedHandles(size: size)
        let (s, e, w) = GradientMath.localPoints(h, size: size)
        func unit(_ q: CGPoint) -> GradientPoint { GradientPoint(Double(q.x / size.width), Double(q.y / size.height)) }
        switch handle {
        case .start:
            if kind == .linear {
                h.start = unit(p)
            } else {
                let d = CGPoint(x: p.x - s.x, y: p.y - s.y)
                h.start = unit(p)
                h.end = unit(CGPoint(x: e.x + d.x, y: e.y + d.y))
                h.width = unit(CGPoint(x: w.x + d.x, y: w.y + d.y))
            }
        case .end:
            if kind == .linear || kind == .solid || kind == .image {
                h.end = unit(p)
            } else {
                // Complex division in local points: the width handle follows the same turn and scale.
                let u = CGPoint(x: e.x - s.x, y: e.y - s.y), nu = CGPoint(x: p.x - s.x, y: p.y - s.y)
                let v = CGPoint(x: w.x - s.x, y: w.y - s.y)
                let den = u.x * u.x + u.y * u.y
                if den > 1e-12 {
                    let fr = (nu.x * u.x + nu.y * u.y) / den, fi = (nu.y * u.x - nu.x * u.y) / den
                    let nv = CGPoint(x: v.x * fr - v.y * fi, y: v.x * fi + v.y * fr)
                    h.width = unit(CGPoint(x: s.x + nv.x, y: s.y + nv.y))
                }
                h.end = unit(p)
            }
        case .width:
            h.width = unit(p)
        }
        handles = h
        if kind == .linear {
            let (ns, ne, _) = GradientMath.localPoints(h, size: size)
            if hypot(ne.x - ns.x, ne.y - ns.y) > 1e-6 { angle = Double(degrees(atan2(ne.y - ns.y, ne.x - ns.x))) }
        }
    }

    /// Local position of a handle.
    func handlePoint(_ handle: GradientHandle, size: CGSize) -> CGPoint {
        let (s, e, w) = GradientMath.localPoints(resolvedHandles(size: size), size: size)
        switch handle {
        case .start: return s
        case .end: return e
        case .width: return w
        }
    }
}
