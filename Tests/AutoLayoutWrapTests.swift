import AppKit
import Foundation
import Testing
@testable import DesignerRendering

/// Wrap, min / max sizes, negative gaps, stacking order, strokes in layout and baseline alignment.
@MainActor
struct AutoLayoutWrapTests {
    typealias Fixture = AutoLayoutTests.Fixture
    static let box = CGSize(width: 40, height: 10)

    static func wrapped(_ sizes: [CGSize], width: CGFloat = 100, height: CGFloat = 300, _ configure: (inout AutoLayout) -> Void = { _ in }) -> Fixture {
        Fixture(frame: CGSize(width: width, height: height), sizes: sizes) { l in
            l.wrap = true
            configure(&l)
        }
    }

    // MARK: Wrap

    @Test func childrenFlowOntoNewRowsWhenTheyDontFit() {
        let f = Self.wrapped(Array(repeating: Self.box, count: 5)) { $0.gap = 10; $0.crossGap = 6 }
        // 40 + 10 + 40 = 90 fits in 100; a third doesn't.
        #expect(f.rect(0).origin == CGPoint(x: 100, y: 100))
        #expect(f.rect(1).origin == CGPoint(x: 150, y: 100))
        #expect(f.rect(2).origin == CGPoint(x: 100, y: 116), "second row, separated by the row gap")
        #expect(f.rect(3).origin == CGPoint(x: 150, y: 116))
        #expect(f.rect(4).origin == CGPoint(x: 100, y: 132))
    }

    @Test func rowGapFollowsTheGapUntilSet() {
        let f = Self.wrapped(Array(repeating: Self.box, count: 3)) { $0.gap = 10 }
        #expect(f.rect(2).minY == 120, "10pt row height + the 10pt gap")
        let g = Self.wrapped(Array(repeating: Self.box, count: 3)) { $0.gap = 10; $0.crossGap = 0 }
        #expect(g.rect(2).minY == 110)
    }

    @Test func rowsAreAsTallAsTheirTallestItem() {
        let f = Self.wrapped([CGSize(width: 40, height: 10), CGSize(width: 40, height: 30), CGSize(width: 40, height: 5)]) { $0.gap = 10; $0.crossGap = 4 }
        let third: CGFloat = 134
        #expect(f.rect(2).minY == third)
    }

    @Test func hugHeightGrowsWithTheRows() {
        var f = Self.wrapped(Array(repeating: Self.box, count: 5)) { $0.gap = 10; $0.crossGap = 6; $0.paddingTop = 5; $0.paddingBottom = 7 }
        f.doc.nodes[f.frame]?.layoutSizing = LayoutSizing(horizontal: .fixed, vertical: .hug)
        f.solve()
        let expected: CGFloat = 5 + 30 + 12 + 7
        #expect(f.frameRect.height == expected)
        #expect(f.frameRect.width == 100)
        // A wider frame needs fewer rows.
        f.doc.nodes[f.frame]?.width = 200
        f.solve()
        let shorter: CGFloat = 5 + 20 + 6 + 7
        #expect(f.frameRect.height == shorter, "40·4 + 30 = 190 fits: 4 + 1")
    }

    @Test func hugWidthIsASingleRowUnlessCapped() {
        var f = Self.wrapped(Array(repeating: Self.box, count: 4)) { $0.gap = 10 }
        f.doc.nodes[f.frame]?.layoutSizing = LayoutSizing(horizontal: .hug, vertical: .hug)
        f.solve()
        #expect(f.frameRect.size == CGSize(width: 40 * 4 + 30, height: 10))
        // A max width makes the hugging frame wrap at the limit.
        f.doc.nodes[f.frame]?.layoutSizing?.maxWidth = 100
        f.solve()
        #expect(f.frameRect.size == CGSize(width: 100, height: 10 + 10 + 10))
        #expect(f.rect(2).minY == 120)
    }

    @Test func autoGapSpreadsEachRow() {
        let f = Self.wrapped(Array(repeating: Self.box, count: 3)) { $0.spaceBetween = true; $0.crossGap = 5 }
        #expect(f.rect(0).minX == 100 && f.rect(1).maxX == 200, "the first row is spread to both edges")
        #expect(f.rect(2).minX == 100, "a lone item stays at the start")
    }

    @Test func alignmentAppliesPerRowAndRowsFormABlock() {
        // Primary centre: the second row (one item) is centred on its own.
        let f = Self.wrapped(Array(repeating: Self.box, count: 3)) { $0.gap = 10; $0.primary = .center; $0.crossGap = 0 }
        #expect(f.rect(0).minX == 105 && f.rect(1).minX == 155, "row of 90 centred in 100")
        #expect(f.rect(2).minX == 130, "row of 40 centred in 100")
        // Counter end: rows sit at the bottom of the frame as a block, items on each row's bottom edge.
        let g = Self.wrapped([CGSize(width: 40, height: 10), CGSize(width: 40, height: 30), CGSize(width: 40, height: 20)]) { $0.gap = 10; $0.counter = .end; $0.crossGap = 4 }
        // Rows are 30 and 20 tall plus 4 = 54, pushed to the bottom of the 300pt frame.
        #expect(g.rect(2).maxY == 400)
        let upper: CGFloat = 376
        #expect(g.rect(1).maxY == upper)
        #expect(g.rect(0).maxY == g.rect(1).maxY, "bottom-aligned within the first row")
    }

    @Test func fillChildrenInAWrapRowTakeTheRowAndBreakAtTheirMinimum() {
        var f = Self.wrapped(Array(repeating: CGSize(width: 10, height: 10), count: 4), width: 200) { $0.gap = 10 }
        for k in f.kids { f.doc.nodes[k]?.layoutSizing = LayoutSizing(horizontal: .fill); f.doc.nodes[k]?.layoutSizing?.minWidth = 60 }
        f.solve()
        // Three minimum widths plus gaps fill 200; the fourth wraps and takes its whole row.
        #expect(f.rect(0).width == 60 && f.rect(1).width == 60 && f.rect(2).width == 60)
        #expect(f.rect(3).minY > f.rect(0).minY && f.rect(3).width == 200)
    }

    @Test func wrapOnlyAppliesToHorizontalLayouts() {
        let f = Self.wrapped(Array(repeating: Self.box, count: 5)) { $0.direction = .vertical; $0.gap = 0 }
        #expect(f.rect(4).minY == 140 && f.rect(4).minX == 100)
    }

    @Test func wrappedSolvingIsStable() {
        var f = Self.wrapped(Array(repeating: Self.box, count: 5)) { $0.gap = 10; $0.spaceBetween = true }
        f.doc.nodes[f.kids[1]]?.layoutSizing = LayoutSizing(horizontal: .fill)
        f.doc.nodes[f.frame]?.layoutSizing = LayoutSizing(horizontal: .fixed, vertical: .hug)
        f.solve()
        let once = f.doc.nodes
        f.solve()
        #expect(f.doc.nodes == once)
    }

    // MARK: Min / max

    @Test func hugRespectsMinAndMax() {
        var f = Fixture(sizes: [CGSize(width: 150, height: 20), CGSize(width: 150, height: 20)]) { $0.gap = 0 }
        f.doc.nodes[f.frame]?.layoutSizing = LayoutSizing(horizontal: .hug, vertical: .hug)
        f.doc.nodes[f.frame]?.layoutSizing?.maxWidth = 200
        f.doc.nodes[f.frame]?.layoutSizing?.minHeight = 60
        f.solve()
        #expect(f.frameRect.size == CGSize(width: 200, height: 60), "content is 300×20")
        f.doc.nodes[f.frame]?.layoutSizing?.maxWidth = nil
        f.doc.nodes[f.frame]?.layoutSizing?.minWidth = 400
        f.solve()
        #expect(f.frameRect.width == 400)
    }

    @Test func fillRespectsMinAndMax() {
        var f = Fixture(sizes: [CGSize(width: 10, height: 10), CGSize(width: 10, height: 10)]) { $0.gap = 0 }
        f.doc.nodes[f.kids[0]]?.layoutSizing = LayoutSizing(horizontal: .fill)
        f.doc.nodes[f.kids[1]]?.layoutSizing = LayoutSizing(horizontal: .fill)
        f.doc.nodes[f.kids[0]]?.layoutSizing?.maxWidth = 100
        f.solve()
        #expect(f.rect(0).width == 100 && f.rect(1).width == 300, "the capped child hands its share to the other")
        f.doc.nodes[f.kids[0]]?.layoutSizing?.maxWidth = nil
        f.doc.nodes[f.kids[1]]?.layoutSizing?.minWidth = 300
        f.solve()
        #expect(f.rect(1).width == 300 && f.rect(0).width == 100)
        #expect(f.rect(1).minX == 200)
    }

    @Test func fillAcrossTheStackIsClampedAndAligned() {
        var f = Fixture(sizes: [CGSize(width: 10, height: 10)]) { $0.counter = .center }
        f.doc.nodes[f.kids[0]]?.layoutSizing = LayoutSizing(horizontal: .fixed, vertical: .fill)
        f.doc.nodes[f.kids[0]]?.layoutSizing?.maxHeight = 100
        f.solve()
        #expect(f.rect(0).height == 100 && f.rect(0).minY == 200, "centred in the 300pt frame")
    }

    @Test func fixedSizesAreClamped() {
        var f = Fixture(sizes: [CGSize(width: 50, height: 20), CGSize(width: 50, height: 20)]) { $0.gap = 0 }
        f.doc.nodes[f.kids[0]]?.layoutSizing = LayoutSizing()
        f.doc.nodes[f.kids[0]]?.layoutSizing?.minWidth = 80
        f.doc.nodes[f.kids[1]]?.layoutSizing = LayoutSizing()
        f.doc.nodes[f.kids[1]]?.layoutSizing?.maxHeight = 5
        f.solve()
        #expect(f.rect(0).width == 80 && f.rect(1).minX == 180)
        #expect(f.rect(1).height == 5)
        // A fixed auto-layout frame is limited too.
        f.doc.nodes[f.frame]?.layoutSizing = LayoutSizing()
        f.doc.nodes[f.frame]?.layoutSizing?.maxWidth = 250
        f.solve()
        #expect(f.frameRect.width == 250)
    }

    @Test func limitsAreClampedInsideHuggingChildren() {
        var f = Fixture(sizes: [CGSize(width: 10, height: 10)]) { _ in }
        f.doc.nodes[f.frame]?.layoutSizing = LayoutSizing(horizontal: .hug, vertical: .hug)
        f.doc.nodes[f.kids[0]]?.layoutSizing = LayoutSizing()
        f.doc.nodes[f.kids[0]]?.layoutSizing?.minWidth = 70
        f.solve()
        #expect(f.frameRect.width == 70, "the hugging frame follows the limited child")
    }

    @Test func hugTextWrapsAtItsMaxWidth() {
        var doc = DesignDocument()
        var frame = Node(kind: .frame, name: "F", rect: CGRect(x: 0, y: 0, width: 10, height: 10))
        frame.autoLayout = AutoLayout()
        frame.layoutSizing = LayoutSizing(horizontal: .hug, vertical: .hug)
        var text = Node(kind: .text, name: "T", rect: CGRect(x: 0, y: 0, width: 10, height: 10))
        text.text = "A rather long line of text that needs several lines to fit"
        text.textStyle = TextStyle()
        text.layoutSizing = LayoutSizing(horizontal: .hug, vertical: .hug)
        doc.insert(frame, parent: nil, pageIndex: 0)
        doc.insert(text, parent: frame.id, pageIndex: 0)
        AutoLayoutEngine.solve(&doc, ids: nil)
        let single = doc.nodes[text.id]!
        #expect(single.width > 150)
        doc.nodes[text.id]?.layoutSizing?.maxWidth = 120
        AutoLayoutEngine.solve(&doc, ids: nil)
        let t = doc.nodes[text.id]!
        #expect(t.width == 120 && t.height > single.height, "wrapped at the limit")
        #expect(doc.nodes[frame.id]!.width == 120 && doc.nodes[frame.id]!.height == t.height)
        // Solving again keeps it that way.
        let once = doc.nodes
        AutoLayoutEngine.solve(&doc, ids: nil)
        #expect(doc.nodes == once)
    }

    @Test func limitCommandsAddAndRemove() throws {
        let f = Fixture(sizes: [CGSize(width: 33.4, height: 20)]) { _ in }
        let e = Editor(document: f.doc)
        e.selection = [f.kids[0]]
        e.addSizeLimit(.horizontal, maximum: false)
        #expect(e.document.nodes[f.kids[0]]!.layoutSizing?.minWidth == 33)
        e.setSizeLimit(.horizontal, maximum: false, 60)
        #expect(e.document.nodes[f.kids[0]]!.width == 60)
        e.setSizeLimit(.horizontal, maximum: false, nil)
        #expect(e.document.nodes[f.kids[0]]!.layoutSizing?.minWidth == nil)
        // Plain layers outside auto layout take none.
        let (plain, ids) = AutoLayoutTests().editor(rows: [CGRect(x: 0, y: 0, width: 10, height: 10)])
        plain.selection = Set(ids)
        plain.addSizeLimit(.vertical, maximum: true)
        #expect(plain.document.nodes[ids[0]]!.layoutSizing == nil)
    }

    // MARK: Negative gap and stacking

    @Test func negativeGapOverlapsItems() {
        var f = Fixture(sizes: [Self.box, Self.box, Self.box]) { $0.gap = -10 }
        #expect(f.rect(1).minX == 130 && f.rect(2).minX == 160)
        f.doc.nodes[f.frame]?.layoutSizing = LayoutSizing(horizontal: .hug, vertical: .hug)
        f.solve()
        #expect(f.frameRect.width == 100, "40·3 − 2·10")
    }

    @Test func stackingOrderDecidesWhoIsOnTop() throws {
        var f = Fixture(sizes: [Self.box, Self.box]) { $0.gap = -20 }
        f.doc.nodes[f.kids[0]]?.fills = [Paint(RGBA(1, 0, 0, 1))]
        f.doc.nodes[f.kids[1]]?.fills = [Paint(RGBA(0, 0, 1, 1))]
        let overlap = CGPoint(x: 130, y: 105)
        let e = Editor(document: f.doc)
        #expect(e.hitChain(at: overlap, tolerance: 0)?.last == f.kids[1], "last on top by default")
        #expect(e.document.nodes[f.frame]!.paintsFirstOnTop == false)
        e.selection = [f.frame]
        e.updateAutoLayout(key: "", name: "Stacking") { $0.firstOnTop = true }
        #expect(e.document.nodes[f.frame]!.paintsFirstOnTop)
        #expect(e.hitChain(at: overlap, tolerance: 0)?.last == f.kids[0], "first on top")
        #expect(e.frame(at: overlap) == f.frame)

        // The picture agrees: red (first) covers blue where they overlap.
        let size = 400
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
                                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let gc = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
        let ctx = gc.cgContext
        ctx.translateBy(x: 0, y: CGFloat(size)); ctx.scaleBy(x: 1, y: -1)
        Renderer(document: e.document, shadowScale: 1).drawPage(0, in: ctx)
        let color = try #require(bitmap.colorAt(x: 130, y: 105)?.usingColorSpace(.deviceRGB))
        #expect(color.redComponent > 0.9 && color.blueComponent < 0.1, "red on top")
        // And last-on-top paints blue there.
        var doc = e.document
        doc.nodes[f.frame]?.autoLayout?.firstOnTop = false
        let flipped = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
                                                    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let gc2 = try #require(NSGraphicsContext(bitmapImageRep: flipped))
        gc2.cgContext.translateBy(x: 0, y: CGFloat(size)); gc2.cgContext.scaleBy(x: 1, y: -1)
        Renderer(document: doc, shadowScale: 1).drawPage(0, in: gc2.cgContext)
        let c2 = try #require(flipped.colorAt(x: 130, y: 105)?.usingColorSpace(.deviceRGB))
        #expect(c2.blueComponent > 0.9 && c2.redComponent < 0.1, "blue on top")
    }

    // MARK: Strokes in layout

    @Test func includedStrokesCountTowardSizeAndSpacing() {
        func stroke(_ align: StrokeAlign) -> [Stroke] { var s = Stroke(); s.width = 4; s.align = align; return [s] }
        var f = Fixture(sizes: [Self.box, Self.box]) { $0.gap = 10; $0.includeStrokes = true }
        f.doc.nodes[f.kids[0]]?.strokes = stroke(.outside)
        f.doc.nodes[f.kids[1]]?.strokes = stroke(.center)
        f.doc.nodes[f.frame]?.layoutSizing = LayoutSizing(horizontal: .hug, vertical: .hug)
        f.solve()
        // Outside: 4 on every side. Centre: 2.
        #expect(f.rect(0).origin == CGPoint(x: 104, y: 104))
        let second: CGFloat = 160
        #expect(f.rect(1).minX == second)
        let hugWidth: CGFloat = 102
        #expect(f.frameRect.width == hugWidth)
        let hugHeight: CGFloat = 18
        #expect(f.frameRect.height == hugHeight)
        // Inside strokes never move anything, and the option off ignores the rest.
        f.doc.nodes[f.kids[0]]?.strokes = stroke(.inside)
        f.solve()
        #expect(f.rect(0).minX == 100)
        f.doc.nodes[f.frame]?.autoLayout?.includeStrokes = false
        f.solve()
        #expect(f.rect(1).minX == 150)
        #expect(f.frameRect.width == 90)
    }

    @Test func includedStrokesShrinkFillChildrenToLeaveRoomForThem() {
        var f = Fixture(sizes: [Self.box]) { $0.includeStrokes = true }
        var s = Stroke(); s.width = 5; s.align = .outside
        f.doc.nodes[f.kids[0]]?.strokes = [s]
        f.doc.nodes[f.kids[0]]?.layoutSizing = LayoutSizing(horizontal: .fill, vertical: .fill)
        f.solve()
        #expect(f.rect(0) == CGRect(x: 105, y: 105, width: 390, height: 290))
    }

    // MARK: Baseline

    @Test func baselineAlignmentLinesUpTheFirstBaseline() {
        func textNode(_ size: Double) -> Node {
            var t = Node(kind: .text, name: "T", rect: CGRect(x: 0, y: 0, width: 10, height: 10))
            t.text = "Hamburg"
            var style = TextStyle()
            style.fontSize = size
            t.textStyle = style
            t.layoutSizing = LayoutSizing(horizontal: .hug, vertical: .hug)
            return t
        }
        var doc = DesignDocument()
        var frame = Node(kind: .frame, name: "F", rect: CGRect(x: 0, y: 0, width: 300, height: 100))
        var layout = AutoLayout()
        layout.counter = .start
        frame.autoLayout = layout
        frame.layoutSizing = LayoutSizing(horizontal: .fixed, vertical: .hug)
        let small = textNode(12), big = textNode(32)
        doc.insert(frame, parent: nil, pageIndex: 0)
        doc.insert(small, parent: frame.id, pageIndex: 0)
        doc.insert(big, parent: frame.id, pageIndex: 0)
        AutoLayoutEngine.solve(&doc, ids: nil)
        #expect(doc.nodes[small.id]!.y == doc.nodes[big.id]!.y, "tops line up without the option")

        doc.nodes[frame.id]?.autoLayout?.alignBaseline = true
        AutoLayoutEngine.solve(&doc, ids: nil)
        let s = doc.nodes[small.id]!, b = doc.nodes[big.id]!
        let sBase = s.y + TextLayout.firstBaseline(of: s), bBase = b.y + TextLayout.firstBaseline(of: b)
        #expect(abs(sBase - bBase) < 1e-6)
        #expect(s.y > b.y, "the smaller text moves down to the larger one's baseline")
        #expect(abs(doc.nodes[frame.id]!.height - max(s.rect.maxY, b.rect.maxY)) < 1e-6, "the hugging frame holds both")
        // The option only applies to top-aligned rows.
        doc.nodes[frame.id]?.autoLayout?.counter = .end
        AutoLayoutEngine.solve(&doc, ids: nil)
        #expect(doc.nodes[small.id]!.rect.maxY == doc.nodes[big.id]!.rect.maxY)
    }

    // MARK: Dragging

    @Test func insertionLineFollowsTheRowUnderThePointer() throws {
        let f = Self.wrapped(Array(repeating: Self.box, count: 5)) { $0.gap = 10; $0.crossGap = 6 }
        let e = Editor(document: f.doc)
        e.camera = Camera(origin: .zero, zoom: 1)
        // Second row (y 116…126): items 2 and 3 at x 100…140 and 150…190. Pointer between them.
        let between = try #require(e.layoutDrop(at: CGPoint(x: 146, y: 121), excluding: []))
        #expect(between.index == 3)
        #expect(between.line.0.x == 145 && between.line.1.x == 145)
        #expect(between.line.0.y == 116 && between.line.1.y == 126, "the line spans only that row")
        // Before the first item of a row, and past the end of the last row.
        let start = try #require(e.layoutDrop(at: CGPoint(x: 101, y: 121), excluding: []))
        #expect(start.index == 2 && start.line.0.x <= 101, "just left of the row, kept inside the frame")
        let end = try #require(e.layoutDrop(at: CGPoint(x: 195, y: 140), excluding: []))
        #expect(end.index == 5 && end.line.0.x > 140 && end.line.0.y == 132)
        // Pointer in the gap between rows belongs to the nearer one.
        let gap = try #require(e.layoutDrop(at: CGPoint(x: 120, y: 103), excluding: []))
        #expect(gap.line.0.y == 100)
        // Dragged layers are left out of the rows.
        let skipping = try #require(e.layoutDrop(at: CGPoint(x: 196, y: 105), excluding: [f.kids[2]]))
        #expect(skipping.index == 2, "after item 1, which now ends the first row")
    }

    // MARK: Components and files

    @Test func instancesReflowTheirOwnRows() {
        let f = ComponentTests.Fixture()
        f.editor.perform("al") { doc in
            var m = doc.nodes[f.main]!
            var l = AutoLayout()
            l.gap = 10; l.wrap = true; l.crossGap = 4
            m.autoLayout = l
            doc.nodes[f.main] = m
        }
        let i = f.instance()
        #expect(f.doc.nodes[i.root]!.autoLayout?.wrap == true, "instances take the main's layout settings")
        let sameRow = f.doc.nodes[i.rect]!.rect.minY == f.doc.nodes[i.text]!.rect.minY
        #expect(sameRow, "200pt holds both")
        // Narrowing only the instance wraps its rows; the main is untouched.
        f.editor.update([i.root], key: "", name: "Resize") { $0.width = 70 }
        let r = f.doc.nodes[i.rect]!, t = f.doc.nodes[i.text]!
        #expect(t.rect.minY == r.rect.maxY + 4 && t.rect.minX == r.rect.minX, "text wrapped to a second row")
        #expect(f.doc.nodes[f.text]!.rect.minY == f.doc.nodes[f.rect]!.rect.minY, "the main still has one row")
        // A min width on the main's layer reaches the instance.
        f.editor.update([f.rect], key: "", name: "Min") { n in n.layoutSizing = LayoutSizing(); n.layoutSizing?.minWidth = 80 }
        #expect(f.doc.nodes[i.rect]!.layoutSizing?.minWidth == 80 && f.doc.nodes[i.rect]!.width == 80)
    }

    @Test func olderLayoutsDecodeWithoutTheNewFields() throws {
        let legacy = #"{"direction":"vertical","gap":4,"spaceBetween":true,"primary":"center","counter":"end"}"#
        let l = try JSONDecoder().decode(AutoLayout.self, from: Data(legacy.utf8))
        #expect(l.direction == .vertical && l.gap == 4 && l.spaceBetween && l.primary == .center)
        #expect(!l.wrap && l.crossGap == nil && !l.firstOnTop && !l.includeStrokes && !l.alignBaseline)
        let s = try JSONDecoder().decode(LayoutSizing.self, from: Data(#"{"horizontal":"fill"}"#.utf8))
        #expect(s.horizontal == .fill && !s.hasLimits)

        // A whole document saved before these fields still opens.
        var f = Fixture(sizes: [Self.box]) { $0.gap = 3 }
        f.doc.nodes[f.kids[0]]?.layoutSizing = LayoutSizing(horizontal: .fill)
        let data = try JSONEncoder().encode(f.doc)
        var json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        var nodes = try #require(json["nodes"] as? [[String: Any]])
        let newKeys = ["wrap", "crossGap", "firstOnTop", "includeStrokes", "alignBaseline"]
        let limitKeys = ["minWidth", "maxWidth", "minHeight", "maxHeight"]
        for i in nodes.indices {
            if var al = nodes[i]["autoLayout"] as? [String: Any] { newKeys.forEach { al.removeValue(forKey: $0) }; nodes[i]["autoLayout"] = al }
            if var ls = nodes[i]["layoutSizing"] as? [String: Any] { limitKeys.forEach { ls.removeValue(forKey: $0) }; nodes[i]["layoutSizing"] = ls }
        }
        json["nodes"] = nodes
        let old = try JSONSerialization.data(withJSONObject: json)
        let back = try JSONDecoder().decode(DesignDocument.self, from: old)
        #expect(back.nodes[f.frame]?.autoLayout?.gap == 3 && back.nodes[f.frame]?.autoLayout?.wrap == false)
        #expect(back.nodes[f.kids[0]]?.layoutSizing?.horizontal == .fill)
    }

    @Test func newFieldsSurviveASaveRoundTrip() throws {
        var f = Self.wrapped([Self.box]) { $0.crossGap = -3; $0.firstOnTop = true; $0.includeStrokes = true; $0.alignBaseline = true; $0.gap = -2 }
        f.doc.nodes[f.kids[0]]?.layoutSizing = LayoutSizing(horizontal: .fill)
        f.doc.nodes[f.kids[0]]?.layoutSizing?.minWidth = 5
        f.doc.nodes[f.kids[0]]?.layoutSizing?.maxHeight = 90
        let back = try JSONDecoder().decode(DesignDocument.self, from: JSONEncoder().encode(f.doc))
        #expect(back.nodes[f.frame]?.autoLayout == f.doc.nodes[f.frame]?.autoLayout)
        #expect(back.nodes[f.kids[0]]?.layoutSizing == f.doc.nodes[f.kids[0]]?.layoutSizing)
    }

    @Test func switchingDirectionAndWrapThroughTheEditorReflows() throws {
        let f = Self.wrapped(Array(repeating: Self.box, count: 3)) { $0.wrap = false; $0.gap = 10 }
        let e = Editor(document: f.doc)
        e.selection = [f.frame]
        #expect(e.document.nodes[f.kids[2]]!.rect.minX == 200, "all on one row: 40·3 + 20 overflows the frame's right edge")
        e.updateAutoLayout(key: "", name: "Wrap") { $0.wrap = true }
        #expect(e.document.nodes[f.kids[2]]!.rect.minX == 100 && e.document.nodes[f.kids[2]]!.rect.minY == 120)
        e.updateAutoLayout(key: "", name: "Direction") { $0.direction = .vertical }
        #expect(e.document.nodes[f.kids[2]]!.rect.minY == 140 && e.document.nodes[f.kids[2]]!.rect.minX == 100, "vertical ignores wrap")
        #expect(e.document.nodes[f.frame]!.autoLayout?.wraps == false)
    }
}
