import CoreGraphics
import Foundation

/// Builds node outlines in node-local coordinates.
nonisolated enum ShapeGeometry {
    static func path(for n: Node) -> CGPath {
        let rect = n.localRect
        switch n.kind {
        case .rectangle, .frame, .image, .text, .group:
            if n.kind.supportsIndependentCorners, n.effectiveRadii.maxValue > 0.01 {
                return roundedRect(rect, radii: n.radii, smoothing: n.cornerSmoothing)
            }
            return CGPath(rect: rect, transform: nil)
        case .ellipse:
            guard let arc = n.arc, !arc.isFullEllipse else { return CGPath(ellipseIn: rect, transform: nil) }
            return arcPath(in: rect, arc: arc, cornerRadius: CGFloat(n.cornerRadius))
        case .polygon:
            return polygon(in: rect, sides: max(3, n.sides), cornerRadius: CGFloat(n.cornerRadius))
        case .star:
            return star(in: rect, points: max(3, n.sides), inner: n.innerRadius, cornerRadius: CGFloat(n.cornerRadius))
        case .line, .arrow:
            return vector(n.path ?? VectorPath(points: []))
        case .path:
            return vector(n.path ?? VectorPath(points: []), cornerRadius: CGFloat(n.cornerRadius))
        }
    }

    /// Round the rendered outline only. The original anchors and controls remain editable.
    /// A point's own radius wins over `cornerRadius`.
    static func vector(_ v: VectorPath, cornerRadius: CGFloat = 0) -> CGPath {
        let path = CGMutablePath()
        for (k, range) in v.contours.enumerated() {
            let closed = v.isClosed(contour: k)
            let points = Array(v.points[range])
            guard let first = points.first else { continue }
            let radii = points.map { p -> CGFloat in
                let r = p.cornerRadius.map { CGFloat($0) } ?? cornerRadius
                return r > 0.01 && r.isFinite ? r : 0
            }
            if points.count > 2, radii.contains(where: { $0 > 0 }) {
                roundedContour(points, closed: closed, radii: radii, to: path)
            } else {
                path.move(to: first.p)
                for i in 1..<points.count {
                    Cubic(from: points[i - 1], to: points[i]).append(to: path)
                }
                if closed { Cubic(from: points[points.count - 1], to: first).append(to: path) }
            }
            if closed { path.closeSubpath() }
        }
        return path
    }

    private static func roundedContour(_ points: [PathPoint], closed: Bool, radii: [CGFloat], to path: CGMutablePath) {
        // An explicit return to the first point before Z adds an empty edge.
        // Skip only constant segments, preserving loops with coincident endpoints.
        // A corner made of coincident points takes the largest of their radii.
        var edges: [Cubic] = []
        var corners: [CGFloat] = []
        var pending: CGFloat = 0
        edges.reserveCapacity(points.count)
        corners.reserveCapacity(points.count)
        for i in 0..<(closed ? points.count : points.count - 1) {
            let edge = Cubic(from: points[i], to: points[(i + 1) % points.count])
            pending = max(pending, radii[i])
            guard edge.p0 != edge.p3 || edge.c1 != edge.p0 || edge.c2 != edge.p0 else { continue }
            edges.append(edge)
            corners.append(pending)
            pending = 0
        }
        guard !edges.isEmpty else { path.move(to: points[0].p); return }
        corners[0] = max(corners[0], pending)
        let n = closed ? edges.count : edges.count + 1
        let lengths = edges.map { $0.arcLength(to: 0.5) + $0.reversed.arcLength(to: 0.5) }
        var trims = [CGFloat](repeating: 0, count: n)
        for i in (closed ? 0 : 1)..<(closed ? n : n - 1) {
            let prev = (i + n - 1) % n
            let incoming = edges[prev], outgoing = edges[i]
            guard let u = incoming.endDirection, let v = outgoing.startDirection else { continue }
            // tan(turn / 2). Collinear smooth joins and exact reversals have no fillet.
            let sum = (u + v).length, difference = (u - v).length
            guard sum > 1e-5, difference > 1e-5 else { continue }
            let straight = incoming.isLine && outgoing.isLine
            // A sharp turn on a curved side can otherwise swallow a whole lobe.
            let distance = corners[i] * (straight ? difference / sum : min(2, difference / sum))
            trims[i] = min(distance, lengths[prev], lengths[i])
        }

        // Share space between adjacent corners. An acute corner can use spare length
        // on a straight side, while each curve keeps its own half for the other end.
        let requested = trims
        for i in edges.indices {
            let j = (i + 1) % n
            let total = requested[i] + requested[j]
            if !edges[i].isLine {
                trims[i] = min(trims[i], lengths[i] / 2)
                trims[j] = min(trims[j], lengths[i] / 2)
            } else if total > lengths[i] {
                let scale = lengths[i] / total
                trims[i] = min(trims[i], requested[i] * scale)
                trims[j] = min(trims[j], requested[j] * scale)
            }
        }

        let cuts = edges.indices.map { i in
            let edge = edges[i], length = lengths[i]
            let start = edge.parameter(distance: trims[i], length: length)
            // Measure from the nearer endpoint to avoid subtracting two long,
            // nearly equal lengths for small radii on long curves.
            let end = 1 - edge.reversed.parameter(distance: trims[(i + 1) % n], length: length)
            return (start: start, end: max(start, end))
        }
        let pieces = edges.indices.map { edges[$0].portion(from: cuts[$0].start, to: cuts[$0].end) }
        path.move(to: pieces[0].p0)
        for i in pieces.indices {
            let j = (i + 1) % n
            let left = pieces[i]
            left.append(to: path)
            guard trims[j] > 0 else { continue }
            let right = pieces[j]
            if edges[i].isLine && edges[j].isLine,
               let u = edges[i].endDirection, let v = edges[j].startDirection {
                let r = trims[j] * (u + v).length / (u - v).length
                path.addArc(tangent1End: edges[j].p0, tangent2End: edges[j].p3, radius: r)
            } else {
                // Match the tangents at the actual cuts, including on concave joins.
                // Use the circular arc cubic handle length expressed in chord and turn.
                let u = edges[i].direction(at: cuts[i].end), v = edges[j].direction(at: cuts[j].start)
                let chord = right.p0 - left.p3
                let handle = chord.length * (2 / 3) / (1 + (u + v).length / 2)
                path.addCurve(to: right.p0, control1: left.p3 + u * handle, control2: right.p0 - v * handle)
            }
        }
    }

    /// An ellipse arc, pie or ring as a vector outline, so its corners round with the same
    /// algorithm as vector paths. A full ring is two contours: the inner one runs backwards so
    /// non-zero filling leaves a hole.
    static func arcPath(in rect: CGRect, arc: EllipseArc, cornerRadius: CGFloat = 0) -> CGPath {
        let c = CGPoint(x: rect.midX, y: rect.midY), rx = rect.width / 2, ry = rect.height / 2
        let ratio = CGFloat(clamp(arc.ratio, 0, 0.999))
        let sweep = CGFloat(clamp(arc.sweep, 0.0001, 1)) * 2 * .pi
        let a0 = radians(arc.start)

        /// Points along the ellipse scaled by `k` from angle `s` to `e`, with cubic handles.
        func ring(_ k: CGFloat, from s: CGFloat, to e: CGFloat) -> [PathPoint] {
            let n = max(1, Int(ceil(abs(e - s) / (.pi / 2) - 1e-9)))
            let step = (e - s) / CGFloat(n)
            let kappa = 4 / 3 * tan(step / 4)
            return (0...n).map { j in
                let t = s + CGFloat(j) * step
                let p = CGPoint(x: c.x + k * rx * cos(t), y: c.y + k * ry * sin(t))
                let d = CGPoint(x: -k * rx * sin(t), y: k * ry * cos(t)) * kappa
                return PathPoint(p, inC: j > 0 ? p - d : nil, outC: j < n ? p + d : nil)
            }
        }

        if sweep >= 2 * .pi - 1e-4 {
            // Full ring: close each loop onto its first point.
            func loop(_ k: CGFloat, _ s: CGFloat, _ e: CGFloat) -> [PathPoint] {
                var pts = ring(k, from: s, to: e)
                let last = pts.removeLast()
                pts[0].inC = last.inC
                return pts
            }
            let outer = loop(1, a0, a0 + 2 * .pi), inner = loop(ratio, a0 + 2 * .pi, a0)
            return vector(VectorPath(points: outer + inner, closed: true, contourStarts: [outer.count], closedContours: [true, true]))
        }
        return filletedArc(in: rect, start: a0, sweep: sweep, ratio: ratio, radius: cornerRadius)
    }

    /// A pie or partial ring with exact circular fillets: each rounded corner is a true circle
    /// tangent to both the straight cap and the curved side, so every end rounds evenly.
    ///
    /// Built in circle space (radius = the geometric mean of the ellipse radii) and then scaled
    /// to the ellipse, so circles are exact and ellipses stay proportionate.
    static func filletedArc(in rect: CGRect, start a0: CGFloat, sweep s: CGFloat, ratio: CGFloat, radius requested: CGFloat) -> CGPath {
        let rx = rect.width / 2, ry = rect.height / 2
        let R = max(sqrt(rx * ry), 0.0001)
        let rho = ratio > 0.0001 ? ratio * R : 0
        let a1 = a0 + s
        func dir(_ t: CGFloat) -> CGPoint { CGPoint(x: cos(t), y: sin(t)) }

        /// Whether fillets of radius `r` fit: caps, both curved sides and (for a pie) the centre.
        func fits(_ r: CGFloat) -> Bool {
            guard r < R - r else { return false }
            let alphaOuter = asin(min(1, r / (R - r)))
            if 2 * alphaOuter > s { return false }
            let tOuter = sqrt(max((R - r) * (R - r) - r * r, 0))
            if rho > 0 {
                guard r <= (R - rho) / 2 else { return false }
                return 2 * asin(min(1, r / (rho + r))) <= s
            }
            // The centre fillet's tangent length along each radius must not pass the outer one.
            let half = tan(s / 2)
            let d = abs(half) < 1e-6 ? .infinity : r / abs(half)
            return d <= tOuter
        }
        var r = max(0, requested.isFinite ? requested : 0)
        if r > 0, !fits(r) {
            var lo: CGFloat = 0, hi = r
            for _ in 0..<40 { let mid = (lo + hi) / 2; if fits(mid) { lo = mid } else { hi = mid } }
            r = lo
        }

        let path = CGMutablePath()
        /// Appends a circular arc around `center` from point `from` to point `to` (shorter way).
        func fillet(_ center: CGPoint, _ from: CGPoint, _ to: CGPoint) {
            let sa = atan2(from.y - center.y, from.x - center.x)
            var delta = atan2(to.y - center.y, to.x - center.x) - sa
            while delta > .pi { delta -= 2 * .pi }
            while delta < -.pi { delta += 2 * .pi }
            path.addRelativeArc(center: center, radius: r, startAngle: sa, delta: delta)
        }
        // Normals pointing into the shape from each cap line.
        let n0 = CGPoint(x: -sin(a0), y: cos(a0)), n1 = CGPoint(x: sin(a1), y: -cos(a1))

        // Outer corners.
        let alphaOuter = r > 0 ? asin(min(1, r / (R - r))) : 0
        let tOuter = r > 0 ? sqrt(max((R - r) * (R - r) - r * r, 0)) : R
        let p0 = dir(a0) * tOuter
        path.move(to: p0)
        if r > 0 { fillet(dir(a0) * tOuter + n0 * r, p0, dir(a0 + alphaOuter) * R) }
        path.addRelativeArc(center: .zero, radius: R, startAngle: a0 + alphaOuter, delta: s - 2 * alphaOuter)
        if r > 0 { fillet(dir(a1) * tOuter + n1 * r, dir(a1 - alphaOuter) * R, dir(a1) * tOuter) }

        if rho > 0 {
            // Inner corners: fillets touch the inner circle from outside it.
            let alphaInner = r > 0 ? asin(min(1, r / (rho + r))) : 0
            let tInner = r > 0 ? sqrt(max((rho + r) * (rho + r) - r * r, 0)) : rho
            path.addLine(to: dir(a1) * tInner)
            if r > 0 { fillet(dir(a1) * tInner + n1 * r, dir(a1) * tInner, dir(a1 - alphaInner) * rho) }
            path.addRelativeArc(center: .zero, radius: rho, startAngle: a1 - alphaInner, delta: -(s - 2 * alphaInner))
            if r > 0 { fillet(dir(a0) * tInner + n0 * r, dir(a0 + alphaInner) * rho, dir(a0) * tInner) }
        } else if r > 0 {
            // Centre of a pie: convex or concave, a tangent arc handles both.
            path.addArc(tangent1End: .zero, tangent2End: p0, radius: r)
        } else {
            path.addLine(to: .zero)
        }
        path.closeSubpath()

        var t = CGAffineTransform(translationX: rect.midX, y: rect.midY).scaledBy(x: rx / R, y: ry / R)
        return path.copy(using: &t) ?? path
    }

    /// Regular polygon corners; rounded with the same algorithm as vector paths.
    static func polygon(in rect: CGRect, sides: Int, cornerRadius: CGFloat = 0) -> CGPath {
        let corners = (0..<sides).map { i -> CGPoint in
            let a = -CGFloat.pi / 2 + CGFloat(i) * 2 * .pi / CGFloat(sides)
            return CGPoint(x: rect.midX + cos(a) * rect.width / 2, y: rect.midY + sin(a) * rect.height / 2)
        }
        return vector(VectorPath(points: corners.map { PathPoint($0) }, closed: true), cornerRadius: cornerRadius)
    }

    /// Star corners, alternating outer and inner; both kinds are rounded like vector corners.
    static func star(in rect: CGRect, points: Int, inner: Double, cornerRadius: CGFloat = 0) -> CGPath {
        let corners = (0..<points * 2).map { i -> CGPoint in
            let a = -CGFloat.pi / 2 + CGFloat(i) * .pi / CGFloat(points)
            let k: CGFloat = i % 2 == 0 ? 1 : CGFloat(clamp(inner, 0.05, 1))
            return CGPoint(x: rect.midX + cos(a) * rect.width / 2 * k, y: rect.midY + sin(a) * rect.height / 2 * k)
        }
        return vector(VectorPath(points: corners.map { PathPoint($0) }, closed: true), cornerRadius: cornerRadius)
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
        // Markers sit on the start of the first contour and the end of the last one.
        let all = v.contours
        guard let first = all.first, let last = all.last, first.count >= 2, last.count >= 2 else { return nil }
        let a = v.points[first.lowerBound], b = v.points[first.lowerBound + 1]
        let startFrom: CGPoint = usable(a.outC, a.p) ?? usable(b.inC, a.p) ?? b.p
        let y = v.points[last.upperBound - 2], z = v.points[last.upperBound - 1]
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
        case .lineArrow:
            let arm = strokeWidth * 4.5 * CGFloat(0.5).squareRoot()
            let back = tip - u * arm
            path.move(to: back + nrm * arm)
            path.addLine(to: tip)
            path.addLine(to: back - nrm * arm)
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

private nonisolated extension Cubic {
    func append(to path: CGMutablePath) {
        if isLine { path.addLine(to: p3) }
        else { path.addCurve(to: p3, control1: c1, control2: c2) }
    }

    // SVGs and pen paths often place the first control directly on its anchor.
    // The first distinct control gives the limiting tangent in that case.
    var startDirection: CGPoint? { unit(c1 - p0) ?? unit(c2 - p0) ?? unit(p3 - p0) }
    var endDirection: CGPoint? { unit(p3 - c2) ?? unit(p3 - c1) ?? unit(p3 - p0) }

    private func unit(_ d: CGPoint) -> CGPoint? {
        let size = d.length
        return size > 1e-9 ? d / size : nil
    }

    private func derivative(_ t: CGFloat) -> CGPoint {
        let s = 1 - t
        return ((c1 - p0) * (s * s) + (c2 - c1) * (2 * s * t) + (p3 - c2) * (t * t)) * 3
    }

    func direction(at t: CGFloat) -> CGPoint {
        if isLine { return unit(p3 - p0) ?? .zero }
        return unit(derivative(t)) ?? (t < 0.5 ? startDirection : endDirection) ?? .zero
    }

    var reversed: Cubic { Cubic(p3, c2, c1, p0, isLine: isLine) }

    // Five-point Gauss–Legendre integration measures distance along the curve.
    func arcLength(to t: CGFloat) -> CGFloat {
        if isLine { return p0.distance(to: p3) * t }
        let m = t / 2
        func pair(_ x: CGFloat) -> CGFloat {
            derivative(m - m * x).length + derivative(m + m * x).length
        }
        return m * (0.5688888889 * derivative(m).length + 0.4786286705 * pair(0.5384693101)
                    + 0.2369268851 * pair(0.9061798459))
    }

    func parameter(distance: CGFloat, length: CGFloat) -> CGFloat {
        guard distance > 0 else { return 0 }
        guard distance < length else { return 1 }
        if isLine { return distance / length }
        // Safeguarded Newton iteration also handles a stationary endpoint.
        var lo: CGFloat = 0, hi: CGFloat = 1
        var t = distance / length
        for _ in 0..<20 {
            let error = arcLength(to: t) - distance
            if abs(error) < 1e-6 { break }
            if error < 0 { lo = t } else { hi = t }
            let speed = derivative(t).length
            let next = speed > 1e-9 ? t - error / speed : lo
            t = next > lo && next < hi ? next : (lo + hi) / 2
        }
        return t
    }

    func portion(from start: CGFloat, to end: CGFloat) -> Cubic {
        if start == 0 && end == 1 { return self }
        let prefix = end == 1 ? self : split(at: end).0
        return start == 0 ? prefix : prefix.split(at: start / end).1
    }
}
