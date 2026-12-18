import CoreGraphics
import Foundation

nonisolated enum LayoutGridKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case grid, columns, rows

    var id: String { rawValue }
    var title: String {
        switch self {
        case .grid: "Grid"
        case .columns: "Columns"
        case .rows: "Rows"
        }
    }
    /// Icon name (an SF Symbol name, see `Image(icon:)`).
    var symbol: String {
        switch self {
        case .grid: "grid"
        case .columns: "rectangle.split.3x1"
        case .rows: "rectangle.split.1x3"
        }
    }
}

/// How columns or rows sit along their axis. Rows read Left as Top and Right as Bottom.
nonisolated enum LayoutGridAlignment: String, Codable, CaseIterable, Identifiable, Sendable {
    case stretch, start, center, end

    var id: String { rawValue }
    func title(rows: Bool) -> String {
        switch self {
        case .stretch: "Stretch"
        case .start: rows ? "Top" : "Left"
        case .center: "Center"
        case .end: rows ? "Bottom" : "Right"
        }
    }
}

/// A stretch of a frame along one axis, in the frame's local units.
nonisolated struct GridBand: Equatable, Sendable {
    var start: Double
    var length: Double
    var end: Double { start + length }
}

/// A Figma-style layout grid on a frame: a square grid, or columns / rows. Grids are an
/// overlay for the editor: they never render into exports or thumbnails.
nonisolated struct LayoutGrid: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var kind: LayoutGridKind = .grid
    var isVisible = true
    var color = LayoutGrid.defaultColor

    /// Square grid cell size.
    var size: Double = 10
    /// Columns / rows: how many; nil is Auto (as many as fit).
    var count: Int? = 5
    var alignment: LayoutGridAlignment = .stretch
    /// Width of a column / height of a row. For Stretch with Auto count it is the minimum.
    var sectionSize: Double = 64
    var gutter: Double = 20
    /// Margin for Stretch, offset from the near (Left/Top) or far (Right/Bottom) edge otherwise;
    /// Center ignores it.
    var offset: Double = 0

    static let defaultColor = RGBA(1, 0, 0, 0.1)
    /// The most columns or rows one grid produces; keeps an absurd Auto count bounded.
    static let maxCount = 1000

    init(kind: LayoutGridKind = .grid) {
        self.kind = kind
        switch kind {
        case .grid: break
        case .columns: count = 12; alignment = .stretch; gutter = 20; offset = 40
        case .rows: count = 5; alignment = .stretch; gutter = 20; offset = 0
        }
    }

    var isBands: Bool { kind != .grid }

    func scaled(by k: Double) -> LayoutGrid {
        var g = self
        g.size = max(g.size * k, 0.01)
        g.sectionSize = max(g.sectionSize * k, 0.01)
        g.gutter *= k
        g.offset *= k
        return g
    }

    // MARK: Geometry

    /// The columns (or rows) along an axis of `length`, in order of increasing position.
    /// Empty for a square grid, or when nothing fits.
    func bands(length: Double) -> [GridBand] {
        guard isBands, length > 0 else { return [] }
        let gutter = max(self.gutter, 0), section = max(sectionSize, 0.01), offset = self.offset
        func clamped(_ n: Int) -> Int { min(max(n, 0), LayoutGrid.maxCount) }
        switch alignment {
        case .stretch:
            let room = length - 2 * offset
            guard room > 0 else { return [] }
            let n = clamped(count ?? Int(((room + gutter) / (section + gutter)).rounded(.down)))
            guard n > 0 else { return [] }
            let w = (room - Double(n - 1) * gutter) / Double(n)
            guard w > 0 else { return [] }
            return (0..<n).map { GridBand(start: offset + Double($0) * (w + gutter), length: w) }
        case .start, .end, .center:
            let step = section + gutter
            let available = alignment == .center ? length : length - offset
            let fit = clamped(Int(((available + gutter) / step).rounded(.down)))
            let n = count.map { clamped($0) } ?? fit
            guard n > 0 else { return [] }
            let total = Double(n) * section + Double(n - 1) * gutter
            let first: Double
            switch alignment {
            case .start: first = offset
            case .end: first = length - offset - total
            default: first = (length - total) / 2
            }
            return (0..<n).map { GridBand(start: first + Double($0) * step, length: section) }
        }
    }

    /// Positions where something should snap along an axis: the edges of every band.
    func snapPositions(length: Double) -> [Double] {
        bands(length: length).flatMap { [$0.start, $0.end] }
    }

    /// "12 columns (Stretch)", "Grid 10", "Auto columns (Left)".
    var summary: String {
        switch kind {
        case .grid: return "Grid \(formatNumber(size, decimals: 2))"
        case .columns, .rows:
            let noun = kind == .columns ? "column" : "row"
            let rows = kind == .rows
            let n = count.map { "\($0) \(noun)\($0 == 1 ? "" : "s")" } ?? "Auto \(noun)s"
            return "\(n) (\(alignment.title(rows: rows)))"
        }
    }
}

extension Node {
    /// The frame's grids that are switched on.
    nonisolated var visibleLayoutGrids: [LayoutGrid] { (layoutGrids ?? []).filter(\.isVisible) }

    /// Page-space lines the layers inside this frame snap to: the edges of its visible columns
    /// (x) and rows (y). Empty for rotated or flipped frames, whose grid lines aren't axis aligned.
    nonisolated var layoutGridSnapLines: (xs: [CGFloat], ys: [CGFloat]) {
        guard rotation == 0, !flipX, !flipY, kind == .frame else { return ([], []) }
        var xs: [CGFloat] = [], ys: [CGFloat] = []
        for g in visibleLayoutGrids where g.isBands {
            if g.kind == .columns {
                xs += g.snapPositions(length: width).map { x + CGFloat($0) }
            } else {
                ys += g.snapPositions(length: height).map { y + CGFloat($0) }
            }
        }
        return (xs, ys)
    }
}
