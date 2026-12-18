import CoreGraphics
import Foundation

/// One measured distance between two rectangles, drawn as a line with a distance label.
nonisolated struct MeasureSegment: Equatable, Sendable {
    /// Page-space end points of the measuring line.
    var start: CGPoint
    var end: CGPoint
    /// Whether the line runs vertically (measuring a vertical gap).
    var vertical: Bool
    /// Dashed leader lines tying the line back to a rectangle it doesn't touch.
    var leaders: [Leader] = []

    struct Leader: Equatable, Sendable {
        var from: CGPoint
        var to: CGPoint
    }

    var distance: CGFloat { vertical ? abs(end.y - start.y) : abs(end.x - start.x) }
    var midpoint: CGPoint { CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2) }

    fileprivate var transposed: MeasureSegment {
        MeasureSegment(start: start.transposed, end: end.transposed, vertical: !vertical,
                       leaders: leaders.map { Leader(from: $0.from.transposed, to: $0.to.transposed) })
    }
}

nonisolated private extension CGPoint {
    var transposed: CGPoint { CGPoint(x: y, y: x) }
}

nonisolated private extension CGRect {
    var transposed: CGRect { CGRect(x: minY, y: minX, width: height, height: width) }
}

/// Figma-style measurement between a selection and another layer (or its frame).
nonisolated enum Measure {
    /// Distances from `a` (the selection) to `b`:
    /// - side by side or stacked: the gap between the facing edges;
    /// - diagonal: both gaps, with dashed leaders to the layer they don't reach;
    /// - overlapping or contained: the offsets between corresponding edges (insets).
    static func segments(from a: CGRect, to b: CGRect) -> [MeasureSegment] {
        guard !a.isNull, !b.isNull else { return [] }
        return horizontal(a, b) + horizontal(a.transposed, b.transposed).map(\.transposed)
    }

    private static let epsilon: CGFloat = 0.001

    /// Horizontal measuring lines (distances along x). The vertical ones are the same
    /// computation on transposed rectangles.
    private static func horizontal(_ a: CGRect, _ b: CGRect) -> [MeasureSegment] {
        let xOverlap = a.minX < b.maxX && b.minX < a.maxX
        let yLo = max(a.minY, b.minY), yHi = min(a.maxY, b.maxY)
        let yOverlap = yLo < yHi
        // Offsets between overlapping edges only make sense when the rectangles intersect.
        if xOverlap && !yOverlap { return [] }

        // Where the line sits across the other axis.
        let y = yOverlap ? (yLo + yHi) / 2 : a.midY

        var spans: [(lo: CGFloat, hi: CGFloat)] = []
        var reachEdge: CGFloat?   // The x where the line meets `b` when the rectangles are apart.
        if !xOverlap {
            if a.maxX <= b.minX { spans = [(a.maxX, b.minX)]; reachEdge = b.minX } else { spans = [(b.maxX, a.minX)]; reachEdge = b.maxX }
        } else {
            spans = [(min(a.minX, b.minX), max(a.minX, b.minX)), (min(a.maxX, b.maxX), max(a.maxX, b.maxX))]
        }

        return spans.compactMap { span in
            guard span.hi - span.lo > epsilon else { return nil }
            var segment = MeasureSegment(start: CGPoint(x: span.lo, y: y), end: CGPoint(x: span.hi, y: y), vertical: false)
            if !yOverlap, let x = reachEdge {
                // The line floats beside `b`: lead it to the nearest horizontal edge of `b`.
                let edge = y < b.minY ? b.minY : b.maxY
                segment.leaders = [.init(from: CGPoint(x: x, y: y), to: CGPoint(x: x, y: edge))]
            }
            return segment
        }
    }
}
