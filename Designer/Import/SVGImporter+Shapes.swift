import CoreGraphics
import Foundation

/// A transform split into the parts a native shape can carry: scale, rotation and a flip.
nonisolated struct SVGDecomposed {
    var sx: CGFloat
    var sy: CGFloat
    /// Degrees, clockwise on screen (the transform's own angle).
    var rotation: Double
    var flipX: Bool
    var flipY: Bool
    /// False when the transform skews: a native shape can't hold that.
    var isOrthogonal: Bool

    init(_ m: CGAffineTransform) {
        sx = hypot(m.a, m.b)
        sy = hypot(m.c, m.d)
        let det = m.a * m.d - m.b * m.c
        isOrthogonal = sx > 1e-9 && sy > 1e-9 && abs(m.a * m.c + m.b * m.d) <= 1e-6 * sx * sy
        var angle = degrees(atan2(m.b, m.a))
        var fx = false, fy = det < 0
        if fy, abs(abs(angle) - 180) < 1e-6 { angle = 0; fx = true; fy = false }
        if abs(angle) < 1e-7 { angle = 0 }
        rotation = angle
        flipX = fx
        flipY = fy
    }
}

nonisolated extension SVGBuilder {
    /// A shape before paint: the node (no parent yet) and its bounds in the element's own space,
    /// which `objectBoundingBox` gradients and clips are measured against.
    struct Shape {
        var node: Node
        var bbox: CGRect
    }

    // MARK: Visiting

    func visitShape(_ e: Element, _ ctx: Ctx, props: [String: String], m: CGAffineTransform, opacity: Double, fx: Effects) -> [UUID] {
        guard !ctx.style.hidden, var shape = makeShape(e, m: m, ctx: ctx, evenOdd: ctx.style.fillRule == "evenodd") else { return [] }
        if e.attributes["id"] == nil, e.attributes["data-name"] == nil, let name = ctx.name { shape.node.name = name }
        applyPaints(&shape.node, style: ctx.style, ctm: m, bbox: shape.bbox, isLine: e.name == "line", viewport: ctx.viewport)
        guard !shape.node.fills.isEmpty || !shape.node.strokes.isEmpty else { return [] }
        shape.node.opacity = opacity
        shape.node.blendMode = fx.blend
        if let f = fx.filter ?? ctx.filter { apply(f, to: &shape.node, ctm: m) }
        return emit(shape.node, ctm: m, ctx: ctx, fx: fx, bbox: shape.bbox)
    }

    /// Adds a finished layer to the import, inside a clip group when the element is clipped or masked.
    func emit(_ node: Node, ctm m: CGAffineTransform, ctx: Ctx, fx: Effects, bbox: CGRect?) -> [UUID] {
        var n = node
        guard fx.clip != nil || fx.mask != nil else {
            n.parentID = ctx.parent
            nodes.append(n)
            return [n.id]
        }
        var g = Node(kind: .group, name: "Group", rect: .zero)
        g.parentID = ctx.parent
        let gi = nodes.count
        nodes.append(g)
        guard let masks = clipNodes(fx, ctm: m, parent: g.id, ctx: ctx, bbox: { bbox }) else {
            nodes.remove(at: gi)
            return []
        }
        n.parentID = g.id
        nodes.append(n)
        nodes[gi].childIDs = masks + [n.id]
        return [g.id]
    }

    // MARK: Shapes

    /// The geometry of a basic shape or path under `m`, with no paint.
    func makeShape(_ e: Element, m: CGAffineTransform, ctx: Ctx, evenOdd: Bool) -> Shape? {
        let a = properties(e)
        let vp = ctx.viewport
        let fs = ctx.style.fontSize
        let diagonal = sqrt((vp.width * vp.width + vp.height * vp.height) / 2)
        func x(_ k: String) -> CGFloat { SVGValues.length(a[k], reference: vp.width, fontSize: fs) ?? 0 }
        func y(_ k: String) -> CGFloat { SVGValues.length(a[k], reference: vp.height, fontSize: fs) ?? 0 }
        func r(_ k: String) -> CGFloat { SVGValues.length(a[k], reference: diagonal, fontSize: fs) ?? 0 }
        let d = SVGDecomposed(m)

        switch e.name {
        case "rect":
            let rect = CGRect(x: x("x"), y: y("y"), width: x("width"), height: y("height"))
            guard rect.width > 0, rect.height > 0 else { return nil }
            var rx = SVGValues.length(a["rx"], reference: vp.width, fontSize: fs)
            var ry = SVGValues.length(a["ry"], reference: vp.height, fontSize: fs)
            if rx == nil { rx = ry }
            if ry == nil { ry = rx }
            let cx = min(max(rx ?? 0, 0), rect.width / 2), cy = min(max(ry ?? 0, 0), rect.height / 2)
            if d.isOrthogonal, abs(cx * d.sx - cy * d.sy) <= 0.005 * max(cx * d.sx, cy * d.sy) + 1e-6 {
                var n = native(.rectangle, name: layerName(e, fallback: "Rectangle"), rect: rect, d: d, m: m)
                n.cornerRadius = Double(cx * d.sx)
                return Shape(node: n, bbox: rect)
            }
            return pathShape(e, [Self.roundedRect(rect, rx: cx, ry: cy)], m: m, evenOdd: evenOdd, fallback: "Rectangle")
        case "circle", "ellipse":
            let rx = e.name == "circle" ? r("r") : x("rx"), ry = e.name == "circle" ? r("r") : y("ry")
            guard rx > 0, ry > 0 else { return nil }
            let rect = CGRect(x: x("cx") - rx, y: y("cy") - ry, width: rx * 2, height: ry * 2)
            if d.isOrthogonal {
                return Shape(node: native(.ellipse, name: layerName(e, fallback: "Ellipse"), rect: rect, d: d, m: m), bbox: rect)
            }
            return pathShape(e, [Self.ellipse(rect)], m: m, evenOdd: evenOdd, fallback: "Ellipse")
        case "line":
            let c = Contour(points: [PathPoint(CGPoint(x: x("x1"), y: y("y1"))), PathPoint(CGPoint(x: x("x2"), y: y("y2")))], closed: false)
            return pathShape(e, [c], m: m, evenOdd: false, fallback: "Line")
        case "polyline", "polygon":
            let v = SVGValues.numbers(a["points"] ?? "")
            var pts: [PathPoint] = []
            var i = 0
            while i + 1 < v.count { pts.append(PathPoint(CGPoint(x: v[i], y: v[i + 1]))); i += 2 }
            guard pts.count >= 2 else { return nil }
            return pathShape(e, [Contour(points: pts, closed: e.name == "polygon")], m: m, evenOdd: evenOdd,
                             fallback: e.name == "polygon" ? "Polygon" : "Vector")
        case "path":
            var parser = PathDataParser()
            return pathShape(e, parser.parse(a["d"] ?? ""), m: m, evenOdd: evenOdd, fallback: "Vector")
        default:
            return nil
        }
    }

    /// A rectangle or ellipse carrying the transform as scale, rotation and flip.
    func native(_ kind: NodeKind, name: String, rect: CGRect, d: SVGDecomposed, m: CGAffineTransform) -> Node {
        var n = Node(kind: kind, name: name, rect: CGRect(x: 0, y: 0, width: rect.width * d.sx, height: rect.height * d.sy))
        n.rotation = d.rotation
        n.flipX = d.flipX
        n.flipY = d.flipY
        n.setCenter(CGPoint(x: rect.midX, y: rect.midY).applying(m))
        return n
    }

    /// A vector path with the transform baked into its points.
    private func pathShape(_ e: Element, _ contours: [Contour], m: CGAffineTransform, evenOdd: Bool, fallback: String) -> Shape? {
        let local = contours.filter { $0.points.count >= 2 }
        guard !local.isEmpty else { return nil }
        let bbox = Self.bounds(of: local)
        var cs = local.map { $0.applying(m) }
        if evenOdd, cs.count > 1 { cs = Contour.orientForNonzero(cs) }
        var points: [PathPoint] = []
        var starts: [Int] = []
        for c in cs {
            if !points.isEmpty { starts.append(points.count) }
            points += c.points
        }
        let flags = cs.map(\.closed)
        var n = Node(kind: .path, name: layerName(e, fallback: fallback), rect: .zero)
        n.path = VectorPath(points: points, closed: flags.count == 1 ? flags[0] : false,
                            contourStarts: starts.isEmpty ? nil : starts, closedContours: flags.count > 1 ? flags : nil)
        n.x = 0; n.y = 0; n.width = 0; n.height = 0
        Self.normalizePath(&n)
        return Shape(node: n, bbox: bbox)
    }

    /// Makes a path node's bounds hug the path again without moving it on the page.
    static func normalizePath(_ n: inout Node) {
        guard var v = n.path, !v.points.isEmpty else { return }
        let b = ShapeGeometry.vector(v).boundingBoxOfPath
        guard !b.isNull, b.width.isFinite, b.height.isFinite else { return }
        let newCenter = b.center.applying(n.transform)
        v.points = v.points.map { $0.offset(by: CGPoint(x: -b.minX, y: -b.minY)) }
        n.path = v
        n.width = b.width
        n.height = b.height
        n.setCenter(newCenter)
    }

    static func bounds(of contours: [Contour]) -> CGRect {
        let path = CGMutablePath()
        for c in contours {
            guard let first = c.points.first else { continue }
            path.move(to: first.p)
            let n = c.points.count
            for i in 1..<n {
                let s = Cubic(from: c.points[i - 1], to: c.points[i])
                path.addCurve(to: s.p3, control1: s.c1, control2: s.c2)
            }
            if c.closed, n > 1 {
                let s = Cubic(from: c.points[n - 1], to: first)
                path.addCurve(to: s.p3, control1: s.c1, control2: s.c2)
                path.closeSubpath()
            }
        }
        return path.boundingBoxOfPath
    }

    static func roundedRect(_ r: CGRect, rx: CGFloat, ry: CGFloat) -> Contour {
        guard rx > 0, ry > 0 else {
            return Contour(points: [
                PathPoint(CGPoint(x: r.minX, y: r.minY)), PathPoint(CGPoint(x: r.maxX, y: r.minY)),
                PathPoint(CGPoint(x: r.maxX, y: r.maxY)), PathPoint(CGPoint(x: r.minX, y: r.maxY))], closed: true)
        }
        let k: CGFloat = 0.552_284_749_8
        let kx = rx * k, ky = ry * k
        let (x0, x1, y0, y1) = (r.minX, r.maxX, r.minY, r.maxY)
        return Contour(points: [
            PathPoint(CGPoint(x: x0 + rx, y: y0), inC: CGPoint(x: x0 + rx - kx, y: y0)),
            PathPoint(CGPoint(x: x1 - rx, y: y0), outC: CGPoint(x: x1 - rx + kx, y: y0)),
            PathPoint(CGPoint(x: x1, y: y0 + ry), inC: CGPoint(x: x1, y: y0 + ry - ky)),
            PathPoint(CGPoint(x: x1, y: y1 - ry), outC: CGPoint(x: x1, y: y1 - ry + ky)),
            PathPoint(CGPoint(x: x1 - rx, y: y1), inC: CGPoint(x: x1 - rx + kx, y: y1)),
            PathPoint(CGPoint(x: x0 + rx, y: y1), outC: CGPoint(x: x0 + rx - kx, y: y1)),
            PathPoint(CGPoint(x: x0, y: y1 - ry), inC: CGPoint(x: x0, y: y1 - ry + ky)),
            PathPoint(CGPoint(x: x0, y: y0 + ry), outC: CGPoint(x: x0, y: y0 + ry - ky)),
        ], closed: true)
    }

    static func ellipse(_ r: CGRect) -> Contour {
        let k: CGFloat = 0.552_284_749_8
        let cx = r.midX, cy = r.midY, rx = r.width / 2, ry = r.height / 2
        return Contour(points: [
            PathPoint(CGPoint(x: cx + rx, y: cy), inC: CGPoint(x: cx + rx, y: cy - ry * k), outC: CGPoint(x: cx + rx, y: cy + ry * k)),
            PathPoint(CGPoint(x: cx, y: cy + ry), inC: CGPoint(x: cx + rx * k, y: cy + ry), outC: CGPoint(x: cx - rx * k, y: cy + ry)),
            PathPoint(CGPoint(x: cx - rx, y: cy), inC: CGPoint(x: cx - rx, y: cy + ry * k), outC: CGPoint(x: cx - rx, y: cy - ry * k)),
            PathPoint(CGPoint(x: cx, y: cy - ry), inC: CGPoint(x: cx - rx * k, y: cy - ry), outC: CGPoint(x: cx + rx * k, y: cy - ry)),
        ], closed: true)
    }
}
