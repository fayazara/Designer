import AppKit
import Foundation
import Testing
@testable import DesignerRendering

/// Vector edit mode geometry: splitting, nearest point, bend, cut, contours.
struct PathEditTests {
    static func close(_ a: CGPoint, _ b: CGPoint, _ eps: CGFloat = 1e-6) -> Bool { a.distance(to: b) < eps }

    static let curve = Cubic(CGPoint(x: 0, y: 0), CGPoint(x: 30, y: -60), CGPoint(x: 90, y: 80), CGPoint(x: 120, y: 10))

    /// Samples an outline densely, contour by contour, so two paths can be compared by shape.
    static func samples(_ v: VectorPath) -> [CGPoint] {
        v.segments.flatMap { s in (0...20).map { v.cubic(s.0, s.1).point(at: CGFloat($0) / 20) } }
    }

    /// Every sample of `a` lies on `b` (within `eps`), and vice versa.
    static func sameOutline(_ a: VectorPath, _ b: VectorPath, eps: CGFloat = 1e-3) -> Bool {
        func on(_ p: CGPoint, _ v: VectorPath) -> Bool { v.segments.contains { v.cubic($0.0, $0.1).nearest(to: p).distance < eps } }
        return samples(a).allSatisfy { on($0, b) } && samples(b).allSatisfy { on($0, a) }
    }

    static let zigzag = VectorPath(points: [PathPoint(CGPoint(x: 0, y: 0)), PathPoint(CGPoint(x: 100, y: 0)),
                                            PathPoint(CGPoint(x: 100, y: 100)), PathPoint(CGPoint(x: 0, y: 100))])
    static let square: VectorPath = { var v = zigzag; v.closed = true; return v }()

    // MARK: Cubic

    @Test(arguments: [0.1, 0.25, 0.5, 0.8])
    func splitTracesTheSameCurve(t: Double) {
        let (l, r) = Self.curve.split(at: t)
        #expect(Self.close(l.p3, Self.curve.point(at: t)) && Self.close(r.p0, l.p3))
        for k in 0...10 {
            let u = CGFloat(k) / 10
            #expect(Self.close(l.point(at: u), Self.curve.point(at: t * u)))
            #expect(Self.close(r.point(at: u), Self.curve.point(at: t + (1 - t) * u)))
        }
    }

    @Test func nearestFindsThePointOnTheCurve() {
        for t in stride(from: 0.05, through: 0.95, by: 0.15) {
            let p = Self.curve.point(at: t)
            let hit = Self.curve.nearest(to: p)
            #expect(hit.distance < 1e-3, "t=\(t)")
            #expect(Self.close(Self.curve.point(at: hit.t), p, 1e-3))
        }
        let line = Cubic(from: PathPoint(.zero), to: PathPoint(CGPoint(x: 100, y: 0)))
        let hit = line.nearest(to: CGPoint(x: 30, y: 7))
        #expect(abs(hit.t - 0.3) < 1e-9 && abs(hit.distance - 7) < 1e-9)
        #expect(line.nearest(to: CGPoint(x: -20, y: 0)).t == 0)
    }

    @Test(arguments: [0.12, 0.3, 0.5, 0.7, 0.9])
    func bendPutsTheGrabbedPointOnTheCursor(t: Double) {
        let delta = CGPoint(x: 13, y: -27)
        for seg in [Self.curve, Cubic(from: PathPoint(.zero), to: PathPoint(CGPoint(x: 100, y: 40)))] {
            let bent = seg.bent(at: t, by: delta)
            #expect(Self.close(bent.point(at: t), seg.point(at: t) + delta, 1e-6))
            #expect(bent.p0 == seg.p0 && bent.p3 == seg.p3, "anchors stay put")
            #expect(!bent.isLine)
        }
    }

    // MARK: Insert

    @Test func insertingOnALineKeepsItStraight() {
        var v = Self.zigzag
        let i = v.insertPoint(segment: 0, 1, t: 0.5)
        #expect(i == 1 && v.points.count == 5)
        #expect(v.points[1] == PathPoint(CGPoint(x: 50, y: 0)))
        #expect(Self.sameOutline(v, Self.zigzag))
    }

    @Test func insertingOnACurveKeepsTheShape() {
        let original = VectorPath(points: [PathPoint(Self.curve.p0, outC: Self.curve.c1), PathPoint(Self.curve.p3, inC: Self.curve.c2)])
        var v = original
        let i = v.insertPoint(segment: 0, 1, t: 0.37)
        #expect(i == 1)
        #expect(v.points[1].inC != nil && v.points[1].outC != nil)
        #expect(Self.sameOutline(v, original))
    }

    @Test func insertingOnTheClosingSegmentAppends() {
        var v = Self.square
        let i = v.insertPoint(segment: 3, 0, t: 0.5)
        #expect(i == 4 && v.points[4].p == CGPoint(x: 0, y: 50))
        #expect(v.isClosedContour)
        #expect(Self.sameOutline(v, Self.square))
    }

    // MARK: Cut

    @Test func cuttingAClosedShapeOpensItAtTheCut() {
        var v = Self.square
        let head = v.cut(at: 2)
        #expect(head == 0)
        #expect(!v.closed && v.contours.count == 1 && v.points.count == 5)
        #expect(v.points.first?.p == CGPoint(x: 100, y: 100) && v.points.last?.p == CGPoint(x: 100, y: 100))
        #expect(v.points.map(\.p) == [CGPoint(x: 100, y: 100), CGPoint(x: 0, y: 100), CGPoint(x: 0, y: 0),
                                      CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 100)])
        #expect(Self.sameOutline(v, Self.square))
    }

    @Test func cuttingAnOpenPathMakesTwoPiecesInOneLayer() {
        var v = Self.zigzag
        let head = v.cut(at: 1)
        #expect(head == 2)
        #expect(v.contours == [0..<2, 2..<5])
        #expect(v.isEndpoint(1) && v.isEndpoint(2))
        #expect(v.segments.count == 3, "the cut removes no segment, it only disconnects")
        #expect(Self.sameOutline(v, Self.zigzag))
        // Cutting again in the second piece shifts nothing in the first.
        let i = v.insertPoint(segment: 3, 4, t: 0.5)
        _ = v.cut(at: i)
        #expect(v.contours.count == 3)
        #expect(Self.sameOutline(v, Self.zigzag))
    }

    @Test func cuttingAnEndpointDoesNothing() {
        var v = Self.zigzag
        let first = v.cut(at: 0), last = v.cut(at: 3)
        #expect(first == nil && last == nil)
        #expect(v == Self.zigzag)
    }

    @Test func cutOnACurveKeepsBothHalvesCurved() {
        let original = VectorPath(points: [PathPoint(Self.curve.p0, outC: Self.curve.c1), PathPoint(Self.curve.p3, inC: Self.curve.c2)])
        var v = original
        let i = v.insertPoint(segment: 0, 1, t: 0.5)
        _ = v.cut(at: i)
        #expect(v.contours.count == 2)
        #expect(v.points[1].outC == nil && v.points[2].inC == nil, "cut ends have no dangling handles")
        #expect(Self.sameOutline(v, original))
    }

    // MARK: Contours

    @Test func removingAPointCanDropALoneContour() {
        var v = Self.zigzag
        _ = v.cut(at: 1)                       // [0,1] [2,3,4]
        let removed = v.removePoint(0)         // the first piece is gone entirely
        #expect(removed)
        #expect(v.points.count == 3 && v.contourStarts == nil)
        #expect(v.points.map(\.p) == [CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 100), CGPoint(x: 0, y: 100)])
    }

    @Test func multiContourPathsRenderAsSeparateSubpaths() {
        var v = Self.zigzag
        _ = v.cut(at: 2)
        var moves = 0
        ShapeGeometry.vector(v).applyWithBlock { if $0.pointee.type == .moveToPoint { moves += 1 } }
        #expect(moves == 2)
        let tangents = ShapeGeometry.endTangents(v)
        #expect(tangents?.start.0 == CGPoint(x: 0, y: 0) && tangents?.end.0 == CGPoint(x: 0, y: 100))
        // Corner radius still applies inside each piece.
        let rounded = ShapeGeometry.vector(v, cornerRadius: 20).boundingBoxOfPath
        #expect(rounded.maxX < 100.01 && rounded.width > 0)
    }

    @Test func oldFilesStillDecodeAndSinglePathsEncodeTheSame() throws {
        let legacy = #"{"points":[{"p":[0,0]},{"p":[10,0]},{"p":[10,10]}],"closed":true}"#
        let v = try JSONDecoder().decode(VectorPath.self, from: Data(legacy.utf8))
        #expect(v.isClosedContour && v.contours == [0..<3])
        let json = String(decoding: try JSONEncoder().encode(v), as: UTF8.self)
        #expect(!json.contains("contourStarts"))
        var cut = Self.zigzag
        _ = cut.cut(at: 1)
        let round = try JSONDecoder().decode(VectorPath.self, from: JSONEncoder().encode(cut))
        #expect(round == cut)
    }
}

/// Drives the real canvas with mouse events: double-click into edit mode, then Move, Bend, Cut.
@Suite(.serialized)
struct PathEditInteractionTests {
    @Test func doubleClickAddBendAndCut() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 720, height: 500),
                              styleMask: .borderless, backing: .buffered, defer: false)
        var doc = DesignDocument()
        var path = Node(kind: .path, name: "Zig", rect: .zero)
        path.path = VectorPath(points: [PathPoint(CGPoint(x: 100, y: 100)), PathPoint(CGPoint(x: 300, y: 100)),
                                        PathPoint(CGPoint(x: 300, y: 300))])
        path.strokes = [Stroke(color: .black, width: 2, align: .center)]
        Editor.normalizePath(&path)
        doc.insert(path, parent: nil, pageIndex: 0)
        let editor = Editor(document: doc)
        let canvas = CanvasView(editor: editor)
        window.contentView = canvas
        defer { window.contentView = nil }
        editor.camera = Camera(origin: .zero, zoom: 1)
        let id = path.id

        func event(_ type: NSEvent.EventType, _ p: CGPoint, clicks: Int = 1, flags: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: canvas.convert(editor.camera.toScreen(p), to: nil), modifierFlags: flags,
                               timestamp: 0, windowNumber: window.windowNumber, context: nil,
                               eventNumber: 0, clickCount: clicks, pressure: 1)!
        }
        func click(_ p: CGPoint, clicks: Int = 1) {
            canvas.mouseDown(with: event(.leftMouseDown, p, clicks: clicks))
            canvas.mouseUp(with: event(.leftMouseUp, p, clicks: clicks))
        }
        func drag(_ from: CGPoint, _ to: CGPoint) {
            canvas.mouseDown(with: event(.leftMouseDown, from))
            for k in 1...4 { canvas.mouseDragged(with: event(.leftMouseDragged, from + (to - from) * (CGFloat(k) / 4))) }
            canvas.mouseUp(with: event(.leftMouseUp, to))
        }
        func node() -> Node { editor.document.nodes[id]! }
        func pagePoints() -> [CGPoint] { node().path!.points.map { $0.p.applying(node().transform) } }
        func near(_ a: CGPoint, _ b: CGPoint) -> Bool { a.distance(to: b) < 0.01 }

        // First click selects, the double-click opens vector edit mode.
        click(CGPoint(x: 200, y: 100))
        #expect(editor.selection == [id] && editor.editingPathID == nil)
        click(CGPoint(x: 200, y: 100), clicks: 2)
        #expect(editor.editingPathID == id && editor.pathEditTool == .move)

        // Move: pressing on a segment adds a point there and drags it.
        drag(CGPoint(x: 150, y: 100), CGPoint(x: 150, y: 60))
        #expect(pagePoints().count == 4)
        #expect(near(pagePoints()[1], CGPoint(x: 150, y: 60)))
        #expect(editor.selectedPathPoint == 1)

        // Near the midpoint dot, the new point lands exactly on the midpoint.
        click(CGPoint(x: 302, y: 203))
        #expect(pagePoints().count == 5)
        #expect(near(pagePoints()[3], CGPoint(x: 300, y: 200)))

        // Bend: the grabbed spot of the segment follows the cursor exactly.
        editor.pathEditTool = .bend
        let a = node().path!.cubic(3, 4)
        let grab = a.point(at: 0.5).applying(node().transform)
        drag(grab, grab + CGPoint(x: 40, y: 0))
        let bent = node().path!.cubic(3, 4)
        #expect(!bent.isLine)
        #expect(bent.point(at: 0.5).applying(node().transform).distance(to: grab + CGPoint(x: 40, y: 0)) < 0.01)

        // Cut: clicking a segment splits the path into two pieces in the same layer.
        editor.pathEditTool = .cut
        click(CGPoint(x: 225, y: 80))     // on the segment from (150, 60) to (300, 100)
        let v = node().path!
        #expect(v.contours.count == 2)
        #expect(editor.document.pages[0].rootIDs.count == 1)
        let ends = v.contours.flatMap { [$0.lowerBound, $0.upperBound - 1] }.map { v.points[$0].p.applying(node().transform) }
        #expect(ends.filter { $0.distance(to: CGPoint(x: 225, y: 80)) < 0.6 }.count == 2, "both new ends sit at the cut")

        // Clicking empty canvas leaves edit mode.
        click(CGPoint(x: 600, y: 450))
        #expect(editor.editingPathID == nil)
    }
}
