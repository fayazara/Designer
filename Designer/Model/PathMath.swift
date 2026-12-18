import CoreGraphics
import Foundation

// MARK: - Cubic Bézier segments

/// One segment of a vector path as a cubic Bézier. A straight segment has its control
/// points on its anchors (`isLine`), which keeps it a line through every edit.
nonisolated struct Cubic: Equatable, Sendable {
    var p0: CGPoint, c1: CGPoint, c2: CGPoint, p3: CGPoint
    var isLine: Bool

    init(_ p0: CGPoint, _ c1: CGPoint, _ c2: CGPoint, _ p3: CGPoint, isLine: Bool = false) {
        self.p0 = p0; self.c1 = c1; self.c2 = c2; self.p3 = p3; self.isLine = isLine
    }

    init(from a: PathPoint, to b: PathPoint) {
        let line = a.outC == nil && b.inC == nil
        self.init(a.p, a.outC ?? a.p, b.inC ?? b.p, b.p, isLine: line)
    }

    func point(at t: CGFloat) -> CGPoint {
        if isLine { return p0 + (p3 - p0) * t }
        let u = 1 - t
        let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
        return CGPoint(x: a * p0.x + b * c1.x + c * c2.x + d * p3.x,
                       y: a * p0.y + b * c1.y + c * c2.y + d * p3.y)
    }

    /// de Casteljau subdivision: the two halves trace exactly the original curve.
    func split(at t: CGFloat) -> (Cubic, Cubic) {
        if isLine {
            let m = point(at: t)
            return (Cubic(p0, p0, m, m, isLine: true), Cubic(m, m, p3, p3, isLine: true))
        }
        func lerp(_ a: CGPoint, _ b: CGPoint) -> CGPoint { a + (b - a) * t }
        let q0 = lerp(p0, c1), q1 = lerp(c1, c2), q2 = lerp(c2, p3)
        let r0 = lerp(q0, q1), r1 = lerp(q1, q2)
        let s = lerp(r0, r1)
        return (Cubic(p0, q0, r0, s), Cubic(s, r1, q2, p3))
    }

    /// The parameter and distance of the point on the curve nearest to `p`: a coarse scan
    /// followed by golden-section refinement around the best sample.
    func nearest(to p: CGPoint) -> (t: CGFloat, distance: CGFloat) {
        if isLine {
            let d = p3 - p0
            let len2 = d.x * d.x + d.y * d.y
            guard len2 > 1e-12 else { return (0, p.distance(to: p0)) }
            let t = max(0, min(1, ((p.x - p0.x) * d.x + (p.y - p0.y) * d.y) / len2))
            return (t, p.distance(to: point(at: t)))
        }
        let samples = 48
        var best: CGFloat = 0, bestD = CGFloat.infinity
        for i in 0...samples {
            let t = CGFloat(i) / CGFloat(samples)
            let d = p.distance(to: point(at: t))
            if d < bestD { bestD = d; best = t }
        }
        var lo = max(0, best - 1 / CGFloat(samples)), hi = min(1, best + 1 / CGFloat(samples))
        let g: CGFloat = 0.618_033_988_75
        for _ in 0..<40 {
            let a = hi - (hi - lo) * g, b = lo + (hi - lo) * g
            if p.distance(to: point(at: a)) < p.distance(to: point(at: b)) { hi = b } else { lo = a }
        }
        let t = (lo + hi) / 2
        let d = p.distance(to: point(at: t))
        return d < bestD ? (t, d) : (best, bestD)
    }

    /// Bends the curve so the point at `t` moves by `delta`, the way a designer drags a
    /// segment: only the two inner control points move, and B(t) lands exactly on target.
    ///
    /// B(t) is linear in the controls, so moving c1 by Δ₁ and c2 by Δ₂ shifts B(t) by
    /// 3(1−t)²t·Δ₁ + 3(1−t)t²·Δ₂. Splitting Δ with a weight w that favours the nearer end
    /// (Inkscape's curve-drag weighting) and solving gives Δ₁ = (1−w)Δ / 3(1−t)²t and
    /// Δ₂ = wΔ / 3(1−t)t², so the grabbed point follows the cursor exactly.
    func bent(at t: CGFloat, by delta: CGPoint) -> Cubic {
        let t = max(0.02, min(0.98, t))
        let w: CGFloat
        if t <= 1.0 / 6 { w = 0 }
        else if t <= 0.5 { w = pow((6 * t - 1) / 2, 3) / 2 }
        else if t <= 5.0 / 6 { w = (1 - pow((6 * (1 - t) - 1) / 2, 3)) / 2 + 0.5 }
        else { w = 1 }
        // A straight segment bends from its "thirds" form, the cubic that traces the same line.
        let base = isLine ? Cubic(p0, p0 + (p3 - p0) / 3, p0 + (p3 - p0) * (2.0 / 3), p3) : self
        let d1 = delta * ((1 - w) / (3 * t * (1 - t) * (1 - t)))
        let d2 = delta * (w / (3 * t * t * (1 - t)))
        return Cubic(base.p0, base.c1 + d1, base.c2 + d2, base.p3)
    }
}

// MARK: - Contours and segments

nonisolated extension VectorPath {
    /// The index ranges of each contour in `points`.
    var contours: [Range<Int>] {
        let starts = [0] + (contourStarts ?? []).filter { $0 > 0 && $0 < points.count }
        var out: [Range<Int>] = []
        for (k, s) in starts.enumerated() {
            let e = k + 1 < starts.count ? starts[k + 1] : points.count
            if e > s { out.append(s..<e) }
        }
        return out
    }

    /// Whether a single-contour path loops (two anchors suffice when a segment curves).
    var isClosedContour: Bool { contourStarts == nil && closed && points.count > 1 }

    /// Whether contour `k` (an index into `contours`) loops back to its start.
    func isClosed(contour k: Int) -> Bool {
        let all = contours
        guard all.indices.contains(k), all[k].count > 1 else { return false }
        if all.count == 1 { return closed }
        return closedContours?[safe: k] ?? false
    }

    /// The closed flag of every contour, in order.
    var contourClosedFlags: [Bool] { contours.indices.map { isClosed(contour: $0) } }

    /// Stores per-contour closed flags in canonical form.
    mutating func setContourClosedFlags(_ flags: [Bool]) {
        if contours.count <= 1 {
            closedContours = nil
            closed = (flags.first ?? false) && points.count > 1
        } else {
            closedContours = flags
            closed = flags.allSatisfy { $0 }
        }
    }

    func contour(containing i: Int) -> Range<Int>? { contours.first { $0.contains(i) } }
    private func contourIndex(containing i: Int) -> Int? { contours.firstIndex { $0.contains(i) } }

    /// Every segment as (from, to) indices, including each closed contour's closing segment.
    var segments: [(Int, Int)] {
        var out: [(Int, Int)] = []
        for (k, r) in contours.enumerated() {
            for i in r.dropLast() { out.append((i, i + 1)) }
            if isClosed(contour: k) { out.append((r.upperBound - 1, r.lowerBound)) }
        }
        return out
    }

    func cubic(_ a: Int, _ b: Int) -> Cubic { Cubic(from: points[a], to: points[b]) }

    /// The anchors before and after `i` along its contour (wrapping on a closed contour).
    func neighbours(of i: Int) -> (prev: Int?, next: Int?) {
        guard let k = contourIndex(containing: i) else { return (nil, nil) }
        let r = contours[k]
        let wrap = isClosed(contour: k)
        let prev = i > r.lowerBound ? i - 1 : (wrap ? r.upperBound - 1 : nil)
        let next = i < r.upperBound - 1 ? i + 1 : (wrap ? r.lowerBound : nil)
        return (prev, next)
    }

    /// Whether anchor `i` ends an open contour (nothing to cut there).
    func isEndpoint(_ i: Int) -> Bool {
        let n = neighbours(of: i)
        return n.prev == nil || n.next == nil
    }

    // MARK: Editing

    /// Inserts an anchor on segment (a → b) at parameter `t`, keeping the outline unchanged.
    /// Returns the new anchor's index.
    @discardableResult
    mutating func insertPoint(segment a: Int, _ b: Int, t: CGFloat) -> Int {
        let seg = cubic(a, b)
        let (left, right) = seg.split(at: t)
        var mid = PathPoint(left.p3)
        if !seg.isLine {
            // Keep a handle only where the original had a curve, so corners stay corners.
            points[a].outC = points[a].outC == nil && left.c1 == left.p0 ? nil : left.c1
            points[b].inC = points[b].inC == nil && right.c2 == right.p3 ? nil : right.c2
            mid.inC = left.c2
            mid.outC = right.c1
        }
        // On a closing segment (last → first) the new anchor goes at the end of its contour.
        let index = b == a + 1 ? b : (contour(containing: a)?.upperBound ?? points.count)
        points.insert(mid, at: index)
        if var starts = contourStarts {
            for k in starts.indices where starts[k] >= index { starts[k] += 1 }
            contourStarts = starts
        }
        return index
    }

    /// Breaks the outline at anchor `i`, which becomes two coincident endpoints.
    /// A closed contour opens up there; an open contour splits in two. Returns the index of
    /// the endpoint that starts the outline after the cut, or nil when `i` is already an endpoint.
    @discardableResult
    mutating func cut(at i: Int) -> Int? {
        guard points.indices.contains(i), let k = contourIndex(containing: i) else { return nil }
        var flags = contourClosedFlags
        let r = contours[k]
        var head = points[i], tail = points[i]
        head.inC = nil      // starts a run: nothing comes in
        tail.outC = nil     // ends a run: nothing goes out
        if flags[k] {
            // Rotate the contour so it starts and ends at the cut; it gains one anchor.
            let loop = [head] + Array(points[(i + 1)..<r.upperBound]) + Array(points[r.lowerBound..<i]) + [tail]
            points.replaceSubrange(r, with: loop)
            if var starts = contourStarts {
                for s in starts.indices where starts[s] >= r.upperBound { starts[s] += 1 }
                contourStarts = starts
            }
            flags[k] = false
            setContourClosedFlags(flags)
            return r.lowerBound
        }
        guard !isEndpoint(i) else { return nil }
        points[i] = tail
        points.insert(head, at: i + 1)
        var starts = (contourStarts ?? []).map { $0 > i ? $0 + 1 : $0 }
        starts.append(i + 1)
        starts.sort()
        contourStarts = starts
        flags.insert(false, at: k + 1)
        setContourClosedFlags(flags)
        return i + 1
    }

    /// Removes anchor `i`. A contour left with a single anchor is removed with it.
    /// Returns false when the path would be left with fewer than two anchors.
    mutating func removePoint(_ i: Int) -> Bool {
        guard let k = contourIndex(containing: i) else { return false }
        let r = contours[k]
        var flags = contourClosedFlags
        var drop = [i]
        if r.count <= 2 { drop = Array(r); flags.remove(at: k) }
        guard points.count - drop.count >= 2 else { return false }
        let lo = drop.min()!, removed = drop.count
        points.removeSubrange(lo..<(lo + removed))
        if var starts = contourStarts {
            starts = starts.compactMap { s in
                if s > lo && s < lo + removed { return nil }
                return s >= lo + removed ? s - removed : s
            }
            starts = starts.filter { $0 > 0 && $0 < points.count }
            contourStarts = starts.isEmpty ? nil : Array(Set(starts)).sorted()
        }
        // A contour left with two anchors can no longer enclose anything.
        let remaining = contours
        for (j, c) in remaining.enumerated() where j < flags.count && c.count < 2 { flags[j] = false }
        setContourClosedFlags(flags)
        return true
    }

    /// Removes several anchors at once. Contours left with fewer than two anchors go too.
    /// Returns false (changing nothing) when fewer than two anchors would remain.
    mutating func removePoints(_ indices: Set<Int>) -> Bool {
        guard !indices.isEmpty else { return false }
        let flags = contourClosedFlags
        var kept: [[PathPoint]] = []
        var keptFlags: [Bool] = []
        for (k, r) in contours.enumerated() {
            let left = r.filter { !indices.contains($0) }.map { points[$0] }
            guard left.count >= 2 else { continue }
            kept.append(left)
            keptFlags.append(k < flags.count ? flags[k] : false)
        }
        guard kept.reduce(0, { $0 + $1.count }) >= 2 else { return false }
        points = kept.flatMap { $0 }
        var starts: [Int] = []
        var at = 0
        for c in kept.dropLast() { at += c.count; starts.append(at) }
        contourStarts = starts.isEmpty ? nil : starts
        setContourClosedFlags(keptFlags)
        return true
    }

    /// Bends segment (a → b) so its point at `t` moves by `delta`. Starts from `original`
    /// every time, so a drag never accumulates error.
    mutating func bend(segment a: Int, _ b: Int, t: CGFloat, delta: CGPoint, from original: VectorPath) {
        let c = original.cubic(a, b).bent(at: t, by: delta)
        points[a].outC = c.c1
        points[b].inC = c.c2
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
