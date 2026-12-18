import CoreGraphics
import Foundation

/// A ruler guide: an infinite line at a fixed page coordinate. Vertical guides sit at an x
/// position (dragged out of the left ruler), horizontal ones at a y position (top ruler).
nonisolated struct Guide: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var vertical: Bool
    var position: CGFloat
}

/// Tick layout for the rulers: pure functions of the zoom level, kept apart from drawing.
nonisolated enum RulerScale {
    /// Closest the labelled (major) ticks may get, in screen points.
    static let minMajorSpacing: CGFloat = 56

    struct Spacing: Equatable {
        /// Page units between labelled ticks (1, 2 or 5 × a power of ten).
        var major: CGFloat
        /// Minor intervals per major one.
        var subdivisions: Int
        var minor: CGFloat { major / CGFloat(subdivisions) }
    }

    struct Tick: Equatable {
        var value: CGFloat
        var isMajor: Bool
    }

    /// The smallest 1-2-5 step whose labelled ticks stay at least `minMajorSpacing` apart.
    static func spacing(zoom: CGFloat) -> Spacing {
        let target = minMajorSpacing / max(zoom, 1e-9)
        var exponent = floor(log10(target))
        while true {
            let unit = pow(10, exponent)
            for (mantissa, subdivisions) in [(CGFloat(1), 10), (2, 4), (5, 5)] {
                let step = mantissa * unit
                if step * zoom >= minMajorSpacing - 1e-9 { return Spacing(major: step, subdivisions: subdivisions) }
            }
            exponent += 1
        }
    }

    /// Ticks covering `lo...hi` (page units), major ones flagged. Values are exact multiples of
    /// the minor step; capped so a degenerate range can never produce an unbounded list.
    static func ticks(from lo: CGFloat, to hi: CGFloat, spacing: Spacing, limit: Int = 4000) -> [Tick] {
        guard lo.isFinite, hi.isFinite, hi >= lo else { return [] }
        let first = Int((lo / spacing.minor).rounded(.up))
        let last = Int((hi / spacing.minor).rounded(.down))
        guard last >= first, last - first < limit else { return [] }
        return (first...last).map { i in
            Tick(value: CGFloat(Double(i) * Double(spacing.major) / Double(spacing.subdivisions)),
                 isMajor: i % spacing.subdivisions == 0)
        }
    }

    /// Ruler label for a page coordinate.
    static func label(_ value: CGFloat) -> String { formatNumber(Double(value), decimals: 3) }
}
