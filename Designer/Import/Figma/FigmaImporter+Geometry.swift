import CoreGraphics
import Foundation

// Placing Figma layers on Designer's page and turning Figma geometry into Designer paths.

/// A Figma transform split into what a Designer node stores.
nonisolated struct FigPlacement {
    var rect: CGRect
    var rotation: Double
    var flipX: Bool
    /// Scale baked into the size (Figma transforms are normally rigid, so this is usually 1).
    var scale: CGSize
    var axisTilt: Double?

    init(size: CGSize, world m: CGAffineTransform) {
        let sx = hypot(m.a, m.b), sy = hypot(m.c, m.d)
        let det = m.a * m.d - m.b * m.c
        scale = CGSize(width: sx > 1e-9 ? sx : 1, height: sy > 1e-9 ? sy : 1)
        flipX = det < 0
        let theta = flipX ? atan2(-m.b, -m.a) : atan2(m.b, m.a)
        var deg = Double(theta) * 180 / .pi
        if abs(deg) < 1e-6 { deg = 0 }
        if deg <= -180 { deg += 360 }
        if deg > 180 { deg -= 360 }
        rotation = deg
        let dot = (m.a * m.c + m.b * m.d) / max(sx * sy, 1e-12)
        // In the rotated, possibly reflected basis the unit Y axis is
        // (dot, |det| / (sx * sy)). Reject singular bases before hit testing.
        if abs(dot) > 1e-6, abs(det) > 1e-8 * sx * sy {
            axisTilt = atan2(m.a * m.c + m.b * m.d, abs(det)) * 180 / .pi
        }
        let w = size.width * scale.width, h = size.height * scale.height
        let c = CGPoint(x: size.width / 2, y: size.height / 2).applying(m)
        rect = CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h)
    }
}

extension CGAffineTransform {
    /// A Figma `Matrix` (m00 m01 m02 / m10 m11 m12).
    nonisolated init?(fig v: KiwiValue?) {
        guard let v, let a = v["m00"]?.double, let c = v["m01"]?.double, let tx = v["m02"]?.double,
              let b = v["m10"]?.double, let d = v["m11"]?.double, let ty = v["m12"]?.double else { return nil }
        self.init(a: a, b: b, c: c, d: d, tx: tx, ty: ty)
    }
}

nonisolated enum FigGeometry {
    // MARK: Commands blobs

    /// `fillGeometry` / `strokeGeometry` blobs: 0 close, 1 move, 2 line, 3 quad, 4 cubic, with
    /// little-endian Float32 coordinates in the layer's local space.
    static func contours(commands data: Data) -> [Contour] {
        let b = [UInt8](data)
        var i = 0
        func f() -> CGFloat? {
            guard i + 4 <= b.count else { return nil }
            let bits = UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
            i += 4
            return CGFloat(Float(bitPattern: bits))
        }
        func pt() -> CGPoint? { guard let x = f(), let y = f() else { return nil }; return CGPoint(x: x, y: y) }
        var out: [Contour] = []
        var cur: [PathPoint] = []
        func flush(closed: Bool) {
            guard !cur.isEmpty else { return }
            var pts = cur
            if closed, pts.count > 1, let last = pts.last, last.p.distance(to: pts[0].p) < 1e-4 {
                pts[0].inC = last.inC
                pts.removeLast()
            }
            out.append(Contour(points: pts, closed: closed))
            cur = []
        }
        while i < b.count {
            let cmd = b[i]; i += 1
            switch cmd {
            case 0: flush(closed: true)
            case 1:
                flush(closed: false)
                guard let p = pt() else { return out }
                cur = [PathPoint(p)]
            case 2:
                guard let p = pt() else { return out }
                if cur.isEmpty { cur = [PathPoint(p)] } else { cur.append(PathPoint(p)) }
            case 3:
                guard let c = pt(), let p = pt() else { return out }
                let from = cur.last?.p ?? c
                if cur.isEmpty { cur = [PathPoint(from)] }
                cur[cur.count - 1].outC = from + (c - from) * (2.0 / 3.0)
                cur.append(PathPoint(p, inC: p + (c - p) * (2.0 / 3.0)))
            case 4:
                guard let c1 = pt(), let c2 = pt(), let p = pt() else { return out }
                if cur.isEmpty { cur = [PathPoint(c1)] }
                cur[cur.count - 1].outC = c1
                cur.append(PathPoint(p, inC: c2))
            default:
                return out
            }
        }
        flush(closed: false)
        return out
    }

    // MARK: Vector networks

    struct Network {
        struct Segment { var start: Int; var end: Int; var t1: CGPoint; var t2: CGPoint }
        struct Region { var evenOdd: Bool; var loops: [[Int]] }
        var vertices: [CGPoint] = []
        /// Each vertex's entry in the layer's `styleOverrideTable` (0 is none).
        var styles: [Int] = []
        var segments: [Segment] = []
        var regions: [Region] = []
    }

    /// Reads `vectorNetworkBlob`: vertex, segment and region counts, then 12-byte vertices
    /// (style, x, y), 28-byte segments (style, start, tangent, end, tangent) and regions (style
    /// with the winding rule in bit 0, then loops of segment indices).
    static func network(_ data: Data) -> Network? {
        let b = [UInt8](data)
        var i = 0
        func u32() -> Int? {
            guard i + 4 <= b.count else { return nil }
            defer { i += 4 }
            return Int(UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24)
        }
        func f() -> CGFloat? { u32().map { CGFloat(Float(bitPattern: UInt32($0))) } }
        guard let nv = u32(), let ns = u32(), let nr = u32(), nv < 1_000_000, ns < 1_000_000, nr < 100_000 else { return nil }
        guard nv * 12 + ns * 28 + nr * 8 <= b.count - i else { return nil }
        var net = Network()
        net.vertices.reserveCapacity(nv)
        net.segments.reserveCapacity(ns)
        net.regions.reserveCapacity(nr)
        for _ in 0..<nv {
            guard let style = u32(), let x = f(), let y = f() else { return nil }
            net.styles.append(style)
            net.vertices.append(CGPoint(x: x, y: y))
        }
        for _ in 0..<ns {
            guard u32() != nil, let s = u32(), let tx1 = f(), let ty1 = f(), let e = u32(), let tx2 = f(), let ty2 = f(),
                  s < nv, e < nv else { return nil }
            net.segments.append(.init(start: s, end: e, t1: CGPoint(x: tx1, y: ty1), t2: CGPoint(x: tx2, y: ty2)))
        }
        for _ in 0..<nr {
            guard let style = u32(), let nl = u32(), nl < 100_000 else { return nil }
            var loops: [[Int]] = []
            for _ in 0..<nl {
                guard let n = u32(), n < 1_000_000 else { return nil }
                var loop: [Int] = []
                for _ in 0..<n { guard let s = u32(), s < ns else { return nil }; loop.append(s) }
                loops.append(loop)
            }
            net.regions.append(.init(evenOdd: style & 1 == 0, loops: loops))
        }
        return net
    }

    /// The network as contours: every region loop, then the segments no region uses, chained
    /// into open (or closed) runs. Coordinates are scaled by `k` (normalised size → layer size).
    /// `radii` holds the corner radius of each vertex style that sets one.
    static func contours(_ net: Network, scale k: CGSize, radii: [Int: Double] = [:]) -> (contours: [Contour], evenOdd: Bool) {
        let v = net.vertices.map { CGPoint(x: $0.x * k.width, y: $0.y * k.height) }
        // Some .fig layers are editable anchors without any connected segments.
        if net.segments.isEmpty { return (v.map { Contour(points: [PathPoint($0)], closed: false) }, false) }
        func tangent(_ t: CGPoint) -> CGPoint { CGPoint(x: t.x * k.width, y: t.y * k.height) }
        typealias Oriented = (from: Int, to: Int, c1: CGPoint?, c2: CGPoint?)
        func oriented(_ s: Int, reversed: Bool) -> Oriented {
            let seg = net.segments[s]
            let a = seg.t1 == .zero ? nil : v[seg.start] + tangent(seg.t1)
            let b = seg.t2 == .zero ? nil : v[seg.end] + tangent(seg.t2)
            return reversed ? (seg.end, seg.start, b, a) : (seg.start, seg.end, a, b)
        }
        func point(_ i: Int, inC: CGPoint? = nil) -> PathPoint {
            PathPoint(v[i], inC: inC, cornerRadius: radii.isEmpty ? nil : radii[net.styles[i]])
        }
        func contour(_ chain: [Oriented]) -> Contour? {
            guard let first = chain.first else { return nil }
            var pts = [point(first.from)]
            for s in chain {
                pts[pts.count - 1].outC = s.c1
                pts.append(point(s.to, inC: s.c2))
            }
            let closed = chain.last!.to == first.from && chain.count > 1
            if closed {
                pts[0].inC = pts.last!.inC
                pts.removeLast()
            }
            return Contour(points: pts, closed: closed)
        }

        var used = Set<Int>()
        var out: [Contour] = []
        var evenOdd = false
        for region in net.regions {
            if region.evenOdd { evenOdd = true }
            for loop in region.loops where !loop.isEmpty {
                // Orient each segment so it starts where the previous one ended.
                var chain: [Oriented] = []
                let s0 = net.segments[loop[0]]
                var reverseFirst = false
                if loop.count > 1 {
                    let s1 = net.segments[loop[1]]
                    reverseFirst = !(s0.end == s1.start || s0.end == s1.end)
                }
                chain.append(oriented(loop[0], reversed: reverseFirst))
                for s in loop.dropFirst() {
                    let seg = net.segments[s]
                    chain.append(oriented(s, reversed: seg.start != chain.last!.to && seg.end == chain.last!.to))
                }
                used.formUnion(loop)
                if let c = contour(chain) { out.append(c) }
            }
        }

        // Loose segments: walk from vertices that end a run, then whatever cycles remain.
        let loose = net.segments.indices.filter { !used.contains($0) }
        if !loose.isEmpty {
            var byVertex: [Int: [Int]] = [:]
            for s in loose { byVertex[net.segments[s].start, default: []].append(s); byVertex[net.segments[s].end, default: []].append(s) }
            // Consume each adjacency once, including at high-degree junctions.
            var left = Set(loose)
            var cursor: [Int: Int] = [:]
            func next(_ vertex: Int) -> Int? {
                guard let edges = byVertex[vertex] else { return nil }
                var i = cursor[vertex] ?? 0
                defer { cursor[vertex] = i }
                while i < edges.count {
                    let edge = edges[i]
                    i += 1
                    if left.remove(edge) != nil { return edge }
                }
                return nil
            }
            func walk(from start: Int) -> [Oriented] {
                var chain: [Oriented] = []
                var at = start
                while let s = next(at) {
                    let o = oriented(s, reversed: net.segments[s].start != at)
                    chain.append(o)
                    at = o.to
                    // Don't run through a junction: a branch point starts its own run.
                    if (byVertex[at]?.count ?? 0) != 2 { break }
                }
                return chain
            }
            let ends = byVertex.keys.sorted().filter { byVertex[$0]!.count != 2 }
            for e in ends {
                while let c = contour(walk(from: e)) { out.append(c) }
            }
            for s in loose where left.contains(s) {
                if let c = contour(walk(from: net.segments[s].start)) { out.append(c) }
            }
        }
        return (out, evenOdd)
    }

    /// Contours as one Designer path (several contours stay in one layer).
    static func path(_ contours: [Contour], evenOdd: Bool) -> VectorPath? {
        var list = contours.filter { !$0.points.isEmpty }
        guard !list.isEmpty else { return nil }
        if evenOdd, list.filter(\.closed).count > 1 { list = Contour.orientForNonzero(list) }
        if list.count == 1 { return VectorPath(points: list[0].points, closed: list[0].closed) }
        var points: [PathPoint] = []
        var starts: [Int] = []
        for (i, c) in list.enumerated() {
            if i > 0 { starts.append(points.count) }
            points.append(contentsOf: c.points)
        }
        return VectorPath(points: points, closed: false, contourStarts: starts, closedContours: list.map(\.closed))
    }
}
