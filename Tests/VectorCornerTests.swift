import AppKit
import Testing
@testable import DesignerRendering

/// Corner radius on vector paths: round sharp joins while preserving smooth transitions.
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

    @Test func pointRadiusOverridesTheLayers() throws {
        var v = Self.square
        v.points[1].cornerRadius = 20
        // The raster's rows run bottom-up: the second point, (90, 10), samples at y = 87.
        var red = Self.raster(ShapeGeometry.vector(v))
        #expect(red(CGPoint(x: 87, y: 87)) > 220, "only the second corner is cut away")
        for corner in [CGPoint(x: 12, y: 12), CGPoint(x: 87, y: 12), CGPoint(x: 12, y: 87)] { #expect(red(corner) < 35) }
        v.points[1].cornerRadius = 0
        red = Self.raster(ShapeGeometry.vector(v, cornerRadius: 20))
        #expect(red(CGPoint(x: 87, y: 87)) < 35 && red(CGPoint(x: 12, y: 12)) > 220, "zero keeps a corner sharp")

        // Kept through moves, resizes, reversal and saving; absent from files that never set it.
        v.points[1].cornerRadius = 7
        #expect(v.points[1].offset(by: CGPoint(x: 3, y: 3)).cornerRadius == 7 && v.points[1].scaled(sx: 2, sy: 3).cornerRadius == 7)
        #expect(Contour(points: v.points, closed: true).reversed.points[2].cornerRadius == 7)
        #expect(try JSONDecoder().decode(VectorPath.self, from: JSONEncoder().encode(v)) == v)
        #expect(!String(decoding: try JSONEncoder().encode(Self.square), as: UTF8.self).contains("cornerRadius"))
    }

    @Test @MainActor func pointRadiusEditsAndScales() throws {
        let editor = Editor()
        var n = Node(kind: .path, name: "P", rect: CGRect(x: 0, y: 0, width: 80, height: 80))
        n.path = VectorPath(points: Self.square.points.map { $0.offset(by: CGPoint(x: -10, y: -10)) }, closed: true)
        n.cornerRadius = 5
        editor.perform("Add") { $0.insert(n, parent: nil, pageIndex: 0) }
        editor.editingPathID = n.id
        editor.selectedPathPoints = [1, 2]
        #expect(editor.selectedPathPointRadius == 5)
        editor.setPathPointRadius(12)
        editor.selectedPathPoints = [0, 1]
        #expect(editor.selectedPathPointRadius == nil)
        #expect(editor.document.nodes[n.id]?.path?.points.map(\.cornerRadius) == [nil, 12, 12, nil])

        var doc = editor.document
        Editor.scaleUniform([n.id], by: 2, about: .zero, in: &doc)
        #expect(doc.nodes[n.id]?.path?.points[1].cornerRadius == 24 && doc.nodes[n.id]?.cornerRadius == 10)

        // One radius for the whole layer replaces them all.
        var whole = try #require(editor.document.nodes[n.id])
        #expect(whole.hasMixedCorners)
        whole.setCornerRadius(3)
        #expect(!whole.hasMixedCorners && whole.cornerRadius == 3)
    }

    @Test func radiusClampsToHalfTheShortestSide() {
        // A huge radius on a square becomes a circle (radius = half the side), not a mess.
        let b = ShapeGeometry.vector(Self.square, cornerRadius: 10_000).boundingBoxOfPath
        #expect(abs(b.minX - 10) < 0.5 && abs(b.maxX - 90) < 0.5 && abs(b.minY - 10) < 0.5 && abs(b.maxY - 90) < 0.5)
        let red = Self.raster(ShapeGeometry.vector(Self.square, cornerRadius: 10_000))
        #expect(red(CGPoint(x: 20, y: 20)) > 220)          // outside a circle of radius 40
        #expect(red(CGPoint(x: 50, y: 12)) < 35)           // still touches the side midpoints
    }

    @Test func openPathKeepsEndpointsAndRoundsLineToCurve() {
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
        #expect(!points.contains(CGPoint(x: 50, y: 20)))
    }

    // Mixed line/cubic outline from the original radius-23 regression. Includes
    // zero-length endpoint handles, two smooth joins, and a tight concave notch.
    static let mixed = VectorPath(points: [
        PathPoint(CGPoint(x: 0, y: 125.711)),
        PathPoint(CGPoint(x: 122, y: 3.711), outC: CGPoint(x: 122, y: 3.711)),
        PathPoint(CGPoint(x: 323, y: 109.711), inC: CGPoint(x: 417.112, y: -30.646), outC: CGPoint(x: 228.888, y: 250.068)),
        PathPoint(CGPoint(x: 228, y: 249.711), inC: CGPoint(x: 228, y: 249.711), outC: CGPoint(x: 228, y: 249.711)),
        PathPoint(CGPoint(x: 394, y: 251.711), inC: CGPoint(x: 474.43, y: 123.499), outC: CGPoint(x: 313.57, y: 379.924)),
        PathPoint(CGPoint(x: 126, y: 289.711), inC: CGPoint(x: 126, y: 289.711)),
        PathPoint(CGPoint(x: 138, y: 96.711))
    ], closed: true)

    @Test func mixedOutlineRoundsOnlySharpJoins() {
        let path = ShapeGeometry.vector(Self.mixed, cornerRadius: 23)
        let stroke = path.copy(strokingWithWidth: 0.25, lineCap: .round, lineJoin: .round, miterLimit: 4)
        for (i, anchor) in Self.mixed.points.enumerated() {
            #expect(stroke.contains(anchor.p) == (i == 2 || i == 4), "join \(i)")
        }
        // Probe both sides of the notch to catch a missing curve or an excessive cut.
        #expect(path.contains(CGPoint(x: 238, y: 240)))
        #expect(!path.contains(CGPoint(x: 282, y: 205)))
    }

    @Test func explicitClosingLineDoesNotHideFirstCorner() {
        var repeated = Self.mixed
        repeated.points.append(Self.mixed.points[0])
        #expect(ShapeGeometry.vector(repeated, cornerRadius: 23) == ShapeGeometry.vector(Self.mixed, cornerRadius: 23))
    }

    @Test func continuousCurveIsUnchanged() {
        let smooth = VectorPath(points: [
            PathPoint(.zero, outC: CGPoint(x: 25, y: 0)),
            PathPoint(CGPoint(x: 50, y: 50), inC: CGPoint(x: 50, y: 20), outC: CGPoint(x: 50, y: 90)),
            PathPoint(CGPoint(x: 100, y: 100))
        ])
        #expect(ShapeGeometry.vector(smooth, cornerRadius: 23) == ShapeGeometry.vector(smooth))
    }

    @Test func mixedOutlineExportsRoundedNotch() async throws {
        _ = NSApplication.shared
        var node = Node(kind: .path, name: "Vector", rect: CGRect(x: 0, y: 0, width: 410, height: 321))
        node.path = Self.mixed
        node.strokes = [Stroke(color: .black, width: 8.5, align: .center)]
        node.cornerRadius = 23
        var doc = DesignDocument()
        doc.insert(node, parent: nil, pageIndex: 0)
        let bounds = try #require(Exporter.bounds([node.id], in: doc))
        let size = CGSize(width: ceil(bounds.width), height: ceil(bounds.height))
        for format in [ExportFormat.png, .svg, .pdf] {
            let data = try #require(Exporter.data(ids: [node.id], document: doc, format: format, scale: 1))
            let ctx = try #require(CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            let rect = CGRect(origin: .zero, size: size)
            ctx.setFillColor(RGBA.white.cgColor)
            ctx.fill(rect)
            switch format {
            case .pdf:
                let pdf = try #require(CGPDFDocument(CGDataProvider(data: data as CFData)!))
                ctx.drawPDFPage(try #require(pdf.page(at: 1)))
            case .svg:
                let reader = SVGReader()
                ctx.draw(try await reader.render(data, size: size), in: rect)
            default:
                let image = try #require(NSBitmapImageRep(data: data)?.cgImage)
                ctx.draw(image, in: rect)
            }
            func red(_ x: CGFloat, _ y: CGFloat) -> UInt8 {
                let offset = Int(y - bounds.minY) * ctx.bytesPerRow + Int(x - bounds.minX) * 4
                return ctx.data!.load(fromByteOffset: offset, as: UInt8.self)
            }
            #expect(red(228, 249) > 220, "\(format) should cut away the original cusp")
            #expect(red(253, 224) < 35, "\(format) should stroke the rounded notch")
        }
    }

    @Test func mixedOutlineRemainsFiniteAtExtremeRadii() {
        for radius: CGFloat in [0.02, 1, 23, 100, 10_000] {
            let path = ShapeGeometry.vector(Self.mixed, cornerRadius: radius)
            let bounds = path.boundingBoxOfPath
            #expect(!bounds.isNull && !bounds.isInfinite)
            #expect(CGRect(x: -10, y: -40, width: 500, height: 430).contains(bounds))
        }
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
                let reader = SVGReader()
                ctx.draw(try await reader.render(bytes, size: CGSize(width: 80, height: 80)), in: CGRect(x: 0, y: 0, width: 80, height: 80))
            }
            func red(_ x: Int, _ y: Int) -> UInt8 { ctx.data!.load(fromByteOffset: y * ctx.bytesPerRow + x * 4, as: UInt8.self) }
            #expect(red(2, 2) > 220 && red(77, 77) > 220, "\(format) corners should be rounded")
            #expect(red(40, 40) < 35 && red(40, 2) < 35, "\(format) body should be filled")
        }
    }
}

/// Polygons and stars round their corners with the vector corner algorithm.
struct ShapeCornerTests {
    static func node(_ kind: NodeKind, radius: Double) -> Node {
        var n = Node(kind: kind, name: "", rect: CGRect(x: 0, y: 0, width: 100, height: 100))
        n.sides = 5
        n.cornerRadius = radius
        return n
    }

    @Test(arguments: [NodeKind.polygon, .star])
    func roundingPullsTheTipsInward(kind: NodeKind) {
        let sharp = ShapeGeometry.path(for: Self.node(kind, radius: 0)).boundingBoxOfPath
        let round = ShapeGeometry.path(for: Self.node(kind, radius: 12)).boundingBoxOfPath
        // The top tip sits on the box edge when sharp, and below it when rounded.
        #expect(abs(sharp.minY) < 1e-6)
        #expect(round.minY > 1)
        #expect(sharp.insetBy(dx: -1e-6, dy: -1e-6).contains(round))
    }

    @Test func zeroRadiusKeepsTheOriginalCorners() {
        let path = ShapeGeometry.path(for: Self.node(.polygon, radius: 0))
        var points: [CGPoint] = []
        path.applyWithBlock { e in
            if e.pointee.type == .moveToPoint || e.pointee.type == .addLineToPoint { points.append(e.pointee.points[0]) }
            if e.pointee.type == .addCurveToPoint { points.append(e.pointee.points[2]) }
        }
        #expect(abs(points[0].x - 50) < 1e-6 && abs(points[0].y) < 1e-6)
        #expect(points.count >= 5)
    }
}
