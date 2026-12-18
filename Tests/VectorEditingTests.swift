import AppKit
import Foundation
import Testing
@testable import DesignerRendering

/// Finishing touches of vector editing: handle mirroring, multi-point removal, stroke caps
/// and joins.
struct VectorEditingModelTests {
    static func close(_ a: CGPoint?, _ b: CGPoint, _ eps: CGFloat = 1e-6) -> Bool { a.map { $0.distance(to: b) < eps } ?? false }

    @Test func mirroringIsInferredFromHandles() {
        let o = CGPoint(x: 10, y: 10)
        #expect(PathPoint(o).effectiveMirror == .none)
        #expect(PathPoint(o, inC: CGPoint(x: 0, y: 10), outC: CGPoint(x: 20, y: 10)).effectiveMirror == .angleAndLength)
        #expect(PathPoint(o, inC: CGPoint(x: 5, y: 10), outC: CGPoint(x: 20, y: 10)).effectiveMirror == .angle)
        #expect(PathPoint(o, inC: CGPoint(x: 10, y: 0), outC: CGPoint(x: 20, y: 10)).effectiveMirror == .none)
        // An explicit choice wins.
        #expect(PathPoint(o, inC: CGPoint(x: 0, y: 10), outC: CGPoint(x: 20, y: 10), mirror: PathMirror.none).effectiveMirror == .none)
    }

    @Test func draggingAHandleFollowsTheMirroring() {
        let o = CGPoint.zero
        let base = PathPoint(o, inC: CGPoint(x: -5, y: 0), outC: CGPoint(x: 10, y: 0))

        var full = base
        full.setHandle(.outC, to: CGPoint(x: 0, y: 20), mode: .angleAndLength)
        #expect(Self.close(full.inC, CGPoint(x: 0, y: -20)))

        var angle = base
        angle.setHandle(.outC, to: CGPoint(x: 0, y: 20), mode: .angle)
        #expect(Self.close(angle.inC, CGPoint(x: 0, y: -5)), "keeps its own length")

        var free = base
        free.setHandle(.outC, to: CGPoint(x: 0, y: 20), mode: .none)
        #expect(Self.close(free.inC, CGPoint(x: -5, y: 0)), "stays put")
    }

    @Test func applyingMirroringReshapesHandles() {
        // Uneven, kinked handles become straight and, for angle and length, equal.
        var p = PathPoint(.zero, inC: CGPoint(x: -4, y: 0), outC: CGPoint(x: 0, y: 8))
        p.applyMirror(.angleAndLength, prev: nil, next: nil)
        let i = p.inC!, o = p.outC!
        #expect(abs(i.length - 6) < 1e-6 && abs(o.length - 6) < 1e-6)
        #expect(Self.close(i + o, .zero))
        #expect(p.effectiveMirror == .angleAndLength)

        // A corner gets handles along its neighbours.
        var c = PathPoint(CGPoint(x: 10, y: 0))
        c.applyMirror(.angle, prev: CGPoint(x: 0, y: 0), next: CGPoint(x: 20, y: 0))
        #expect(Self.close(c.inC, CGPoint(x: 5, y: 0)) && Self.close(c.outC, CGPoint(x: 15, y: 0)))
        #expect(c.mirror == .angle)
    }

    @Test func removingSeveralPointsKeepsContoursConsistent() {
        // Two contours: a closed square (0–3) and an open line (4–6).
        let pts = [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 10, y: 10), CGPoint(x: 0, y: 10),
                   CGPoint(x: 20, y: 0), CGPoint(x: 30, y: 0), CGPoint(x: 40, y: 0)].map { PathPoint($0) }
        var v = VectorPath(points: pts, closed: false, contourStarts: [4], closedContours: [true, false])

        var a = v
        let removedA = a.removePoints([1, 5])
        #expect(removedA)
        #expect(a.points.count == 5)
        #expect(a.contours == [0..<3, 3..<5])
        #expect(a.contourClosedFlags == [true, false])

        // Taking the line down to one point drops that contour.
        var b = v
        let removedB = b.removePoints([4, 5])
        #expect(removedB)
        #expect(b.contours.count == 1 && b.points.count == 4 && b.closed)

        // Nothing usable left: refused, unchanged.
        let removedAll = v.removePoints(Set(0..<6))
        #expect(!removedAll)
        #expect(v.points.count == 7)
    }

    @Test func strokesFromOlderDocumentsStillDecode() throws {
        let old = #"{"id":"6B1D4F40-8C47-4B53-A7A4-2C6E9F0D1E11","color":{"r":0,"g":0,"b":0,"a":1},"width":2,"align":"center","dash":0,"isEnabled":true}"#
        let s = try JSONDecoder().decode(Stroke.self, from: Data(old.utf8))
        #expect(s.cap == nil && s.join == nil)
        #expect(s.resolvedCap(pathBased: true) == .round && s.resolvedJoin(pathBased: false) == .miter)

        var t = s
        t.cap = .square; t.join = .bevel
        let back = try JSONDecoder().decode(Stroke.self, from: JSONEncoder().encode(t))
        #expect(back.cap == .square && back.join == .bevel)
    }

    @Test func capsAndJoinsRoundTripThroughSVG() throws {
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 40 40" width="40" height="40">
          <path d="M4 4 L20 30 L36 4" fill="none" stroke="#000" stroke-width="3" stroke-linecap="square" stroke-linejoin="bevel"/>
          <path d="M4 36 L36 36" fill="none" stroke="#000" stroke-width="3"/>
        </svg>
        """
        let r = try #require(SVGImporter.parse(svg))
        let paths = r.nodes.filter { $0.kind == .path }
        #expect(paths.count == 2)
        #expect(paths[0].strokes.first?.cap == .square && paths[0].strokes.first?.join == .bevel)
        // SVG's defaults are butt caps and miter joins, not our rounded path defaults.
        #expect(paths[1].strokes.first?.cap == .butt && paths[1].strokes.first?.join == .miter)

        var doc = DesignDocument()
        for n in paths { doc.insert(n, parent: nil, pageIndex: 0) }
        let out = SVGExporter.svg(ids: paths.map(\.id), document: doc)
        #expect(out.contains(#"stroke-linecap="square""#) && out.contains(#"stroke-linejoin="bevel""#))
        // Default caps and joins are left implicit.
        #expect(!out.contains(#"stroke-linecap="butt""#) && !out.contains(#"stroke-linejoin="miter""#))
    }
}

/// Multi-point selection, marquee, snapping and the point inspector, driven through the
/// real canvas with synthetic mouse events.
@MainActor
struct VectorEditingInteractionTests {
    final class Harness {
        let window: NSWindow
        let editor: Editor
        let canvas: CanvasView
        let id: UUID
        let undo = UndoManager()

        init(points: [CGPoint], closed: Bool = false, extra: [Node] = []) {
            _ = NSApplication.shared
            window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 720, height: 500),
                              styleMask: .borderless, backing: .buffered, defer: false)
            var doc = DesignDocument()
            var path = Node(kind: .path, name: "Shape", rect: .zero)
            path.path = VectorPath(points: points.map { PathPoint($0) }, closed: closed)
            path.strokes = [Stroke(color: .black, width: 2, align: .center)]
            Editor.normalizePath(&path)
            doc.insert(path, parent: nil, pageIndex: 0)
            for n in extra { doc.insert(n, parent: nil, pageIndex: 0) }
            editor = Editor(document: doc)
            editor.undoManager = undo
            canvas = CanvasView(editor: editor)
            window.contentView = canvas
            editor.camera = Camera(origin: .zero, zoom: 1)
            id = path.id
            editor.selection = [id]
            editor.editingPathID = id
        }

        deinit { MainActor.assumeIsolated { window.contentView = nil } }

        func event(_ type: NSEvent.EventType, _ p: CGPoint, clicks: Int = 1, flags: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: canvas.convert(editor.camera.toScreen(p), to: nil), modifierFlags: flags,
                               timestamp: 0, windowNumber: window.windowNumber, context: nil,
                               eventNumber: 0, clickCount: clicks, pressure: 1)!
        }
        func click(_ p: CGPoint, flags: NSEvent.ModifierFlags = []) {
            canvas.mouseDown(with: event(.leftMouseDown, p, flags: flags))
            canvas.mouseUp(with: event(.leftMouseUp, p, flags: flags))
        }
        func drag(_ from: CGPoint, _ to: CGPoint, flags: NSEvent.ModifierFlags = []) {
            canvas.mouseDown(with: event(.leftMouseDown, from, flags: flags))
            for k in 1...4 { canvas.mouseDragged(with: event(.leftMouseDragged, from + (to - from) * (CGFloat(k) / 4), flags: flags)) }
            canvas.mouseUp(with: event(.leftMouseUp, to, flags: flags))
        }
        var node: Node { editor.document.nodes[id]! }
        var pagePoints: [CGPoint] { node.path!.points.map { $0.p.applying(node.transform) } }
    }

    static func near(_ a: CGPoint, _ b: CGPoint) -> Bool { a.distance(to: b) < 0.01 }

    @Test func shiftClickSelectsSeveralAndDragMovesThemTogether() {
        let h = Harness(points: [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 100), CGPoint(x: 300, y: 300)])
        h.click(CGPoint(x: 100, y: 100))
        h.click(CGPoint(x: 300, y: 100), flags: .shift)
        #expect(h.editor.selectedPathPoints == [0, 1])

        h.drag(CGPoint(x: 300, y: 100), CGPoint(x: 310, y: 130))
        #expect(Self.near(h.pagePoints[0], CGPoint(x: 110, y: 130)))
        #expect(Self.near(h.pagePoints[1], CGPoint(x: 310, y: 130)))
        #expect(Self.near(h.pagePoints[2], CGPoint(x: 300, y: 300)))
        #expect(h.editor.selectedPathPoints == [0, 1], "dragging keeps the selection")

        // A plain click on one of them narrows the selection to it.
        h.click(CGPoint(x: 110, y: 130))
        #expect(h.editor.selectedPathPoints == [0])

        // Shift-click toggles it back off.
        h.click(CGPoint(x: 110, y: 130), flags: .shift)
        #expect(h.editor.selectedPathPoints.isEmpty)
    }

    @Test func marqueeSelectsAnchorsAndDeleteRemovesThem() {
        let h = Harness(points: [CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 100), CGPoint(x: 300, y: 100),
                                 CGPoint(x: 300, y: 300)])
        h.drag(CGPoint(x: 150, y: 50), CGPoint(x: 350, y: 150))
        #expect(h.editor.selectedPathPoints == [1, 2])
        #expect(h.editor.editingPathID == h.id, "a marquee drag stays in edit mode")

        // Shift-marquee adds to the selection.
        h.drag(CGPoint(x: 250, y: 250), CGPoint(x: 350, y: 350), flags: .shift)
        #expect(h.editor.selectedPathPoints == [1, 2, 3])

        // Arrow keys nudge every selected anchor.
        h.editor.movePathPoints(by: CGPoint(x: 0, y: 10))
        #expect(Self.near(h.pagePoints[1], CGPoint(x: 200, y: 110)) && Self.near(h.pagePoints[0], CGPoint(x: 100, y: 100)))

        h.editor.selectedPathPoints = [1, 2]
        let deleted = h.editor.deleteSelectedPathPoints()
        #expect(deleted)
        #expect(h.pagePoints.count == 2)
        #expect(h.editor.selectedPathPoints.isEmpty)

        // Undo restores both in one step.
        h.undo.undo()
        #expect(h.pagePoints.count == 4)
    }

    @Test func anchorsSnapToOtherAnchorsAndLayers() {
        var box = Node(kind: .rectangle, name: "Box", rect: CGRect(x: 400, y: 380, width: 100, height: 60))
        box.fills = []
        let h = Harness(points: [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 100), CGPoint(x: 300, y: 300)], extra: [box])

        // Dropped 3px off the first anchor's x: snaps onto it.
        h.drag(CGPoint(x: 300, y: 300), CGPoint(x: 103, y: 250))
        #expect(Self.near(h.pagePoints[2], CGPoint(x: 100, y: 250)))

        // ...and onto another layer's edge.
        h.drag(CGPoint(x: 100, y: 250), CGPoint(x: 200, y: 383))
        #expect(Self.near(h.pagePoints[2], CGPoint(x: 200, y: 380)))

        // Control turns snapping off.
        h.drag(CGPoint(x: 200, y: 380), CGPoint(x: 103, y: 250), flags: .control)
        #expect(Self.near(h.pagePoints[2], CGPoint(x: 103, y: 250)))
    }

    @Test func pointInspectorMovesAndMirrors() {
        let h = Harness(points: [CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 200), CGPoint(x: 300, y: 100)])
        h.editor.selectedPathPoints = [1]
        #expect(h.editor.selectedPathPointBounds?.origin == CGPoint(x: 200, y: 200))
        #expect(h.editor.selectedPathPointMirror == PathMirror.none)

        h.editor.setPathPointPosition(x: 220, y: nil)
        #expect(Self.near(h.pagePoints[1], CGPoint(x: 220, y: 200)))

        h.editor.setPathPointMirror(.angleAndLength)
        let p = h.node.path!.points[1]
        #expect(p.inC != nil && p.outC != nil)
        #expect(h.editor.selectedPathPointMirror == .angleAndLength)
        #expect(Self.near(h.pagePoints[1], CGPoint(x: 220, y: 200)), "the anchor stays put")
    }

    @Test func clickingEmptyCanvasStillLeavesEditMode() {
        let h = Harness(points: [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 100)])
        h.editor.selectedPathPoints = [0]
        h.click(CGPoint(x: 600, y: 450))
        #expect(h.editor.editingPathID == nil)
    }
}
