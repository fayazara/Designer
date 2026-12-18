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

/// Rounded arc ends are true, symmetric fillets.
struct ArcFilletTests {
    /// Mirrors a point across the line through the centre at `angle`.
    static func mirror(_ p: CGPoint, across angle: CGFloat) -> CGPoint {
        let c = CGPoint(x: 50, y: 50), d = CGPoint(x: cos(angle), y: sin(angle))
        let v = p - c
        let along = v.x * d.x + v.y * d.y
        return CGPoint(x: c.x + 2 * along * d.x - v.x, y: c.y + 2 * along * d.y - v.y)
    }

    @Test(arguments: [(0.75, 0.5, 12.0), (0.6, 0.0, 10.0), (0.3, 0.7, 6.0), (0.9, 0.2, 40.0)])
    func bothEndsRoundTheSame(sweep: Double, ratio: Double, radius: Double) {
        let start = 30.0
        let n = ArcTests.ellipse(EllipseArc(start: start, sweep: sweep, ratio: ratio), radius: radius)
        let path = ShapeGeometry.path(for: n)
        // The shape is symmetric about its middle angle, so its two ends must match.
        let mid = radians(start) + CGFloat(sweep) * .pi
        var mismatches = 0
        for x in stride(from: 0.5, to: 100, by: 1.5) {
            for y in stride(from: 0.5, to: 100, by: 1.5) {
                let p = CGPoint(x: x, y: y)
                if path.contains(p) != path.contains(Self.mirror(p, across: mid)) { mismatches += 1 }
            }
        }
        #expect(mismatches <= 6)
    }

    @Test func ringEndIsAHalfCircleAtHalfTheBand() {
        // Band from radius 30 to 50; a radius of 10 (half the band) makes each end a half circle
        // centred on the band's middle line (radius 40), set back by asin(10 / 40) from the cap.
        let n = ArcTests.ellipse(EllipseArc(start: 0, sweep: 0.5, ratio: 0.6), radius: 10)
        let path = ShapeGeometry.path(for: n)
        let back = asin(10.0 / 40.0)
        let centre = CGPoint(x: 50 + 40 * cos(back), y: 50 + 40 * sin(back))
        for k in 0..<12 {
            let a = CGFloat(k) / 12 * 2 * .pi
            let ray = CGPoint(x: cos(a), y: sin(a))
            // Just inside the cap circle is filled; just outside it, on the open side, is not.
            #expect(path.contains(centre + ray * 9.5))
            if ray.y < -0.3 { #expect(!path.contains(centre + ray * 10.5)) }
        }
    }
}
