import AppKit
import Foundation
import Testing
@testable import DesignerRendering

/// Boolean layers, CGPath → VectorPath conversion, Flatten and Outline Stroke.
@MainActor
struct BooleanTests {
    // MARK: Fixtures

    /// Two overlapping squares: A (0,0)–(100,100) below, B (50,50)–(150,150) above.
    static func twoSquares() -> (doc: DesignDocument, a: UUID, b: UUID) {
        var doc = DesignDocument()
        var a = Node(kind: .rectangle, name: "A", rect: CGRect(x: 0, y: 0, width: 100, height: 100))
        a.fills = [Paint(RGBA(1, 0, 0, 1))]
        var b = Node(kind: .rectangle, name: "B", rect: CGRect(x: 50, y: 50, width: 100, height: 100))
        b.fills = [Paint(RGBA(0, 0, 1, 1))]
        doc.insert(a, parent: nil, pageIndex: 0)
        doc.insert(b, parent: nil, pageIndex: 0)
        return (doc, a.id, b.id)
    }

    static func editor(_ doc: DesignDocument) -> (Editor, UndoManager) {
        _ = NSApplication.shared
        let editor = Editor(document: doc)
        let undo = UndoManager()
        editor.undoManager = undo
        return (editor, undo)
    }

    /// UndoManager groups everything in one run-loop turn; end the turn so each command is its own step.
    static func endUndoGroup() { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }

    static func path(_ op: BooleanOp, _ doc: DesignDocument, _ ids: [UUID]) -> CGPath {
        BooleanGeometry.combine(op, ids.compactMap { BooleanGeometry.operandPath($0, in: doc) })
    }

    // Probe points: only A, only B, in both, in neither.
    static let onlyA = CGPoint(x: 20, y: 20)
    static let onlyB = CGPoint(x: 130, y: 130)
    static let both = CGPoint(x: 75, y: 75)
    static let neither = CGPoint(x: 140, y: 10)

    // MARK: Operation geometry

    @Test func unionCoversEverything() {
        let f = Self.twoSquares()
        let p = Self.path(.union, f.doc, [f.a, f.b])
        #expect(p.contains(Self.onlyA) && p.contains(Self.onlyB) && p.contains(Self.both))
        #expect(!p.contains(Self.neither))
    }

    @Test func subtractRemovesTopFromBottom() {
        let f = Self.twoSquares()
        let p = Self.path(.subtract, f.doc, [f.a, f.b])
        #expect(p.contains(Self.onlyA))
        #expect(!p.contains(Self.both) && !p.contains(Self.onlyB) && !p.contains(Self.neither))
    }

    @Test func intersectKeepsOverlap() {
        let f = Self.twoSquares()
        let p = Self.path(.intersect, f.doc, [f.a, f.b])
        #expect(p.contains(Self.both))
        #expect(!p.contains(Self.onlyA) && !p.contains(Self.onlyB))
        let b = p.boundingBoxOfPath
        #expect(abs(b.minX - 50) < 0.01 && abs(b.maxX - 100) < 0.01)
    }

    @Test func excludeDropsOverlap() {
        let f = Self.twoSquares()
        let p = Self.path(.exclude, f.doc, [f.a, f.b])
        #expect(p.contains(Self.onlyA) && p.contains(Self.onlyB))
        #expect(!p.contains(Self.both) && !p.contains(Self.neither))
    }

    @Test func disjointIntersectIsEmpty() {
        var f = Self.twoSquares()
        f.doc.nodes[f.b]?.x = 500
        #expect(Self.path(.intersect, f.doc, [f.a, f.b]).isEmpty)
    }

    @Test func rotatedOperandUsesItsTransform() {
        var f = Self.twoSquares()
        f.doc.nodes[f.b]?.rotation = 45
        let p = Self.path(.union, f.doc, [f.a, f.b])
        // B's centre is (100, 100); rotated 45° its corner reaches ~41 units beyond.
        #expect(p.boundingBoxOfPath.maxX > 160)
    }

    // MARK: CGPath → VectorPath

    @Test func roundTripPreservesShape() {
        let source = CGMutablePath()
        source.addRoundedRect(in: CGRect(x: 0, y: 0, width: 80, height: 60), cornerWidth: 12, cornerHeight: 12)
        source.addEllipse(in: CGRect(x: 100, y: 10, width: 40, height: 40))
        let v = VectorPath(cgPath: source)
        #expect((v.contourStarts?.count ?? 0) == 1)
        let back = ShapeGeometry.path(for: {
            var n = Node(kind: .path, name: "", rect: .zero)
            n.path = v
            return n
        }())
        let a = source.boundingBoxOfPath, b = back.boundingBoxOfPath
        #expect(abs(a.minX - b.minX) < 0.1 && abs(a.maxX - b.maxX) < 0.1)
        #expect(abs(a.minY - b.minY) < 0.1 && abs(a.maxY - b.maxY) < 0.1)
        for p in [CGPoint(x: 40, y: 30), CGPoint(x: 120, y: 30), CGPoint(x: 1, y: 1), CGPoint(x: 90, y: 30), CGPoint(x: 120, y: 5)] {
            #expect(source.contains(p) == back.contains(p), "\(p)")
        }
    }

    @Test func explicitClosingLineDoesNotAddAnAnchor() {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 0, y: 0))
        p.addLine(to: CGPoint(x: 10, y: 0))
        p.addLine(to: CGPoint(x: 10, y: 10))
        p.addLine(to: CGPoint(x: 0, y: 0))
        p.closeSubpath()
        let v = VectorPath(cgPath: p)
        #expect(v.points.count == 3 && v.closed)
    }

    @Test func quadraticCurvesBecomeCubics() {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 0, y: 0))
        p.addQuadCurve(to: CGPoint(x: 30, y: 0), control: CGPoint(x: 15, y: 30))
        let v = VectorPath(cgPath: p)
        #expect(v.points.count == 2 && !v.closed)
        let o = v.points[0].outC, i = v.points[1].inC
        #expect(o != nil && i != nil)
        #expect(abs(o!.x - 10) < 1e-6 && abs(o!.y - 20) < 1e-6)
        #expect(abs(i!.x - 20) < 1e-6 && abs(i!.y - 20) < 1e-6)
    }

    @Test func lonePointsAreDropped() {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 5, y: 5))
        #expect(VectorPath(cgPath: p).points.isEmpty)
    }

    // MARK: Boolean layers

    @Test func createBooleanWrapsSelection() throws {
        let f = Self.twoSquares()
        let (editor, _) = Self.editor(f.doc)
        editor.selection = [f.a, f.b]
        #expect(editor.canCreateBoolean)
        editor.createBoolean(.subtract)
        let id = try #require(editor.selection.first)
        let group = try #require(editor.document.nodes[id])
        #expect(group.isBoolean && group.booleanOp == .subtract)
        #expect(Set(group.childIDs) == [f.a, f.b])
        // Takes the look of the bottom-most layer; bounds are the result's, not the union's.
        #expect(group.fills.first?.color == RGBA(1, 0, 0, 1))
        #expect(abs(group.rect.maxX - 100) < 0.5 && abs(group.rect.maxY - 100) < 0.5)
    }

    @Test func switchingOperationUpdatesBoundsAndName() throws {
        let f = Self.twoSquares()
        let (editor, _) = Self.editor(f.doc)
        editor.selection = [f.a, f.b]
        editor.createBoolean(.subtract)
        let id = try #require(editor.selection.first)
        editor.applyBoolean(.union)
        let group = try #require(editor.document.nodes[id])
        #expect(group.booleanOp == .union && group.name == BooleanOp.union.title)
        #expect(abs(group.rect.maxX - 150) < 0.5)
    }

    @Test func undoCreateBooleanRestoresLayers() throws {
        let f = Self.twoSquares()
        let (editor, undo) = Self.editor(f.doc)
        editor.selection = [f.a, f.b]
        editor.createBoolean(.union)
        let id = try #require(editor.selection.first)
        undo.undo()
        #expect(editor.document.nodes[id] == nil)
        #expect(editor.document.nodes[f.a]?.parentID == nil && editor.document.nodes[f.b]?.parentID == nil)
        #expect(editor.document.pages[0].rootIDs == [f.a, f.b])
        undo.redo()
        #expect(editor.document.nodes[id]?.isBoolean == true)
    }

    @Test func undoUngroupRestoresBoolean() throws {
        let f = Self.twoSquares()
        let (editor, undo) = Self.editor(f.doc)
        editor.selection = [f.a, f.b]
        editor.createBoolean(.exclude)
        let id = try #require(editor.selection.first)
        Self.endUndoGroup()
        editor.ungroupSelection()
        #expect(editor.document.nodes[id] == nil)
        #expect(editor.document.pages[0].rootIDs == [f.a, f.b])
        undo.undo()
        let group = try #require(editor.document.nodes[id])
        #expect(group.booleanOp == .exclude && Set(group.childIDs) == [f.a, f.b])
        #expect(editor.document.pages[0].rootIDs == [id])
    }

    @Test func textAndFramesAreNotOperands() {
        var f = Self.twoSquares()
        let text = Node(kind: .text, name: "T", rect: CGRect(x: 0, y: 0, width: 40, height: 20))
        f.doc.insert(text, parent: nil, pageIndex: 0)
        let (editor, _) = Self.editor(f.doc)
        editor.selection = [f.a, text.id]
        #expect(!editor.canCreateBoolean)
        editor.selection = [f.a]
        #expect(!editor.canCreateBoolean)
    }

    // MARK: Flatten

    @Test func flattenBooleanPreservesOutline() throws {
        let f = Self.twoSquares()
        let (editor, undo) = Self.editor(f.doc)
        editor.selection = [f.a, f.b]
        editor.createBoolean(.exclude)
        let id = try #require(editor.selection.first)
        let group = try #require(editor.document.nodes[id])
        let before = BooleanGeometry.resultPath(of: group, in: editor.document)
        Self.endUndoGroup()

        editor.flattenSelection()
        let flat = try #require(editor.selection.first.flatMap { editor.document.nodes[$0] })
        #expect(flat.kind == .path && flat.childIDs.isEmpty)
        #expect(editor.document.nodes[id] == nil && editor.document.nodes[f.a] == nil && editor.document.nodes[f.b] == nil)
        #expect(flat.fills.first?.color == RGBA(1, 0, 0, 1))
        let after = VectorPath.page(flat)
        for p in [Self.onlyA, Self.onlyB, Self.both, Self.neither] {
            #expect(before.contains(p) == after.contains(p), "\(p)")
        }

        undo.undo()
        #expect(editor.document.nodes[id]?.isBoolean == true)
        #expect(editor.document.nodes[flat.id] == nil)
    }

    @Test func flattenMultipleLayersUnitesThem() throws {
        let f = Self.twoSquares()
        let (editor, _) = Self.editor(f.doc)
        editor.selection = [f.a, f.b]
        editor.flattenSelection()
        let flat = try #require(editor.selection.first.flatMap { editor.document.nodes[$0] })
        let page = VectorPath.page(flat)
        #expect(page.contains(Self.onlyA) && page.contains(Self.onlyB) && page.contains(Self.both))
        #expect(!page.contains(Self.neither))
        #expect(editor.document.pages[0].rootIDs == [flat.id])
    }

    @Test func flattenRoundedRectangleBakesCorners() throws {
        var doc = DesignDocument()
        var r = Node(kind: .rectangle, name: "R", rect: CGRect(x: 10, y: 10, width: 100, height: 60))
        r.cornerRadius = 20
        r.fills = [Paint(RGBA(0, 1, 0, 1))]
        doc.insert(r, parent: nil, pageIndex: 0)
        let (editor, _) = Self.editor(doc)
        let before = ShapeGeometry.path(for: r).copy(using: [r.transform])!
        editor.selection = [r.id]
        editor.flattenSelection()
        let flat = try #require(editor.document.nodes[r.id])
        #expect(flat.kind == .path && flat.cornerRadius == 0)
        let after = VectorPath.page(flat)
        // The rounded-off corner is outside; the middle of the edge is inside.
        #expect(!after.contains(CGPoint(x: 11, y: 11)) && after.contains(CGPoint(x: 60, y: 11)))
        let a = before.boundingBoxOfPath, b = after.boundingBoxOfPath
        #expect(abs(a.width - b.width) < 0.2 && abs(a.height - b.height) < 0.2)
    }

    // MARK: Outline stroke

    static func strokeNode(width: Double, align: StrokeAlign) -> Node {
        var n = Node(kind: .rectangle, name: "S", rect: CGRect(x: 100, y: 100, width: 100, height: 100))
        n.strokes = [Stroke(color: RGBA(0, 0, 1, 1), width: width, align: align)]
        return n
    }

    @Test func outlineWidthAndAlignment() {
        let probe = { (align: StrokeAlign) -> CGPath in
            let n = Self.strokeNode(width: 10, align: align)
            return BooleanGeometry.strokeOutline(of: n, path: ShapeGeometry.path(for: n), stroke: n.strokes[0])
        }
        // Local coordinates: the shape is (0,0)–(100,100); the edge is x = 0.
        let center = probe(.center), inside = probe(.inside), outside = probe(.outside)
        #expect(center.contains(CGPoint(x: -4, y: 50)) && center.contains(CGPoint(x: 4, y: 50)))
        #expect(!center.contains(CGPoint(x: 6, y: 50)) && !center.contains(CGPoint(x: -6, y: 50)))
        #expect(inside.contains(CGPoint(x: 8, y: 50)) && !inside.contains(CGPoint(x: -2, y: 50)))
        #expect(!inside.contains(CGPoint(x: 12, y: 50)))
        #expect(outside.contains(CGPoint(x: -8, y: 50)) && !outside.contains(CGPoint(x: 2, y: 50)))
        #expect(!outside.contains(CGPoint(x: -12, y: 50)))
        // Total extent: centre ±w/2, inside 0…w inward, outside w outward.
        #expect(abs(center.boundingBoxOfPath.width - 110) < 0.1)
        #expect(abs(inside.boundingBoxOfPath.width - 100) < 0.1)
        #expect(abs(outside.boundingBoxOfPath.width - 120) < 0.1)
    }

    @Test func outlineStrokeReplacesStrokeOnlyLayer() throws {
        var doc = DesignDocument()
        var n = Self.strokeNode(width: 6, align: .center)
        n.fills = []
        doc.insert(n, parent: nil, pageIndex: 0)
        let (editor, undo) = Self.editor(doc)
        editor.selection = [n.id]
        #expect(editor.canOutlineStroke)
        editor.outlineStroke()
        let out = try #require(editor.selection.first.flatMap { editor.document.nodes[$0] })
        #expect(out.kind == .path && out.strokes.isEmpty)
        #expect(out.fills.first?.color == RGBA(0, 0, 1, 1))
        #expect(editor.document.nodes[n.id] == nil)
        // Page space: the ring covers the edge, not the middle.
        let page = VectorPath.page(out)
        #expect(page.contains(CGPoint(x: 101, y: 150)) && page.contains(CGPoint(x: 98, y: 150)))
        #expect(!page.contains(CGPoint(x: 150, y: 150)))
        #expect(abs(page.boundingBoxOfPath.width - 106) < 0.2)

        undo.undo()
        #expect(editor.document.nodes[n.id]?.strokes.count == 1)
        #expect(editor.document.nodes[out.id] == nil)
    }

    @Test func outlineStrokeKeepsFilledLayer() throws {
        var doc = DesignDocument()
        var n = Self.strokeNode(width: 6, align: .outside)
        n.fills = [Paint(RGBA(1, 1, 0, 1))]
        doc.insert(n, parent: nil, pageIndex: 0)
        let (editor, _) = Self.editor(doc)
        editor.selection = [n.id]
        editor.outlineStroke()
        let kept = try #require(editor.document.nodes[n.id])
        #expect(kept.strokes.isEmpty && kept.kind == .rectangle)
        let ring = try #require(editor.selection.first.flatMap { editor.document.nodes[$0] })
        #expect(ring.kind == .path)
        // The ring sits above the fill.
        let order = editor.document.pages[0].rootIDs
        let ringIndex = try #require(order.firstIndex(of: ring.id))
        let fillIndex = try #require(order.firstIndex(of: n.id))
        #expect(ringIndex > fillIndex)
    }

    // MARK: Documents

    @Test func oldDocumentsDecodeWithoutBooleans() throws {
        let f = Self.twoSquares()
        let data = try JSONEncoder().encode(f.doc)
        var json = try JSONSerialization.jsonObject(with: data)
        func strip(_ any: Any) -> Any {
            if let d = any as? [String: Any] { return d.filter { $0.key != "booleanOp" }.mapValues(strip) }
            if let a = any as? [Any] { return a.map(strip) }
            return any
        }
        json = strip(json)
        let old = try JSONSerialization.data(withJSONObject: json)
        let doc = try JSONDecoder().decode(DesignDocument.self, from: old)
        #expect(doc.nodes[f.a]?.booleanOp == nil && doc.nodes[f.b]?.booleanOp == nil)
        #expect(doc.nodes[f.a]?.isBoolean == false)
        #expect(doc.pages == f.doc.pages)
    }

    @Test func booleanSurvivesSaveAndReopen() throws {
        let f = Self.twoSquares()
        let (editor, _) = Self.editor(f.doc)
        editor.selection = [f.a, f.b]
        editor.createBoolean(.intersect)
        let doc = editor.document
        let reopened = try JSONDecoder().decode(DesignDocument.self, from: JSONEncoder().encode(doc))
        #expect(reopened.nodes == doc.nodes)
        let id = try #require(editor.selection.first)
        #expect(reopened.nodes[id]?.booleanOp == .intersect)
    }
}

private extension VectorPath {
    /// A vector layer's outline in page space.
    static func page(_ n: Node) -> CGPath {
        var t = n.transform
        return ShapeGeometry.path(for: n).copy(using: &t) ?? ShapeGeometry.path(for: n)
    }
}

private extension CGPath {
    func copy(using transforms: [CGAffineTransform]) -> CGPath? {
        var t = transforms.reduce(CGAffineTransform.identity) { $0.concatenating($1) }
        return copy(using: &t)
    }
}
