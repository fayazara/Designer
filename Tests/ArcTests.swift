import CoreGraphics
import Foundation
import Testing
@testable import DesignerRendering

/// Ellipse arcs, pies and rings.
struct ArcTests {
    static func ellipse(_ arc: EllipseArc?, radius: Double = 0) -> Node {
        var n = Node(kind: .ellipse, name: "", rect: CGRect(x: 0, y: 0, width: 100, height: 100))
        n.arc = arc
        n.cornerRadius = radius
        return n
    }

    /// A point at `angle` (radians, clockwise from 3 o'clock) and fraction `k` of the radius.
    static func at(_ angle: CGFloat, _ k: CGFloat) -> CGPoint { CGPoint(x: 50 + 50 * k * cos(angle), y: 50 + 50 * k * sin(angle)) }

    @Test func noArcIsAPlainEllipse() {
        let plain = ShapeGeometry.path(for: Self.ellipse(nil))
        let full = ShapeGeometry.path(for: Self.ellipse(EllipseArc()))
        #expect(plain.boundingBoxOfPath == full.boundingBoxOfPath)
    }

    @Test func halfPieCoversTheLowerHalf() {
        let path = ShapeGeometry.path(for: Self.ellipse(EllipseArc(start: 0, sweep: 0.5)))
        let b = path.boundingBoxOfPath
        #expect(abs(b.minY - 50) < 0.01 && abs(b.maxY - 100) < 0.01)
        #expect(abs(b.minX) < 0.01 && abs(b.maxX - 100) < 0.01)
        #expect(path.contains(Self.at(.pi / 2, 0.5)))
        #expect(!path.contains(Self.at(-.pi / 2, 0.5)))
    }

    @Test func fullRingHasAHole() {
        let path = ShapeGeometry.path(for: Self.ellipse(EllipseArc(ratio: 0.5)))
        #expect(!path.contains(CGPoint(x: 50, y: 50)))
        for t in stride(from: 0.0, to: 6.28, by: 0.5) {
            #expect(path.contains(Self.at(CGFloat(t), 0.75)))
            #expect(!path.contains(Self.at(CGFloat(t), 0.3)))
        }
    }

    @Test func partialRingFollowsBothRadii() {
        let path = ShapeGeometry.path(for: Self.ellipse(EllipseArc(start: 0, sweep: 0.25, ratio: 0.5)))
        #expect(path.contains(Self.at(.pi / 4, 0.75)))
        #expect(!path.contains(Self.at(.pi / 4, 0.3)))
        #expect(!path.contains(Self.at(.pi, 0.75)))
    }

    @Test func cornerRadiusRoundsOnlyTheSharpCorners() {
        // A quarter pie (bottom-right quadrant): its centre corner is a convex 90°.
        let arc = EllipseArc(start: 0, sweep: 0.25)
        let sharp = ShapeGeometry.path(for: Self.ellipse(arc))
        let round = ShapeGeometry.path(for: Self.ellipse(arc, radius: 10))
        let nearCentre = CGPoint(x: 50.5, y: 50.5)
        #expect(sharp.contains(nearCentre))
        #expect(!round.contains(nearCentre))
        // The curved side between the two straight edges keeps its shape.
        #expect(round.contains(Self.at(.pi / 4, 0.95)))
        #expect(round.boundingBoxOfPath.maxX <= 100.01 && round.boundingBoxOfPath.maxY <= 100.01)
    }
}
