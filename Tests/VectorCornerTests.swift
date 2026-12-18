import AppKit
import Testing
@testable import DesignerRendering

/// Corner radius on vector paths: sharp straight-sided corners round, everything else stays.
struct VectorCornerTests {
    /// Rasterises `path` filled black on white and returns a red-channel sampler.
    static func raster(_ path: CGPath, size: Int = 100) -> (CGPoint) -> UInt8 {
        let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(RGBA.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
        ctx.addPath(path)
        ctx.setFillColor(RGBA.black.cgColor)
        ctx.fillPath()
        return { p in ctx.data!.load(fromByteOffset: Int(p.y) * ctx.bytesPerRow + Int(p.x) * 4, as: UInt8.self) }
    }

    static let square = VectorPath(points: [PathPoint(CGPoint(x: 10, y: 10)), PathPoint(CGPoint(x: 90, y: 10)),
                                            PathPoint(CGPoint(x: 90, y: 90)), PathPoint(CGPoint(x: 10, y: 90))], closed: true)

    @Test func closedSquareRoundsEveryCorner() {
        let red = Self.raster(ShapeGeometry.vector(Self.square, cornerRadius: 20))
        for corner in [CGPoint(x: 12, y: 12), CGPoint(x: 87, y: 12), CGPoint(x: 87, y: 87), CGPoint(x: 12, y: 87)] {
            #expect(red(corner) > 220, "corner \(corner) should be cut away")
        }
        #expect(red(CGPoint(x: 50, y: 50)) < 35)
        #expect(red(CGPoint(x: 50, y: 12)) < 35, "edge midpoints stay filled")
        #expect(red(CGPoint(x: 12, y: 50)) < 35)
    }

    @Test func zeroRadiusMatchesSharpPath() {
        #expect(ShapeGeometry.vector(Self.square, cornerRadius: 0) == ShapeGeometry.vector(Self.square))
    }

    @Test func radiusClampsToHalfTheShortestSide() {
        // A huge radius on a square becomes a circle (radius = half the side), not a mess.
        let b = ShapeGeometry.vector(Self.square, cornerRadius: 10_000).boundingBoxOfPath
        #expect(abs(b.minX - 10) < 0.5 && abs(b.maxX - 90) < 0.5 && abs(b.minY - 10) < 0.5 && abs(b.maxY - 90) < 0.5)
        let red = Self.raster(ShapeGeometry.vector(Self.square, cornerRadius: 10_000))
        #expect(red(CGPoint(x: 20, y: 20)) > 220)          // outside a circle of radius 40
        #expect(red(CGPoint(x: 50, y: 12)) < 35)           // still touches the side midpoints
    }

    @Test func openPathKeepsEndpointsAndCurvesSharp() {
        let open = VectorPath(points: [PathPoint(CGPoint(x: 0, y: 70)), PathPoint(CGPoint(x: 50, y: 20)),
                                       PathPoint(CGPoint(x: 70, y: 100), inC: CGPoint(x: 70, y: 80))])
        let path = ShapeGeometry.vector(open, cornerRadius: 10)
        // Starts at the first anchor and ends at the last one, untouched.
        var points: [CGPoint] = []
        path.applyWithBlock { el in
            let e = el.pointee
            switch e.type {
            case .moveToPoint, .addLineToPoint: points.append(e.points[0])
            case .addQuadCurveToPoint: points.append(e.points[1])
            case .addCurveToPoint: points.append(e.points[2])
            default: break
            }
        }
        #expect(points.first == CGPoint(x: 0, y: 70))
        #expect(points.last == CGPoint(x: 70, y: 100))
        // The middle corner borders a curve, so it stays sharp: the anchor itself is on the path.
        #expect(points.contains(CGPoint(x: 50, y: 20)))
    }

    @Test func openPolylineRoundsInteriorCorner() {
        let open = VectorPath(points: [PathPoint(CGPoint(x: 0, y: 70)), PathPoint(CGPoint(x: 50, y: 20)), PathPoint(CGPoint(x: 70, y: 100))])
        let b = ShapeGeometry.vector(open, cornerRadius: 10).boundingBoxOfPath
        #expect(b.minY > 21, "the apex is rounded below the sharp corner")
    }

    @Test func exportsRoundTheSameWay() async throws {
        _ = NSApplication.shared
        var n = Node(kind: .path, name: "Square", rect: CGRect(x: 0, y: 0, width: 80, height: 80))
        n.path = VectorPath(points: [PathPoint(.zero), PathPoint(CGPoint(x: 80, y: 0)),
                                     PathPoint(CGPoint(x: 80, y: 80)), PathPoint(CGPoint(x: 0, y: 80))], closed: true)
        n.fills = [Paint(.black)]
        n.cornerRadius = 30
        var doc = DesignDocument()
        doc.insert(n, parent: nil, pageIndex: 0)
        for format in [ExportFormat.svg, .pdf] {
            let bytes = Exporter.data(ids: [n.id], document: doc, format: format, scale: 1)!
            let ctx = CGContext(data: nil, width: 80, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(RGBA.white.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: 80, height: 80))
            if format == .pdf {
                ctx.drawPDFPage(CGPDFDocument(CGDataProvider(data: bytes as CFData)!)!.page(at: 1)!)
            } else {
                ctx.draw(try await SVGReader().render(bytes, size: CGSize(width: 80, height: 80)), in: CGRect(x: 0, y: 0, width: 80, height: 80))
            }
            func red(_ x: Int, _ y: Int) -> UInt8 { ctx.data!.load(fromByteOffset: y * ctx.bytesPerRow + x * 4, as: UInt8.self) }
            #expect(red(2, 2) > 220 && red(77, 77) > 220, "\(format) corners should be rounded")
            #expect(red(40, 40) < 35 && red(40, 2) < 35, "\(format) body should be filled")
        }
    }
}
