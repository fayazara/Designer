import AppKit
import Foundation
import Testing
@testable import DesignerRendering

@MainActor
struct ComponentTests {
    /// An editor with a main component "Card" (frame 200×100 at 0,0) holding a rect and a text.
    struct Fixture {
        let editor: Editor
        let main: UUID, rect: UUID, text: UUID

        init() {
            var doc = DesignDocument()
            var f = Node(kind: .frame, name: "Card", rect: CGRect(x: 0, y: 0, width: 200, height: 100))
            f.fills = [Paint(.white)]
            f.isComponent = true
            var r = Node(kind: .rectangle, name: "Bg", rect: CGRect(x: 10, y: 20, width: 50, height: 40))
            r.fills = [Paint(RGBA(hex: "FF0000")!)]
            var t = Node(kind: .text, name: "Label", rect: CGRect(x: 70, y: 30, width: 60, height: 20))
            t.text = "Hello"; t.textStyle = TextStyle(); t.fills = [Paint(.black)]
            main = f.id; rect = r.id; text = t.id
            doc.insert(f, parent: nil, pageIndex: 0)
            doc.insert(r, parent: f.id, pageIndex: 0)
            doc.insert(t, parent: f.id, pageIndex: 0)
            editor = Editor(document: doc)
        }

        var doc: DesignDocument { editor.document }

        /// Inserts an instance and moves it to (500, 300). Returns (root, layer for rect, layer for text).
        func instance() -> (root: UUID, rect: UUID, text: UUID) {
            editor.insertInstance(of: main)
            let root = editor.selection.first!
            editor.perform("move") { $0.translate(root, dx: 500 - $0.nodes[root]!.x, dy: 300 - $0.nodes[root]!.y) }
            let kids = editor.document.nodes[root]!.childIDs
            let r = kids.first { editor.document.nodes[$0]?.sourceID == rect }!
            let t = kids.first { editor.document.nodes[$0]?.sourceID == text }!
            return (root, r, t)
        }
    }

    @Test func instanceMirrorsMain() {
        let f = Fixture()
        let i = f.instance()
        let root = f.doc.nodes[i.root]!
        #expect(root.componentID == f.main && root.isComponent == nil)
        #expect(f.doc.nodes[i.rect]!.x == 510 && f.doc.nodes[i.rect]!.y == 320)
        #expect(f.doc.nodes[i.text]!.text == "Hello")
    }

    @Test func mainEditsPropagate() {
        let f = Fixture()
        let i = f.instance()
        f.editor.update([f.rect], key: "", name: "Fill") { $0.fills = [Paint(RGBA(hex: "00FF00")!)] }
        #expect(f.doc.nodes[i.rect]!.fills == f.doc.nodes[f.rect]!.fills)
        f.editor.update([f.rect], key: "k", name: "Move") { $0.x += 5 }
        #expect(f.doc.nodes[i.rect]!.x == 515)
        // New layers in the main appear in the instance; deleted ones go.
        let extra = Node(kind: .ellipse, name: "Dot", rect: CGRect(x: 150, y: 10, width: 10, height: 10))
        f.editor.perform("add") { $0.insert(extra, parent: f.main, pageIndex: 0) }
        #expect(f.doc.nodes[i.root]!.childIDs.count == 3)
        f.editor.perform("del") { $0.delete(f.text) }
        #expect(f.doc.nodes[i.root]!.childIDs.count == 2)
        #expect(f.doc.nodes[i.text] == nil)
    }

    @Test func gestureEditsPropagateAndUndoSafe() {
        let f = Fixture()
        let i = f.instance()
        f.editor.beginGesture()
        f.editor.updateInGesture(affecting: [f.rect]) { $0.nodes[f.rect]?.width = 90 }
        #expect(f.doc.nodes[i.rect]!.width == 90)
        f.editor.cancelGesture()
        #expect(f.doc.nodes[i.rect]!.width == 50)
    }

    @Test func overridesSurviveMainUpdates() {
        let f = Fixture()
        let i = f.instance()
        let blue = [Paint(RGBA(hex: "0000FF")!)]
        f.editor.update([i.rect], key: "", name: "Fill") { $0.fills = blue }
        f.editor.update([i.text], key: "", name: "Text") { $0.text = "Custom" }
        f.editor.update([i.text], key: "", name: "Hide") { $0.isVisible = false }
        #expect(f.doc.nodes[i.rect]!.overrides == [.fills])
        #expect(Set(f.doc.nodes[i.text]!.overrides ?? []) == [.text, .visible])
        // Change the main: untouched properties follow, overridden ones stay.
        f.editor.update([f.rect], key: "", name: "Main") { $0.fills = [Paint(.black)]; $0.cornerRadius = 6 }
        f.editor.update([f.text], key: "", name: "Main") { $0.text = "Changed"; $0.name = "Title" }
        #expect(f.doc.nodes[i.rect]!.fills == blue)
        #expect(f.doc.nodes[i.rect]!.cornerRadius == 6)
        #expect(f.doc.nodes[i.text]!.text == "Custom")
        #expect(f.doc.nodes[i.text]!.isVisible == false)
        #expect(f.doc.nodes[i.text]!.name == "Title")
    }

    @Test func strokesAndEffectsOverride() {
        let f = Fixture()
        let i = f.instance()
        f.editor.update([i.rect], key: "", name: "S") { $0.strokes = [Stroke()]; $0.shadows = [Shadow()] }
        #expect(Set(f.doc.nodes[i.rect]!.overrides ?? []) == [.strokes, .effects])
        f.editor.update([f.rect], key: "", name: "M") { $0.strokes = []; $0.shadows = [] }
        #expect(f.doc.nodes[i.rect]!.strokes.count == 1)
        #expect(f.doc.nodes[i.rect]!.shadows.count == 1)
    }

    @Test func resetAllOverrides() {
        let f = Fixture()
        let i = f.instance()
        f.editor.update([i.rect], key: "", name: "Fill") { $0.fills = [Paint(RGBA(hex: "0000FF")!)] }
        f.editor.update([i.text], key: "", name: "Text") { $0.text = "Custom" }
        f.editor.selection = [i.root]
        f.editor.resetAllOverrides()
        #expect(f.doc.nodes[i.rect]!.fills == f.doc.nodes[f.rect]!.fills)
        #expect(f.doc.nodes[i.text]!.text == "Hello")
        #expect(f.doc.nodes[i.rect]!.overrides == nil)
    }

    @Test func detachMakesPlainFrame() {
        let f = Fixture()
        let i = f.instance()
        f.editor.selection = [i.rect]   // detaching from a layer inside works too
        f.editor.detachInstance()
        #expect(f.doc.nodes[i.root]!.componentID == nil)
        #expect(f.doc.nodes[i.rect]!.sourceID == nil)
        f.editor.update([f.rect], key: "", name: "Main") { $0.fills = [Paint(.black)] }
        #expect(f.doc.nodes[i.rect]!.fills != f.doc.nodes[f.rect]!.fills)
        #expect(f.doc.nodes[i.root]!.kind == .frame)
    }

    @Test func deletingMainDetachesInstances() {
        let f = Fixture()
        let i = f.instance()
        f.editor.selection = [f.main]
        f.editor.deleteSelection()
        #expect(f.doc.nodes[i.root]!.componentID == nil)
        #expect(f.doc.nodes[i.root]!.childIDs.count == 2, "the instance keeps rendering from its own copy")
    }

    @Test func resizeKeepsTopLeftOffsets() {
        let f = Fixture()
        let i = f.instance()
        f.editor.perform("resize") { doc in
            guard var n = doc.nodes[i.root] else { return }
            n.width = 400; n.height = 300
            doc.nodes[i.root] = n
        }
        #expect(f.doc.nodes[i.rect]!.x == 510)
        f.editor.update([f.rect], key: "", name: "Main") { $0.x += 1 }
        #expect(f.doc.nodes[i.rect]!.x == 511)
        #expect(f.doc.nodes[i.root]!.width == 400, "a resized instance keeps its size")
        f.editor.update([f.main], key: "", name: "Main") { $0.width = 300 }
        #expect(f.doc.nodes[i.root]!.width == 400)
    }

    @Test func resizedInstanceFollowsConstraints() {
        let f = Fixture()
        f.editor.update([f.rect], key: "", name: "Pin") { $0.constraints = NodeConstraints(horizontal: .end, vertical: .both) }
        let i = f.instance()
        f.editor.perform("resize") { doc in
            guard var n = doc.nodes[i.root] else { return }
            n.width = 400; n.height = 300
            doc.nodes[i.root] = n
        }
        // Main: rect at x 10…60 in a 200 wide frame (140 from the right), y 20…60 in 100 high (40 from the bottom).
        let r = f.doc.nodes[i.rect]!
        #expect(abs(r.x - (500 + 400 - 140 - 50)) < 1e-6)
        #expect(abs(r.y - 320) < 1e-6 && abs(r.height - 240) < 1e-6)
        // A main edit re-syncs and still honours the constraints.
        f.editor.update([f.rect], key: "", name: "Main") { $0.fills = [Paint(.black)] }
        #expect(abs(f.doc.nodes[i.rect]!.x - 710) < 1e-6)
        // The main itself is untouched.
        #expect(f.doc.nodes[f.rect]!.x == 10)
    }

    @Test func unresizedInstanceFollowsMainSize() {
        let f = Fixture()
        let i = f.instance()
        f.editor.update([f.main], key: "", name: "Main") { $0.width = 300 }
        #expect(f.doc.nodes[i.root]!.width == 300)
    }

    @Test func autoLayoutInsideInstance() {
        let f = Fixture()
        f.editor.perform("al") { doc in
            var m = doc.nodes[f.main]!
            var l = AutoLayout(); l.gap = 10; l.paddingLeft = 5; l.paddingTop = 5
            m.autoLayout = l
            doc.nodes[f.main] = m
        }
        let i = f.instance()
        let r = f.doc.nodes[i.rect]!, t = f.doc.nodes[i.text]!
        #expect(r.x == 505 && r.y == 305)
        #expect(abs(t.x - (r.rect.maxX + 10)) < 1e-6, "r=\(r.rect) t=\(t.rect) main=\(f.doc.nodes[f.rect]!.rect) \(f.doc.nodes[f.text]!.rect)")
        // Overriding the text makes the layout reflow in the instance only.
        f.editor.update([i.text], key: "", name: "T") { $0.text = "A much longer label here" }
        let t2 = f.doc.nodes[i.text]!
        #expect(t2.width > t.width)
        #expect(abs(t2.x - 565) < 1e-6)
    }

    @Test func createComponentFromSelection() {
        let editor = Editor()
        var a = Node(kind: .rectangle, name: "A", rect: CGRect(x: 0, y: 0, width: 10, height: 10))
        a.fills = [Paint(.black)]
        let b = Node(kind: .rectangle, name: "B", rect: CGRect(x: 30, y: 0, width: 10, height: 10))
        editor.perform("add") { $0.insert(a, parent: nil, pageIndex: 0); $0.insert(b, parent: nil, pageIndex: 0) }
        editor.selection = [a.id, b.id]
        editor.createComponent()
        let main = editor.selection.first!
        #expect(editor.document.nodes[main]!.isMainComponent)
        #expect(editor.document.nodes[main]!.childIDs.count == 2)
        // A plain frame is flagged in place.
        let frame = Node(kind: .frame, name: "F", rect: CGRect(x: 100, y: 0, width: 50, height: 50))
        editor.perform("f") { $0.insert(frame, parent: nil, pageIndex: 0) }
        editor.selection = [frame.id]
        editor.createComponent()
        #expect(editor.document.nodes[frame.id]!.isMainComponent)
        #expect(editor.componentItems.count == 2)
    }

    @Test func duplicatingMainMakesInstance() {
        let f = Fixture()
        f.editor.selection = [f.main]
        f.editor.duplicateSelection()
        let copy = f.editor.selection.first!
        #expect(f.doc.nodes[copy]!.componentID == f.main)
        #expect(f.doc.nodes[copy]!.isComponent == nil)
        #expect(f.doc.nodes[copy]!.childIDs.allSatisfy { f.doc.nodes[$0]?.sourceID != nil })
    }

    @Test func duplicatingInstanceKeepsLinkAndOverrides() {
        let f = Fixture()
        let i = f.instance()
        f.editor.update([i.text], key: "", name: "T") { $0.text = "Mine" }
        f.editor.selection = [i.root]
        f.editor.duplicateSelection()
        let copy = f.editor.selection.first!
        #expect(f.doc.nodes[copy]!.componentID == f.main)
        let t = f.doc.nodes[copy]!.childIDs.first { f.doc.nodes[$0]?.sourceID == f.text }!
        #expect(f.doc.nodes[t]!.text == "Mine")
        f.editor.update([f.rect], key: "", name: "M") { $0.cornerRadius = 9 }
        #expect(f.doc.nodes.values.filter { $0.componentID == f.main }.count == 2)
        #expect(f.doc.nodes.values.filter { $0.sourceID == f.rect }.allSatisfy { $0.cornerRadius == 9 })
    }

    @Test func pasteKeepsLink() {
        let f = Fixture()
        let i = f.instance()
        f.editor.selection = [i.root]
        f.editor.copySelection()
        f.editor.paste()
        let pasted = f.editor.selection.first!
        #expect(pasted != i.root)
        #expect(f.doc.nodes[pasted]!.componentID == f.main)
        f.editor.selection = [f.main]
        f.editor.copySelection()
        f.editor.paste()
        let fromMain = f.editor.selection.first!
        #expect(f.doc.nodes[fromMain]!.componentID == f.main, "pasting a main makes an instance")
    }

    @Test func saveRoundTripKeepsLinks() throws {
        let f = Fixture()
        let i = f.instance()
        f.editor.update([i.rect], key: "", name: "Fill") { $0.fills = [Paint(RGBA(hex: "0000FF")!)] }
        let data = try JSONEncoder().encode(f.doc)
        let back = try JSONDecoder().decode(DesignDocument.self, from: data)
        #expect(back.nodes[f.main]!.isMainComponent)
        #expect(back.nodes[i.root]!.componentID == f.main)
        #expect(back.nodes[i.rect]!.sourceID == f.rect)
        #expect(back.nodes[i.rect]!.overrides == [.fills])
        // Reopening and editing the main still propagates.
        let reopened = Editor(document: back)
        reopened.update([f.rect], key: "", name: "M") { $0.cornerRadius = 4 }
        #expect(reopened.document.nodes[i.rect]!.cornerRadius == 4)
        #expect(reopened.document.nodes[i.rect]!.fills == [Paint(RGBA(hex: "0000FF")!)] || reopened.document.nodes[i.rect]!.hasOverride(.fills))
    }

    @Test func oldDocumentsDecode() throws {
        let doc = DesignDocument()
        let data = try JSONEncoder().encode(doc)
        #expect(try JSONDecoder().decode(DesignDocument.self, from: data).pages.count == 1)
    }

    @Test func hidingInstanceLayerInsteadOfDeleting() {
        let f = Fixture()
        let i = f.instance()
        f.editor.selection = [i.text]
        f.editor.deleteSelection()
        #expect(f.doc.nodes[i.text]?.isVisible == false)
        #expect(f.doc.nodes[i.text]?.hasOverride(.visible) == true)
    }
}
