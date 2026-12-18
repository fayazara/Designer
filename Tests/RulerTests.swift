import AppKit
import Foundation
import Testing
@testable import DesignerRendering

struct RulerScaleTests {
    @Test func majorTicksKeepTheirScreenSpacingAtEveryZoom() {
        for zoom in [0.02, 0.05, 0.1, 0.25, 0.5, 1, 1.5, 2, 4, 8, 16, 64, 128, 256] as [CGFloat] {
            let s = RulerScale.spacing(zoom: zoom)
            #expect(s.major * zoom >= RulerScale.minMajorSpacing - 1e-6, "zoom \(zoom)")
            #expect(s.major * zoom < RulerScale.minMajorSpacing * 2.6, "zoom \(zoom)")
            #expect(s.minor * zoom >= 4, "zoom \(zoom)")
        }
    }

    @Test func spacingUsesOneTwoFiveSteps() {
        #expect(RulerScale.spacing(zoom: 1) == RulerScale.Spacing(major: 100, subdivisions: 10))
        #expect(RulerScale.spacing(zoom: 2) == RulerScale.Spacing(major: 50, subdivisions: 5))
        #expect(RulerScale.spacing(zoom: 4) == RulerScale.Spacing(major: 20, subdivisions: 4))
        #expect(RulerScale.spacing(zoom: 10) == RulerScale.Spacing(major: 10, subdivisions: 10))
        #expect(RulerScale.spacing(zoom: 0.1) == RulerScale.Spacing(major: 1000, subdivisions: 10))
        #expect(RulerScale.spacing(zoom: 256).major == 0.5)
    }

    @Test func ticksFlagMajorsAndCoverNegativeRanges() {
        let s = RulerScale.spacing(zoom: 1)
        let ticks = RulerScale.ticks(from: 0, to: 200, spacing: s)
        #expect(ticks.count == 21)
        #expect(ticks.filter(\.isMajor).map(\.value) == [0, 100, 200])
        let negative = RulerScale.ticks(from: -250, to: -40, spacing: s)
        #expect(negative.first?.value == -250)
        #expect(negative.filter(\.isMajor).map(\.value) == [-200, -100])
        #expect(RulerScale.ticks(from: 10, to: 5, spacing: s).isEmpty)
    }

    @Test func fractionalTicksStayExact() {
        let s = RulerScale.spacing(zoom: 256)
        let ticks = RulerScale.ticks(from: 0, to: 1, spacing: s)
        #expect(ticks.map(\.value) == [0, 0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, 1])
        #expect(RulerScale.label(0.3) == "0.3")
        #expect(RulerScale.label(100) == "100")
    }
}

struct MeasureTests {
    private func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x, y: y, width: w, height: h) }

    @Test func sideBySideMeasuresTheGap() {
        let s = Measure.segments(from: rect(0, 0, 100, 50), to: rect(150, 10, 50, 30))
        #expect(s.count == 1)
        #expect(s[0].distance == 50)
        #expect(!s[0].vertical)
        #expect(s[0].start == CGPoint(x: 100, y: 25))   // Mid of the shared vertical range.
        #expect(s[0].end == CGPoint(x: 150, y: 25))
        #expect(s[0].leaders.isEmpty)
    }

    @Test func aboveAndBelowMeasureVerticalGaps() {
        let below = Measure.segments(from: rect(0, 0, 100, 50), to: rect(20, 80, 40, 40))
        #expect(below.count == 1)
        #expect(below[0].vertical)
        #expect(below[0].distance == 30)
        #expect(below[0].start == CGPoint(x: 40, y: 50))
        let above = Measure.segments(from: rect(0, 100, 100, 50), to: rect(0, 0, 100, 60))
        #expect(above.map(\.distance) == [40])
    }

    @Test func diagonalNeighboursGetBothGapsWithLeaders() {
        let s = Measure.segments(from: rect(0, 0, 50, 50), to: rect(100, 80, 40, 40))
        #expect(s.count == 2)
        let h = s.first { !$0.vertical }!, v = s.first { $0.vertical }!
        #expect(h.distance == 50)
        #expect(v.distance == 30)
        #expect(h.leaders.count == 1 && v.leaders.count == 1)
        // The horizontal line runs at the selection's mid height and is led down to the layer's top edge.
        #expect(h.leaders[0].from == CGPoint(x: 100, y: 25))
        #expect(h.leaders[0].to == CGPoint(x: 100, y: 80))
    }

    @Test func partialOverlapMeasuresTheEdgeOffsets() {
        let s = Measure.segments(from: rect(0, 0, 100, 100), to: rect(60, 40, 100, 100))
        #expect(s.count == 4)
        #expect(s.filter { !$0.vertical }.map(\.distance).sorted() == [60, 60])
        #expect(s.filter(\.vertical).map(\.distance).sorted() == [40, 40])
    }

    @Test func containmentMeasuresInsets() {
        let outer = rect(0, 0, 200, 100), inner = rect(20, 10, 60, 30)
        for (a, b) in [(inner, outer), (outer, inner)] {
            let s = Measure.segments(from: a, to: b)
            #expect(s.count == 4)
            #expect(s.filter { !$0.vertical }.map(\.distance).sorted() == [20, 120])
            #expect(s.filter(\.vertical).map(\.distance).sorted() == [10, 60])
            // Lines sit through the middle of the inner rectangle.
            #expect(s.filter { !$0.vertical }.allSatisfy { $0.start.y == 25 })
            #expect(s.filter(\.vertical).allSatisfy { $0.start.x == 50 })
        }
    }

    @Test func degenerateCasesProduceNothing() {
        #expect(Measure.segments(from: rect(0, 0, 10, 10), to: rect(0, 0, 10, 10)).isEmpty)
        #expect(Measure.segments(from: rect(0, 0, 10, 10), to: .null).isEmpty)
        // Touching edges have no gap to show.
        #expect(Measure.segments(from: rect(0, 0, 10, 10), to: rect(10, 0, 10, 10)).isEmpty)
    }
}

@MainActor
@Suite(.serialized)
struct GuideTests {
    /// A document with one 100×100 rectangle at the page origin.
    private func makeEditor() -> (Editor, UndoManager, UUID) {
        var doc = DesignDocument()
        let node = Node(kind: .rectangle, name: "Box", rect: CGRect(x: 0, y: 0, width: 100, height: 100))
        doc.insert(node, parent: nil, pageIndex: 0)
        let editor = Editor(document: doc)
        let undo = UndoManager()
        undo.groupsByEvent = false
        editor.undoManager = undo
        return (editor, undo, node.id)
    }

    private func step(_ undo: UndoManager, _ body: () -> Void) {
        undo.beginUndoGrouping()
        body()
        undo.endUndoGrouping()
    }

    @Test func guidesSnapMovingAndResizingEdges() {
        let (editor, _, _) = makeEditor()
        editor.showRulers = true
        defer { editor.showRulers = false }
        editor.addGuide(vertical: true, position: 300)
        editor.addGuide(vertical: false, position: 200)
        let engine = SnapEngine(editor: editor, excluding: [])
        // Left edge 3 away from the vertical guide, bottom 2 away from the horizontal one.
        let r = engine.snap(CGRect(x: 297, y: 98, width: 50, height: 100), threshold: 6)
        #expect(r.dx == 3)
        #expect(r.dy == 2)
        // Centres and far edges snap too.
        let far = engine.snap(CGRect(x: 250, y: 0, width: 48, height: 10), threshold: 6, xs: [2], ys: [])
        #expect(far.dx == 2)
        // Out of range, and axes the caller excludes, stay put.
        #expect(engine.snap(CGRect(x: 400, y: 400, width: 10, height: 10), threshold: 6).dx == 0)
        #expect(engine.snap(CGRect(x: 297, y: 0, width: 10, height: 10), threshold: 6, xs: [], ys: [0]).dx == 0)
        // Point snapping (resize handles, creation) uses guides as well.
        let p = engine.snapPoint(CGPoint(x: 302, y: 500), threshold: 6)
        #expect(p.0 == CGPoint(x: 300, y: 500))
    }

    @Test func hiddenRulersMeanNoGuideSnapping() {
        let (editor, _, _) = makeEditor()
        editor.showRulers = false
        editor.addGuide(vertical: true, position: 300)
        let engine = SnapEngine(editor: editor, excluding: [])
        #expect(engine.snap(CGRect(x: 297, y: 0, width: 10, height: 10), threshold: 6).dx == 0)
    }

    @Test func guideEditsAreUndoable() throws {
        let (editor, undo, _) = makeEditor()
        var id = UUID()
        step(undo) { id = editor.addGuide(vertical: true, position: 40) }
        #expect(editor.pageGuides.map(\.position) == [40])
        step(undo) { editor.moveGuide(id, to: 90) }
        #expect(editor.pageGuides.map(\.position) == [90])
        step(undo) { editor.removeGuide(id) }
        #expect(editor.pageGuides.isEmpty)
        #expect(editor.currentPage.guides == nil)

        undo.undo()   // delete
        #expect(editor.pageGuides.map(\.position) == [90])
        undo.undo()   // move
        #expect(editor.pageGuides.map(\.position) == [40])
        undo.undo()   // add
        #expect(editor.pageGuides.isEmpty)
        undo.redo()
        #expect(editor.pageGuides.map(\.position) == [40])
        #expect(editor.pageGuides.first?.id == id)
    }

    @Test func guidesPersistAndOldPagesStillDecode() throws {
        var doc = DesignDocument()
        doc.pages[0].guides = [Guide(vertical: true, position: 12.5), Guide(vertical: false, position: -30)]
        let data = try JSONEncoder().encode(doc)
        let back = try JSONDecoder().decode(DesignDocument.self, from: data)
        #expect(back.pages[0].guides == doc.pages[0].guides)

        // A page saved before guides existed has no such key.
        let plain = try JSONEncoder().encode(DesignDocument())
        #expect(!String(decoding: plain, as: UTF8.self).contains("guides"))
        let old = Data(#"{"id":"11111111-1111-1111-1111-111111111111","name":"Old","rootIDs":[],"background":{"r":1,"g":1,"b":1,"a":1}}"#.utf8)
        if let page = try? JSONDecoder().decode(Page.self, from: old) {
            #expect(page.guides == nil)
        }
        let decoded = try JSONDecoder().decode(DesignDocument.self, from: plain)
        #expect(decoded.pages[0].guides == nil)
    }

    @Test func rulerVisibilityIsRemembered() {
        let editor = Editor()
        let before = UserDefaults.standard.bool(forKey: "canvas.showRulers")
        defer { UserDefaults.standard.set(before, forKey: "canvas.showRulers") }
        editor.showRulers = true
        #expect(UserDefaults.standard.bool(forKey: "canvas.showRulers"))
        #expect(Editor().showRulers)
        editor.showRulers = false
        #expect(!Editor().showRulers)
    }

    // MARK: Canvas interaction

    private func canvasHarness() -> (NSWindow, Editor, CanvasView, UndoManager) {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 720, height: 500),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let (editor, undo, _) = makeEditor()
        let canvas = CanvasView(editor: editor)
        window.contentView = canvas
        editor.camera = Camera(origin: .zero, zoom: 1)
        editor.showRulers = true
        return (window, editor, canvas, undo)
    }

    private func mouse(_ type: NSEvent.EventType, _ screen: CGPoint, canvas: CanvasView, window: NSWindow) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: canvas.convert(screen, to: nil), modifierFlags: [], timestamp: 0,
                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    private func drag(_ points: [CGPoint], canvas: CanvasView, window: NSWindow, undo: UndoManager) {
        undo.beginUndoGrouping()
        canvas.mouseDown(with: mouse(.leftMouseDown, points[0], canvas: canvas, window: window))
        for p in points.dropFirst() { canvas.mouseDragged(with: mouse(.leftMouseDragged, p, canvas: canvas, window: window)) }
        canvas.mouseUp(with: mouse(.leftMouseUp, points.last!, canvas: canvas, window: window))
        undo.endUndoGrouping()
    }

    @Test func draggingFromRulersCreatesMovesAndDeletesGuides() throws {
        let (window, editor, canvas, undo) = canvasHarness()
        defer { window.contentView = nil; editor.showRulers = false }

        // Left ruler → vertical guide.
        drag([CGPoint(x: 10, y: 200), CGPoint(x: 80, y: 200), CGPoint(x: 250.4, y: 210)], canvas: canvas, window: window, undo: undo)
        let guide = try #require(editor.pageGuides.first)
        #expect(guide.vertical && guide.position == 250)
        // Top ruler → horizontal guide.
        drag([CGPoint(x: 300, y: 8), CGPoint(x: 300, y: 120)], canvas: canvas, window: window, undo: undo)
        #expect(editor.pageGuides.count == 2)
        #expect(editor.pageGuides.last?.vertical == false && editor.pageGuides.last?.position == 120)

        // Releasing a new guide on the ruler doesn't create it.
        drag([CGPoint(x: 10, y: 300), CGPoint(x: 100, y: 300), CGPoint(x: 12, y: 300)], canvas: canvas, window: window, undo: undo)
        #expect(editor.pageGuides.count == 2)

        // Grab the vertical guide and move it.
        drag([CGPoint(x: 251, y: 300), CGPoint(x: 400, y: 300)], canvas: canvas, window: window, undo: undo)
        #expect(editor.pageGuides.first?.id == guide.id)
        #expect(editor.pageGuides.first?.position == 399)   // Moved by the drag distance from the grab point.
        undo.undo()
        #expect(editor.pageGuides.first?.position == 250)

        // Dragging a guide back onto the ruler deletes it; undo brings it back.
        drag([CGPoint(x: 251, y: 300), CGPoint(x: 100, y: 300), CGPoint(x: 5, y: 300)], canvas: canvas, window: window, undo: undo)
        #expect(!editor.pageGuides.contains { $0.id == guide.id })
        undo.undo()
        #expect(editor.pageGuides.contains { $0.id == guide.id })
        #expect(editor.selection.isEmpty)
    }

    @Test func rulerStripsOnlyCoverTheirEdges() {
        let (window, editor, canvas, _) = canvasHarness()
        defer { window.contentView = nil; editor.showRulers = false }
        #expect(canvas.rulerStrip(at: CGPoint(x: 100, y: 5)) == .top)
        #expect(canvas.rulerStrip(at: CGPoint(x: 5, y: 100)) == .left)
        #expect(canvas.rulerStrip(at: CGPoint(x: 5, y: 5)) == .corner)
        #expect(canvas.rulerStrip(at: CGPoint(x: 100, y: 100)) == nil)
        editor.showRulers = false
        #expect(canvas.rulerStrip(at: CGPoint(x: 100, y: 5)) == nil)
    }

    @Test func optionHoverPicksALayerToMeasure() throws {
        let (window, editor, canvas, _) = canvasHarness()
        defer { window.contentView = nil; editor.showRulers = false }
        var other = Node(kind: .rectangle, name: "Other", rect: CGRect(x: 200, y: 20, width: 80, height: 60))
        other.id = UUID()
        editor.perform("Add") { $0.insert(other, parent: nil, pageIndex: 0) }
        editor.selection = [try #require(editor.currentPage.rootIDs.first)]
        #expect(canvas.measureTargetID(at: CGPoint(x: 230, y: 40)) == other.id)
        #expect(canvas.measureTargetID(at: CGPoint(x: 50, y: 50)) == nil)     // The selection itself.
        #expect(canvas.measureTargetID(at: CGPoint(x: 600, y: 400)) == nil)   // Empty page.
    }
}
