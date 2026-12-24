import CoreGraphics
import Foundation

// MARK: - Contours

nonisolated struct Contour {
    var points: [PathPoint]
    var closed: Bool

    func applying(_ m: CGAffineTransform) -> Contour {
        Contour(points: points.map { PathPoint($0.p.applying(m), inC: $0.inC?.applying(m), outC: $0.outC?.applying(m), cornerRadius: $0.cornerRadius) }, closed: closed)
    }

    var reversed: Contour {
        Contour(points: points.reversed().map { PathPoint($0.p, inC: $0.outC, outC: $0.inC, cornerRadius: $0.cornerRadius) }, closed: closed)
    }

    /// A polygon through the curve, for area and containment tests.
    var polyline: [CGPoint] {
        var out: [CGPoint] = []
        let n = points.count
        for i in 0..<(closed ? n : n - 1) {
            let c = Cubic(from: points[i], to: points[(i + 1) % n])
            for k in 0..<(c.isLine ? 1 : 12) { out.append(c.point(at: CGFloat(k) / (c.isLine ? 1 : 12))) }
        }
        return out
    }

    var signedArea: CGFloat {
        let p = polyline
        guard p.count > 2 else { return 0 }
        var a: CGFloat = 0
        for i in p.indices { let q = p[(i + 1) % p.count]; a += p[i].x * q.y - q.x * p[i].y }
        return a / 2
    }

    /// Re-orients nested closed contours so that filling with the nonzero rule gives the
    /// even-odd result: each contour winds opposite to the one around it.
    static func orientForNonzero(_ contours: [Contour]) -> [Contour] {
        let polylines = contours.map { $0.polyline }
        let boxes = polylines.map { CGRect(points: $0) }
        let shapes = polylines.map { poly -> CGPath in
            let path = CGMutablePath()
            path.addLines(between: poly)
            path.closeSubpath()
            return path
        }
        return contours.enumerated().map { i, c in
            guard c.closed, let probe = polylines[i].first else { return c }
            var depth = 0
            for j in contours.indices where j != i && contours[j].closed && boxes[j].contains(probe) && shapes[j].contains(probe, using: .winding) {
                depth += 1
            }
            let wantPositive = depth % 2 == 0
            return (c.signedArea > 0) == wantPositive ? c : c.reversed
        }
    }
}

// MARK: - Path data

/// Reads SVG path data (every command, absolute and relative) into contours of cubic
/// Béziers. Quadratics are raised to cubics and elliptical arcs are split into ≤90° cubic
/// pieces, both exactly or to within a tiny fraction of a pixel.
nonisolated struct PathDataParser {
    private var contours: [Contour] = []
    private var current: [PathPoint] = []
    private var pen = CGPoint.zero
    private var start = CGPoint.zero
    private var lastCubicControl: CGPoint?
    private var lastQuadControl: CGPoint?

    mutating func parse(_ d: String) -> [Contour] {
        var s = NumberScanner(Array(d.utf8))
        var command: UInt8 = 0
        while true {
            s.skipSeparators()
            guard let c = s.peek() else { break }
            if NumberScanner.isCommand(c) { command = c; s.advance() } else if command == 0 { s.advance(); continue }
            let rel = command >= 97   // lowercase
            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { rel ? CGPoint(x: pen.x + x, y: pen.y + y) : CGPoint(x: x, y: y) }
            switch command | 0x20 {   // lowercase for matching
            case UInt8(ascii: "m"):
                guard let x = s.number(), let y = s.number() else { command = 0; continue }
                finish(closed: false)
                pen = pt(x, y); start = pen
                current = [PathPoint(pen)]
                // Further pairs after a moveto are implicit linetos.
                command = rel ? UInt8(ascii: "l") : UInt8(ascii: "L")
                clearControls()
            case UInt8(ascii: "z"):
                close()
                command = 0
            case UInt8(ascii: "l"):
                guard let x = s.number(), let y = s.number() else { command = 0; continue }
                line(to: pt(x, y))
            case UInt8(ascii: "h"):
                guard let x = s.number() else { command = 0; continue }
                line(to: CGPoint(x: rel ? pen.x + x : x, y: pen.y))
            case UInt8(ascii: "v"):
                guard let y = s.number() else { command = 0; continue }
                line(to: CGPoint(x: pen.x, y: rel ? pen.y + y : y))
            case UInt8(ascii: "c"):
                guard let x1 = s.number(), let y1 = s.number(), let x2 = s.number(), let y2 = s.number(),
                      let x = s.number(), let y = s.number() else { command = 0; continue }
                cubic(pt(x1, y1), pt(x2, y2), pt(x, y))
            case UInt8(ascii: "s"):
                guard let x2 = s.number(), let y2 = s.number(), let x = s.number(), let y = s.number() else { command = 0; continue }
                let c1 = lastCubicControl.map { pen * 2 - $0 } ?? pen
                cubic(c1, pt(x2, y2), pt(x, y))
            case UInt8(ascii: "q"):
                guard let x1 = s.number(), let y1 = s.number(), let x = s.number(), let y = s.number() else { command = 0; continue }
                quad(pt(x1, y1), pt(x, y))
            case UInt8(ascii: "t"):
                guard let x = s.number(), let y = s.number() else { command = 0; continue }
                let q = lastQuadControl.map { pen * 2 - $0 } ?? pen
                quad(q, pt(x, y))
            case UInt8(ascii: "a"):
                guard let rx = s.number(), let ry = s.number(), let rot = s.number(),
                      let large = s.flag(), let sweep = s.flag(), let x = s.number(), let y = s.number() else { command = 0; continue }
                arc(rx: rx, ry: ry, rotation: rot, large: large, sweep: sweep, to: pt(x, y))
            default:
                s.advance()
            }
        }
        finish(closed: false)
        return contours
    }

    private mutating func clearControls() { lastCubicControl = nil; lastQuadControl = nil }

    private mutating func beginIfNeeded() {
        if current.isEmpty { current = [PathPoint(pen)]; start = pen }
    }

    private mutating func line(to p: CGPoint) {
        beginIfNeeded()
        current.append(PathPoint(p))
        pen = p
        clearControls()
    }

    private mutating func cubic(_ c1: CGPoint, _ c2: CGPoint, _ p: CGPoint) {
        beginIfNeeded()
        // A control on its own anchor adds nothing; leave it out so corners stay corners.
        if c1 != pen { current[current.count - 1].outC = c1 }
        current.append(PathPoint(p, inC: c2 == p ? nil : c2))
        pen = p
        lastCubicControl = c2
        lastQuadControl = nil
    }

    private mutating func quad(_ q: CGPoint, _ p: CGPoint) {
        let c1 = pen + (q - pen) * (2.0 / 3), c2 = p + (q - p) * (2.0 / 3)
        cubic(c1, c2, p)
        lastCubicControl = nil
        lastQuadControl = q
    }

    private mutating func close() {
        guard !current.isEmpty else { pen = start; return }
        finish(closed: true)
        pen = start
        clearControls()
    }

    private mutating func finish(closed: Bool) {
        defer { current = [] }
        var pts = current
        guard pts.count >= 2 else { return }
        if closed, pts.count > 2, let first = pts.first, let last = pts.last, first.p.distance(to: last.p) < 1e-6 {
            // An explicit segment back to the start: merge the duplicate anchor.
            pts[0].inC = last.inC
            pts.removeLast()
        }
        contours.append(Contour(points: pts, closed: closed))
    }

    /// Endpoint arc → center parameterisation (SVG spec F.6.5), then ≤90° cubic pieces.
    private mutating func arc(rx rxIn: CGFloat, ry ryIn: CGFloat, rotation: CGFloat, large: Bool, sweep: Bool, to p: CGPoint) {
        let p0 = pen
        var rx = abs(rxIn), ry = abs(ryIn)
        guard rx > 1e-9, ry > 1e-9, p0 != p else { line(to: p); return }
        let phi = rotation * .pi / 180, cosP = cos(phi), sinP = sin(phi)
        let dx = (p0.x - p.x) / 2, dy = (p0.y - p.y) / 2
        let x1 = cosP * dx + sinP * dy, y1 = -sinP * dx + cosP * dy
        let lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry)
        if lambda > 1 { rx *= sqrt(lambda); ry *= sqrt(lambda) }
        let num = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
        let den = rx * rx * y1 * y1 + ry * ry * x1 * x1
        var coef = sqrt(max(0, num / den))
        if large == sweep { coef = -coef }
        let cxp = coef * rx * y1 / ry, cyp = -coef * ry * x1 / rx
        let cx = cosP * cxp - sinP * cyp + (p0.x + p.x) / 2
        let cy = sinP * cxp + cosP * cyp + (p0.y + p.y) / 2
        func angle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
            let a = atan2(ux * vy - uy * vx, ux * vx + uy * vy)
            return a
        }
        let theta1 = angle(1, 0, (x1 - cxp) / rx, (y1 - cyp) / ry)
        var delta = angle((x1 - cxp) / rx, (y1 - cyp) / ry, (-x1 - cxp) / rx, (-y1 - cyp) / ry)
        if !sweep && delta > 0 { delta -= 2 * .pi } else if sweep && delta < 0 { delta += 2 * .pi }
        let pieces = max(1, Int(ceil(abs(delta) / (.pi / 2) - 1e-9)))
        let step = delta / CGFloat(pieces)
        let k = 4.0 / 3 * tan(step / 4)
        func point(_ t: CGFloat) -> CGPoint {
            CGPoint(x: cx + rx * cos(t) * cosP - ry * sin(t) * sinP, y: cy + rx * cos(t) * sinP + ry * sin(t) * cosP)
        }
        func derivative(_ t: CGFloat) -> CGPoint {
            CGPoint(x: -rx * sin(t) * cosP - ry * cos(t) * sinP, y: -rx * sin(t) * sinP + ry * cos(t) * cosP)
        }
        var t = theta1
        for i in 0..<pieces {
            let t2 = t + step
            let a = point(t), b = i == pieces - 1 ? p : point(t2)
            cubic(a + derivative(t) * k, b - derivative(t2) * k, b)
            t = t2
        }
        clearControls()
    }
}

