import CoreGraphics
import Foundation

struct SnapGuide {
    var vertical: Bool
    var position: CGFloat
    var start: CGFloat
    var end: CGFloat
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
    }

    /// For tests: a frame's grid lines as snap targets.
    mutating func addGridTarget(_ target: GridTarget) { gridTargets.append(target) }

    /// Adds single points (path anchors) as snap targets.
    mutating func addPoints(_ points: [CGPoint]) {
        boxes += points.map { CGRect(origin: $0, size: .zero) }
    }

    /// Snaps a moving box. `xs`/`ys` choose which of the box's edges participate
    /// (0 = min, 1 = mid, 2 = max).
    func snap(_ box: CGRect, threshold: CGFloat, xs: [Int] = [0, 1, 2], ys: [Int] = [0, 1, 2]) -> (dx: CGFloat, dy: CGFloat, guides: [SnapGuide]) {
        func edges(_ r: CGRect, _ vertical: Bool) -> [CGFloat] { vertical ? [r.minX, r.midX, r.maxX] : [r.minY, r.midY, r.maxY] }
        let bx = edges(box, true), by = edges(box, false)
        var bestX: CGFloat?, bestY: CGFloat?
        for b in boxes {
            for c in edges(b, true) {
                for i in xs {
                    let d = c - bx[i]
                    if abs(d) < threshold, bestX == nil || abs(d) < abs(bestX!) { bestX = d }
                }
            }
            for c in edges(b, false) {
                for i in ys {
                    let d = c - by[i]
                    if abs(d) < threshold, bestY == nil || abs(d) < abs(bestY!) { bestY = d }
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
        let dx = bestX ?? 0, dy = bestY ?? 0
        let snapped = box.offsetBy(dx: dx, dy: dy)
        var guides: [SnapGuide] = []
        if bestX != nil { guides += self.guides(for: snapped, vertical: true, which: xs) }
        if bestY != nil { guides += self.guides(for: snapped, vertical: false, which: ys) }
        return (dx, dy, guides)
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
            for b in boxes {
                let e = vertical ? [b.minX, b.midX, b.maxX] : [b.minY, b.midY, b.maxY]
                if e.contains(where: { abs($0 - v) < 0.5 }) {
                    matched = true
                    lo = min(lo, vertical ? b.minY : b.minX)
                    hi = max(hi, vertical ? b.maxY : b.maxX)
                }
            }
            for t in gridTargets where t.attracts(box, slack: 0.5) {
                if (vertical ? t.xs : t.ys).contains(where: { abs($0 - v) < 0.5 }) {
                    matched = true
                    lo = min(lo, vertical ? t.frame.minY : t.frame.minX)
                    hi = max(hi, vertical ? t.frame.maxY : t.frame.maxX)
                }
            }
            if matched { result.append(SnapGuide(vertical: vertical, position: v, start: lo, end: hi)) }
        }
        return result
    }
}
