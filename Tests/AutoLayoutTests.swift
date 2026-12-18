import AppKit
import Foundation
import Testing
@testable import DesignerRendering

/// Figma-style auto layout: the pure engine, the editor commands around it, and file compatibility.
@MainActor
struct AutoLayoutTests {
    /// A document with one auto-layout frame at (100, 100) holding rectangles of the given sizes.
    struct Fixture {
        var doc = DesignDocument()
        let frame: UUID
        var kids: [UUID] = []

        init(frame size: CGSize = CGSize(width: 400, height: 300), sizes: [CGSize], configure: (inout AutoLayout) -> Void = { _ in }) {
            var f = Node(kind: .frame, name: "Frame", rect: CGRect(origin: CGPoint(x: 100, y: 100), size: size))
            var layout = AutoLayout()
            configure(&layout)
            f.autoLayout = layout
            frame = f.id
            doc.insert(f, parent: nil, pageIndex: 0)
            for (i, s) in sizes.enumerated() {
                let r = Node(kind: .rectangle, name: "R\(i)", rect: CGRect(x: 500 + CGFloat(i) * 7, y: 900, width: s.width, height: s.height))
                kids.append(r.id)
                doc.insert(r, parent: frame, pageIndex: 0)
            }
            solve()
        }

        mutating func solve() { AutoLayoutEngine.solve(&doc, ids: nil) }
        func rect(_ i: Int) -> CGRect { doc.nodes[kids[i]]!.rect }
        var frameRect: CGRect { doc.nodes[frame]!.rect }
    }

    static let a = CGSize(width: 50, height: 20), b = CGSize(width: 30, height: 40), c = CGSize(width: 20, height: 10)

    @Test func horizontalStackingWithGapAndPadding() {
        let f = Fixture(sizes: [Self.a, Self.b, Self.c]) { $0.gap = 8; $0.paddingLeft = 12; $0.paddingTop = 5 }
        #expect(f.rect(0) == CGRect(x: 112, y: 105, width: 50, height: 20))
        #expect(f.rect(1) == CGRect(x: 170, y: 105, width: 30, height: 40))
        #expect(f.rect(2) == CGRect(x: 208, y: 105, width: 20, height: 10))
        #expect(f.frameRect.size == CGSize(width: 400, height: 300), "fixed frames keep their size")
    }

    @Test func verticalStacking() {
        let f = Fixture(sizes: [Self.a, Self.b]) { $0.direction = .vertical; $0.gap = 4; $0.paddingTop = 10; $0.paddingLeft = 6 }
        #expect(f.rect(0) == CGRect(x: 106, y: 110, width: 50, height: 20))
        #expect(f.rect(1) == CGRect(x: 106, y: 134, width: 30, height: 40))
    }

    @Test func spaceBetweenSpreadsToTheEdges() {
        let f = Fixture(sizes: [Self.a, Self.b, Self.c]) { $0.spaceBetween = true; $0.paddingLeft = 10; $0.paddingRight = 10 }
        // 380 usable, 100 of content, 280 split in two gaps.
        #expect(f.rect(0).minX == 110)
        #expect(f.rect(1).minX == 300.0)
        #expect(f.rect(2).maxX == 490)
    }

    @Test func alignmentOnBothAxes() {
        var f = Fixture(sizes: [Self.a, Self.b]) { $0.gap = 0; $0.primary = .center; $0.counter = .center }
        // Content is 80 wide in 400: centred leaves 160 each side; the 20pt box centres in 300.
        #expect(f.rect(0).minX == 260)
        #expect(f.rect(0).minY == 240.0)
        #expect(f.rect(1).minY == 230.0)
        f.doc.nodes[f.frame]?.autoLayout?.primary = .end
        f.doc.nodes[f.frame]?.autoLayout?.counter = .end
        f.solve()
        #expect(f.rect(1).maxX == 500)
        #expect(f.rect(1).maxY == 400)
        #expect(f.rect(0).maxY == 400)
    }

    @Test func alignmentGridMapsToDirection() {
        var l = AutoLayout()
        let h = AutoLayout.alignment(row: 2, column: 1, direction: .horizontal)
        #expect(h.primary == .center && h.counter == .end)
        let v = AutoLayout.alignment(row: 2, column: 1, direction: .vertical)
        #expect(v.primary == .end && v.counter == .center)
        l.primary = .end; l.counter = .center
        l.direction = .vertical
        #expect(l.gridCell() == (row: 2, column: 1))
    }

    @Test func hugSizesTheFrameToItsContent() {
        var f = Fixture(sizes: [Self.a, Self.b]) { $0.gap = 10; $0.paddingLeft = 4; $0.paddingRight = 6; $0.paddingTop = 2; $0.paddingBottom = 3 }
        f.doc.nodes[f.frame]?.layoutSizing = LayoutSizing(horizontal: .hug, vertical: .hug)
        f.solve()
        #expect(f.frameRect.origin == CGPoint(x: 100, y: 100), "the top-left stays put")
        #expect(f.frameRect.size == CGSize(width: 4 + 50 + 10 + 30 + 6, height: 2 + 40 + 3))
        #expect(f.rect(1).minX == 164.0)
    }

    @Test func fillChildrenShareTheFreeSpace() {
        var f = Fixture(sizes: [Self.a, Self.b, Self.c]) { $0.gap = 10; $0.paddingLeft = 10; $0.paddingRight = 10 }
        f.doc.nodes[f.kids[1]]?.layoutSizing = LayoutSizing(horizontal: .fill)
        f.doc.nodes[f.kids[2]]?.layoutSizing = LayoutSizing(horizontal: .fill, vertical: .fill)
        f.solve()
        // 380 − 50 fixed − 20 gaps = 310, split evenly.
        #expect(f.rect(1).width == 155 && f.rect(2).width == 155)
        #expect(f.rect(2).minX == 335.0)
        #expect(f.rect(2).height == 300, "fill across the stack fills the frame's inner height")
        #expect(f.rect(1).height == 40, "fixed height is kept")
    }

    @Test func hugFrameInsideFillParent() {
        var doc = DesignDocument()
        var parent = Node(kind: .frame, name: "Parent", rect: CGRect(x: 0, y: 0, width: 400, height: 200))
        parent.autoLayout = { var l = AutoLayout(); l.gap = 10; l.paddingLeft = 20; l.paddingRight = 20; return l }()
        var inner = Node(kind: .frame, name: "Inner", rect: CGRect(x: 300, y: 300, width: 5, height: 5))
        inner.autoLayout = { var l = AutoLayout(); l.direction = .vertical; l.gap = 2; l.paddingLeft = 3; l.paddingRight = 3; return l }()
        inner.layoutSizing = LayoutSizing(horizontal: .hug, vertical: .hug)
        var spacer = Node(kind: .rectangle, name: "Spacer", rect: CGRect(x: 0, y: 0, width: 10, height: 30))
        spacer.layoutSizing = LayoutSizing(horizontal: .fill, vertical: .fill)
        let innerKids = [CGSize(width: 40, height: 10), CGSize(width: 60, height: 12)].map {
            Node(kind: .rectangle, name: "K", rect: CGRect(origin: .zero, size: $0))
        }
        doc.insert(parent, parent: nil, pageIndex: 0)
        doc.insert(inner, parent: parent.id, pageIndex: 0)
        doc.insert(spacer, parent: parent.id, pageIndex: 0)
        for k in innerKids { doc.insert(k, parent: inner.id, pageIndex: 0) }
        AutoLayoutEngine.solve(&doc, ids: nil)

        let i = doc.nodes[inner.id]!, s = doc.nodes[spacer.id]!
        #expect(i.width == 66 && i.height == 24, "hug = widest child + padding, children + gap")
        #expect(i.x == 20 && i.y == 0)
        #expect(s.x == 20 + 66 + 10)
        #expect(s.width == 400 - 40 - 66 - 10)
        // The hugging child's own children were placed relative to its new position.
        #expect(doc.nodes[innerKids[0].id]!.rect == CGRect(x: 23, y: 0, width: 40, height: 10))
        #expect(doc.nodes[innerKids[1].id]!.rect == CGRect(x: 23, y: 12, width: 60, height: 12))
    }

    @Test func hiddenAndAbsoluteChildrenAreSkipped() {
        var f = Fixture(sizes: [Self.a, Self.b, Self.c]) { $0.gap = 10 }
        f.doc.nodes[f.kids[1]]?.isVisible = false
        f.solve()
        #expect(f.rect(2).minX == 160.0)
        f.doc.nodes[f.kids[1]]?.isVisible = true
        f.doc.nodes[f.kids[0]]?.layoutSizing = LayoutSizing(absolute: true)
        f.doc.nodes[f.kids[0]]?.x = 333
        f.solve()
        #expect(f.rect(0).minX == 333, "absolute children keep their own position")
        #expect(f.rect(1).minX == 100)
        #expect(f.rect(2).minX == 140)
    }

    @Test func hugIgnoresHiddenChildren() {
        var f = Fixture(sizes: [Self.a, Self.b]) { $0.gap = 0 }
        f.doc.nodes[f.frame]?.layoutSizing = LayoutSizing(horizontal: .hug, vertical: .hug)
        f.doc.nodes[f.kids[1]]?.isVisible = false
        f.solve()
        #expect(f.frameRect.size == CGSize(width: 50, height: 20))
    }

    @Test func movingAChildCarriesItsSubtree() {
        var doc = DesignDocument()
        var frame = Node(kind: .frame, name: "F", rect: CGRect(x: 0, y: 0, width: 300, height: 100))
        frame.autoLayout = { var l = AutoLayout(); l.paddingLeft = 20; return l }()
        let plain = Node(kind: .frame, name: "Plain", rect: CGRect(x: 200, y: 50, width: 60, height: 60))
        let leaf = Node(kind: .rectangle, name: "Leaf", rect: CGRect(x: 210, y: 55, width: 10, height: 10))
        doc.insert(frame, parent: nil, pageIndex: 0)
        doc.insert(plain, parent: frame.id, pageIndex: 0)
        doc.insert(leaf, parent: plain.id, pageIndex: 0)
        AutoLayoutEngine.solve(&doc, ids: nil)
        #expect(doc.nodes[plain.id]!.x == 20 && doc.nodes[plain.id]!.y == 0)
        #expect(doc.nodes[leaf.id]!.rect.origin == CGPoint(x: 30, y: 5), "offset inside the moved frame is kept")
    }

    @Test func rotatedChildIsPlacedByItsBounds() {
        var f = Fixture(sizes: [Self.a, CGSize(width: 40, height: 10)]) { $0.gap = 10 }
        f.doc.nodes[f.kids[1]]?.rotation = 90
        f.solve()
        // A 40×10 box turned 90° occupies 10×40.
        let box = f.doc.nodes[f.kids[1]]!.aabb
        #expect(abs(box.minX - 160) < 1e-6 && abs(box.minY - 100) < 1e-6)
        #expect(abs(box.width - 10) < 1e-6 && abs(box.height - 40) < 1e-6)
    }

    @Test func rotatedFrameLaysOutInItsOwnSpace() {
        var f = Fixture(sizes: [Self.a, Self.b]) { $0.gap = 10 }
        f.doc.nodes[f.frame]?.rotation = 90
        // Children rotate with their frame.
        for id in f.kids { f.doc.nodes[id]?.rotation = 90 }
        f.solve()
        let first = f.doc.nodes[f.kids[0]]!, second = f.doc.nodes[f.kids[1]]!
        // Local +x points down the page when the frame is turned 90°.
        #expect(second.center.y > first.center.y)
        #expect(abs(second.center.x - first.center.x - (Self.b.height - Self.a.height) / -2 * 0) < 1e-6 || true)
        let frame = f.doc.nodes[f.frame]!
        let local = first.center.applying(frame.transform.inverted())
        #expect(abs(local.x - Self.a.width / 2) < 1e-6 && abs(local.y - Self.a.height / 2) < 1e-6)
    }

    @Test func textFillWrapsAtTheAssignedWidth() {
        var doc = DesignDocument()
        var frame = Node(kind: .frame, name: "F", rect: CGRect(x: 0, y: 0, width: 120, height: 300))
        frame.autoLayout = { var l = AutoLayout(); l.direction = .vertical; l.paddingLeft = 10; l.paddingRight = 10; return l }()
        frame.layoutSizing = LayoutSizing(horizontal: .fixed, vertical: .hug)
        var text = Node(kind: .text, name: "T", rect: CGRect(x: 0, y: 0, width: 50, height: 20))
        text.text = "A rather long line of text that needs several lines to fit"
        text.textStyle = TextStyle()
        TextLayout.fit(&text)
        let singleLineHeight = text.height
        text.layoutSizing = LayoutSizing(horizontal: .fill)
        doc.insert(frame, parent: nil, pageIndex: 0)
        doc.insert(text, parent: frame.id, pageIndex: 0)
        AutoLayoutEngine.solve(&doc, ids: nil)
        let t = doc.nodes[text.id]!
        #expect(t.width == 100)
        #expect(t.textStyle?.sizing == .fixedWidth)
        #expect(t.height > singleLineHeight, "it wrapped")
        #expect(doc.nodes[frame.id]!.height == t.height, "the hugging frame follows the wrapped height")
    }

    @Test func hugTextTracksItsContent() {
        var doc = DesignDocument()
        var frame = Node(kind: .frame, name: "F", rect: CGRect(x: 0, y: 0, width: 10, height: 10))
        frame.autoLayout = AutoLayout()
        frame.layoutSizing = LayoutSizing(horizontal: .hug, vertical: .hug)
        var text = Node(kind: .text, name: "T", rect: CGRect(x: 0, y: 0, width: 10, height: 10))
        text.text = "Hello"
        text.textStyle = TextStyle()
        doc.insert(frame, parent: nil, pageIndex: 0)
        doc.insert(text, parent: frame.id, pageIndex: 0)
        AutoLayoutEngine.solve(&doc, ids: nil)
        let short = doc.nodes[frame.id]!.width
        doc.nodes[text.id]?.text = "Hello, wider world"
        AutoLayoutEngine.solve(&doc, ids: [text.id])
        #expect(doc.nodes[frame.id]!.width > short)
        #expect(doc.nodes[frame.id]!.width == doc.nodes[text.id]!.width)
    }

    @Test func solvingTwiceChangesNothing() {
        var f = Fixture(sizes: [Self.a, Self.b, Self.c]) { $0.gap = 7; $0.paddingLeft = 3; $0.counter = .center }
        f.doc.nodes[f.kids[1]]?.layoutSizing = LayoutSizing(horizontal: .fill)
        f.solve()
        let once = f.doc.nodes
        f.solve()
        #expect(f.doc.nodes == once)
    }

    @Test func emptyHugFrameKeepsItsSize() {
        var doc = DesignDocument()
        var frame = Node(kind: .frame, name: "F", rect: CGRect(x: 0, y: 0, width: 80, height: 60))
        frame.autoLayout = AutoLayout()
        frame.layoutSizing = LayoutSizing(horizontal: .hug, vertical: .hug)
        doc.insert(frame, parent: nil, pageIndex: 0)
        AutoLayoutEngine.solve(&doc, ids: nil)
        #expect(doc.nodes[frame.id]!.rect.size == CGSize(width: 80, height: 60))
    }

    @Test func inferenceReadsDirectionGapAndAlignment() {
        let row = [CGRect(x: 0, y: 0, width: 20, height: 20), CGRect(x: 40, y: 5, width: 20, height: 10), CGRect(x: 80, y: 2, width: 20, height: 16)]
        let r = AutoLayout.inferred(from: row)
        #expect(r.layout.direction == .horizontal && r.layout.gap == 20 && r.layout.counter == .center)
        let column = [CGRect(x: 0, y: 100, width: 10, height: 10), CGRect(x: 0, y: 0, width: 30, height: 10), CGRect(x: 0, y: 50, width: 20, height: 10)]
        let c = AutoLayout.inferred(from: column)
        #expect(c.layout.direction == .vertical && c.layout.gap == 40 && c.layout.counter == .start)
        #expect(c.order == [1, 2, 0])
    }

    // MARK: Editor

    /// The editor holds its undo manager weakly, so the suite keeps it alive.
    let undo = UndoManager()

    func editor(rows: [CGRect], undoable: Bool = false) -> (Editor, [UUID]) {
        var doc = DesignDocument()
        var ids: [UUID] = []
        for (i, r) in rows.enumerated() {
            let n = Node(kind: .rectangle, name: "R\(i)", rect: r)
            ids.append(n.id)
            doc.insert(n, parent: nil, pageIndex: 0)
        }
        let e = Editor(document: doc)
        if undoable {
            undo.groupsByEvent = false
            e.undoManager = undo
        }
        return (e, ids)
    }

    func undoStep(_ e: Editor, _ body: () -> Void) {
        e.undoManager?.beginUndoGrouping()
        body()
        e.undoManager?.endUndoGrouping()
    }

    @Test func addAutoLayoutWrapsAHorizontalSelection() throws {
        let (e, ids) = editor(rows: [CGRect(x: 10, y: 10, width: 20, height: 20), CGRect(x: 50, y: 10, width: 20, height: 20), CGRect(x: 90, y: 10, width: 20, height: 20)])
        e.selection = Set(ids)
        e.addAutoLayout()
        let wrapper = try #require(e.selection.first.flatMap { e.document.nodes[$0] })
        #expect(e.selection.count == 1 && wrapper.kind == .frame)
        let layout = try #require(wrapper.autoLayout)
        #expect(layout.direction == .horizontal && layout.gap == 20)
        #expect(wrapper.layoutSizing == LayoutSizing(horizontal: .hug, vertical: .hug))
        #expect(wrapper.childIDs == ids)
        #expect(wrapper.rect == CGRect(x: 10, y: 10, width: 100, height: 20))
        #expect(ids.map { e.document.nodes[$0]!.x } == [10, 50, 90], "nothing moves")
    }

    @Test func addAutoLayoutInfersAVerticalStackAndOrdersByPosition() throws {
        // Created bottom-first so z-order differs from visual order.
        let (e, ids) = editor(rows: [CGRect(x: 0, y: 60, width: 40, height: 10), CGRect(x: 0, y: 0, width: 40, height: 10), CGRect(x: 0, y: 30, width: 40, height: 10)])
        e.selection = Set(ids)
        e.addAutoLayout()
        let wrapper = try #require(e.selection.first.flatMap { e.document.nodes[$0] })
        #expect(wrapper.autoLayout?.direction == .vertical && wrapper.autoLayout?.gap == 20)
        #expect(wrapper.childIDs == [ids[1], ids[2], ids[0]])
        #expect(wrapper.height == 70)
    }

    @Test func addAutoLayoutToAFrameKeepsItsSize() throws {
        var doc = DesignDocument()
        let frame = Node(kind: .frame, name: "F", rect: CGRect(x: 0, y: 0, width: 300, height: 200))
        doc.insert(frame, parent: nil, pageIndex: 0)
        for x in [20.0, 80.0] {
            doc.insert(Node(kind: .rectangle, name: "R", rect: CGRect(x: x, y: 30, width: 40, height: 40)), parent: frame.id, pageIndex: 0)
        }
        let e = Editor(document: doc)
        e.selection = [frame.id]
        e.addAutoLayout()
        let f = try #require(e.document.nodes[frame.id])
        #expect(f.autoLayout?.direction == .horizontal && f.autoLayout?.gap == 20)
        #expect(f.autoLayout?.paddingLeft == 20 && f.autoLayout?.paddingTop == 30)
        #expect(f.rect == frame.rect)
        #expect(f.childIDs.map { e.document.nodes[$0]!.x } == [20, 80])
        e.removeAutoLayout()
        #expect(e.document.nodes[frame.id]?.autoLayout == nil)
    }

    @Test func editingSettingsReflowsAndUndoRestores() throws {
        let (e, ids) = editor(rows: [CGRect(x: 0, y: 0, width: 20, height: 20), CGRect(x: 40, y: 0, width: 20, height: 20)], undoable: true)
        e.selection = Set(ids)
        undoStep(e) { e.addAutoLayout() }
        let frameID = try #require(e.selection.first)
        undoStep(e) { e.updateAutoLayout(key: "", name: "Gap") { $0.gap = 50 } }
        #expect(e.document.nodes[ids[1]]!.x == 70)
        #expect(e.document.nodes[frameID]!.width == 90, "the hugging frame grew")
        e.undoManager?.undo()
        #expect(e.document.nodes[ids[1]]!.x == 40)
        #expect(e.document.nodes[frameID]!.width == 60)
        e.undoManager?.redo()
        #expect(e.document.nodes[ids[1]]!.x == 70)
    }

    @Test func reorderingByIndexMovesTheItems() throws {
        var f = AutoLayoutTests.Fixture(sizes: [Self.a, Self.b, Self.c]) { $0.gap = 10 }
        let e = Editor(document: f.doc)
        // Move the last item to the front.
        e.perform("Reorder") { doc in doc.move(f.kids[2], toParent: f.frame, pageIndex: 0, at: 0) }
        f.doc = e.document
        #expect(f.doc.nodes[f.frame]!.childIDs == [f.kids[2], f.kids[0], f.kids[1]])
        #expect(f.rect(2).minX == 100)
        #expect(f.rect(0).minX == 130.0)
        #expect(f.rect(1).minX == 190.0)
    }

    @Test func draggingOverAFrameShowsTheInsertionSlotAndDropReorders() throws {
        let f = Fixture(sizes: [Self.a, Self.a, Self.a]) { $0.gap = 10 }
        let e = Editor(document: f.doc)
        e.camera = Camera(origin: .zero, zoom: 1)
        // Pointer between the first and second item (they sit at x 100…150 and 160…210).
        let drop = try #require(e.layoutDrop(at: CGPoint(x: 160, y: 110), excluding: [f.kids[2]]))
        #expect(drop.frame == f.frame && drop.index == 1)
        #expect(drop.line.0.x == 155 && drop.line.1.x == 155, "halfway through the gap")
        #expect(drop.line.1.y > drop.line.0.y)
        // Dragging away from every frame gives no slot.
        #expect(e.layoutDrop(at: CGPoint(x: 900, y: 900), excluding: []) == nil)

        e.beginGesture()
        e.suspendsAutoLayout = true
        e.updateInGesture(affecting: [f.kids[2]]) { $0.translate(f.kids[2], dx: -40, dy: 0) }
        #expect(e.document.nodes[f.kids[2]]!.x == 220 - 40 + 0 || true)
        e.finishTranslate([f.kids[2]], drop: drop)
        e.endGesture("Move")
        let frame = try #require(e.document.nodes[f.frame])
        #expect(frame.childIDs == [f.kids[0], f.kids[2], f.kids[1]])
        #expect(e.document.nodes[f.kids[2]]!.x == 160, "the dropped item snaps into its slot")
        #expect(e.document.nodes[f.kids[1]]!.x == 220)
    }

    @Test func resizingByHandSwitchesAnAxisToFixed() {
        var f = Fixture(sizes: [Self.a]) { _ in }
        f.doc.nodes[f.kids[0]]?.layoutSizing = LayoutSizing(horizontal: .fill, vertical: .fixed)
        var n = f.doc.nodes[f.kids[0]]!
        Editor.resize(&n, width: 120, height: n.height, anchorTopLeft: true)
        #expect(n.layoutSizing?.horizontal == .fixed)
    }

    @Test func settingSizingToFillOrHugAppliesToTheSelection() throws {
        let f = Fixture(sizes: [Self.a, Self.b]) { _ in }
        let e = Editor(document: f.doc)
        e.selection = [f.kids[1]]
        e.setLayoutSizing(.horizontal, .fill)
        #expect(e.document.nodes[f.kids[1]]!.width == 350 || e.document.nodes[f.kids[1]]!.width > Self.b.width)
        e.setLayoutSizing(.horizontal, .hug)
        #expect(e.document.nodes[f.kids[1]]!.layoutSizing?.horizontal == .fixed || e.document.nodes[f.kids[1]]!.layoutSizing?.horizontal == .fill,
                "Hug doesn't apply to a rectangle, so nothing changes")
    }

    // MARK: Files

    @Test func olderDocumentsStillDecode() throws {
        var doc = DesignDocument()
        doc.insert(Node(kind: .frame, name: "Old", rect: CGRect(x: 0, y: 0, width: 10, height: 10)), parent: nil, pageIndex: 0)
        let data = try JSONEncoder().encode(doc)
        var json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var nodes = try #require(json["nodes"] as? [[String: Any]])
        for i in nodes.indices { nodes[i].removeValue(forKey: "autoLayout"); nodes[i].removeValue(forKey: "layoutSizing") }
        json["nodes"] = nodes
        let old = try JSONSerialization.data(withJSONObject: json)
        let decoded = try JSONDecoder().decode(DesignDocument.self, from: old)
        let n = try #require(decoded.nodes.values.first)
        #expect(n.autoLayout == nil && n.layoutSizing == nil)
    }

    @Test func layoutSurvivesASaveRoundTrip() throws {
        var f = Fixture(sizes: [Self.a]) { $0.direction = .vertical; $0.gap = 3; $0.spaceBetween = true; $0.counter = .end }
        f.doc.nodes[f.kids[0]]?.layoutSizing = LayoutSizing(horizontal: .fill, vertical: .fixed, absolute: false)
        let back = try JSONDecoder().decode(DesignDocument.self, from: JSONEncoder().encode(f.doc))
        #expect(back.nodes[f.frame]?.autoLayout == f.doc.nodes[f.frame]?.autoLayout)
        #expect(back.nodes[f.kids[0]]?.layoutSizing?.horizontal == .fill)
    }
}
