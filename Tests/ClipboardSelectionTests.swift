import AppKit
import Foundation
import Testing
@testable import DesignerRendering

/// Paste modes, copy/paste properties, selection commands and smart duplicate.
@MainActor
struct ClipboardSelectionTests {
    struct Fixture {
        let editor: Editor
        let frame: UUID, inner: UUID, other: UUID, outside: UUID
        var doc: DesignDocument { editor.document }

        init() {
            var d = DesignDocument()
            var f = Node(kind: .frame, name: "Frame", rect: CGRect(x: 100, y: 100, width: 300, height: 300))
            f.fills = [Paint(.white)]
            var a = Node(kind: .rectangle, name: "Box", rect: CGRect(x: 120, y: 120, width: 40, height: 40))
            a.fills = [Paint(RGBA(hex: "FF0000")!)]
            a.strokes = [Stroke(color: .black, width: 2, align: .outside, dash: 4, cap: .round)]
            a.shadows = [Shadow()]
            a.opacity = 0.5; a.blendMode = .multiply; a.cornerRadius = 6
            var b = Node(kind: .rectangle, name: "Box", rect: CGRect(x: 200, y: 120, width: 40, height: 40))
            b.fills = [Paint(RGBA(hex: "FF0000")!)]
            let c = Node(kind: .ellipse, name: "Dot", rect: CGRect(x: 2000, y: 2000, width: 30, height: 30))
            frame = f.id; inner = a.id; other = b.id; outside = c.id
            d.insert(f, parent: nil, pageIndex: 0)
            d.insert(a, parent: f.id, pageIndex: 0)
            d.insert(b, parent: f.id, pageIndex: 0)
            d.insert(c, parent: nil, pageIndex: 0)
            editor = Editor(document: d)
            editor.viewportSize = CGSize(width: 1000, height: 800)
            editor.camera = Camera(origin: .zero, zoom: 1)
        }

        func payload(of ids: [UUID]) -> ClipboardPayload {
            editor.selection = Set(ids)
            return editor.clipboardPayload()!
        }
    }

    // MARK: Paste modes

    @Test func pasteIntoSelectedFrameKeepsVisiblePosition() {
        let f = Fixture()
        let p = f.payload(of: [f.inner])
        f.editor.selection = [f.frame]
        f.editor.pastePayload(p)
        let new = f.editor.selection.first!
        #expect(new != f.inner)
        #expect(f.doc.nodes[new]!.parentID == f.frame)
        #expect(f.doc.nodes[new]!.rect == f.doc.nodes[f.inner]!.rect)
        #expect(f.doc.nodes[f.frame]!.childIDs.last == new)
    }

    @Test func pasteCentersInViewWhenOriginIsOffscreen() {
        let f = Fixture()
        let p = f.payload(of: [f.outside])
        f.editor.selection = []
        f.editor.pastePayload(p)
        let n = f.doc.nodes[f.editor.selection.first!]!
        #expect(n.parentID == nil)
        #expect(n.center == CGPoint(x: 500, y: 400))
    }

    @Test func pasteInPlaceKeepsExactCoordinates() {
        let f = Fixture()
        let p = f.payload(of: [f.outside])
        f.editor.selection = []
        f.editor.pastePayload(p, mode: .inPlace)
        let n = f.doc.nodes[f.editor.selection.first!]!
        #expect(n.rect == CGRect(x: 2000, y: 2000, width: 30, height: 30))
    }

    @Test func pasteIntoFrameCentersWhenOriginIsOutsideIt() {
        let f = Fixture()
        let p = f.payload(of: [f.outside])
        f.editor.selection = [f.frame]
        f.editor.pastePayload(p)
        let n = f.doc.nodes[f.editor.selection.first!]!
        #expect(n.parentID == f.frame && n.center == f.doc.nodes[f.frame]!.center)
    }

    @Test func pasteAfterSelectedChildLandsRightAboveIt() {
        let f = Fixture()
        let p = f.payload(of: [f.outside])
        f.editor.selection = [f.inner]
        f.editor.pastePayload(p, mode: .inPlace)
        let new = f.editor.selection.first!
        #expect(f.doc.nodes[new]!.parentID == f.frame)
        #expect(f.doc.nodes[f.frame]!.childIDs == [f.inner, new, f.other])
    }

    @Test func pasteIntoAutoLayoutFrameInsertsAfterSelectedChild() {
        var af = AutoLayoutTests.Fixture(sizes: [AutoLayoutTests.a, AutoLayoutTests.b, AutoLayoutTests.c])
        af.solve()
        let e = Editor(document: af.doc)
        e.viewportSize = CGSize(width: 1000, height: 800)
        e.selection = [af.kids[2]]
        let p = e.clipboardPayload()!
        e.selection = [af.kids[0]]
        e.pastePayload(p)
        let new = e.selection.first!
        #expect(e.document.nodes[af.frame]!.childIDs == [af.kids[0], new, af.kids[1], af.kids[2]])
        // The layout reflowed with the new child in the flow.
        #expect(e.document.nodes[new]!.x == e.document.nodes[af.kids[0]]!.rect.maxX + e.document.nodes[af.frame]!.autoLayout!.gap)
    }

    @Test func pasteToReplaceKeepsParentAndZOrder() {
        let f = Fixture()
        let p = f.payload(of: [f.outside])
        f.editor.selection = [f.inner]
        let target = f.doc.nodes[f.inner]!.center
        f.editor.pastePayload(p, mode: .replace)
        let new = f.editor.selection.first!
        #expect(f.doc.nodes[f.inner] == nil)
        #expect(f.doc.nodes[new]!.kind == .ellipse && f.doc.nodes[new]!.center == target)
        #expect(f.doc.nodes[f.frame]!.childIDs == [new, f.other])
    }

    @Test func pasteToReplaceHandlesEachSelectedLayer() {
        let f = Fixture()
        let p = f.payload(of: [f.outside])
        f.editor.selection = [f.inner, f.other]
        f.editor.pastePayload(p, mode: .replace)
        #expect(f.editor.selection.count == 2)
        let kids = f.doc.nodes[f.frame]!.childIDs
        #expect(kids.count == 2 && kids.allSatisfy { f.doc.nodes[$0]!.kind == .ellipse })
        #expect(Set(kids) == f.editor.selection)
    }

    // MARK: Properties

    @Test func copyAndPasteProperties() throws {
        let f = Fixture()
        f.editor.selection = [f.inner]
        let props = try #require(f.editor.propertiesPayload())
        // Round trip through the pasteboard encoding.
        let decoded = try JSONDecoder().decode(PropertiesPayload.self, from: JSONEncoder().encode(props))
        f.editor.selection = [f.other, f.outside]
        f.editor.applyProperties(decoded)
        for id in [f.other, f.outside] {
            let n = f.doc.nodes[id]!
            #expect(n.fills.map(\.color) == f.doc.nodes[f.inner]!.fills.map(\.color))
            #expect(n.strokes.count == 1 && n.strokes[0].width == 2 && n.strokes[0].align == .outside && n.strokes[0].dash == 4 && n.strokes[0].cap == .round)
            #expect(n.shadows.count == 1 && n.opacity == 0.5 && n.blendMode == .multiply && n.cornerRadius == 6)
        }
        #expect(f.doc.nodes[f.other]!.strokes[0].id != f.doc.nodes[f.inner]!.strokes[0].id)
    }

    @Test func pastePropertiesIsOneUndoStep() {
        let undo = UndoManager()
        undo.groupsByEvent = false
        let f = Fixture()
        f.editor.undoManager = undo
        f.editor.selection = [f.inner]
        let props = f.editor.propertiesPayload()!
        f.editor.selection = [f.other, f.outside]
        undo.beginUndoGrouping()
        f.editor.applyProperties(props)
        undo.endUndoGrouping()
        #expect(f.doc.nodes[f.other]!.opacity == 0.5)
        undo.undo()
        #expect(f.doc.nodes[f.other]!.opacity == 1 && f.doc.nodes[f.outside]!.opacity == 1)
    }

    @Test func textStyleCopiesAndClearsRuns() {
        let f = Fixture()
        var d = f.editor.document
        var t1 = Node(kind: .text, name: "A", rect: CGRect(x: 0, y: 0, width: 80, height: 20))
        t1.text = "Hello"; t1.textStyle = TextStyle(fontSize: 30, weight: 700); t1.fills = [Paint(.black)]
        var t2 = Node(kind: .text, name: "B", rect: CGRect(x: 0, y: 50, width: 80, height: 20))
        t2.text = "World"; t2.textStyle = TextStyle(); t2.textRuns = [TextRun(length: 2)]
        d.insert(t1, parent: nil, pageIndex: 0)
        d.insert(t2, parent: nil, pageIndex: 0)
        let e = Editor(document: d)
        e.selection = [t1.id]
        let props = e.propertiesPayload()!
        e.selection = [t2.id, f.inner]
        e.applyProperties(props)
        let n = e.document.nodes[t2.id]!
        #expect(n.textStyle?.fontSize == 30 && n.textStyle?.weight == 700 && n.textRuns == nil)
        #expect(n.text == "World")
        // A shape doesn't take a text style.
        #expect(e.document.nodes[f.inner]!.textStyle == nil)
    }

    @Test func propertiesCarryStylesAcrossDocuments() throws {
        var d = DesignDocument()
        let style = ColorStyle(name: "Brand", color: RGBA(hex: "00FF00")!)
        d.styles.colors.append(style)
        var a = Node(kind: .rectangle, name: "A", rect: CGRect(x: 0, y: 0, width: 10, height: 10))
        var p = Paint(style.color); p.styleID = style.id
        a.fills = [p]
        d.insert(a, parent: nil, pageIndex: 0)
        let src = Editor(document: d)
        src.selection = [a.id]
        let data = try JSONEncoder().encode(src.propertiesPayload()!)

        let dst = Fixture()
        dst.editor.selection = [dst.other]
        dst.editor.applyProperties(try JSONDecoder().decode(PropertiesPayload.self, from: data))
        #expect(dst.doc.styles.colors.contains { $0.id == style.id })
        #expect(dst.doc.nodes[dst.other]!.fills.first?.styleID == style.id)
    }

    // MARK: Selection commands

    @Test func selectAllWorksInTheSelectionsParent() {
        let f = Fixture()
        f.editor.selection = [f.inner]
        f.editor.selectAll()
        #expect(f.editor.selection == [f.inner, f.other])
        f.editor.selection = []
        f.editor.selectAll()
        #expect(f.editor.selection == [f.frame, f.outside])
    }

    @Test func selectInverseAndNone() {
        let f = Fixture()
        f.editor.selection = [f.inner]
        f.editor.selectInverse()
        #expect(f.editor.selection == [f.other])
        f.editor.selectNone()
        #expect(f.editor.selection.isEmpty)
    }

    @Test func selectSameFillStrokeEffectAndMatching() {
        let f = Fixture()
        f.editor.selection = [f.inner]
        f.editor.selectSameFill()
        #expect(f.editor.selection == [f.inner, f.other])
        f.editor.selection = [f.inner]
        f.editor.selectSameStroke()
        #expect(f.editor.selection == [f.inner])
        f.editor.selectSameEffect()
        #expect(f.editor.selection == [f.inner])
        f.editor.selection = [f.other]
        f.editor.selectAllMatching()
        #expect(f.editor.selection == [f.inner, f.other])
        f.editor.selection = [f.outside]
        f.editor.selectAllMatching()
        #expect(f.editor.selection == [f.outside])
    }

    @Test func selectSameFont() {
        var d = DesignDocument()
        var ids: [UUID] = []
        for (i, size) in [14.0, 14, 20].enumerated() {
            var t = Node(kind: .text, name: "T\(i)", rect: CGRect(x: 0, y: CGFloat(i) * 30, width: 50, height: 20))
            t.text = "x"; t.textStyle = TextStyle(fontSize: size)
            ids.append(t.id)
            d.insert(t, parent: nil, pageIndex: 0)
        }
        let e = Editor(document: d)
        e.selection = [ids[0]]
        e.selectSameFont()
        #expect(e.selection == [ids[0], ids[1]])
    }

    @Test func selectSameInstance() {
        let c = ComponentTests.Fixture()
        c.editor.insertInstance(of: c.main)
        let first = c.editor.selection.first!
        c.editor.insertInstance(of: c.main)
        let second = c.editor.selection.first!
        c.editor.selection = [first]
        c.editor.selectSameInstance()
        #expect(c.editor.selection == [first, second])
        // From the main component, and from a layer inside an instance.
        c.editor.selection = [c.main]
        c.editor.selectSameInstance()
        #expect(c.editor.selection == [first, second])
        c.editor.selection = [c.editor.document.nodes[second]!.childIDs[0]]
        c.editor.selectSameInstance()
        #expect(c.editor.selection == [first, second])
    }

    @Test func parentChildrenAndSiblingCycling() {
        let f = Fixture()
        f.editor.selection = [f.frame]
        f.editor.selectChildren()
        #expect(f.editor.selection == [f.inner, f.other])
        f.editor.selectParent()
        #expect(f.editor.selection == [f.frame])
        // Layer list order is top first: outside, frame (root), then inner/other.
        f.editor.selection = [f.other]
        f.editor.selectSibling(forward: true)
        #expect(f.editor.selection == [f.inner])
        f.editor.selectSibling(forward: true)
        #expect(f.editor.selection == [f.other], "wraps around")
        f.editor.selectSibling(forward: false)
        #expect(f.editor.selection == [f.inner] || f.editor.selection == [f.other])
        f.editor.selection = []
        f.editor.selectSibling(forward: true)
        #expect(f.editor.selection == [f.outside], "starts at the top of the layer list")
    }

    // MARK: Smart duplicate

    @Test func duplicateRepeatsTheMovedOffset() {
        let f = Fixture()
        f.editor.selection = [f.inner]
        let origin = f.doc.nodes[f.inner]!.origin
        f.editor.duplicateSelection()
        let first = f.editor.selection.first!
        #expect(f.doc.nodes[first]!.origin == CGPoint(x: origin.x + 10, y: origin.y + 10))
        // Move the copy, then duplicate again: the same step repeats.
        f.editor.perform("move") { $0.translate(first, dx: 50, dy: 0) }
        let moved = f.doc.nodes[first]!.origin
        f.editor.duplicateSelection()
        let second = f.editor.selection.first!
        #expect(second != first)
        #expect(f.doc.nodes[second]!.origin == CGPoint(x: moved.x + 60, y: moved.y + 10))
        f.editor.duplicateSelection()
        let third = f.editor.selection.first!
        #expect(f.doc.nodes[third]!.origin == CGPoint(x: moved.x + 120, y: moved.y + 20))
        // A different selection starts over.
        f.editor.selection = [f.other]
        let o = f.doc.nodes[f.other]!.origin
        f.editor.duplicateSelection()
        #expect(f.doc.nodes[f.editor.selection.first!]!.origin == CGPoint(x: o.x + 10, y: o.y + 10))
    }
}

private extension Node {
    var origin: CGPoint { CGPoint(x: x, y: y) }
}
