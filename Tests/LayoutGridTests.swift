import Foundation
import Testing
@testable import DesignerRendering

/// Layout grids: column / row geometry for every type, snapping targets, scaling and files.
struct LayoutGridTests {
    private func columns(_ alignment: LayoutGridAlignment, count: Int? = 4, size: Double = 50, gutter: Double = 10, offset: Double = 0) -> LayoutGrid {
        var g = LayoutGrid(kind: .columns)
        g.alignment = alignment; g.count = count; g.sectionSize = size; g.gutter = gutter; g.offset = offset
        return g
    }

    @Test func stretchDividesTheSpaceBetweenMargins() {
        // 400 wide, 20 margins, 3 gutters of 10: (360 - 30) / 4 = 82.5.
        let b = columns(.stretch, offset: 20).bands(length: 400)
        #expect(b.count == 4)
        #expect(b.map(\.length) == [82.5, 82.5, 82.5, 82.5])
        #expect(b[0].start == 20 && b[1].start == 112.5 && b[3].end == 380)
    }

    @Test func leftStartsAtTheOffset() {
        let b = columns(.start, offset: 15).bands(length: 400)
        #expect(b.map(\.start) == [15, 75, 135, 195])
        #expect(b.allSatisfy { $0.length == 50 })
    }

    @Test func rightMirrorsLeftFromTheFarEdge() {
        let b = columns(.end, offset: 15).bands(length: 400)
        #expect(b.map(\.start) == [155, 215, 275, 335])
        #expect(b.last?.end == 385)
    }

    @Test func centerIgnoresTheOffset() {
        // 4 × 50 + 3 × 10 = 230 → starts at 85.
        let b = columns(.center, offset: 99).bands(length: 400)
        #expect(b.map(\.start) == [85, 145, 205, 265])
        #expect(b.last?.end == 315)
    }

    @Test func autoCountFitsAsManyAsPossible() {
        // Left: (400 - 0 + 10) / 60 = 6.83 → 6 columns.
        #expect(columns(.start, count: nil).bands(length: 400).count == 6)
        // Offset takes room: (400 - 40 + 10) / 60 → 6; (400 - 100 + 10) / 60 → 5.
        #expect(columns(.start, count: nil, offset: 100).bands(length: 400).count == 5)
        #expect(columns(.center, count: nil).bands(length: 400).count == 6)
        // Stretch auto: width is a minimum, so columns grow to fill: 6 fit, each (400 - 50) / 6.
        let s = columns(.stretch, count: nil).bands(length: 400)
        #expect(s.count == 6)
        #expect(abs(s[0].length - 350.0 / 6) < 1e-9)
        #expect(abs(s.last!.end - 400) < 1e-9)
    }

    @Test func rowsUseTheHeightWithTopAndBottom() {
        var g = LayoutGrid(kind: .rows)
        g.count = 3; g.alignment = .end; g.sectionSize = 20; g.gutter = 5; g.offset = 10
        // 3 rows of 20 + 2 gutters of 5 = 70, ending 10 above the bottom: starts 20, 45, 70.
        #expect(g.bands(length: 100).map(\.start) == [20, 45, 70])
    }

    @Test func degenerateGridsAreEmpty() {
        #expect(LayoutGrid(kind: .grid).bands(length: 400).isEmpty)
        #expect(columns(.stretch, offset: 250).bands(length: 400).isEmpty)
        #expect(columns(.stretch, count: 50, gutter: 20).bands(length: 100).isEmpty)
        #expect(columns(.start, count: nil, size: 500).bands(length: 400).isEmpty)
        #expect(columns(.start, count: 0).bands(length: 400).isEmpty)
        #expect(columns(.start, count: nil, size: 0.01, gutter: 0).bands(length: 1e9).count == LayoutGrid.maxCount)
    }

    @Test func summaries() {
        var g = LayoutGrid(kind: .columns)
        #expect(g.summary == "12 columns (Stretch)")
        g.count = nil; g.alignment = .start
        #expect(g.summary == "Auto columns (Left)")
        var r = LayoutGrid(kind: .rows)
        r.count = 1; r.alignment = .end
        #expect(r.summary == "1 row (Bottom)")
        #expect(LayoutGrid(kind: .grid).summary == "Grid 10")
    }

    // MARK: Snapping

    private func frameWithGrids(_ grids: [LayoutGrid], rect: CGRect = CGRect(x: 100, y: 50, width: 400, height: 300)) -> (DesignDocument, UUID) {
        var doc = DesignDocument()
        var f = Node(kind: .frame, name: "F", rect: rect)
        f.layoutGrids = grids
        doc.insert(f, parent: nil, pageIndex: 0)
        return (doc, f.id)
    }

    @Test func snapLinesAreInPageCoordinates() {
        let (doc, id) = frameWithGrids([columns(.start, count: 2), {
            var r = LayoutGrid(kind: .rows); r.count = 2; r.alignment = .start; r.sectionSize = 30; r.gutter = 10; r.offset = 5
            return r
        }()])
        let lines = doc.nodes[id]!.layoutGridSnapLines
        #expect(lines.xs == [100, 150, 160, 210])
        #expect(lines.ys == [55, 85, 95, 125])
    }

    @Test func hiddenAndRotatedGridsDoNotSnap() {
        var g = columns(.start, count: 1)
        g.isVisible = false
        let (doc, id) = frameWithGrids([g])
        #expect(doc.nodes[id]!.layoutGridSnapLines.xs.isEmpty)
        var rotated = doc.nodes[id]!
        rotated.layoutGrids = [columns(.start, count: 1)]
        rotated.rotation = 10
        #expect(rotated.layoutGridSnapLines.xs.isEmpty)
        // A square grid never adds lines.
        rotated.rotation = 0
        rotated.layoutGrids = [LayoutGrid(kind: .grid)]
        #expect(rotated.layoutGridSnapLines.xs.isEmpty && rotated.layoutGridSnapLines.ys.isEmpty)
    }

    @Test func snapEngineSnapsToColumnEdgesInsideTheFrame() {
        let (doc, fid) = frameWithGrids([columns(.start, count: 2)])
        let editor = Editor(document: doc)
        editor.showLayoutGrids = true
        let engine = SnapEngine(editor: editor, excluding: [])
        #expect(engine.gridTargets.count == 1)
        // A layer whose left edge is 3 off the column at x = 150 snaps onto it.
        let r = engine.snap(CGRect(x: 153, y: 80, width: 20, height: 20), threshold: 6, xs: [0], ys: [0])
        #expect(r.dx == -3 && r.dy == 0)
        #expect(r.guides.contains { $0.vertical && $0.position == 150 })
        // The right edge snaps to a column's far edge (160).
        let r2 = engine.snap(CGRect(x: 138, y: 80, width: 20, height: 20), threshold: 6, xs: [2], ys: [])
        #expect(r2.dx == 2)
        // Outside the threshold nothing happens; away from the frame nothing attracts.
        #expect(engine.snap(CGRect(x: 175, y: 80, width: 10, height: 10), threshold: 6, xs: [0], ys: [0]).dx == 0)
        #expect(engine.snap(CGRect(x: 1000, y: 80, width: 10, height: 10), threshold: 6, xs: [0], ys: [0]).dx == 0)
        // A frame being moved doesn't snap to its own grid.
        #expect(SnapEngine(editor: editor, excluding: [fid]).gridTargets.isEmpty)
        editor.showLayoutGrids = false
        #expect(SnapEngine(editor: editor, excluding: []).gridTargets.isEmpty)
    }

    @Test func snapEngineSnapsToRowEdges() {
        var r = LayoutGrid(kind: .rows); r.count = 2; r.alignment = .start; r.sectionSize = 40; r.gutter = 20; r.offset = 0
        let (doc, _) = frameWithGrids([r])
        let engine = SnapEngine(editor: Editor(document: doc), excluding: [])
        // Rows at y = 50…90 and 110…150: a top edge at 108 snaps to 110.
        let s = engine.snap(CGRect(x: 120, y: 108, width: 20, height: 20), threshold: 6, xs: [], ys: [0])
        #expect(s.dy == 2 && s.guides.contains { !$0.vertical && $0.position == 110 })
    }

    // MARK: Scale, files, export

    @Test func uniformScaleScalesSizesGuttersAndMargins() {
        var g = columns(.start, count: 3, size: 40, gutter: 8, offset: 12)
        g.size = 10
        let (doc0, id) = frameWithGrids([g])
        var doc = doc0
        Editor.scaleUniform([id], by: 2, about: .zero, in: &doc)
        let s = doc.nodes[id]!.layoutGrids![0]
        #expect(s.sectionSize == 80 && s.gutter == 16 && s.offset == 24 && s.size == 20)
        #expect(s.count == 3 && s.alignment == .start && s.id == g.id)
    }

    @Test func roundTripsThroughJSON() throws {
        var auto = columns(.center, count: nil)
        auto.color = RGBA(0, 0, 1, 0.2)
        var hidden = LayoutGrid(kind: .grid); hidden.isVisible = false; hidden.size = 8
        let (doc, id) = frameWithGrids([auto, hidden, LayoutGrid(kind: .rows)])
        let data = try JSONEncoder().encode(doc)
        let back = try JSONDecoder().decode(DesignDocument.self, from: data)
        #expect(back.nodes[id]?.layoutGrids == doc.nodes[id]?.layoutGrids)
        #expect(back.nodes[id]?.layoutGrids?[0].count == nil)
    }

    @Test func oldDocumentsStillOpen() throws {
        let (doc, id) = frameWithGrids([])
        var plain = doc
        plain.nodes[id]?.layoutGrids = nil
        var json = try #require(String(data: JSONEncoder().encode(plain), encoding: .utf8))
        #expect(!json.contains("layoutGrids"))
        json = json.replacingOccurrences(of: "\"layoutGrids\":[],", with: "")
        let back = try JSONDecoder().decode(DesignDocument.self, from: Data(json.utf8))
        #expect(back.nodes[id]?.layoutGrids == nil)
    }

    @Test func gridsNeverReachExports() {
        let (docWith, id) = frameWithGrids([columns(.stretch), LayoutGrid(kind: .grid)])
        var docWithout = docWith
        docWithout.nodes[id]?.layoutGrids = nil
        let a = SVGExporter.svg(ids: [id], document: docWith)
        let b = SVGExporter.svg(ids: [id], document: docWithout)
        #expect(a == b)
    }

    @Test func editingIsUndoableAndEmptyListsAreDropped() {
        let (doc, id) = frameWithGrids([])
        let undo = UndoManager()
        undo.groupsByEvent = false
        let editor = Editor(document: doc)
        editor.undoManager = undo
        editor.selection = [id]
        undo.beginUndoGrouping()
        editor.addLayoutGrid(.columns)
        undo.endUndoGrouping()
        #expect(editor.document.nodes[id]?.layoutGrids?.count == 1)
        undo.beginUndoGrouping()
        editor.updateLayoutGrids(key: "", name: "Remove Layout Grid") { $0.removeAll() }
        undo.endUndoGrouping()
        #expect(editor.document.nodes[id]?.layoutGrids == nil)
        undo.undo()
        #expect(editor.document.nodes[id]?.layoutGrids?.count == 1)
    }
}
