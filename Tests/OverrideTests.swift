import Foundation
import Testing
@testable import DesignerRendering

/// What an instance changes from its main, one property at a time.
@MainActor
struct OverrideTests {
    /// A card holding a rectangle, a text, a row with auto layout and a nested icon, and one instance of it.
    @MainActor
    struct Fixture {
        let editor: Editor
        let main: UUID, icon: UUID, other: UUID, instance: UUID
        var doc: DesignDocument { editor.document }

        init() {
            var doc = DesignDocument()
            func add(_ n: Node, in parent: UUID? = nil) -> UUID { doc.insert(n, parent: parent, pageIndex: 0); return n.id }
            func component(_ name: String, x: Double, size: Double) -> UUID {
                var f = Node(kind: .frame, name: name, rect: CGRect(x: x, y: 400, width: size, height: size)); f.isComponent = true
                let id = add(f)
                _ = add(Node(kind: .ellipse, name: "Dot", rect: CGRect(x: x + 2, y: 402, width: 10, height: 10)), in: id)
                return id
            }
            icon = component("Icon", x: 0, size: 20); other = component("Other", x: 100, size: 30)
            var card = Node(kind: .frame, name: "Card", rect: CGRect(x: 0, y: 0, width: 200, height: 200))
            card.isComponent = true; card.fills = [Paint(.white)]
            main = add(card)
            var bg = Node(kind: .rectangle, name: "Bg", rect: CGRect(x: 10, y: 10, width: 50, height: 40))
            bg.fills = [Paint(.black)]; bg.strokes = [Stroke()]
            _ = add(bg, in: card.id)
            var label = Node(kind: .text, name: "Label", rect: CGRect(x: 10, y: 60, width: 60, height: 20))
            label.text = "Hello"; label.textStyle = TextStyle(); label.fills = [Paint(.black)]
            TextLayout.fit(&label)
            _ = add(label, in: card.id)
            var row = Node(kind: .frame, name: "Row", rect: CGRect(x: 10, y: 100, width: 150, height: 30))
            row.autoLayout = AutoLayout()
            _ = add(row, in: card.id)
            for i in 0..<2 { _ = add(Node(kind: .rectangle, name: "Cell \(i)", rect: CGRect(x: 10, y: 100, width: 20, height: 20)), in: row.id) }
            _ = add(Node(kind: .star, name: "Star", rect: CGRect(x: 100, y: 10, width: 20, height: 20)), in: card.id)
            let (root, nodes) = Components.makeInstance(of: icon, in: doc)!
            for n in nodes { doc.nodes[n.id] = n }
            doc.insert(doc.nodes[root]!, parent: card.id, pageIndex: 0)
            doc.translate(root, dx: 150 - doc.nodes[root]!.x, dy: 10 - doc.nodes[root]!.y)
            editor = Editor(document: doc)
            editor.insertInstance(of: card.id)
            instance = editor.selection.first!
        }

        func layer(_ name: String, in root: UUID? = nil) -> UUID {
            doc.descendants(of: root ?? instance).first { id in doc.nodes[id]?.name == name || doc.nodes[id]?.sourceID.map { doc.nodes[$0]?.name == name } == true }!
        }
        func node(_ name: String, in root: UUID? = nil) -> Node { doc.nodes[layer(name, in: root)]! }
        func edit(_ id: UUID, _ change: @escaping (inout Node) -> Void) { editor.update([id], key: "", name: "Edit", change) }
        /// The document as it opens after saving.
        func reopened() throws -> Editor { Editor(document: try JSONDecoder().decode(DesignDocument.self, from: JSONEncoder().encode(doc))) }
    }

    typealias Change = (layer: String, key: OverrideKey, change: (inout Node) -> Void)

    static let changes: [Change] = [
        ("Bg", .name, { $0.name = "Mine" }), ("Bg", .visible, { $0.isVisible = false }), ("Bg", .opacity, { $0.opacity = 0.5 }),
        ("Bg", .blendMode, { $0.blendMode = .multiply }), ("Bg", .lockAspect, { $0.lockAspect = true }), ("Bg", .fills, { $0.fills = [Paint(.white)] }),
        ("Bg", .strokePaints, { $0.strokes[0].color = .white }), ("Bg", .strokeWeight, { $0.strokes[0].width = 9 }),
        ("Bg", .strokeAlign, { $0.strokes[0].align = $0.strokes[0].align == .outside ? .inside : .outside }),
        ("Bg", .strokeDash, { $0.strokes[0].dash = 4 }), ("Bg", .effects, { $0.shadows = [Shadow()] }),
        ("Bg", .topLeftRadius, { var r = $0.radii; r.topLeft = 7; $0.setCornerRadii(r) }),
        ("Bg", .bottomRightRadius, { var r = $0.radii; r.bottomRight = 3; $0.setCornerRadii(r) }),
        ("Bg", .cornerSmoothing, { $0.cornerSmoothing = 0.6 }), ("Bg", .size, { $0.width = 80 }),
        ("Label", .characters, { $0.text = "Bye" }), ("Label", .fontSize, { $0.textStyle?.fontSize = 33 }),
        ("Label", .fontName, { $0.textStyle?.weight = 700 }), ("Label", .lineHeight, { $0.textStyle?.lineHeight = 2 }),
        ("Label", .letterSpacing, { $0.textStyle?.letterSpacing = 3 }), ("Label", .textAlign, { $0.textStyle?.align = .right }),
        ("Label", .textDecoration, { $0.textStyle?.underline = true }),
        ("Row", .gap, { $0.autoLayout?.gap = 31 }), ("Row", .paddingLeft, { $0.autoLayout?.paddingLeft = 6 }),
        ("Row", .paddingTop, { $0.autoLayout?.paddingTop = 5 }), ("Row", .primaryAlign, { $0.autoLayout?.primary = .end }),
        ("Row", .counterAlign, { $0.autoLayout?.counter = .center }), ("Row", .clipsContent, { $0.clipsContent.toggle() }),
        ("Row", .layoutGrids, { $0.layoutGrids = [LayoutGrid(kind: .columns)] }),
        ("Star", .pointCount, { $0.sides = 9 }), ("Star", .starRatio, { $0.innerRadius = 0.8 }),
    ]

    /// Each property is overridden alone, outlives changes to the main and saving, and can be put
    /// back alone.
    @Test(arguments: changes.indices)
    func eachPropertyStandsAlone(_ i: Int) throws {
        let c = Self.changes[i]
        let f = Fixture()
        let id = f.layer(c.layer), source = f.layer(c.layer, in: f.main)
        let clean = f.doc.nodes[id]!
        f.edit(id, c.change)
        let mine = f.doc.nodes[id]!
        #expect(mine.overrides == [c.key], "\(c.key)")
        #expect(!c.key.matches(mine, clean))
        // The main moves on in every other way.
        f.edit(source) { n in
            if c.key != .opacity { n.opacity = 0.25 }
            if c.key != .fills { n.fills = [Paint(RGBA(hex: "00FF00")!)] }
            if n.kind == .text, c.key != .letterSpacing { n.textStyle?.letterSpacing = 1.5 }
            if n.autoLayout != nil, c.key != .paddingBottom { n.autoLayout?.paddingBottom = 4 }
        }
        for doc in [f.doc, try f.reopened().document] {
            let now = doc.nodes[id]!, main = doc.nodes[source]!
            #expect(c.key.matches(now, mine), "\(c.key) is kept")
            #expect(now.overrides == [c.key])
            for key in [OverrideKey.opacity, .fills, .letterSpacing, .paddingBottom] where key != c.key { #expect(key.matches(now, main), "\(key) follows the main") }
        }
        f.editor.selection = [id]
        f.editor.resetOverrides([c.key])
        #expect(c.key.matches(f.doc.nodes[id]!, f.doc.nodes[source]!) && !f.doc.nodes[id]!.hasOverrides)
    }

    /// A new property of `Node` has to be made overridable, or be listed here as one that isn't.
    @Test func everyPropertyIsAccountedFor() {
        let covered: Set<String> = [
            "name", "isVisible", "opacity", "blendMode", "lockAspect", "fills", "imageRef", "strokes", "strokeSides", "startMarker", "endMarker",
            "shadows", "layerBlur", "backgroundBlur", "surfaceEffects", "effectStyleID", "cornerRadius", "cornerRadii", "cornerSmoothing",
            "clipsContent", "text", "textRuns", "textStyle", "textStyleID", "width", "height", "layoutSizing", "autoLayout", "layoutGrids",
            "arc", "sides", "innerRadius", "overflowScroll", "variableModes", "swapID", "variableBindings",
        ]
        let always: Set<String> = [
            // From the main: place, order and shape.
            "kind", "x", "y", "rotation", "axisTilt", "flipX", "flipY", "constraints", "booleanOp", "path", "isMask", "maskType",
            // The layer's own, never the main's.
            "id", "parentID", "childIDs", "isLocked", "exports", "interactions", "flowStart", "importedGlyphs", "usageNote", "codeLink", "variationOf",
            // What links them.
            "isComponent", "componentID", "sourceID", "overrides", "syncedMainSize", "componentScale", "isComponentSet",
            "variantProperties", "variantValues", "componentProps", "boundProps",
        ]
        let fields = Set(Mirror(reflecting: Node(kind: .frame, name: "", rect: .zero)).children.compactMap(\.label))
        #expect(fields.subtracting(covered).subtracting(always).isEmpty)
    }

    @Test func instancesFollowTheirMainsNameAndOpacity() {
        let f = Fixture()
        f.edit(f.main) { $0.name = "Tile"; $0.opacity = 0.4 }
        #expect(f.doc.nodes[f.instance]!.name == "Tile" && f.doc.nodes[f.instance]!.opacity == 0.4)
        f.edit(f.instance) { $0.name = "Hero" }
        f.edit(f.main) { $0.name = "Card" }
        #expect(f.doc.nodes[f.instance]!.name == "Hero" && f.doc.nodes[f.instance]!.overrides == [.name])
    }

    /// Only what was resized by hand is a change; what a layout or a frame around it does isn't.
    @Test func layoutsDontOverrideSizes() {
        let f = Fixture()
        f.edit(f.layer("Bg", in: f.main)) { $0.constraints = NodeConstraints(horizontal: .both, vertical: .end) }
        f.editor.perform("resize") { doc in
            let old = doc.nodes[f.instance]!
            AutoLayoutEngine.setSizeKeepingTopLeft(&doc.nodes[f.instance]!, width: 300, height: 260)
            ConstraintEngine.reflow(frame: f.instance, from: old, in: &doc)
        }
        #expect(f.node("Bg").width == 150 && !f.doc.descendants(of: f.instance).contains { f.doc.nodes[$0]!.hasOverrides })
        f.edit(f.layer("Label")) { $0.text = "A good deal longer than before" }
        #expect(f.node("Label").overrides == [.characters])
    }

    @Test func aResizedLayerKeepsTheEdgeItIsPinnedTo() {
        let f = Fixture()
        f.edit(f.layer("Bg", in: f.main)) { $0.constraints = NodeConstraints(horizontal: .end, vertical: .start) }
        let right = f.node("Bg").rect.maxX
        f.edit(f.layer("Bg")) { $0.x += 50 - 30; $0.width = 30 }
        f.edit(f.layer("Bg", in: f.main)) { $0.opacity = 0.9 }
        #expect(f.node("Bg").width == 30 && f.node("Bg").rect.maxX == right)
    }

    /// A layer alone, or the whole instance from its root.
    @Test func resettingCoversWhatIsSelected() {
        let f = Fixture()
        f.edit(f.layer("Bg")) { $0.opacity = 0.5; $0.cornerRadius = 8 }
        f.edit(f.layer("Label")) { $0.opacity = 0.5 }
        f.editor.selection = [f.layer("Bg")]
        #expect(f.editor.resettableProperties.map(\.title) == ["Opacity", "Corner Radius"])
        f.editor.resetAllOverrides()
        #expect(!f.node("Bg").hasOverrides && f.node("Bg").opacity == 1 && f.node("Label").opacity == 0.5)
        f.editor.selection = [f.instance]
        f.editor.resetAllOverrides()
        #expect(!f.node("Label").hasOverrides && !f.editor.selectionHasOverrides)
    }

    @Test func pushingMakesChangesTheMains() {
        let f = Fixture()
        f.editor.insertInstance(of: f.main)
        let second = f.editor.selection.first!
        f.edit(f.layer("Bg")) { $0.fills = [Paint(.white)]; $0.cornerRadius = 8 }
        f.edit(f.layer("Label")) { $0.text = "Pushed" }
        f.edit(f.instance) { $0.opacity = 0.5 }
        // A layer can't push, only its instance.
        f.editor.selection = [f.layer("Bg")]
        #expect(!f.editor.canPushOverrides)
        f.editor.selection = [f.instance]
        #expect(f.editor.canPushOverrides)
        let undo = UndoManager()
        f.editor.undoManager = undo
        f.editor.pushOverrides()
        #expect(!f.editor.canPushOverrides && !f.node("Bg").hasOverrides)
        for root in [f.main, second] {
            #expect(f.node("Bg", in: root).fills.first?.color == .white && f.node("Bg", in: root).cornerRadius == 8)
            #expect(f.node("Label", in: root).text == "Pushed" && f.doc.nodes[root]!.opacity == 0.5)
        }
        undo.undo()
        #expect(f.node("Label", in: f.main).text == "Hello" && f.node("Label").text == "Pushed")
    }

    /// Variants whose property was the same to begin with keep a change of it.
    @Test func variantsKeepChangesToWhatTheyShare() {
        let f = VariantTests.Fixture()
        let i = f.instance(of: f.a)
        f.editor.update([i.layer(f.aIcon)!], key: "", name: "F") { $0.fills = [Paint(.black)] }
        f.editor.update([i.layer(f.aBg)!], key: "", name: "F") { $0.fills = [Paint(.black)]; $0.opacity = 0.5 }
        f.editor.setInstanceVariant(i.root, "Property 1", to: "Variant2")
        #expect(f.doc.nodes[i.layer(f.bIcon)!]!.fills.first?.color == .black, "both icons were green")
        #expect(f.doc.nodes[i.layer(f.bBg)!]!.overrides == [.opacity], "the backgrounds had different fills")
        #expect(f.doc.nodes[i.layer(f.bBg)!]!.opacity == 0.5)
    }

    /// A component changed inside another reaches the instances of that one too, however deep.
    @Test func changesTravelThroughNestedComponents() {
        let f = Fixture()
        f.edit(f.layer("Dot", in: f.icon)) { $0.opacity = 0.3 }
        #expect(f.node("Dot").opacity == 0.3)
    }

    /// Swapped-in components sit at the slot's corner at their own size, unless the slot was resized.
    @Test func aSwapKeepsTheSlotsPlace() {
        for resized in [false, true] {
            let f = Fixture()
            if resized { f.edit(f.layer("Icon", in: f.main)) { $0.x -= 0; $0.width = 44; $0.height = 44 } }
            let slot = f.node("Icon")
            f.editor.perform("swap") { $0.nodes[slot.id]?.swapID = f.other; $0.nodes[slot.id]?.setOverride(.component, true) }
            let now = f.doc.nodes[slot.id]!
            #expect(now.x == slot.x && now.y == slot.y)
            #expect(now.width == (resized ? 44 : 30) && now.overrides == [.component])
        }
    }

    /// Before version 2, overrides were grouped, and an instance's name and opacity were its own.
    @Test func olderDocumentsLookTheSame() throws {
        let f = Fixture()
        f.edit(f.layer("Label")) { $0.text = "Mine"; $0.textStyle?.fontSize = 30 }
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(f.doc)) as! [String: Any]
        json["version"] = 1
        let text = String(data: try JSONSerialization.data(withJSONObject: json), encoding: .utf8)!
            .replacingOccurrences(of: #"["characters","fontSize"]"#, with: #"["text"]"#)
        #expect(text.contains(#"["text"]"#))
        var old = try JSONDecoder().decode(DesignDocument.self, from: Data(text.utf8))
        #expect(old.nodes[f.layer("Label")]!.overrides == [.characters, .fontSize] && old.version == 2)
        #expect(Editor(document: old).document.nodes[f.layer("Label")] == f.node("Label"))
        // An instance that was renamed and faded before those were overrides.
        old.version = 1
        old.nodes[f.instance]!.name = "Hero"; old.nodes[f.instance]!.opacity = 0.3
        Components.upgradeOverrides(&old)
        #expect(old.nodes[f.instance]!.overrides == [.opacity, .name])
        #expect(Editor(document: old).document.nodes[f.instance]!.name == "Hero")
    }

    // MARK: Constraints, as Figma works them out

    /// Values from a real file: ten keys 46 wide, 7 apart, held by ten stretching columns.
    @Test func layersFollowTheColumnsTheySitIn() {
        var grid = LayoutGrid(kind: .columns)
        grid.count = 10; grid.gutter = 7; grid.offset = 0; grid.isVisible = false
        let keys = (0..<10).map { i in ConstraintKind.both.resolve(Double(i) * 53, Double(i) * 53 + 46, old: 523, new: 516, guides: [grid]) }
        #expect(keys.map(\.0) == [0, 53, 104, 157, 209, 261, 314, 366, 419, 470])
        #expect(keys.map { $0.1 - $0.0 } == [46, 44, 46, 45, 45, 46, 45, 46, 44, 46])
        // Fixed columns are only drawn; the frame is what holds the layer.
        grid.alignment = .start
        #expect(ConstraintKind.both.resolve(53, 99, old: 523, new: 516, guides: [grid]) == (53, 92))
    }

    @Test func constrainedLayersStayOnWholePixels() {
        func center(_ a: Double, _ b: Double, _ old: Double, _ new: Double) -> [Double] { let r = ConstraintKind.center.resolve(a, b, old: old, new: new, guides: []); return [r.0, r.1] }
        #expect(center(11, 30, 42, 43) == [12, 31])
        #expect(center(439, 754, 1167, 1352) == [531, 846])
        #expect(center(10.25, 20.25, 40, 41) == [10.75, 20.75], "one that wasn't isn't moved onto them")
        let s = ConstraintKind.scale.resolve(6, 26, old: 32, new: 42, guides: [])
        #expect(s == (7.875, 34.125))
    }

    /// A layer turned by a quarter stretches with its frame along its other axis.
    @Test func quarterTurnsStretch() {
        var doc = DesignDocument()
        let frame = Node(kind: .frame, name: "F", rect: CGRect(x: 0, y: 0, width: 100, height: 60))
        var n = Node(kind: .rectangle, name: "R", rect: CGRect(x: 30, y: 10, width: 40, height: 40))
        n.rotation = 90; n.constraints = NodeConstraints(horizontal: .both, vertical: .start)
        doc.insert(frame, parent: nil, pageIndex: 0); doc.insert(n, parent: frame.id, pageIndex: 0)
        doc.nodes[frame.id]!.width = 160
        ConstraintEngine.reflow(frame: frame.id, from: frame, in: &doc)
        let box = doc.nodes[n.id]!.aabb
        #expect(abs(box.minX - 30) < 1e-6 && abs(box.width - 100) < 1e-6 && abs(box.height - 40) < 1e-6)
    }

    /// Scaling a group leaves the proportions of what is turned inside it.
    @Test func scalingKeepsTurnedLayersInProportion() {
        var doc = DesignDocument()
        var n = Node(kind: .rectangle, name: "R", rect: CGRect(x: 0, y: 0, width: 20, height: 2)); n.rotation = 45
        doc.insert(n, parent: nil, pageIndex: 0)
        Editor.scale([n.id], from: n.aabb, to: n.aabb, in: &doc)
        #expect(abs(doc.nodes[n.id]!.width - 20) < 1e-9 && abs(doc.nodes[n.id]!.height - 2) < 1e-9)
    }
}
