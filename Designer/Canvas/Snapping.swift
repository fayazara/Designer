import CoreGraphics
import Foundation

struct SnapGuide {
    var vertical: Bool
    var position: CGFloat
    var start: CGFloat
    var end: CGFloat
    /// Where aligned corners, edge ends and centres sit along the line; drawn as small crosses.
    var marks: [CGFloat] = []
    /// Set for a spacing indicator: the gap it measures, drawn with end caps and a label.
    var gap: CGFloat? = nil
}

/// Smart-guide snapping against the edges and centres of nearby layers. Candidate boxes are
/// collected once when a gesture starts.
struct SnapEngine {
    private(set) var boxes: [CGRect] = []
    /// Ruler guides: vertical ones snap x edges, horizontal ones snap y edges.
    private(set) var guideXs: [CGFloat] = []
    private(set) var guideYs: [CGFloat] = []
    /// Column and row edges of frames with layout grids. Unlike ruler guides they only attract
    /// layers that overlap their frame.
    private(set) var gridTargets: [GridTarget] = []
    /// Layers that share a parent with the moving ones, for equal-spacing snaps.
    private(set) var siblings: [CGRect] = []

    struct GridTarget: Equatable {
        var frame: CGRect
        var xs: [CGFloat]
        var ys: [CGFloat]

        /// Whether a layer (or a point, for an empty box) is over the frame, give or take `slack`.
        func attracts(_ box: CGRect, slack: CGFloat) -> Bool {
            box.maxX >= frame.minX - slack && box.minX <= frame.maxX + slack
                && box.maxY >= frame.minY - slack && box.minY <= frame.maxY + slack
        }
    }

    init(editor: Editor, excluding: Set<UUID>) {
        let doc = editor.document
        var excluded = excluding
        for id in excluding { excluded.formUnion(doc.descendants(of: id)) }
        let visible = editor.visiblePageRect.insetBy(dx: -editor.visiblePageRect.width, dy: -editor.visiblePageRect.height)
        func walk(_ ids: [UUID]) {
            for id in ids {
                guard boxes.count < 3000, let n = doc.nodes[id], n.isVisible, !excluded.contains(id) else { continue }
                let b = n.aabb
                if b.intersects(visible) { boxes.append(b) }
                walk(n.childIDs)
            }
        }
        walk(editor.currentPage.rootIDs)
        for f in editor.gridFrames() where !excluded.contains(f.id) {
            let lines = f.layoutGridSnapLines
            if !lines.xs.isEmpty || !lines.ys.isEmpty { gridTargets.append(GridTarget(frame: f.rect, xs: lines.xs, ys: lines.ys)) }
        }
        for g in editor.snappableGuides { if g.vertical { guideXs.append(g.position) } else { guideYs.append(g.position) } }
        // Neighbours for spacing: the moving layers' siblings (or the page's top-level layers).
        if let first = excluding.first(where: { doc.nodes[$0] != nil }) {
            let parent = doc.nodes[first]?.parentID
            let ids = parent.flatMap { doc.nodes[$0]?.childIDs } ?? editor.currentPage.rootIDs
            siblings = ids.compactMap { id in
                guard !excluded.contains(id), let n = doc.nodes[id], n.isVisible else { return nil }
                let b = n.aabb
                return b.intersects(visible) ? b : nil
            }
        }
    }

    /// For tests: neighbours for equal-spacing snaps.
    mutating func setSiblings(_ rects: [CGRect]) { siblings = rects }

    /// For tests: a frame's grid lines as snap targets.
    mutating func addGridTarget(_ target: GridTarget) { gridTargets.append(target) }

    /// Adds single points (path anchors) as snap targets.
    mutating func addPoints(_ points: [CGPoint]) {
        boxes += points.map { CGRect(origin: $0, size: .zero) }
    }

    /// Snaps a moving box. `xs`/`ys` choose which of the box's edges participate
    /// (0 = min, 1 = mid, 2 = max).
    func snap(_ box: CGRect, threshold: CGFloat, xs: [Int] = [0, 1, 2], ys: [Int] = [0, 1, 2],
              spacing: Bool = true) -> (dx: CGFloat, dy: CGFloat, guides: [SnapGuide]) {
        func edges(_ r: CGRect, _ vertical: Bool) -> [CGFloat] { vertical ? [r.minX, r.midX, r.maxX] : [r.minY, r.midY, r.maxY] }
        let bx = edges(box, true), by = edges(box, false)
        var bestX: CGFloat?, bestY: CGFloat?
        for b in boxes {
            if b.minX < box.maxX + threshold && b.maxX > box.minX - threshold {
                for c in edges(b, true) {
                    for i in xs {
                        let d = c - bx[i]
                        if abs(d) < threshold, bestX == nil || abs(d) < abs(bestX!) { bestX = d }
                    }
                }
            }
            if b.minY < box.maxY + threshold && b.maxY > box.minY - threshold {
                for c in edges(b, false) {
                    for i in ys {
                        let d = c - by[i]
                        if abs(d) < threshold, bestY == nil || abs(d) < abs(bestY!) { bestY = d }
                    }
                }
            }
        }
        for c in guideXs {
            for i in xs {
                let d = c - bx[i]
                if abs(d) < threshold, bestX == nil || abs(d) < abs(bestX!) { bestX = d }
            }
        }
        for c in guideYs {
            for i in ys {
                let d = c - by[i]
                if abs(d) < threshold, bestY == nil || abs(d) < abs(bestY!) { bestY = d }
            }
        }
        for t in gridTargets where t.attracts(box, slack: 0) {
            for c in t.xs {
                for i in xs {
                    let d = c - bx[i]
                    if abs(d) < threshold, bestX == nil || abs(d) < abs(bestX!) { bestX = d }
                }
            }
            for c in t.ys {
                for i in ys {
                    let d = c - by[i]
                    if abs(d) < threshold, bestY == nil || abs(d) < abs(bestY!) { bestY = d }
                }
            }
        }
        // Equal spacing wins only when it's strictly closer than an alignment snap.
        var gapX: CGFloat?, gapY: CGFloat?
        if spacing && box.width > 0 && box.height > 0 {
            if !xs.isEmpty, let d = spacingSnap(box, horizontal: true, threshold: threshold),
               bestX == nil || abs(d) < abs(bestX!) - 0.01 { bestX = d; gapX = d }
            if !ys.isEmpty, let d = spacingSnap(box, horizontal: false, threshold: threshold),
               bestY == nil || abs(d) < abs(bestY!) - 0.01 { bestY = d; gapY = d }
        }
        let dx = bestX ?? 0, dy = bestY ?? 0
        let snapped = box.offsetBy(dx: dx, dy: dy)
        var guides: [SnapGuide] = []
        if bestX != nil { guides += gapX != nil ? spacingGuides(for: snapped, horizontal: true)
                                                 : self.guides(for: snapped, vertical: true, which: xs) }
        if bestY != nil { guides += gapY != nil ? spacingGuides(for: snapped, horizontal: false)
                                                 : self.guides(for: snapped, vertical: false, which: ys) }
        return (dx, dy, guides)
    }

    // MARK: Equal spacing

    /// Siblings level with `box` across the axis being spaced (same row for horizontal spacing).
    private func neighbours(of box: CGRect, horizontal: Bool) -> [CGRect] {
        siblings.filter { b in
            !b.contains(box) && !box.contains(b) && (horizontal
                ? b.maxY > box.minY && b.minY < box.maxY
                : b.maxX > box.minX && b.minX < box.maxX)
        }
    }

    private func lo(_ r: CGRect, _ h: Bool) -> CGFloat { h ? r.minX : r.minY }
    private func hi(_ r: CGRect, _ h: Bool) -> CGFloat { h ? r.maxX : r.maxY }

    /// Gaps between neighbouring siblings that sit level with each other, each with its pair.
    private func existingGaps(_ rects: [CGRect], horizontal h: Bool) -> [(a: CGRect, b: CGRect, gap: CGFloat)] {
        let sorted = rects.sorted { lo($0, h) < lo($1, h) }
        var out: [(CGRect, CGRect, CGFloat)] = []
        for (i, a) in sorted.enumerated() {
            // The nearest following rect that overlaps `a` across the axis and doesn't overlap along it.
            let next = sorted[(i + 1)...].first { b in
                lo(b, h) >= hi(a, h) && (h ? b.maxY > a.minY && b.minY < a.maxY : b.maxX > a.minX && b.minX < a.maxX)
            }
            if let b = next, lo(b, h) - hi(a, h) > 0.01 { out.append((a, b, lo(b, h) - hi(a, h))) }
        }
        return out
    }

    /// The offset that gives `box` equal spacing with its neighbours, if one is within `threshold`.
    private func spacingSnap(_ box: CGRect, horizontal h: Bool, threshold: CGFloat) -> CGFloat? {
        let ns = neighbours(of: box, horizontal: h)
        guard !ns.isEmpty else { return nil }
        let before = ns.filter { hi($0, h) <= lo(box, h) + threshold }.max { hi($0, h) < hi($1, h) }
        let after = ns.filter { lo($0, h) >= hi(box, h) - threshold }.min { lo($0, h) < lo($1, h) }
        let size = h ? box.width : box.height
        var best: CGFloat?
        func consider(_ d: CGFloat) {
            if abs(d) < threshold, best == nil || abs(d) < abs(best!) { best = d }
        }
        // Centred between the two nearest neighbours.
        if let a = before, let b = after, lo(b, h) - hi(a, h) > size {
            consider((hi(a, h) + lo(b, h) - size) / 2 - lo(box, h))
        }
        // Repeating a gap that already exists between siblings in this row.
        let gaps = existingGaps(ns, horizontal: h)
        for g in gaps {
            if let a = before { consider(hi(a, h) + g.gap - lo(box, h)) }
            if let b = after { consider(lo(b, h) - g.gap - hi(box, h)) }
        }
        return best
    }

    /// Spacing indicators for a box that has snapped to an equal gap: its own gaps to the nearest
    /// neighbours, plus every sibling gap of the same size in the row.
    private func spacingGuides(for box: CGRect, horizontal h: Bool) -> [SnapGuide] {
        let ns = neighbours(of: box, horizontal: h)
        let before = ns.filter { hi($0, h) <= lo(box, h) + 0.5 }.max { hi($0, h) < hi($1, h) }
        let after = ns.filter { lo($0, h) >= hi(box, h) - 0.5 }.min { lo($0, h) < lo($1, h) }
        var own: [(CGRect, CGRect, CGFloat)] = []
        if let a = before { own.append((a, box, lo(box, h) - hi(a, h))) }
        if let b = after { own.append((box, b, lo(b, h) - hi(box, h))) }
        var all = own
        for g in existingGaps(ns, horizontal: h) where own.contains(where: { abs($0.2 - g.gap) < 0.5 }) {
            // Skip the pair the box now sits between: it's been split into the box's own gaps.
            if let a = before, let b = after, g.a == a, g.b == b { continue }
            all.append((g.a, g.b, g.gap))
        }
        var guides: [SnapGuide] = []
        for (a, b, gap) in all where gap > 0.01 && own.contains(where: { abs($0.2 - gap) < 0.5 }) {
            // Measure across the middle of the overlap between the pair.
            let o0 = max(h ? a.minY : a.minX, h ? b.minY : b.minX), o1 = min(h ? a.maxY : a.maxX, h ? b.maxY : b.maxX)
            guides.append(SnapGuide(vertical: !h, position: (o0 + o1) / 2, start: hi(a, h), end: lo(b, h), gap: gap))
        }
        return guides
    }

    func snapPoint(_ p: CGPoint, threshold: CGFloat) -> (CGPoint, [SnapGuide]) {
        let r = snap(CGRect(origin: p, size: .zero), threshold: threshold, xs: [0], ys: [0])
        return (CGPoint(x: p.x + r.dx, y: p.y + r.dy), r.guides)
    }

    private func guides(for box: CGRect, vertical: Bool, which: [Int]) -> [SnapGuide] {
        var result: [SnapGuide] = []
        let own = vertical ? [box.minX, box.midX, box.maxX] : [box.minY, box.midY, box.maxY]
        for i in which {
            let v = own[i]
            var lo = vertical ? box.minY : box.minX
            var hi = vertical ? box.maxY : box.maxX
            var matched = false
            // Points along the line: ends of an aligned edge, or the middle for a centre.
            func marks(_ r: CGRect, edge: Int) -> [CGFloat] {
                let a = vertical ? r.minY : r.minX, m = vertical ? r.midY : r.midX, z = vertical ? r.maxY : r.maxX
                return edge == 1 ? [m] : (a == z ? [a] : [a, z])
            }
            var points = marks(box, edge: i)
            for b in boxes {
                let start = vertical ? b.minX : b.minY
                let end = vertical ? b.maxX : b.maxY
                guard start < v + 0.5, end > v - 0.5 else { continue }
                let middle = vertical ? b.midX : b.midY
                if abs(start - v) < 0.5 || abs(middle - v) < 0.5 || abs(end - v) < 0.5 {
                    let j = abs(start - v) < 0.5 ? 0 : (abs(middle - v) < 0.5 ? 1 : 2)
                    matched = true
                    lo = min(lo, vertical ? b.minY : b.minX)
                    hi = max(hi, vertical ? b.maxY : b.maxX)
                    points += marks(b, edge: j)
                }
            }
            for t in gridTargets where t.attracts(box, slack: 0.5) {
                if (vertical ? t.xs : t.ys).contains(where: { abs($0 - v) < 0.5 }) {
                    matched = true
                    lo = min(lo, vertical ? t.frame.minY : t.frame.minX)
                    hi = max(hi, vertical ? t.frame.maxY : t.frame.maxX)
                }
            }
            if matched { result.append(SnapGuide(vertical: vertical, position: v, start: lo, end: hi, marks: points)) }
        }
        return result
    }
}
