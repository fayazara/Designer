import CoreGraphics
import Foundation

nonisolated extension VectorPath {
    /// Converts any Core Graphics path (boolean results, stroked outlines, rounded rects…) into
    /// an editable vector: lines stay lines, quadratic curves are raised to cubics, and each
    /// subpath becomes a contour with its own closed flag.
    ///
    /// A closed subpath whose last point sits on its first (CG often writes the closing line
    /// explicitly) is merged into one anchor, so the result has no zero-length closing edge.
    /// Subpaths with a single point and no segments are dropped.
    init(cgPath: CGPath) {
        var points: [PathPoint] = []
        var starts: [Int] = []
        var flags: [Bool] = []
        var contourStart = 0
        var open = false
        /// Where an implicit new subpath begins after a close (CG's current point is the start).
        var restart: CGPoint?
        var subpathStart = CGPoint.zero

        func finish(closed: Bool) {
            defer { open = false }
            guard open else { return }
            let first = contourStart, last = points.count - 1
            if closed, last > first, Self.same(points[first].p, points[last].p) {
                points[first].inC = points[last].inC
                points.removeLast()
            }
            // A lone moveTo (or a collapsed loop) draws nothing.
            if points.count - contourStart < 2 {
                points.removeSubrange(contourStart...)
                return
            }
            if contourStart > 0 { starts.append(contourStart) }
            flags.append(closed)
        }

        func begin(at p: CGPoint) {
            finish(closed: false)
            contourStart = points.count
            points.append(PathPoint(p))
            open = true
            subpathStart = p
        }

        /// Appends a segment ending at `p`; `c1`/`c2` are nil for a straight line.
        func segment(to p: CGPoint, c1: CGPoint?, c2: CGPoint?) {
            if !open { begin(at: restart ?? subpathStart) }
            restart = nil
            var end = PathPoint(p)
            if let c1, let c2 {
                let from = points[points.count - 1].p
                if c1 != from { points[points.count - 1].outC = c1 }
                // Controls sitting on both anchors leave the segment a plain line.
                if c2 != p { end.inC = c2 }
            }
            points.append(end)
        }

        cgPath.applyWithBlock { element in
            let e = element.pointee
            let p = e.points
            switch e.type {
            case .moveToPoint:
                restart = nil
                begin(at: p[0])
            case .addLineToPoint:
                segment(to: p[0], c1: nil, c2: nil)
            case .addQuadCurveToPoint:
                let from = open ? points[points.count - 1].p : (restart ?? subpathStart)
                let q = p[0], end = p[1]
                // Quadratic → cubic: the controls are two thirds of the way to the quad's handle.
                segment(to: end, c1: from + (q - from) * (2.0 / 3), c2: end + (q - end) * (2.0 / 3))
            case .addCurveToPoint:
                segment(to: p[2], c1: p[0], c2: p[1])
            case .closeSubpath:
                if open {
                    finish(closed: true)
                    restart = subpathStart
                }
            @unknown default:
                break
            }
        }
        finish(closed: false)

        self.init(points: points, closed: flags.first ?? false,
                  contourStarts: starts.isEmpty ? nil : starts,
                  closedContours: flags.count > 1 ? flags : nil)
    }

    private static func same(_ a: CGPoint, _ b: CGPoint) -> Bool {
        abs(a.x - b.x) < 1e-4 && abs(a.y - b.y) < 1e-4
    }
}
