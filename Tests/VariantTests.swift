import AppKit
import Foundation
import Testing
@testable import DesignerRendering

@MainActor
struct VariantTests {
    /// Two frames "A" and "B" (each Bg rect, Label text, Icon rect) combined into a set.
    struct Fixture {
        let editor: Editor
        var set: UUID = UUID()
        var a: UUID = UUID(), b: UUID = UUID()
        var aBg = UUID(), aLabel = UUID(), aIcon = UUID()
        var bBg = UUID(), bLabel = UUID(), bIcon = UUID()

        var doc: DesignDocument { editor.document }

        init() {
            var d = DesignDocument()
            func button(_ name: String, x: Double, color: String) -> (frame: Node, bg: Node, label: Node, icon: Node) {
                var f = Node(kind: .frame, name: name, rect: CGRect(x: x, y: 0, width: 200, height: 100))
                f.fills = [Paint(.white)]
                var bg = Node(kind: .rectangle, name: "Bg", rect: CGRect(x: x + 10, y: 10, width: 180, height: 80))
                bg.fills = [Paint(RGBA(hex: color)!)]
                var label = Node(kind: .text, name: "Label", rect: CGRect(x: x + 20, y: 20, width: 60, height: 20))
                label.text = name; label.textStyle = TextStyle(); label.fills = [Paint(.black)]
                var icon = Node(kind: .rectangle, name: "Icon", rect: CGRect(x: x + 150, y: 30, width: 20, height: 20))
                icon.fills = [Paint(RGBA(hex: "00FF00")!)]
                return (f, bg, label, icon)
            }
            let na = button("A", x: 0, color: "FF0000"), nb = button("B", x: 300, color: "0000FF")
            for n in [na, nb] {
                d.insert(n.frame, parent: nil, pageIndex: 0)
                for c in [n.bg, n.label, n.icon] { d.insert(c, parent: n.frame.id, pageIndex: 0) }
            }
            a = na.frame.id; b = nb.frame.id
            aBg = na.bg.id; aLabel = na.label.id; aIcon = na.icon.id
            bBg = nb.bg.id; bLabel = nb.label.id; bIcon = nb.icon.id
            editor = Editor(document: d)
            editor.selection = [a, b]
            editor.combineAsVariants()
            set = editor.selection.first!
        }

        /// Inserts an instance of `main` at (0, 400) and returns it with its layer ids by source.
        func instance(of main: UUID) -> (root: UUID, layer: (UUID) -> UUID?) {
            editor.insertInstance(of: main)
            let root = editor.selection.first!
            editor.perform("move") { $0.translate(root, dx: 0 - $0.nodes[root]!.x, dy: 400 - $0.nodes[root]!.y) }
            return (root, { src in editor.document.nodes[root]!.childIDs.first { editor.document.nodes[$0]?.sourceID == src } })
        }
    }

    @Test func combineMakesSet() {
        let f = Fixture()
        let set = f.doc.nodes[f.set]!
        #expect(set.isVariantSet && set.kind == .frame)
        #expect(set.childIDs == [f.a, f.b])
        #expect(f.doc.nodes[f.a]!.isMainComponent && f.doc.nodes[f.b]!.isMainComponent)
        #expect(f.doc.nodes[f.a]!.name == "Property 1=A")
        #expect(f.doc.nodes[f.b]!.name == "Property 1=B")
        #expect(set.strokes.isEmpty, "the dashed outline is canvas chrome, not a stroke that would export")
        // The set hugs its variants.
        let u = f.doc.nodes[f.a]!.rect.union(f.doc.nodes[f.b]!.rect)
        #expect(set.rect == u.insetBy(dx: -Components.setPadding, dy: -Components.setPadding))
        #expect(f.doc.nodes[f.aBg]!.parentID == f.a)
    }

    @Test func combineKeepsPropValueNames() {
        var d = DesignDocument()
        for (i, n) in ["Size=Small, State=Hover", "Size=Large, State=Hover"].enumerated() {
            d.insert(Node(kind: .frame, name: n, rect: CGRect(x: Double(i) * 300, y: 0, width: 100, height: 50)), parent: nil, pageIndex: 0)
        }
        let e = Editor(document: d)
        e.selection = Set(d.pages[0].rootIDs)
        e.combineAsVariants()
        let set = e.selection.first!
        #expect(e.document.nodes[set]!.variantProperties == ["Size", "State"])
        let vs = Components.variants(of: set, in: e.document)
        #expect(e.document.nodes[vs[1]]!.variantValues == ["Size": "Large", "State": "Hover"])
        #expect(Components.values(of: "Size", in: set, doc: e.document) == ["Small", "Large"])
    }

    @Test func combineReadsSlashNames() {
        var d = DesignDocument()
        for (i, n) in ["Button/Primary/Large", "Button/Primary/Small", "Button/Ghost"].enumerated() {
            d.insert(Node(kind: .frame, name: n, rect: CGRect(x: Double(i) * 300, y: 0, width: 100, height: 50)), parent: nil, pageIndex: 0)
        }
        let e = Editor(document: d)
        e.selection = Set(d.pages[0].rootIDs)
        e.combineAsVariants()
        let set = e.selection.first!
        #expect(e.document.nodes[set]!.name == "Button")
        #expect(Components.variants(of: set, in: e.document).map { e.document.nodes[$0]!.name } ==
            ["Property 1=Primary, Property 2=Large", "Property 1=Primary, Property 2=Small", "Property 1=Ghost, Property 2=Default"])
    }

    @Test func combineNumbersEqualNames() {
        var d = DesignDocument()
        for i in 0..<2 { d.insert(Node(kind: .frame, name: "Card", rect: CGRect(x: Double(i) * 300, y: 0, width: 100, height: 50)), parent: nil, pageIndex: 0) }
        let e = Editor(document: d)
        e.selection = Set(d.pages[0].rootIDs)
        e.combineAsVariants()
        #expect(Components.values(of: "Property 1", in: e.selection.first!, doc: e.document) == ["Card", "Card 2"])
    }

    @Test func propertiesAndNamesStayInSync() {
        let f = Fixture()
        f.editor.renameVariantProperty(f.set, from: "Property 1", to: "State")
        #expect(f.doc.nodes[f.a]!.name == "State=A")
        f.editor.addVariantProperty(f.set)
        #expect(f.doc.nodes[f.set]!.variantProperties == ["State", "Property 2"])
        #expect(f.doc.nodes[f.b]!.name == "State=B, Property 2=Default")
        f.editor.setVariantValue(f.b, "Property 2", to: "Big")
        #expect(f.doc.nodes[f.b]!.name == "State=B, Property 2=Big")
        // Typing a name edits the values.
        f.editor.rename(f.a, to: "State=Rest, Property 2=Big")
        #expect(f.doc.nodes[f.a]!.variantValues == ["State": "Rest", "Property 2": "Big"])
        f.editor.removeVariantProperty(f.set, "Property 2")
        #expect(f.doc.nodes[f.a]!.name == "State=Rest")
        #expect(f.doc.nodes[f.b]!.variantValues == ["State": "B"])
    }

    @Test func addVariantDuplicatesInsideSet() {
        let f = Fixture()
        f.editor.selection = [f.b]
        f.editor.addVariant()
        let made = f.editor.selection.first!
        #expect(f.doc.nodes[made]!.parentID == f.set && f.doc.nodes[made]!.isMainComponent)
        #expect(f.doc.nodes[made]!.childIDs.count == 3)
        #expect(f.doc.nodes[made]!.variantValues?["Property 1"] != f.doc.nodes[f.b]!.variantValues?["Property 1"])
        #expect(f.doc.nodes[f.set]!.rect.contains(f.doc.nodes[made]!.rect))
        f.editor.addVariantValue(f.set, to: "Property 1")
        #expect(Components.variants(of: f.set, in: f.doc).count == 4)
        // A lone main becomes a set of two.
        var d = DesignDocument()
        var m = Node(kind: .frame, name: "Solo", rect: CGRect(x: 0, y: 0, width: 50, height: 50)); m.isComponent = true
        d.insert(m, parent: nil, pageIndex: 0)
        let e = Editor(document: d)
        e.selection = [m.id]
        e.addVariant()
        let s = Components.setContaining(e.selection.first!, in: e.document)!
        #expect(Components.variants(of: s, in: e.document).count == 2)
    }

    @Test func variantValueSwapsInstanceKeepingOverrides() {
        let f = Fixture()
        let i = f.instance(of: f.a)
        #expect(f.doc.nodes[i.root]!.name == f.doc.nodes[f.set]!.name)
        let label = i.layer(f.aLabel)!, bg = i.layer(f.aBg)!
        f.editor.update([label], key: "", name: "T") { $0.text = "Mine" }
        f.editor.update([bg], key: "", name: "F") { $0.fills = [Paint(RGBA(hex: "FFFF00")!)] }
        f.editor.update([i.layer(f.aIcon)!], key: "", name: "V") { $0.isVisible = false }
        let before = f.doc.nodes[i.root]!
        f.editor.setInstanceVariant(i.root, "Property 1", to: "B")
        let root = f.doc.nodes[i.root]!
        #expect(root.componentID == f.b)
        #expect(root.x == before.x && root.y == before.y)
        // Overrides moved to the matching layers of the new variant; other layers follow it.
        #expect(i.layer(f.aLabel) == nil)
        let newLabel = i.layer(f.bLabel)!, newBg = i.layer(f.bBg)!, newIcon = i.layer(f.bIcon)!
        #expect(f.doc.nodes[newLabel]!.text == "Mine")
        // The variants' backgrounds had different fills to begin with, so the change doesn't carry over.
        #expect(f.doc.nodes[newBg]!.fills == f.doc.nodes[f.bBg]!.fills && !f.doc.nodes[newBg]!.hasOverrides)
        #expect(f.doc.nodes[newIcon]!.isVisible == false)
        #expect(f.doc.nodes[newLabel]!.x == 20 + 0 && f.doc.nodes[newLabel]!.y == 420)
        #expect(f.doc.nodes[i.root]!.childIDs.count == 3)
        // Back again.
        f.editor.setInstanceVariant(i.root, "Property 1", to: "A")
        #expect(f.doc.nodes[i.root]!.componentID == f.a)
        #expect(f.doc.nodes[i.layer(f.aLabel)!]!.text == "Mine")
    }

    @Test func resizedInstanceKeepsSizeAcrossVariants() {
        let f = Fixture()
        let i = f.instance(of: f.a)
        f.editor.perform("size") { doc in
            var n = doc.nodes[i.root]!
            AutoLayoutEngine.setSizeKeepingTopLeft(&n, width: 300, height: 100)
            doc.nodes[i.root] = n
        }
        f.editor.setInstanceVariant(i.root, "Property 1", to: "B")
        #expect(f.doc.nodes[i.root]!.width == 300)
    }

    @Test func booleanPropertyHidesLayer() {
        let f = Fixture()
        // Define on the set, bind the icon of each variant.
        f.editor.createAndBind(f.aIcon, .visible)
        let prop = f.doc.nodes[f.set]!.componentProps!.first!
        #expect(prop.kind == .boolean && prop.name == "Icon" && prop.defaultValue == "true")
        f.editor.bind(f.bIcon, .visible, to: prop.id)
        let i = f.instance(of: f.a)
        #expect(Components.instanceProperties(of: i.root, doc: f.doc).first?.value == "true")
        f.editor.setInstanceProperty(i.root, prop.id, to: "false")
        #expect(f.doc.nodes[i.layer(f.aIcon)!]!.isVisible == false)
        #expect(f.doc.nodes[i.layer(f.aIcon)!]!.hasOverride(.visible))
        #expect(Components.instanceProperties(of: i.root, doc: f.doc).first?.value == "false")
        // The value survives a variant change.
        f.editor.setInstanceVariant(i.root, "Property 1", to: "B")
        #expect(Components.instanceProperties(of: i.root, doc: f.doc).first?.value == "false")
        #expect(f.doc.nodes[i.layer(f.bIcon)!]!.isVisible == false)
        // Back to the default clears the override.
        f.editor.setInstanceProperty(i.root, prop.id, to: "true")
        #expect(f.doc.nodes[i.layer(f.bIcon)!]!.isVisible && !f.doc.nodes[i.layer(f.bIcon)!]!.hasOverride(.visible))
        // The default edits the main.
        f.editor.setComponentPropertyDefault(prop.id, owner: f.set, to: "false")
        #expect(f.doc.nodes[f.aIcon]!.isVisible == false && f.doc.nodes[f.bIcon]!.isVisible == false)
        #expect(f.doc.nodes[i.layer(f.bIcon)!]!.isVisible == false)
    }

    @Test func textPropertyEditsContent() {
        let f = Fixture()
        f.editor.selection = [f.aLabel]
        let owner = f.set
        f.editor.createAndBind(f.aLabel, .text)
        let prop = f.doc.nodes[owner]!.componentProps!.first!
        #expect(prop.kind == .text && prop.defaultValue == "A")
        f.editor.bind(f.bLabel, .text, to: prop.id)
        #expect(f.doc.nodes[f.bLabel]!.text == "A")
        let i = f.instance(of: f.b)
        f.editor.setInstanceProperty(i.root, prop.id, to: "Hello world")
        #expect(f.doc.nodes[i.layer(f.bLabel)!]!.text == "Hello world")
        #expect(Components.instanceProperties(of: i.root, doc: f.doc).first?.value == "Hello world")
        // Editing the main's text leaves the override alone.
        f.editor.update([f.bLabel], key: "", name: "T") { $0.fontSizeBump() }
        #expect(f.doc.nodes[i.layer(f.bLabel)!]!.text == "Hello world")
        f.editor.setInstanceProperty(i.root, prop.id, to: "A")
        #expect(f.doc.nodes[i.layer(f.bLabel)!]!.text == "A")
    }

    /// A plain component "Icon X" / "Icon Y" (a rect of a colour each) and a button main nesting an instance of X.
    @Test func instanceSwapProperty() {
        var d = DesignDocument()
        func icon(_ name: String, hex: String, x: Double) -> Node {
            var f = Node(kind: .frame, name: name, rect: CGRect(x: x, y: 500, width: 20, height: 20))
            f.isComponent = true
            return f
        }
        let x = icon("Icon X", hex: "FF0000", x: 0), y = icon("Icon Y", hex: "0000FF", x: 100)
        var rx = Node(kind: .rectangle, name: "Dot", rect: CGRect(x: 0, y: 500, width: 20, height: 20)); rx.fills = [Paint(RGBA(hex: "FF0000")!)]
        var ry = Node(kind: .rectangle, name: "Dot", rect: CGRect(x: 100, y: 500, width: 20, height: 20)); ry.fills = [Paint(RGBA(hex: "0000FF")!)]
        var btn = Node(kind: .frame, name: "Button", rect: CGRect(x: 0, y: 0, width: 100, height: 40)); btn.isComponent = true
        for n in [x, y, btn] { d.insert(n, parent: nil, pageIndex: 0) }
        d.insert(rx, parent: x.id, pageIndex: 0)
        d.insert(ry, parent: y.id, pageIndex: 0)
        let e = Editor(document: d)
        e.insertInstance(of: x.id)
        let nested = e.selection.first!
        e.perform("into button") { doc in
            doc.move(nested, toParent: btn.id, pageIndex: 0, at: nil)
            doc.translate(nested, dx: 10 - doc.nodes[nested]!.x, dy: 10 - doc.nodes[nested]!.y)
        }
        e.createAndBind(nested, .component)
        let prop = e.document.nodes[btn.id]!.componentProps!.first!
        #expect(prop.kind == .instanceSwap && prop.defaultValue == x.id.uuidString)

        e.insertInstance(of: btn.id)
        let inst = e.selection.first!
        let slot = e.document.nodes[inst]!.childIDs.first { e.document.nodes[$0]?.sourceID == nested }!
        func dotFill() -> RGBA? {
            guard let dot = e.document.nodes[slot]!.childIDs.first else { return nil }
            return e.document.nodes[dot]!.fills.first?.color
        }
        #expect(dotFill() == RGBA(hex: "FF0000")!)
        e.setInstanceProperty(inst, prop.id, to: y.id.uuidString)
        #expect(dotFill() == RGBA(hex: "0000FF")!)
        #expect(Components.instanceProperties(of: inst, doc: e.document).first?.value == y.id.uuidString)
        // The slot keeps its place; editing the swapped-in main flows through.
        #expect(e.document.nodes[slot]!.x == e.document.nodes[inst]!.x + 10)
        e.update([ry.id], key: "", name: "F") { $0.fills = [Paint(RGBA(hex: "00FFFF")!)] }
        #expect(dotFill() == RGBA(hex: "00FFFF")!)
        // And back to the default.
        e.setInstanceProperty(inst, prop.id, to: x.id.uuidString)
        #expect(dotFill() == RGBA(hex: "FF0000")!)
        #expect(!e.document.nodes[slot]!.hasOverride(.component))
        // Changing the default in the main swaps the nested instance there.
        e.setComponentPropertyDefault(prop.id, owner: btn.id, to: y.id.uuidString)
        #expect(e.document.nodes[nested]!.componentID == y.id)
        #expect(dotFill() == RGBA(hex: "00FFFF")!)
    }

    /// Two icons, and a main "Day" with an instance of the first in it, whose shadow the main sets.
    private func day() -> (editor: Editor, a: UUID, b: UUID, main: UUID, app: UUID, prop: UUID, instance: UUID) {
        var d = DesignDocument()
        var ids: [UUID] = []
        for (i, name) in ["A", "B", "Day"].enumerated() {
            var f = Node(kind: .frame, name: name, rect: CGRect(x: Double(i) * 200, y: 500, width: i == 2 ? 100 : 20, height: i == 2 ? 100 : 20))
            f.isComponent = true
            d.insert(f, parent: nil, pageIndex: 0)
            if i < 2 { d.insert(Node(kind: .rectangle, name: "Dot \(name)", rect: CGRect(x: Double(i) * 200, y: 500, width: 20, height: 20)), parent: f.id, pageIndex: 0) }
            ids.append(f.id)
        }
        let e = Editor(document: d)
        e.insertInstance(of: ids[0])
        let app = e.selection.first!
        e.perform("in") { doc in
            doc.move(app, toParent: ids[2], pageIndex: 0, at: nil)
            doc.translate(app, dx: 410 - doc.nodes[app]!.x, dy: 510 - doc.nodes[app]!.y)
        }
        e.update([app], key: "", name: "Shadow") { $0.shadows = [Shadow()] }
        e.createAndBind(app, .component)
        let prop = e.document.nodes[ids[2]]!.componentProps!.first!.id
        e.insertInstance(of: ids[2])
        return (e, ids[0], ids[1], ids[2], app, prop, e.selection.first!)
    }

    @Test func swappedNestedInstanceKeepsTheMainsOverrides() throws {
        let f = day()
        f.editor.setInstanceProperty(f.instance, f.prop, to: f.b.uuidString)
        let slot = try #require(Components.instanceLayer(for: f.app, in: f.instance, doc: f.editor.document))
        #expect(f.editor.document.nodes[slot]!.shadows.count == 1)
        #expect(f.editor.document.nodes[slot]!.overrides == [.component])
        f.editor.update([f.app], key: "", name: "No shadow") { $0.shadows = [] }
        #expect(f.editor.document.nodes[slot]!.shadows.isEmpty)
    }

    @Test func layersMovedWithinTheMainKeepTheirOverrides() throws {
        let f = day()
        let e = f.editor
        e.setInstanceProperty(f.instance, f.prop, to: f.b.uuidString)
        let slot = try #require(Components.instanceLayer(for: f.app, in: f.instance, doc: e.document))
        func check(_ parent: UUID) {
            let n = e.document.nodes[slot]
            #expect(n?.swapID == f.b && n?.hasOverride(.component) == true)
            #expect(n?.childIDs.compactMap { e.document.nodes[$0]?.name } == ["Dot B"])
            #expect(n?.parentID == parent && e.document.nodes[parent]?.childIDs == [slot])
            #expect(e.document.descendants(of: f.instance).allSatisfy { e.document.nodes[$0]?.sourceID != nil })
            #expect(e.document.nodes.values.allSatisfy { v in v.parentID.map { e.document.nodes[$0]?.childIDs.contains(v.id) == true } ?? true })
        }
        // Into a new frame, one level deeper, and out again as the frames go.
        let tile = Node(kind: .frame, name: "Tile", rect: CGRect(x: 405, y: 505, width: 40, height: 40))
        e.perform("wrap") { $0.insert(tile, parent: f.main, pageIndex: 0); $0.move(f.app, toParent: tile.id, pageIndex: 0, at: nil) }
        check(try #require(Components.instanceLayer(for: tile.id, in: f.instance, doc: e.document)))
        e.perform("unwrap") { $0.move(f.app, toParent: f.main, pageIndex: 0, at: nil); $0.delete(tile.id) }
        check(f.instance)
        #expect(e.document.nodes[f.instance]!.childIDs.count == 1)
    }

    @Test func swapInstanceKeepsMatchingOverrides() {
        let f = Fixture()
        // A third, unrelated component with a "Label" text but no Icon.
        var other = Node(kind: .frame, name: "Other", rect: CGRect(x: 1000, y: 0, width: 120, height: 60))
        other.isComponent = true
        var l = Node(kind: .text, name: "Label", rect: CGRect(x: 1010, y: 10, width: 40, height: 20)); l.text = "Other"; l.textStyle = TextStyle()
        f.editor.perform("add") { doc in
            doc.insert(other, parent: nil, pageIndex: 0)
            doc.insert(l, parent: other.id, pageIndex: 0)
        }
        let i = f.instance(of: f.a)
        f.editor.update([i.layer(f.aLabel)!], key: "", name: "T") { $0.text = "Custom" }
        f.editor.selection = [i.root]
        #expect(f.editor.swapTargets(for: i.root).contains(other.id))
        f.editor.swapInstance(i.root, to: other.id)
        let root = f.doc.nodes[i.root]!
        #expect(root.componentID == other.id && root.name == "Other")
        #expect(root.childIDs.count == 1)
        #expect(f.doc.nodes[root.childIDs[0]]!.text == "Custom")
        #expect(f.doc.nodes[root.childIDs[0]]!.sourceID == l.id)
        // Can't swap to itself.
        f.editor.swapInstance(i.root, to: other.id)
        #expect(f.doc.nodes[i.root]!.componentID == other.id)
    }

    @Test func listGroupsVariantsUnderTheirSet() {
        let f = Fixture()
        let items = f.editor.componentItems
        #expect(items.count == 3)
        #expect(items[0].isSet && items[0].id == f.set)
        #expect(items[1].setID == f.set && items[2].setID == f.set)
        _ = f.instance(of: f.a)
        #expect(f.editor.componentItems[0].instanceCount == 1)
    }

    @Test func roundTripAndCopies() throws {
        let f = Fixture()
        f.editor.createAndBind(f.aIcon, .visible)
        let prop = f.doc.nodes[f.set]!.componentProps!.first!
        f.editor.bind(f.bIcon, .visible, to: prop.id)
        let i = f.instance(of: f.a)
        f.editor.setInstanceProperty(i.root, prop.id, to: "false")
        f.editor.setInstanceVariant(i.root, "Property 1", to: "B")
        let data = try JSONEncoder().encode(f.doc)
        let back = try JSONDecoder().decode(DesignDocument.self, from: data)
        #expect(back.nodes[f.set]!.isVariantSet)
        #expect(back.nodes[f.set]!.componentProps == f.doc.nodes[f.set]!.componentProps)
        #expect(back.nodes[f.b]!.variantValues == ["Property 1": "B"])
        #expect(back.nodes[f.aIcon]!.boundProps?["visible"] == prop.id)
        #expect(back.nodes[i.root]!.componentID == f.b)
        let reopened = Editor(document: back)
        #expect(Components.instanceProperties(of: i.root, doc: reopened.document).first?.value == "false")
        // Duplicating the set turns its variants into instances (no second set of mains).
        f.editor.selection = [f.set]
        f.editor.duplicateSelection()
        let copy = f.editor.selection.first!
        #expect(f.doc.nodes[copy]!.isComponentSet == nil)
        #expect(f.doc.nodes[copy]!.childIDs.allSatisfy { f.doc.nodes[$0]?.componentID != nil && f.doc.nodes[$0]?.variantValues == nil })
        // Copy / paste of an instance keeps the variant link.
        f.editor.selection = [i.root]
        f.editor.copySelection()
        f.editor.paste()
        #expect(f.doc.nodes[f.editor.selection.first!]!.componentID == f.b)
        // Old documents (no variant fields) still decode.
        let old = DesignDocument()
        let oldData = try JSONEncoder().encode(old)
        #expect(try JSONDecoder().decode(DesignDocument.self, from: oldData).pages.count == 1)
    }

    @Test func deletingAndMovingVariantsRefitsSet() {
        let f = Fixture()
        f.editor.update([f.b], key: "", name: "Move") { _ in }
        f.editor.perform("move") { $0.translate(f.b, dx: 500, dy: 0) }
        let u = f.doc.nodes[f.a]!.rect.union(f.doc.nodes[f.b]!.rect).insetBy(dx: -Components.setPadding, dy: -Components.setPadding)
        #expect(f.doc.nodes[f.set]!.rect == u)
        f.editor.perform("del") { $0.delete(f.b) }
        #expect(f.doc.nodes[f.set]!.rect == f.doc.nodes[f.a]!.rect.insetBy(dx: -Components.setPadding, dy: -Components.setPadding))
    }
}

private extension Node {
    mutating func fontSizeBump() { textStyle?.fontSize += 1 }
}
