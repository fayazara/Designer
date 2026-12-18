import Foundation
import Testing
@testable import DesignerRendering

/// Shared colour, text and effect styles: propagation, detaching, deletion, copy/paste between
/// documents, undo and old files.
@Suite(.serialized)
struct StylesTests {
    let undo = UndoManager()

    struct Fixture {
        let editor: Editor
        let a: UUID, b: UUID, label: UUID
    }

    func fixture(undoable: Bool = false) -> Fixture {
        var doc = DesignDocument()
        var a = Node(kind: .rectangle, name: "A", rect: CGRect(x: 0, y: 0, width: 40, height: 40))
        a.fills = [Paint(RGBA(1, 0, 0))]
        a.strokes = [Stroke(color: .black, width: 2)]
        var b = Node(kind: .rectangle, name: "B", rect: CGRect(x: 60, y: 0, width: 40, height: 40))
        b.fills = [Paint(RGBA(1, 0, 0))]
        var label = Node(kind: .text, name: "Label", rect: CGRect(x: 0, y: 80, width: 100, height: 20))
        label.text = "Hello"
        label.textStyle = TextStyle()
        label.fills = [Paint(.black)]
        TextLayout.fit(&label)
        for n in [a, b, label] { doc.insert(n, parent: nil, pageIndex: 0) }
        let e = Editor(document: doc)
        if undoable {
            undo.groupsByEvent = false
            e.undoManager = undo
        }
        return Fixture(editor: e, a: a.id, b: b.id, label: label.id)
    }

    func step(_ e: Editor, _ body: () -> Void) {
        e.undoManager?.beginUndoGrouping()
        body()
        e.undoManager?.endUndoGrouping()
    }

    // MARK: Colour

    @Test func colorStyleLinksAndPropagatesToEveryUser() throws {
        let f = fixture(), e = f.editor
        e.selection = [f.a]
        let id = try #require(e.createColorStyleFromFill(0, name: "Brand/Primary"))
        #expect(e.document.nodes[f.a]!.fills[0].styleID == id)
        e.selection = [f.b]
        e.applyColorStyle(id, toFill: 0)
        e.applyColorStyle(id, toStroke: 0) // no stroke on B: ignored
        e.selection = [f.a]
        e.applyColorStyle(id, toStroke: 0)

        let blue = RGBA(0, 0, 1)
        e.updateColorStyle(id, color: blue)
        #expect(e.document.nodes[f.a]!.fills[0].color == blue)
        #expect(e.document.nodes[f.b]!.fills[0].color == blue)
        #expect(e.document.nodes[f.a]!.strokes[0].color == blue)
        #expect(e.document.users(ofStyle: id).count == 2)
    }

    @Test func styleEditIsOneUndoStep() throws {
        let f = fixture(undoable: true), e = f.editor
        e.selection = [f.a, f.b]
        var made: UUID?
        step(e) { made = e.createColorStyleFromFill(0, name: "Red") }
        let id = try #require(made)
        let red = RGBA(1, 0, 0)
        step(e) { e.updateColorStyle(id, color: RGBA(0, 1, 0)) }
        #expect(e.document.nodes[f.b]!.fills[0].color == RGBA(0, 1, 0))
        e.undoManager?.undo()
        #expect(e.document.nodes[f.a]!.fills[0].color == red)
        #expect(e.document.nodes[f.b]!.fills[0].color == red)
        #expect(e.document.styles.colors.first?.color == red)
        e.undoManager?.redo()
        #expect(e.document.nodes[f.b]!.fills[0].color == RGBA(0, 1, 0))
    }

    @Test func detachKeepsValueAndStopsFollowing() throws {
        let f = fixture(), e = f.editor
        e.selection = [f.a, f.b]
        let id = try #require(e.createColorStyleFromFill(0, name: "Red"))
        e.selection = [f.a]
        e.detachFillStyle(0)
        e.updateColorStyle(id, color: RGBA(0, 0, 1))
        #expect(e.document.nodes[f.a]!.fills[0].styleID == nil)
        #expect(e.document.nodes[f.a]!.fills[0].color == RGBA(1, 0, 0))
        #expect(e.document.nodes[f.b]!.fills[0].color == RGBA(0, 0, 1))
    }

    @Test func deletingAStyleDetachesUsersWithTheirLastValue() throws {
        let f = fixture(undoable: true), e = f.editor
        e.selection = [f.a, f.b]
        var made: UUID?
        step(e) { made = e.createColorStyleFromFill(0, name: "Red") }
        let id = try #require(made)
        step(e) { e.updateColorStyle(id, color: RGBA(0, 1, 0)) }
        step(e) { e.deleteStyle(id) }
        #expect(e.document.styles.colors.isEmpty)
        for n in [f.a, f.b] {
            #expect(e.document.nodes[n]!.fills[0].styleID == nil)
            #expect(e.document.nodes[n]!.fills[0].color == RGBA(0, 1, 0))
        }
        e.undoManager?.undo()
        #expect(e.document.styles.colors.count == 1)
        #expect(e.document.nodes[f.a]!.fills[0].styleID == id)
    }

    @Test func renameAndGroupNames() throws {
        let f = fixture(), e = f.editor
        let id = e.addColorStyle(name: "Brand/Primary")
        #expect(StyleName.split("Brand/Primary") == (group: "Brand", leaf: "Primary"))
        #expect(StyleName.split("A/B/C") == (group: "A/B", leaf: "C"))
        #expect(StyleName.split("Plain") == (group: nil, leaf: "Plain"))
        e.renameStyle(id, to: "  Brand/Accent ")
        #expect(e.document.styles.colors[0].name == "Brand/Accent")
        e.renameStyle(id, to: "   ")
        #expect(e.document.styles.colors[0].name == "Brand/Accent")
        #expect(StyleName.unique("Color", among: ["Color 1", "Color 2"]) == "Color 3")
    }

    // MARK: Text

    @Test func textStylePropagatesAndRefitsText() throws {
        let f = fixture(), e = f.editor
        e.selection = [f.label]
        let id = try #require(e.createTypeStyleFromSelection(name: "Body"))
        let narrow = e.document.nodes[f.label]!.width
        e.updateTypeStyle(id) { $0.fontSize = 48; $0.weight = 700 }
        let n = e.document.nodes[f.label]!
        #expect(n.textStyle?.fontSize == 48 && n.textStyle?.weight == 700)
        #expect(n.width > narrow, "auto-width text refits to the new size")
        // Layer-level properties stay with the layer.
        e.selection = [f.label]
        e.updateSelection(key: "", name: "Align") { $0.textStyle?.align = .center; $0.textStyle?.italic = true }
        e.updateTypeStyle(id) { $0.fontSize = 20 }
        #expect(e.document.nodes[f.label]!.textStyle?.align == .center)
        #expect(e.document.nodes[f.label]!.textStyle?.italic == true)
        #expect(e.document.nodes[f.label]!.textStyle?.fontSize == 20)
    }

    @Test func applyAndDetachTextStyle() throws {
        let f = fixture(), e = f.editor
        let id = e.addTypeStyle(name: "Title", from: { var s = TextStyle(); s.fontSize = 32; s.weight = 700; s.lineHeight = 1.2; return s }())
        e.selection = [f.label]
        e.applyTypeStyle(id)
        var n = e.document.nodes[f.label]!
        #expect(n.textStyleID == id && n.textStyle?.fontSize == 32 && n.textStyle?.lineHeight == 1.2)
        e.detachTypeStyle()
        e.updateTypeStyle(id) { $0.fontSize = 10 }
        n = e.document.nodes[f.label]!
        #expect(n.textStyleID == nil && n.textStyle?.fontSize == 32)
    }

    // MARK: Effects

    @Test func effectStylePropagates() throws {
        let f = fixture(), e = f.editor
        e.updateSelection(key: "", name: "x") { _ in }
        e.selection = [f.a]
        e.updateSelection(key: "", name: "Shadow") { $0.shadows = [Shadow(x: 0, y: 4, blur: 8)]; $0.layerBlur = Blur(radius: 3) }
        let id = try #require(e.createEffectStyleFromSelection(name: "Elevation/Low"))
        e.selection = [f.b]
        e.applyEffectStyle(id)
        #expect(e.document.nodes[f.b]!.shadows.count == 1 && e.document.nodes[f.b]!.layerBlur?.radius == 3)

        e.updateEffectStyle(id) { $0.shadows[0].blur = 30; $0.layerBlur = nil }
        for n in [f.a, f.b] {
            #expect(e.document.nodes[n]!.shadows[0].blur == 30)
            #expect(e.document.nodes[n]!.layerBlur == nil)
        }
        e.selection = [f.b]
        e.detachEffectStyle()
        e.updateEffectStyle(id) { $0.shadows = [] }
        #expect(e.document.nodes[f.a]!.shadows.isEmpty)
        #expect(e.document.nodes[f.b]!.shadows.count == 1)
    }

    // MARK: Documents

    @Test func stylesRoundTripThroughTheFile() throws {
        let f = fixture(), e = f.editor
        e.selection = [f.a]
        let color = try #require(e.createColorStyleFromFill(0, name: "G/Red"))
        e.selection = [f.label]
        let text = try #require(e.createTypeStyleFromSelection(name: "Body"))
        let data = try JSONEncoder().encode(e.document)
        let back = try JSONDecoder().decode(DesignDocument.self, from: data)
        #expect(back.styles == e.document.styles)
        #expect(back.nodes[f.a]!.fills[0].styleID == color)
        #expect(back.nodes[f.label]!.textStyleID == text)
    }

    @Test func oldDocumentsWithoutStylesStillDecode() throws {
        let doc = fixture().editor.document
        // A document with no styles omits the key entirely, like files from before styles existed.
        let data = try JSONEncoder().encode(doc)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["styles"] == nil)
        let back = try JSONDecoder().decode(DesignDocument.self, from: data)
        #expect(back.styles.isEmpty)
        #expect(back.nodes.count == doc.nodes.count)
        // Nodes saved before links existed decode with none.
        let n = try #require(back.nodes[doc.pages[0].rootIDs[0]])
        #expect(n.textStyleID == nil && n.effectStyleID == nil && n.fills[0].styleID == nil && n.strokes[0].styleID == nil)
        // A library with only some lists decodes too.
        let partial = try JSONDecoder().decode(StyleLibrary.self, from: Data(#"{"colors":[]}"#.utf8))
        #expect(partial.isEmpty)
    }

    @Test func pasteCarriesStylesAndDedupesById() throws {
        let src = fixture()
        let e = src.editor
        e.selection = [src.a]
        let id = try #require(e.createColorStyleFromFill(0, name: "Brand/Red"))
        e.updateColorStyle(id, color: RGBA(0, 1, 0))
        let nodes = [e.document.nodes[src.a]!]
        let payload = ClipboardPayload(nodes: nodes, roots: [src.a], assets: [:], styles: e.document.stylesUsed(by: nodes))
        #expect(payload.styles?.colors.count == 1)

        // Round-trips as the clipboard does.
        let wire = try JSONDecoder().decode(ClipboardPayload.self, from: JSONEncoder().encode(payload))

        let dst = Editor(document: DesignDocument())
        dst.pastePayload(wire)
        #expect(dst.document.styles.colors.map(\.id) == [id])
        let pasted = try #require(dst.selectedNodes.first)
        #expect(pasted.fills[0].styleID == id && pasted.fills[0].color == RGBA(0, 1, 0))

        // Pasting again reuses the style instead of duplicating it, and the copy follows edits.
        dst.pastePayload(wire)
        #expect(dst.document.styles.colors.count == 1)
        dst.updateColorStyle(id, color: RGBA(0, 0, 1))
        for n in dst.document.nodes.values { #expect(n.fills[0].color == RGBA(0, 0, 1)) }

        // A document that already has the style (edited there) wins over the pasted value.
        let other = Editor(document: DesignDocument())
        var lib = StyleLibrary()
        lib.colors = [ColorStyle(id: id, name: "Brand/Red", color: RGBA(1, 1, 0))]
        other.perform("Seed") { $0.styles = lib }
        other.pastePayload(wire)
        #expect(other.document.styles.colors.count == 1)
        #expect(other.selectedNodes.first?.fills[0].color == RGBA(1, 1, 0))
    }

    @Test func pastedLinksWithoutAStyleBecomeDetached() throws {
        let src = fixture()
        var n = src.editor.document.nodes[src.a]!
        n.fills[0].styleID = UUID()
        let dst = Editor(document: DesignDocument())
        dst.pastePayload(ClipboardPayload(nodes: [n], roots: [n.id], assets: [:], styles: nil))
        let pasted = try #require(dst.selectedNodes.first)
        #expect(pasted.fills[0].styleID == nil && pasted.fills[0].color == RGBA(1, 0, 0))
    }

    @Test func duplicatesKeepTheirLinks() throws {
        let f = fixture(), e = f.editor
        e.selection = [f.a]
        let id = try #require(e.createColorStyleFromFill(0, name: "Red"))
        let clone = try #require(e.document.cloneSubtree(f.a)).nodes[0]
        #expect(clone.fills[0].styleID == id)
    }
}
