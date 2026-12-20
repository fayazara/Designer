import CoreGraphics
import Foundation

/// Geometry of strokes with a different width on each side (Figma's individual strokes) for
/// rectangles, frames and images.
///
/// A stroke is the region between an outer and an inner outline. Each outline is the node's
/// rounded rectangle moved outward or inward by the width of each side, so:
/// - inside strokes run from the edge inward, outside strokes from the edge outward, centre
///   strokes straddle the edge;
/// - corners are rounded per axis (an elliptical corner whose horizontal radius shrinks by the
///   left/right width and whose vertical radius shrinks by the top/bottom width), so a side
///   with no neighbour drawn simply tapers to nothing around the corner, as in Figma, and two
///   adjacent sides meet in one continuous curve;
/// - where a corner has no radius, adjacent sides meet in a square corner.
///
/// Dashes can't follow that region, so a dashed stroke is drawn as one dashed band per side,
/// clipped to the region: dashes run along the straight part of each side and stop where the
/// side's band leaves the region at a rounded corner.
nonisolated enum SideStrokes {
    /// How far each outline moves from the node's edge, per side, as (outer, inner) outsets;
    /// positive grows the shape, negative shrinks it.
    static func offsets(_ w: StrokeSides, align: StrokeAlign) -> (outer: [CGFloat], inner: [CGFloat]) {
        let sides = [w.top, w.right, w.bottom, w.left].map { CGFloat(max($0, 0)) }
        switch align {
        case .inside: return (sides.map { _ in 0 }, sides.map { -$0 })
        case .center: return (sides.map { $0 / 2 }, sides.map { -$0 / 2 })
        case .outside: return (sides, sides.map { _ in 0 })
        }
    }

    /// The node's rounded rectangle with each side moved by `delta` (top, right, bottom, left).
    /// Returns nil when the result has no area.
    static func outline(of n: Node, delta d: [CGFloat]) -> CGPath? {
        let base = n.localRect
        let r = n.effectiveRadii
        let rect = CGRect(x: base.minX - d[3], y: base.minY - d[0],
                          width: base.width + d[1] + d[3], height: base.height + d[0] + d[2])
        guard rect.width > 0.0001, rect.height > 0.0001 else { return nil }
        // top-left, top-right, bottom-right, bottom-left
        func corner(_ radius: Double, dx: CGFloat, dy: CGFloat) -> CornerArc {
            guard radius > 0.01 else { return CornerArc(0) }
            return CornerArc(rx: max(0, CGFloat(radius) + dx), ry: max(0, CGFloat(radius) + dy))
        }
        let corners = [corner(r.topLeft, dx: d[3], dy: d[0]), corner(r.topRight, dx: d[1], dy: d[0]),
                       corner(r.bottomRight, dx: d[1], dy: d[2]), corner(r.bottomLeft, dx: d[3], dy: d[2])]
        if corners.allSatisfy({ $0.isSharp }) { return CGPath(rect: rect, transform: nil) }
        return ShapeGeometry.roundedRect(rect, corners: corners, smooth: true, smoothing: n.cornerSmoothing.map { CGFloat($0) })
    }

    /// The painted area of a stroke, node-local. Fill it with the even-odd rule.
    static func region(of n: Node, sides w: StrokeSides, align: StrokeAlign) -> CGPath {
        let (outerDelta, innerDelta) = offsets(w, align: align)
        let path = CGMutablePath()
        guard let outer = outline(of: n, delta: outerDelta) else { return path }
        path.addPath(outer)
        if let inner = outline(of: n, delta: innerDelta) { path.addPath(inner) }
        return path
    }

    /// The painted area as a proper (non-overlapping) shape, for Outline Stroke and booleans.
    static func filledRegion(of n: Node, sides w: StrokeSides, align: StrokeAlign) -> CGPath {
        let (outerDelta, innerDelta) = offsets(w, align: align)
        guard let outer = outline(of: n, delta: outerDelta) else { return CGMutablePath() }
        guard let inner = outline(of: n, delta: innerDelta) else { return outer }
        return outer.subtracting(inner, using: .winding)
    }

    /// One straight line per side that is on, with its width: the centre line of that side's
    /// band, long enough to cross the corners. Stroked with butt caps and a dash pattern, then
    /// clipped to the region, it gives dashed side strokes.
    static func bands(of n: Node, sides w: StrokeSides, align: StrokeAlign) -> [(line: CGPath, width: CGFloat)] {
        let rect = n.localRect
        let reach = CGFloat(w.maxValue) + 1
        func offset(_ width: CGFloat) -> CGFloat {
            switch align {
            case .inside: return width / 2
            case .center: return 0
            case .outside: return -width / 2
            }
        }
        var out: [(CGPath, CGFloat)] = []
        func add(_ from: CGPoint, _ to: CGPoint, _ width: Double) {
            guard width > 0 else { return }
            let p = CGMutablePath()
            p.move(to: from)
            p.addLine(to: to)
            out.append((p, CGFloat(width)))
        }
        let t = CGFloat(w.top), r = CGFloat(w.right), b = CGFloat(w.bottom), l = CGFloat(w.left)
        add(CGPoint(x: rect.minX - reach, y: rect.minY + offset(t)), CGPoint(x: rect.maxX + reach, y: rect.minY + offset(t)), w.top)
        add(CGPoint(x: rect.maxX - offset(r), y: rect.minY - reach), CGPoint(x: rect.maxX - offset(r), y: rect.maxY + reach), w.right)
        add(CGPoint(x: rect.minX - reach, y: rect.maxY - offset(b)), CGPoint(x: rect.maxX + reach, y: rect.maxY - offset(b)), w.bottom)
        add(CGPoint(x: rect.minX + offset(l), y: rect.minY - reach), CGPoint(x: rect.minX + offset(l), y: rect.maxY + reach), w.left)
        return out
    }
}

nonisolated extension Renderer {
    /// Draws a stroke of a node that has per-side widths. Returns false when the node has
    /// none, so the caller strokes the outline as usual.
    func drawSideStroke(_ n: Node, _ s: Stroke, in ctx: CGContext) -> Bool {
        guard let sides = n.activeStrokeSides else { return false }
        guard !sides.isZero else { return true }
        let region = SideStrokes.region(of: n, sides: sides, align: s.align)
        ctx.saveGState()
        defer { ctx.restoreGState() }
        if s.dash > 0 {
            ctx.addPath(region)
            ctx.clip(using: .evenOdd)
            ctx.setStrokeColor(s.color.cgColor)
            ctx.setLineCap(.butt)
            ctx.setLineDash(phase: 0, lengths: [CGFloat(s.dash), CGFloat(s.dash)])
            for band in SideStrokes.bands(of: n, sides: sides, align: s.align) {
                ctx.setLineWidth(band.width)
                ctx.addPath(band.line)
                ctx.strokePath()
            }
        } else {
            ctx.addPath(region)
            ctx.setFillColor(s.color.cgColor)
            ctx.fillPath(using: .evenOdd)
        }
        return true
    }
}
