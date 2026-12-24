import AppKit
import Foundation
import ImageIO
import Testing
@testable import DesignerRendering

/// Independent corner radii and per-side strokes of rectangles, frames and images.
@MainActor
struct IndependentCornersTests {
    static func rect(_ w: Double = 100, _ h: Double = 100, kind: NodeKind = .rectangle) -> Node {
        Node(kind: kind, name: "R", rect: CGRect(x: 0, y: 0, width: w, height: h))
    }

    static func rounded(_ r: CornerRadii, w: Double = 100, h: Double = 100) -> Node {
        var n = rect(w, h)
        n.setCornerRadii(r)
        return n
    }

    static func close(_ a: CGRect, _ b: CGRect, _ tol: CGFloat = 0.01) -> Bool {
        abs(a.minX - b.minX) < tol && abs(a.minY - b.minY) < tol && abs(a.width - b.width) < tol && abs(a.height - b.height) < tol
    }

    // MARK: Radii model

    @Test func clampingScalesAllRadiiProportionally() {
        let r = CornerRadii(topLeft: 80, topRight: 80, bottomRight: 10, bottomLeft: 0).clamped(toWidth: 100, height: 100)
        #expect(r.topLeft == 50 && r.topRight == 50)
        #expect(abs(r.bottomRight - 6.25) < 1e-9 && r.bottomLeft == 0)
        // A lone radius tops out at half the shorter side.
        #expect(CornerRadii(500).clamped(toWidth: 100, height: 40).topLeft == 20)
        // Negative and non-finite values are dropped.
        #expect(CornerRadii(topLeft: -4, topRight: .nan, bottomRight: 3, bottomLeft: 0).clamped(toWidth: 50, height: 50).all == [0, 0, 3, 0])
    }

    @Test func settersKeepCornerRadiusConsistent() {
        var n = Self.rect()
        n.setCornerRadii(CornerRadii(topLeft: 4, topRight: 12, bottomRight: 0, bottomLeft: 8))
        #expect(n.hasIndependentCorners && n.cornerRadius == 12)
        n.setCornerRadii(CornerRadii(7))
        #expect(!n.hasIndependentCorners && n.cornerRadii == nil && n.cornerRadius == 7)
        n.setCornerRadii(CornerRadii(topLeft: 1, topRight: 2, bottomRight: 3, bottomLeft: 4))
        n.setCornerRadius(9)
        #expect(n.cornerRadii == nil && n.radii == CornerRadii(9))
    }

    // MARK: Path geometry

    @Test func unequalCornersShapeThePath() {
        let n = Self.rounded(CornerRadii(topLeft: 40, topRight: 0, bottomRight: 20, bottomLeft: 0))
        let path = ShapeGeometry.path(for: n)
        #expect(path.boundingBoxOfPath == CGRect(x: 0, y: 0, width: 100, height: 100))
        #expect(!path.contains(CGPoint(x: 1, y: 1)))          // rounded top-left
        #expect(path.contains(CGPoint(x: 99, y: 1)))          // sharp top-right
        #expect(path.contains(CGPoint(x: 1, y: 99)))          // sharp bottom-left
        #expect(!path.contains(CGPoint(x: 99, y: 99)))        // rounded bottom-right
        #expect(path.contains(CGPoint(x: 90, y: 90)) && path.contains(CGPoint(x: 50, y: 50)))
        // The big corner takes a bigger bite than the small one.
        #expect(!path.contains(CGPoint(x: 6, y: 6)))
        #expect(path.contains(CGPoint(x: 94, y: 94)))
    }

    @Test func cornersAreSmoothed() {
        let smooth = ShapeGeometry.path(for: Self.rounded(CornerRadii(topLeft: 30, topRight: 10, bottomRight: 0, bottomLeft: 20)))
        let d = SVGExporter.d(smooth)
        // Continuous corners use three cubics each (circular ones use one).
        #expect(d.components(separatedBy: "C").count - 1 == 9)
        // Smoothing reaches 1.53× the radius along each edge.
        let start = smooth.boundingBoxOfPath
        #expect(start == CGRect(x: 0, y: 0, width: 100, height: 100))
        #expect(d.hasPrefix("M\(SVGExporter.f(30 * 1.528665)) 0"))
    }

    @Test func uniformRadiusIsUnchanged() {
        var n = Self.rect(120, 80)
        n.cornerRadius = 16
        let old = ShapeGeometry.continuousRoundedRect(n.localRect, radius: 16)
        #expect(SVGExporter.d(ShapeGeometry.path(for: n)) == SVGExporter.d(old))
        var big = Self.rect(120, 60)
        big.cornerRadius = 500
        #expect(SVGExporter.d(ShapeGeometry.path(for: big)) == SVGExporter.d(ShapeGeometry.continuousRoundedRect(big.localRect, radius: 500)))
        // No radius is a plain rectangle.
        #expect(ShapeGeometry.path(for: Self.rect()) == CGPath(rect: CGRect(x: 0, y: 0, width: 100, height: 100), transform: nil))
    }

    @Test func overlargeRadiiShrinkTogether() {
        let n = Self.rounded(CornerRadii(topLeft: 90, topRight: 90, bottomRight: 0, bottomLeft: 0), w: 100, h: 100)
        let path = ShapeGeometry.path(for: n)
        // 90 + 90 > 100, so both become 50: the top is a half-pill, the bottom stays square.
        #expect(!path.contains(CGPoint(x: 3, y: 3)) && !path.contains(CGPoint(x: 97, y: 3)))
        #expect(path.contains(CGPoint(x: 50, y: 2)) && path.contains(CGPoint(x: 2, y: 98)) && path.contains(CGPoint(x: 98, y: 98)))
        #expect(n.effectiveRadii.topLeft == 50)
    }

    @Test func framesAndImagesRoundToo() {
        for kind in [NodeKind.frame, .image] {
            var n = Self.rect(kind: kind)
            n.setCornerRadii(CornerRadii(topLeft: 30, topRight: 0, bottomRight: 0, bottomLeft: 0))
            let path = ShapeGeometry.path(for: n)
            #expect(!path.contains(CGPoint(x: 1, y: 1)) && path.contains(CGPoint(x: 99, y: 1)))
        }
    }

    // MARK: Consumers of the outline

    @Test func hitTestFollowsTheCorners() {
        var doc = DesignDocument()
        var n = Self.rounded(CornerRadii(topLeft: 40, topRight: 0, bottomRight: 0, bottomLeft: 0))
        n.x = 200; n.y = 200
        doc.insert(n, parent: nil, pageIndex: 0)
        let editor = Editor(document: doc)
        let node = editor.document.nodes[n.id]!
        #expect(!editor.nodeContains(node, CGPoint(x: 202, y: 202), tolerance: 0))
        #expect(editor.nodeContains(node, CGPoint(x: 298, y: 202), tolerance: 0))
        #expect(editor.nodeContains(node, CGPoint(x: 250, y: 250), tolerance: 0))
    }

    @Test func clippingAndMasksUseTheOutline() {
        var n = Self.rounded(CornerRadii(topLeft: 40, topRight: 0, bottomRight: 0, bottomLeft: 0))
        n.isMask = true
        var doc = DesignDocument()
        doc.insert(n, parent: nil, pageIndex: 0)
        let mask = Masks.path(for: n.id, in: doc)
        #expect(!mask.contains(CGPoint(x: 1, y: 1)) && mask.contains(CGPoint(x: 99, y: 1)))
    }

    @Test func booleanOperandUsesCorners() {
        var doc = DesignDocument()
        let n = Self.rounded(CornerRadii(topLeft: 40, topRight: 0, bottomRight: 0, bottomLeft: 0))
        doc.insert(n, parent: nil, pageIndex: 0)
        let operand = BooleanGeometry.operandPath(n.id, in: doc)!
        #expect(!operand.contains(CGPoint(x: 1, y: 1)) && operand.contains(CGPoint(x: 99, y: 1)))
    }

    @Test func geometryCachesNoticeRadiiChanges() {
        let cache = PreviewPaths()
        var n = Self.rounded(CornerRadii(topLeft: 40, topRight: 0, bottomRight: 0, bottomLeft: 0))
        #expect(!cache.path(n).contains(CGPoint(x: 1, y: 1)) && cache.path(n).contains(CGPoint(x: 99, y: 1)))
        n.setCornerRadii(CornerRadii(topLeft: 0, topRight: 40, bottomRight: 0, bottomLeft: 0))
        #expect(cache.path(n).contains(CGPoint(x: 1, y: 1)) && !cache.path(n).contains(CGPoint(x: 99, y: 1)))
    }

    @Test func svgWritesAPathNotRx() {
        var doc = DesignDocument()
        let n = Self.rounded(CornerRadii(topLeft: 40, topRight: 0, bottomRight: 10, bottomLeft: 0))
        var node = n
        node.fills = [Paint(.black)]
        doc.insert(node, parent: nil, pageIndex: 0)
        let svg = SVGExporter.svg(ids: [node.id], document: doc)
        #expect(!svg.contains("rx=") && svg.contains("<path d=\"M"))
        // Only the rounded corners add curves; the square ones are straight.
        #expect(svg.contains("C"))
    }

    // MARK: Per-side strokes

    static func stroked(_ sides: StrokeSides?, align: StrokeAlign = .inside, radii: CornerRadii? = nil, dash: Double = 0) -> Node {
        var n = rect()
        if let radii { n.setCornerRadii(radii) }
        n.strokes = [Stroke(color: .black, width: 1, align: align)]
        n.strokes[0].dash = dash
        n.setStrokeSides(sides)
        return n
    }

    @Test func sideModelPresets() {
        #expect(StrokeSides(3).preset == .all)
        #expect(StrokeSides.preset(.top, width: 4).preset == .top)
        #expect(StrokeSides.preset(.left, width: 4) == StrokeSides(top: 0, right: 0, bottom: 0, left: 4))
        #expect(StrokeSides(top: 1, right: 2, bottom: 0, left: 0).preset == .custom)
        #expect(StrokeSides.preset(.right, width: 2).withActiveWidth(6) == StrokeSides(top: 0, right: 6, bottom: 0, left: 0))
        var n = Self.stroked(StrokeSides(top: 2, right: 0, bottom: 9, left: 0))
        #expect(n.strokes[0].width == 9 && n.hasVisibleStroke)
        n.setStrokeSides(StrokeSides(5))
        #expect(n.strokeSides == nil && n.strokes[0].width == 5)
    }

    @Test func insideSideStrokeRegion() throws {
        let n = Self.stroked(StrokeSides(top: 10, right: 0, bottom: 0, left: 0))
        let region = SideStrokes.filledRegion(of: n, sides: try #require(n.activeStrokeSides), align: .inside)
        #expect(Self.close(region.boundingBoxOfPath, CGRect(x: 0, y: 0, width: 100, height: 10)))
        #expect(region.contains(CGPoint(x: 50, y: 5)) && region.contains(CGPoint(x: 2, y: 5)))
        #expect(!region.contains(CGPoint(x: 50, y: 15)) && !region.contains(CGPoint(x: 5, y: 50)) && !region.contains(CGPoint(x: 50, y: 95)))
    }

    @Test func alignmentMovesTheBand() throws {
        let sides = StrokeSides(top: 10, right: 0, bottom: 0, left: 0)
        let n = Self.stroked(sides)
        let outside = SideStrokes.filledRegion(of: n, sides: sides, align: .outside)
        #expect(Self.close(outside.boundingBoxOfPath, CGRect(x: 0, y: -10, width: 100, height: 10)))
        let center = SideStrokes.filledRegion(of: n, sides: sides, align: .center)
        #expect(Self.close(center.boundingBoxOfPath, CGRect(x: 0, y: -5, width: 100, height: 10)))
        #expect(center.contains(CGPoint(x: 50, y: -3)) && center.contains(CGPoint(x: 50, y: 3)) && !center.contains(CGPoint(x: 50, y: 7)))
    }

    @Test func customWidthsPerSide() throws {
        let sides = StrokeSides(top: 0, right: 2, bottom: 20, left: 4)
        let n = Self.stroked(sides)
        let region = SideStrokes.filledRegion(of: n, sides: sides, align: .inside)
        #expect(region.contains(CGPoint(x: 2, y: 50)) && !region.contains(CGPoint(x: 6, y: 50)))
        #expect(region.contains(CGPoint(x: 99, y: 50)) && !region.contains(CGPoint(x: 97, y: 50)))
        #expect(region.contains(CGPoint(x: 50, y: 90)) && !region.contains(CGPoint(x: 50, y: 70)))
        #expect(!region.contains(CGPoint(x: 50, y: 1)))
        #expect(region.contains(CGPoint(x: 2, y: 95)))   // square corner where two sides meet
    }

    @Test func sideStrokeTapersAroundRoundedCorners() throws {
        // Only the top is stroked: the band follows the corner arcs and fades out toward the
        // sides, with no stroke on the straight left edge.
        let sides = StrokeSides(top: 8, right: 0, bottom: 0, left: 0)
        let n = Self.stroked(sides, radii: CornerRadii(30))
        let region = SideStrokes.filledRegion(of: n, sides: sides, align: .inside)
        #expect(region.contains(CGPoint(x: 50, y: 4)))
        #expect(!region.contains(CGPoint(x: 1, y: 1)))                  // outside the rounded corner
        #expect(!region.contains(CGPoint(x: 1, y: 50)) && !region.contains(CGPoint(x: 1, y: 35)))
        #expect(region.contains(CGPoint(x: 25, y: 3)))                  // on the arc, inside the band
        #expect(region.boundingBoxOfPath.maxY < 40)
        // Everything it covers lies within the node's outline.
        #expect(abs(region.boundingBoxOfPath.minY) < 0.01)
    }

    @Test func allSidesMatchesAnOrdinaryInsideStroke() throws {
        // Equal sides collapse to the ordinary stroke path.
        var n = Self.stroked(StrokeSides(6))
        #expect(n.strokeSides == nil && n.activeStrokeSides == nil)
        n.setStrokeSides(StrokeSides(top: 6, right: 6, bottom: 6, left: 5))
        let sides = try #require(n.activeStrokeSides)
        let region = SideStrokes.filledRegion(of: n, sides: sides, align: .inside)
        #expect(region.contains(CGPoint(x: 3, y: 50)) && region.contains(CGPoint(x: 50, y: 3)) && !region.contains(CGPoint(x: 50, y: 50)))
    }

    @Test func dashedSideStrokes() throws {
        let sides = StrokeSides(top: 6, right: 0, bottom: 0, left: 6)
        let n = Self.stroked(sides, dash: 10)
        #expect(SideStrokes.bands(of: n, sides: sides, align: .inside).count == 2)
        let outline = BooleanGeometry.strokeOutline(of: n, path: ShapeGeometry.path(for: n), stroke: n.strokes[0])
        // Dashes of 10 with 10 gaps along the top (x in 6…): painted at 10…20, gap at 20…30.
        #expect(outline.contains(CGPoint(x: 15, y: 3)) && !outline.contains(CGPoint(x: 25, y: 3)))
        #expect(!outline.contains(CGPoint(x: 50, y: 50)) && !outline.contains(CGPoint(x: 80, y: 97)))
        let solid = Self.stroked(sides)
        let all = BooleanGeometry.strokeOutline(of: solid, path: ShapeGeometry.path(for: solid), stroke: solid.strokes[0])
        #expect(all.contains(CGPoint(x: 25, y: 3)))
    }

    @Test func outlineStrokeProducesTheSideShape() throws {
        let sides = StrokeSides(top: 10, right: 0, bottom: 0, left: 4)
        let n = Self.stroked(sides, align: .center)
        let outline = BooleanGeometry.strokeOutline(of: n, path: ShapeGeometry.path(for: n), stroke: n.strokes[0])
        // Centre: the top band straddles y = 0, the left band x = 0.
        #expect(Self.close(outline.boundingBoxOfPath, CGRect(x: -2, y: -5, width: 102, height: 105)))
        #expect(outline.contains(CGPoint(x: 50, y: -4)) && outline.contains(CGPoint(x: 50, y: 4)) && !outline.contains(CGPoint(x: 50, y: 6)))
        #expect(outline.contains(CGPoint(x: -1, y: 50)) && outline.contains(CGPoint(x: 1, y: 50)) && !outline.contains(CGPoint(x: 3, y: 50)))
        #expect(!outline.contains(CGPoint(x: 99, y: 50)))
    }

    @Test func flattenTurnsSideStrokesIntoLayers() throws {
        var doc = DesignDocument()
        var n = Self.stroked(StrokeSides(top: 10, right: 0, bottom: 0, left: 0))
        n.fills = [Paint(RGBA(1, 0, 0, 1))]
        n.setCornerRadii(CornerRadii(topLeft: 12, topRight: 0, bottomRight: 0, bottomLeft: 0))
        doc.insert(n, parent: nil, pageIndex: 0)
        let editor = Editor(document: doc)
        editor.undoManager = UndoManager()
        editor.selection = [n.id]
        editor.flattenSelection()
        let baked = try #require(editor.document.nodes[n.id])
        #expect(baked.kind == .path && baked.strokes.isEmpty && baked.strokeSides == nil && baked.cornerRadii == nil)
        let outlines = editor.document.pages[0].rootIDs.filter { $0 != n.id }
        #expect(outlines.count == 1)
        let stroke = try #require(editor.document.nodes[outlines[0]])
        #expect(stroke.kind == .path && stroke.fills.first?.color == .black)
        #expect(stroke.rect.height > 9.5 && stroke.rect.height < 13)
    }

    @Test func outlineStrokeCommandWorksOnSideStrokes() throws {
        var doc = DesignDocument()
        let n = Self.stroked(StrokeSides(top: 10, right: 0, bottom: 0, left: 0))
        doc.insert(n, parent: nil, pageIndex: 0)
        let editor = Editor(document: doc)
        editor.undoManager = UndoManager()
        editor.selection = [n.id]
        editor.outlineStroke()
        let id = try #require(editor.selection.first)
        let outline = try #require(editor.document.nodes[id])
        #expect(outline.kind == .path && abs(outline.height - 10) < 0.5 && abs(outline.width - 100) < 0.5)
    }

    // MARK: SVG and raster export

    @Test func svgSideStrokes() {
        var doc = DesignDocument()
        var solid = Self.stroked(StrokeSides(top: 6, right: 0, bottom: 0, left: 0))
        solid.strokes[0].color = RGBA(1, 0, 0, 1)
        var dashed = Self.stroked(StrokeSides(top: 6, right: 0, bottom: 6, left: 0), dash: 5)
        dashed.name = "D"
        doc.insert(solid, parent: nil, pageIndex: 0)
        doc.insert(dashed, parent: nil, pageIndex: 0)
        let a = SVGExporter.svg(ids: [solid.id], document: doc)
        #expect(a.contains("fill-rule=\"evenodd\"") && a.contains("fill=\"#ff0000\"") && !a.contains("stroke-width"))
        let b = SVGExporter.svg(ids: [dashed.id], document: doc)
        #expect(b.contains("<clipPath") && b.contains("clip-rule=\"evenodd\"") && b.contains("stroke-dasharray=\"5 5\""))
        #expect(b.components(separatedBy: "stroke-width=\"6\"").count - 1 == 2)
    }

    @Test func rasterDrawsOnlyTheChosenSides() throws {
        var doc = DesignDocument()
        var n = Self.stroked(StrokeSides(top: 10, right: 0, bottom: 0, left: 0))
        n.strokes[0].color = RGBA(0, 0, 1, 1)
        doc.insert(n, parent: nil, pageIndex: 0)
        let data = try #require(Exporter.data(ids: [n.id], document: doc, format: .png, scale: 1))
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 100 && image.height == 100)
        let bitmap = NSBitmapImageRep(cgImage: image)
        let top = try #require(bitmap.colorAt(x: 50, y: 5)), middle = try #require(bitmap.colorAt(x: 50, y: 50))
        let left = try #require(bitmap.colorAt(x: 2, y: 50)), bottom = try #require(bitmap.colorAt(x: 50, y: 97))
        #expect(top.alphaComponent > 0.99 && top.blueComponent > 0.99)
        #expect(middle.alphaComponent < 0.01 && left.alphaComponent < 0.01 && bottom.alphaComponent < 0.01)
    }

    @Test func rasterRespectsUnequalCorners() throws {
        var doc = DesignDocument()
        var n = Self.rounded(CornerRadii(topLeft: 50, topRight: 0, bottomRight: 0, bottomLeft: 0))
        n.fills = [Paint(RGBA(1, 0, 0, 1))]
        doc.insert(n, parent: nil, pageIndex: 0)
        let data = try #require(Exporter.data(ids: [n.id], document: doc, format: .png, scale: 1))
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let bitmap = NSBitmapImageRep(cgImage: image)
        let corner = try #require(bitmap.colorAt(x: 2, y: 2)), tr = try #require(bitmap.colorAt(x: 97, y: 2)), bl = try #require(bitmap.colorAt(x: 2, y: 97))
        #expect(corner.alphaComponent < 0.01 && tr.alphaComponent > 0.99 && bl.alphaComponent > 0.99)
    }

    // MARK: Scale, persistence, instances

    @Test func uniformScaleScalesRadiiAndSideWidths() throws {
        var doc = DesignDocument()
        var n = Self.stroked(StrokeSides(top: 2, right: 0, bottom: 6, left: 1), radii: CornerRadii(topLeft: 4, topRight: 8, bottomRight: 0, bottomLeft: 2))
        n.strokes[0].dash = 3
        doc.insert(n, parent: nil, pageIndex: 0)
        Editor.scaleUniform([n.id], by: 2, about: .zero, in: &doc)
        let s = try #require(doc.nodes[n.id])
        #expect(s.cornerRadii == CornerRadii(topLeft: 8, topRight: 16, bottomRight: 0, bottomLeft: 4) && s.cornerRadius == 16)
        #expect(s.strokeSides == StrokeSides(top: 4, right: 0, bottom: 12, left: 2))
        #expect(s.strokes[0].width == 12 && s.strokes[0].dash == 6)
    }

    @Test func oldDocumentsStillDecode() throws {
        var n = Self.rect()
        n.cornerRadius = 12
        n.strokes = [Stroke(width: 2)]
        let json = try JSONEncoder().encode(n)
        let text = String(decoding: json, as: UTF8.self)
        #expect(!text.contains("cornerRadii") && !text.contains("strokeSides"))
        let back = try JSONDecoder().decode(Node.self, from: json)
        #expect(back.cornerRadii == nil && back.strokeSides == nil && back.radii == CornerRadii(12))
        // New values round-trip.
        var fancy = n
        fancy.setCornerRadii(CornerRadii(topLeft: 1, topRight: 2, bottomRight: 3, bottomLeft: 4))
        fancy.setStrokeSides(StrokeSides(top: 1, right: 2, bottom: 3, left: 4))
        let again = try JSONDecoder().decode(Node.self, from: try JSONEncoder().encode(fancy))
        #expect(again.cornerRadii == fancy.cornerRadii && again.strokeSides == fancy.strokeSides)
    }

    @Test func instancesMirrorCornersAndKeepStrokeOverrides() throws {
        var doc = DesignDocument()
        var main = Node(kind: .frame, name: "Card", rect: CGRect(x: 0, y: 0, width: 200, height: 100))
        main.isComponent = true
        var r = Self.rect(80, 40)
        r.setCornerRadii(CornerRadii(topLeft: 10, topRight: 0, bottomRight: 10, bottomLeft: 0))
        r.strokes = [Stroke(width: 2)]
        doc.insert(main, parent: nil, pageIndex: 0)
        doc.insert(r, parent: main.id, pageIndex: 0)
        let editor = Editor(document: doc)
        editor.insertInstance(of: main.id)
        let root = try #require(editor.selection.first)
        let layer = try #require(editor.document.nodes[root]?.childIDs.first { editor.document.nodes[$0]?.sourceID == r.id })
        #expect(editor.document.nodes[layer]?.cornerRadii == r.cornerRadii)

        // Corner radii follow the main.
        editor.update([r.id], key: "", name: "Main") { $0.setCornerRadii(CornerRadii(topLeft: 0, topRight: 20, bottomRight: 0, bottomLeft: 4)) }
        #expect(editor.document.nodes[layer]?.cornerRadii == CornerRadii(topLeft: 0, topRight: 20, bottomRight: 0, bottomLeft: 4))

        // Per-side widths set on the instance are a stroke override and survive main edits.
        editor.update([layer], key: "", name: "Sides") { $0.setStrokeSides(StrokeSides(top: 5, right: 0, bottom: 0, left: 0)) }
        #expect(editor.document.nodes[layer]?.overrides?.contains(.strokeWeight) == true)
        editor.update([r.id], key: "", name: "Main") { $0.setCornerRadii(CornerRadii(3)) }
        #expect(editor.document.nodes[layer]?.strokeSides == StrokeSides(top: 5, right: 0, bottom: 0, left: 0))
        #expect(editor.document.nodes[layer]?.cornerRadius == 3 && editor.document.nodes[layer]?.cornerRadii == nil)
    }

    // MARK: Corner smoothing

    @Test func zeroSmoothingIsACircularCorner() {
        var n = Self.rect()
        n.cornerRadius = 30
        n.setCornerSmoothing(0)
        let path = ShapeGeometry.path(for: n)
        // A quarter circle of radius 30 centred on (30, 30): its 45° point is at 30 − 30/√2.
        let k = 30 - 30 / 2.0.squareRoot()
        #expect(!path.contains(CGPoint(x: k - 0.5, y: k - 0.5)) && path.contains(CGPoint(x: k + 0.5, y: k + 0.5)))
        #expect(SVGExporter.d(path).hasPrefix("M30 0"))
    }

    @Test func smoothingStretchesTheCurveAlongEachEdge() {
        for s in [0.25, 0.6, 1.0] {
            var n = Self.rect(200, 200)
            n.cornerRadius = 40
            n.setCornerSmoothing(s)
            #expect(n.cornerSmoothing == (s == 0.6 ? nil : s))
            let path = ShapeGeometry.path(for: n)
            #expect(Self.close(path.boundingBoxOfPath, CGRect(x: 0, y: 0, width: 200, height: 200)))
            if s != 0.6 { #expect(SVGExporter.d(path).hasPrefix("M\(SVGExporter.f(40 * (1 + s))) 0")) }
            // The curve stays inside the corner and is symmetric about the diagonal.
            #expect(path.contains(CGPoint(x: 20, y: 20)) && !path.contains(CGPoint(x: 1, y: 1)))
            #expect(path.contains(CGPoint(x: 199 - 20, y: 20)) == path.contains(CGPoint(x: 20, y: 199 - 20)))
        }
        // Smoothing keeps the 45° point and eases the curve further into each edge.
        func inside(_ s: Double, _ p: CGPoint) -> Bool {
            var n = Self.rect(200, 200); n.cornerRadius = 40; n.setCornerSmoothing(s)
            return ShapeGeometry.path(for: n).contains(p)
        }
        #expect(inside(0, CGPoint(x: 30, y: 1.5)) && !inside(1, CGPoint(x: 30, y: 1.5)))
        #expect(inside(0, CGPoint(x: 12.5, y: 12.5)) && inside(1, CGPoint(x: 12.5, y: 12.5)))
    }

    @Test func smoothingEasesOffWhenTheEdgeIsShort() {
        // A pill: the radius takes the whole height, so there's no room left to smooth.
        var pill = Self.rect(200, 40)
        pill.cornerRadius = 20
        pill.setCornerSmoothing(1)
        let path = ShapeGeometry.path(for: pill)
        #expect(Self.close(path.boundingBoxOfPath, CGRect(x: 0, y: 0, width: 200, height: 40)))
        #expect(!path.contains(CGPoint(x: 2, y: 2)) && path.contains(CGPoint(x: 20, y: 20)) && path.contains(CGPoint(x: 100, y: 1)))
        // Independent corners keep their own radii.
        var n = Self.rounded(CornerRadii(topLeft: 30, topRight: 0, bottomRight: 10, bottomLeft: 0))
        n.setCornerSmoothing(0.8)
        let p = ShapeGeometry.path(for: n)
        #expect(p.contains(CGPoint(x: 99, y: 1)) && p.contains(CGPoint(x: 1, y: 99)) && !p.contains(CGPoint(x: 3, y: 3)))
    }

    @Test func smoothingTravelsWithCopiedPropertiesAndDocuments() throws {
        var n = Self.rect()
        n.cornerRadius = 12
        n.setCornerSmoothing(0.3)
        let back = try JSONDecoder().decode(Node.self, from: JSONEncoder().encode(n))
        #expect(back.cornerSmoothing == 0.3 && back.smoothing == 0.3)
        #expect(Self.rect().smoothing == CornerRadii.iOSSmoothing)
    }
}
