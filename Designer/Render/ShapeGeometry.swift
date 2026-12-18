import CoreGraphics
import Foundation

/// Builds node outlines in node-local coordinates.
nonisolated enum ShapeGeometry {
    static func path(for n: Node) -> CGPath {
        let rect = n.localRect
        switch n.kind {
        case .rectangle, .frame, .image, .text, .group:
            let r = min(CGFloat(n.cornerRadius), min(rect.width, rect.height) / 2)
            if r > 0.01 && n.kind != .text && n.kind != .group {
                return continuousRoundedRect(rect, radius: r)
            }
            return CGPath(rect: rect, transform: nil)
        case .ellipse:
            return CGPath(ellipseIn: rect, transform: nil)
        case .polygon:
            return polygon(in: rect, sides: max(3, n.sides))
        case .star:
            return star(in: rect, points: max(3, n.sides), inner: n.innerRadius)
        case .line, .arrow:
            return vector(n.path ?? VectorPath(points: []))
        case .path:
            return vector(n.path ?? VectorPath(points: []), cornerRadius: CGFloat(n.cornerRadius))
        }
    }

    /// A vector outline with its sharp corners rounded, like Figma's vector corner radius.
    /// Only corners where both neighbouring segments are straight are rounded; endpoints of
    /// open paths and curve joints stay as drawn. Each corner's radius shrinks so its arc never
    /// takes more than half of either neighbouring segment.
    static func vector(_ v: VectorPath, cornerRadius: CGFloat) -> CGPath {
        let pts = v.points, n = pts.count
        let closed = v.closed && n > 2
        guard cornerRadius > 0.01, n > 2 else { return vector(v) }

        struct Corner { var entry: CGPoint; var radius: CGFloat }
        func corner(_ i: Int) -> Corner? {
            guard closed || (i > 0 && i < n - 1) else { return nil }
            let a = pts[(i - 1 + n) % n], b = pts[i], c = pts[(i + 1) % n]
            guard !b.isSmooth, a.outC == nil, c.inC == nil else { return nil }
            let u = a.p - b.p, w = c.p - b.p
            let lu = u.length, lw = w.length
            guard lu > 0.001, lw > 0.001 else { return nil }
            let cosTheta = max(-1, min(1, (u.x * w.x + u.y * w.y) / (lu * lw)))
            let half = acos(cosTheta) / 2
            let t = tan(half)
            guard half > 0.001, t.isFinite, t < 1e4 else { return nil }   // folded back or collinear
            let d = min(cornerRadius / t, min(lu, lw) / 2)
            guard d > 0.001 else { return nil }
            return Corner(entry: b.p + u * (d / lu), radius: d * t)
        }
        let corners = (0..<n).map(corner)

        let path = CGMutablePath()
        func segment(to i: Int) {
            let a = pts[(i - 1 + n) % n], b = pts[i]
            if let k = corners[i] {
                path.addLine(to: k.entry)
                path.addArc(tangent1End: b.p, tangent2End: pts[(i + 1) % n].p, radius: k.radius)
            } else if a.outC != nil || b.inC != nil {
                path.addCurve(to: b.p, control1: a.outC ?? a.p, control2: b.inC ?? b.p)
            } else {
                path.addLine(to: b.p)
            }
        }
        if closed, let k = corners[0] {
            // Start on the far side of the first corner's arc, so the arc closes the loop.
            let b = pts[0].p, w = pts[1].p - b
            let d = (k.entry - b).length
            path.move(to: b + w * (d / w.length))
        } else {
            path.move(to: pts[0].p)
        }
        for i in 1..<n { segment(to: i) }
        if closed {
            segment(to: 0)
            path.closeSubpath()
        }
        return path
    }

    static func vector(_ v: VectorPath) -> CGPath {
        let path = CGMutablePath()
        guard let first = v.points.first else { return path }
        path.move(to: first.p)
        func segment(_ a: PathPoint, _ b: PathPoint) {
            if a.outC != nil || b.inC != nil {
                path.addCurve(to: b.p, control1: a.outC ?? a.p, control2: b.inC ?? b.p)
            } else {
                path.addLine(to: b.p)
            }
        }
        for i in 1..<max(1, v.points.count) where i < v.points.count {
            segment(v.points[i - 1], v.points[i])
        }
        if v.closed && v.points.count > 2 {
            segment(v.points[v.points.count - 1], first)
            path.closeSubpath()
        }
        return path
    }

    static func polygon(in rect: CGRect, sides: Int) -> CGPath {
        let path = CGMutablePath()
        for i in 0..<sides {
            let a = -CGFloat.pi / 2 + CGFloat(i) * 2 * .pi / CGFloat(sides)
            let p = CGPoint(x: rect.midX + cos(a) * rect.width / 2, y: rect.midY + sin(a) * rect.height / 2)
            i == 0 ? path.move(to: p) : path.addLine(to: p)
        }
        path.closeSubpath()
        return path
    }

    static func star(in rect: CGRect, points: Int, inner: Double) -> CGPath {
        let path = CGMutablePath()
        let count = points * 2
        for i in 0..<count {
            let a = -CGFloat.pi / 2 + CGFloat(i) * .pi / CGFloat(points)
            let k: CGFloat = i % 2 == 0 ? 1 : CGFloat(clamp(inner, 0.05, 1))
            let p = CGPoint(x: rect.midX + cos(a) * rect.width / 2 * k, y: rect.midY + sin(a) * rect.height / 2 * k)
            i == 0 ? path.move(to: p) : path.addLine(to: p)
        }
        path.closeSubpath()
        return path
    }

    /// Apple-style continuous ("smooth") corners — the squircle-like curve used by macOS icons
    /// and Sketch's Smooth corners, built from three cubic segments per corner.
    static func continuousRoundedRect(_ rect: CGRect, radius r: CGFloat) -> CGPath {
        let maxR = min(rect.width, rect.height) / 2
        let radius = min(r, maxR)
        let reach: CGFloat = 1.528665
        // Not enough room for the smoothed curve: fall back to circular corners.
        guard radius * reach <= maxR else {
            return CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        }
        let path = CGMutablePath()
        // (dx1, dy1) points back along the incoming edge; (dx2, dy2) along the outgoing one.
        func corner(_ c: CGPoint, _ dx1: CGFloat, _ dy1: CGFloat, _ dx2: CGFloat, _ dy2: CGFloat) {
            func p(_ a: CGFloat, _ b: CGFloat) -> CGPoint {
                CGPoint(x: c.x + (dx1 * a + dx2 * b) * radius, y: c.y + (dy1 * a + dy2 * b) * radius)
            }
            path.addLine(to: p(reach, 0))
            path.addCurve(to: p(0.63149379, 0.07491139), control1: p(1.08849296, 0), control2: p(0.86840694, 0))
            path.addCurve(to: p(0.07491139, 0.63149379), control1: p(0.37282383, 0.16905956), control2: p(0.16905956, 0.37282383))
            path.addCurve(to: p(0, reach), control1: p(0, 0.86840694), control2: p(0, 1.08849296))
        }
        path.move(to: CGPoint(x: rect.minX + radius * reach, y: rect.minY))
        corner(CGPoint(x: rect.maxX, y: rect.minY), -1, 0, 0, 1)
        corner(CGPoint(x: rect.maxX, y: rect.maxY), 0, -1, -1, 0)
        corner(CGPoint(x: rect.minX, y: rect.maxY), 1, 0, 0, -1)
        corner(CGPoint(x: rect.minX, y: rect.minY), 0, 1, 1, 0)
        path.closeSubpath()
        return path
    }

    /// Unit-direction of the path at its start (pointing away from the line) and end.
    static func endTangents(_ v: VectorPath) -> (start: (CGPoint, CGPoint), end: (CGPoint, CGPoint))? {
        guard v.points.count >= 2 else { return nil }
        func usable(_ c: CGPoint?, _ anchor: CGPoint) -> CGPoint? {
            guard let c, c.distance(to: anchor) > 0.001 else { return nil }
            return c
        }
        let a = v.points[0], b = v.points[1]
        let startFrom: CGPoint = usable(a.outC, a.p) ?? usable(b.inC, a.p) ?? b.p
        let y = v.points[v.points.count - 2], z = v.points[v.points.count - 1]
        let endFrom: CGPoint = usable(z.inC, z.p) ?? usable(y.outC, z.p) ?? y.p
        return ((a.p, startFrom), (z.p, endFrom))
    }

    /// Marker geometry at `tip`, pointing away from `from`.
    static func marker(_ m: Marker, tip: CGPoint, from: CGPoint, strokeWidth: CGFloat) -> (path: CGPath, filled: Bool)? {
        let d = tip - from
        let len = d.length
        guard m != .none, len > 0.0001 else { return nil }
        let u = d / len
        let nrm = CGPoint(x: -u.y, y: u.x)
        let size = max(8, strokeWidth * 4)
        let path = CGMutablePath()
        switch m {
        case .none: return nil
        case .arrow:
            let back = tip - u * size
            path.move(to: back + nrm * (size * 0.6))
            path.addLine(to: tip)
            path.addLine(to: back - nrm * (size * 0.6))
            return (path, false)
        case .triangle:
            let back = tip - u * size
            path.move(to: tip)
            path.addLine(to: back + nrm * (size * 0.55))
            path.addLine(to: back - nrm * (size * 0.55))
            path.closeSubpath()
            return (path, true)
        case .circle:
            let r = size * 0.4
            path.addEllipse(in: CGRect(x: tip.x - r, y: tip.y - r, width: r * 2, height: r * 2))
            return (path, true)
        }
    }

    /// Converts freehand samples into a smooth Bézier path (Ramer–Douglas–Peucker + Catmull-Rom).
    static func smoothPath(from samples: [CGPoint], tolerance: CGFloat) -> [PathPoint] {
        guard samples.count > 2 else { return samples.map { PathPoint($0) } }
        let simplified = rdp(samples, epsilon: tolerance)
        guard simplified.count > 2 else { return simplified.map { PathPoint($0) } }
        var out: [PathPoint] = []
        for i in 0..<simplified.count {
            let p = simplified[i]
            if i == 0 || i == simplified.count - 1 { out.append(PathPoint(p)); continue }
            let t = (simplified[i + 1] - simplified[i - 1]) / 6
            out.append(PathPoint(p, inC: p - t, outC: p + t))
        }
        return out
    }

    private static func rdp(_ pts: [CGPoint], epsilon: CGFloat) -> [CGPoint] {
        guard pts.count > 2 else { return pts }
        let a = pts.first!, b = pts.last!
        var maxD: CGFloat = 0, idx = 0
        let ab = b - a, abLen = max(ab.length, 0.0001)
        for i in 1..<(pts.count - 1) {
            let ap = pts[i] - a
            let d = abs(ab.x * ap.y - ab.y * ap.x) / abLen
            if d > maxD { maxD = d; idx = i }
        }
        if maxD > epsilon {
            let left = rdp(Array(pts[0...idx]), epsilon: epsilon)
            let right = rdp(Array(pts[idx...]), epsilon: epsilon)
            return left.dropLast() + right
        }
        return [a, b]
    }
}
