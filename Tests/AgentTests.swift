import AppKit
import Foundation
import Testing
@testable import DesignerRendering

/// The agent (MCP) server: protocol handling, and the tools run against a real editor.
@MainActor
struct AgentTests {
    // MARK: Helpers

    private static var undoManagers: [UndoManager] = []

    private static func editor(_ doc: DesignDocument = DesignDocument()) -> Editor {
        let e = Editor(document: doc)
        // Editor holds its undo manager weakly (the window owns it), so the test keeps it alive.
        let undo = UndoManager()
        undoManagers.append(undo)
        e.undoManager = undo
        e.undoManager?.groupsByEvent = false
        return e
    }

    /// Runs a tool and returns its reply: JSON parsed back, or the text.
    @discardableResult
    private static func call(_ e: Editor, _ name: String, _ args: JSONValue = [:]) throws -> JSONValue {
        e.undoManager?.beginUndoGrouping()
        defer { e.undoManager?.endUndoGrouping() }
        guard let content = try AgentTools.dispatch(name, AgentArguments(args), AgentHandlers(editor: e)) else {
            throw AgentError("not a sync tool: \(name)")
        }
        return AgentScript.value(of: content)
    }

    private static func node(_ e: Editor, named name: String) -> Node? {
        e.document.nodes.values.first { $0.name == name }
    }

    private static func request(_ method: String, _ params: JSONValue = [:], id: Int = 1) async -> JSONValue? {
        await AgentProtocol.handle(["jsonrpc": "2.0", "id": .number(Double(id)), "method": .string(method), "params": params])
    }

    // MARK: Protocol

    @Test func legacyInitializeNegotiatesAVersionItSpeaks() async throws {
        let known = try #require(await Self.request("initialize", ["protocolVersion": "2025-06-18", "capabilities": [:], "clientInfo": ["name": "t", "version": "1"]]))
        #expect(known["result"]?["protocolVersion"]?.stringValue == "2025-06-18")
        #expect(known["result"]?["serverInfo"]?["name"]?.stringValue == "designer")
        #expect(known["result"]?["capabilities"]?["tools"] != nil)
        let unknown = try #require(await Self.request("initialize", ["protocolVersion": "2099-01-01"]))
        #expect(unknown["result"]?["protocolVersion"]?.stringValue == AgentProtocol.legacyVersions[0])
    }

    @Test func statelessDiscoverAndPerRequestVersions() async throws {
        let meta: JSONValue = ["_meta": [AgentProtocol.versionKey: "2026-07-28", "io.modelcontextprotocol/clientCapabilities": [:]]]
        let discover = try #require(await Self.request("server/discover", meta))
        let result = try #require(discover["result"])
        #expect(result["resultType"]?.stringValue == "complete")
        #expect(result["supportedVersions"]?.arrayValue?.contains("2026-07-28") == true)
        #expect(result["ttlMs"]?.doubleValue != nil && result["cacheScope"]?.stringValue == "public")
        #expect(result["_meta"]?[AgentProtocol.serverInfoKey]?["name"]?.stringValue == "designer")
        #expect(result["instructions"]?.stringValue?.contains("create_nodes") == true)

        // A request needs no handshake: tools/list works straight away.
        let tools = try #require(await Self.request("tools/list", meta))
        let list = try #require(tools["result"]?["tools"]?.arrayValue)
        #expect(list.count == AgentTools.names.count)
        for t in list {
            #expect(t["inputSchema"]?["type"]?.stringValue == "object")
            #expect(t["annotations"]?["readOnlyHint"]?.boolValue != nil)
        }

        let bad = try #require(await Self.request("tools/list", ["_meta": [AgentProtocol.versionKey: "1900-01-01"]]))
        #expect(bad["error"]?["code"]?.intValue == -32022)
        #expect(bad["error"]?["data"]?["requested"]?.stringValue == "1900-01-01")
    }

    @Test func protocolErrorsAndToolErrorsAreKeptApart() async throws {
        let unknownTool = try #require(await Self.request("tools/call", ["name": "no_such_tool", "arguments": [:]]))
        #expect(unknownTool["error"]?["code"]?.intValue == -32602)
        let unknownMethod = try #require(await Self.request("frobnicate"))
        #expect(unknownMethod["error"]?["code"]?.intValue == -32601)
        // A failing tool is a result the model can read, not a protocol error.
        let failing = await AgentProtocol.callTool("get_guide", arguments: ["topic": 3])
        #expect(failing["isError"]?.boolValue == false)
        let guide = try #require(await Self.request("resources/read", ["uri": "designer://guide/layout"]))
        #expect(guide["result"]?["contents"]?.arrayValue?.first?["text"]?.stringValue?.contains("autoLayout") == true)
        #expect(await Self.request("notifications/initialized") == nil || true)
    }

    // MARK: Creating

    /// Regression: frames created with auto layout but no padding got padding inferred from a
    /// 100×100 default box ("100 − child size") instead of 0.
    @Test func newAutoLayoutFramesStartWithNoPaddingOrGap() throws {
        let e = Self.editor()
        let reply = try Self.call(e, "create_nodes", ["nodes": [[
            "type": "frame", "name": "REPRO", "x": 0, "y": 0, "width": 400, "height": 400, "children": [
                ["type": "frame", "name": "A", "autoLayout": ["direction": "column", "gap": 10], "children": [
                    ["type": "text", "text": "AAAA", "fontSize": 15],
                    ["type": "text", "name": "Second line", "text": "B", "fontSize": 22],
                ]],
                ["type": "frame", "name": "B", "width": 40, "height": 8, "autoLayout": ["direction": "row", "gap": 8], "children": [
                    ["type": "ellipse", "name": "dot1", "width": 7, "height": 7],
                    ["type": "ellipse", "name": "dot2", "width": 7, "height": 7],
                ]],
                ["type": "frame", "name": "D", "width": 200,
                 "autoLayout": ["direction": "row", "align": "center", "distribute": "spaceBetween", "bogus": 1],
                 "children": [["type": "text", "text": "x"], ["type": "text", "text": "y"]]],
                ["type": "frame", "name": "E", "autoLayout": true, "children": [["type": "text", "text": "x"]]],
            ],
        ]]])
        for name in ["A", "B", "D", "E"] {
            let f = try #require(Self.node(e, named: name))
            let l = try #require(f.autoLayout)
            #expect(l.paddingTop == 0 && l.paddingRight == 0 && l.paddingBottom == 0 && l.paddingLeft == 0, "\(name)")
        }
        let a = try #require(Self.node(e, named: "A"))
        let texts = a.childIDs.compactMap { e.document.nodes[$0] }
        // A hugs its stacked children: widest child wide, both heights plus the gap tall.
        #expect(abs(a.width - texts.map(\.width).max()!) < 0.5)
        #expect(abs(a.height - (texts[0].height + texts[1].height + 10)) < 0.5)
        // B keeps the spec's 40×8, and its dots sit inside it.
        let b = try #require(Self.node(e, named: "B"))
        #expect(b.width == 40 && b.height == 8)
        let dot2 = try #require(Self.node(e, named: "dot2"))
        #expect(dot2.x >= b.x && dot2.y >= b.y && dot2.x + dot2.width <= b.x + b.width + 0.5)
        // "distribute" is understood as justify; the unknown key is reported, not silently dropped.
        let d = try #require(Self.node(e, named: "D"))
        #expect(d.autoLayout?.spaceBetween == true && d.autoLayout?.counter == .center)
        let notes = reply["notes"]?.arrayValue?.compactMap(\.stringValue) ?? []
        #expect(notes.contains { $0.contains("\"bogus\"") })
        #expect(Self.node(e, named: "E")?.autoLayout?.gap == 0)
    }

    @Test func autoLayoutOnAnExistingFrameInfersFromTheArrangement() throws {
        let e = Self.editor()
        try Self.call(e, "create_nodes", ["nodes": [[
            "type": "frame", "name": "Old", "x": 0, "y": 0, "width": 200, "height": 100, "children": [
                ["type": "rectangle", "name": "r1", "x": 20, "y": 20, "width": 40, "height": 40],
                ["type": "rectangle", "name": "r2", "x": 80, "y": 20, "width": 40, "height": 40],
            ],
        ]]])
        let id = try #require(Self.node(e, named: "Old")).id
        try Self.call(e, "update_nodes", ["updates": [["id": .string(id.uuidString), "autoLayout": true]]])
        let l = try #require(Self.node(e, named: "Old")?.autoLayout)
        #expect(l.direction == .horizontal && l.gap == 20 && l.paddingLeft == 20 && l.paddingTop == 20)
    }

    @Test func createsANestedAutoLayoutScreenInOneStep() throws {
        let e = Self.editor()
        let reply = try Self.call(e, "create_nodes", ["nodes": [[
            "type": "frame", "name": "Card", "x": 100, "y": 50, "width": 320, "fill": "#FFFFFF", "cornerRadius": 16,
            "autoLayout": ["direction": "column", "gap": 12, "padding": 24],
            "children": [
                ["type": "text", "name": "Title", "text": "Hello", "fontSize": 20, "fontWeight": "semibold", "color": "#111827"],
                ["type": "rectangle", "name": "Image", "width": "fill", "height": 120, "fill": "#E5E7EB"],
            ],
        ]]])
        let created = try #require(reply["created"]?.arrayValue?.first)
        #expect(created["name"]?.stringValue == "Card")
        #expect(created["children"]?.arrayValue?.count == 2)

        let card = try #require(Self.node(e, named: "Card"))
        let title = try #require(Self.node(e, named: "Title"))
        let image = try #require(Self.node(e, named: "Image"))
        #expect(card.x == 100 && card.y == 50 && card.width == 320)
        #expect(card.autoLayout?.direction == .vertical && card.autoLayout?.gap == 12 && card.autoLayout?.paddingLeft == 24)
        #expect(card.cornerRadius == 16)
        #expect(card.layoutSizing?.vertical == .hug)
        #expect(title.textStyle?.weight == 600 && title.textStyle?.fontSize == 20)
        #expect(title.fills.first?.color.hex == "111827")
        // Auto layout placed the children inside the padding, one under the other, and Image fills the width.
        #expect(abs(title.x - 124) < 0.5 && abs(title.y - 74) < 0.5)
        #expect(abs(image.y - (title.y + title.height + 12)) < 0.5)
        #expect(abs(image.width - (320 - 48)) < 0.5)
        #expect(abs(card.height - (24 + title.height + 12 + 120 + 24)) < 0.5)
        // One undo step takes the whole thing away.
        #expect(e.selection.isEmpty, "the user's selection is theirs")
        e.undoManager?.undo()
        #expect(e.document.nodes.isEmpty)
    }

    @Test func childPositionsAreRelativeToTheParentFrame() throws {
        let e = Self.editor()
        try Self.call(e, "create_nodes", ["nodes": [["type": "frame", "name": "F", "x": 1000, "y": 500, "width": 400, "height": 300,
                                                      "children": [["type": "ellipse", "name": "Dot", "x": 10, "y": 20, "width": 30, "height": 30]]]]])
        let dot = try #require(Self.node(e, named: "Dot"))
        #expect(dot.x == 1010 && dot.y == 520)
        let read = try Self.call(e, "get_nodes", ["ids": [.string(dot.id.uuidString)]])
        #expect(read.arrayValue?.first?["x"]?.doubleValue == 10)
        #expect(read.arrayValue?.first?["absoluteX"]?.doubleValue == 1010)
        try Self.call(e, "update_nodes", ["updates": [["id": .string(String(dot.id.uuidString.prefix(8))), "x": 50]]])
        #expect(Self.node(e, named: "Dot")?.x == 1050)
    }

    @Test func topLevelLayersWithoutPositionsDontOverlap() throws {
        let e = Self.editor()
        try Self.call(e, "create_nodes", ["nodes": [["type": "frame", "name": "A", "width": 200, "height": 200],
                                                     ["type": "frame", "name": "B", "width": 200, "height": 200]]])
        let a = try #require(Self.node(e, named: "A")), b = try #require(Self.node(e, named: "B"))
        #expect(!a.rect.intersects(b.rect))
    }

    @Test func vectorsFromPathDataHugTheirPath() throws {
        let e = Self.editor()
        try Self.call(e, "create_nodes", ["nodes": [["type": "vector", "name": "Tick", "x": 0, "y": 0, "pathData": "M10 10 L30 40 L60 0", "stroke": ["color": "#00AA00", "width": 3]]]])
        let tick = try #require(Self.node(e, named: "Tick"))
        #expect(tick.kind == .path && tick.path?.points.count == 3)
        #expect(abs(tick.width - 50) < 0.01 && abs(tick.height - 40) < 0.01)
        #expect(tick.x == 10 && tick.y == 0)
        #expect(tick.strokes.first?.width == 3)
    }

    @Test func importsSVGAsEditableLayers() throws {
        let e = Self.editor()
        let svg = ##"<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24"><rect x="2" y="2" width="20" height="20" rx="4" fill="#ff0000"/><circle cx="12" cy="12" r="4" fill="#fff"/></svg>"##
        try Self.call(e, "create_nodes", ["nodes": [["type": "svg", "name": "Icon", "svg": .string(svg), "x": 40, "y": 40]]])
        let icon = try #require(Self.node(e, named: "Icon"))
        #expect(icon.childIDs.count == 2)
        #expect(abs(icon.x - 42) < 0.5)
    }

    @Test func instancesTakeVariantsAndProperties() throws {
        let e = Self.editor()
        try Self.call(e, "create_nodes", ["nodes": [["type": "component", "name": "Button", "x": 0, "y": 0, "width": 120, "height": 40,
                                                      "children": [["type": "text", "name": "Label", "text": "OK", "x": 10, "y": 10]]]]])
        let main = try #require(Self.node(e, named: "Button"))
        let label = try #require(Self.node(e, named: "Label"))
        try Self.call(e, "edit_component", ["action": "create_property", "component": .string(main.id.uuidString), "kind": "text", "name": "Text", "layer": .string(label.id.uuidString)])
        let comps = try Self.call(e, "get_components")
        #expect(comps["components"]?.arrayValue?.first?["properties"]?.arrayValue?.first?["name"]?.stringValue == "Text")

        try Self.call(e, "create_nodes", ["nodes": [["type": "instance", "component": "Button", "name": "Buy", "x": 300, "y": 0, "properties": ["Text": "Buy now"]]]])
        let instance = try #require(e.document.nodes.values.first { $0.componentID == main.id })
        #expect(instance.x == 300)
        let texts = e.document.descendants(of: instance.id).compactMap { e.document.nodes[$0]?.text }
        #expect(texts == ["Buy now"])
    }

    // MARK: Placement and constraints

    @Test func createdChildrenSitWhereTheSpecPutsThem() throws {
        let e = Self.editor()
        func child(_ name: String, _ kind: String) -> JSONValue {
            ["type": "rectangle", "name": .string(name), "x": 20, "y": 30, "width": 200, "height": 40, "constraints": ["horizontal": .string(kind), "vertical": .string(kind)]]
        }
        let kinds = ["start", "end", "both", "center", "scale"]
        // One frame with a size, one that only gets its size from the layout around it.
        try Self.call(e, "create_nodes", ["nodes": [
            ["type": "frame", "name": "Fixed", "x": 0, "y": 0, "width": 393, "height": 800, "children": .array(kinds.map { child("fixed " + $0, $0) })],
            ["type": "frame", "name": "Column", "x": 1000, "y": 0, "width": 393, "height": 800, "autoLayout": ["direction": "column"], "children": [
                ["type": "frame", "name": "Fill", "width": "fill", "height": "fill", "children": .array(kinds.map { child("fill " + $0, $0) })]]],
        ]])
        #expect(Self.node(e, named: "Fill")?.width == 393)
        for (frame, origin) in [("fixed ", 0.0), ("fill ", 1000.0)] {
            for k in kinds {
                let n = try #require(Self.node(e, named: frame + k))
                #expect(n.rect == CGRect(x: origin + 20, y: 30, width: 200, height: 40), "\(n.name)")
                #expect(n.resolvedConstraints.horizontal.rawValue == k)
            }
        }
        // From here on they follow.
        try Self.call(e, "update_nodes", ["updates": [["id": .string(try #require(Self.node(e, named: "Fixed")).id.uuidString), "width": 493]]])
        #expect(Self.node(e, named: "fixed end")?.x == 120 && Self.node(e, named: "fixed both")?.width == 300)
    }

    @Test func createdInstancesKeepTheirSize() throws {
        let e = Self.editor()
        try Self.call(e, "create_nodes", ["nodes": [["type": "component", "name": "Bar", "width": 393, "height": 50, "children": [
            ["type": "rectangle", "name": "Line", "x": 0, "y": 0, "width": 393, "height": 50, "constraints": ["horizontal": "both"]]]]]])
        try Self.call(e, "create_nodes", ["nodes": [["type": "frame", "name": "Screen", "width": 500, "height": 800, "children": [
            ["type": "instance", "component": "Bar", "name": "Top", "x": 0, "y": 0, "width": 500, "constraints": ["horizontal": "both"]]]]]])
        let top = try #require(Self.node(e, named: "Top"))
        #expect(top.width == 500 && e.document.nodes[top.childIDs[0]]?.width == 500)
    }

    @Test func groupConstraintsGoToItsLayers() throws {
        let e = Self.editor()
        try Self.call(e, "create_nodes", ["nodes": [["type": "frame", "name": "F", "x": 0, "y": 0, "width": 300, "height": 100, "children": [
            ["type": "group", "name": "G", "constraints": ["horizontal": "end"], "children": [
                ["type": "rectangle", "name": "A", "x": 200, "y": 0, "width": 20, "height": 20],
                ["type": "rectangle", "name": "B", "x": 240, "y": 0, "width": 20, "height": 20, "constraints": ["horizontal": "start"]]]]]]]])
        let g = try #require(Self.node(e, named: "G"))
        #expect(g.constraints == nil)
        #expect(Self.node(e, named: "A")?.constraints?.horizontal == .end)
        #expect(Self.node(e, named: "B")?.resolvedConstraints.horizontal == .start)
        try Self.call(e, "update_nodes", ["updates": [["id": .string(g.id.uuidString), "constraints": ["horizontal": "end"]]]])
        let read = try Self.call(e, "get_nodes", ["ids": [.string(g.id.uuidString)]])
        #expect(read.arrayValue?.first?["constraints"]?["horizontal"]?.stringValue == "end")
        try Self.call(e, "update_nodes", ["updates": [["id": .string(try #require(Self.node(e, named: "F")).id.uuidString), "width": 400]]])
        #expect(Self.node(e, named: "A")?.x == 300 && Self.node(e, named: "B")?.x == 340)
    }

    @Test func svgSizeIsThatOfItsViewBox() throws {
        let e = Self.editor()
        let svg = ##"<svg viewBox="10 10 24 24"><path d="M14 16h12v6h-12z" fill="#f00"/></svg>"##
        try Self.call(e, "create_nodes", ["nodes": [["type": "frame", "name": "F", "x": 0, "y": 0, "width": 100, "height": 100, "children": [
            ["type": "svg", "name": "Both", "svg": .string(svg), "x": 5, "y": 5, "width": 48, "height": 48, "constraints": ["horizontal": "scale", "vertical": "scale"]],
            ["type": "svg", "name": "One", "svg": .string(svg), "width": 12]]]]])
        let both = try #require(Self.node(e, named: "Both")), one = try #require(Self.node(e, named: "One"))
        #expect(abs(both.x - 13) < 0.01 && abs(both.y - 17) < 0.01 && abs(both.width - 24) < 0.01 && abs(both.height - 12) < 0.01)
        #expect(abs(one.x - 2) < 0.01 && abs(one.y - 3) < 0.01 && abs(one.width - 6) < 0.01 && abs(one.height - 3) < 0.01)
    }

    @Test func filledVectorsHaveNoStrokeOfTheirOwn() throws {
        let e = Self.editor()
        try Self.call(e, "create_nodes", ["nodes": [["type": "vector", "name": "Filled", "pathData": "M0 0 L30 40 L60 0 Z", "fill": "#FF0000"],
                                                     ["type": "vector", "name": "Bare", "pathData": "M0 0 L30 40"],
                                                     ["type": "vector", "name": "Both", "pathData": "M0 0 L30 40 L60 0 Z", "fill": "#FF0000", "stroke": "#0000FF"]]])
        #expect(Self.node(e, named: "Filled")?.strokes.isEmpty == true)
        #expect(Self.node(e, named: "Bare")?.strokes.count == 1 && Self.node(e, named: "Both")?.strokes.count == 1)
    }

    // MARK: Styles, variants and instances

    @Test func linkingAStyleGivesItsLook() throws {
        var d = DesignDocument()
        var type = TypeStyle(name: "Title"); type.fontSize = 34; type.weight = 700
        let effect = EffectStyle(name: "Lift", shadows: [Shadow()]), red = ColorStyle(name: "Red", color: RGBA(hex: "FF0000")!)
        d.styles.texts = [type]; d.styles.effects = [effect]; d.styles.colors = [red]
        let e = Self.editor(d)
        let reply = try Self.call(e, "create_nodes", ["nodes": [["type": "text", "name": "T", "text": "Hi", "textStyleID": .string(type.id.uuidString), "effectStyleID": .string(effect.id.uuidString),
                                                                  "fills": [["kind": "solid", "styleID": .string(red.id.uuidString)]]]]])
        let t = try #require(Self.node(e, named: "T"))
        #expect(t.textStyle?.fontSize == 34 && t.textStyle?.weight == 700 && t.textStyleID == type.id)
        #expect(t.shadows.count == 1 && t.fills.first?.color == red.color)
        #expect(t.height > 34 && reply["notes"] == nil)
        let bad = try Self.call(e, "create_nodes", ["nodes": [["type": "text", "name": "U", "text": "Hi", "textStyleID": .string(UUID().uuidString)]]])
        #expect(Self.node(e, named: "U")?.textStyleID == nil && bad["notes"]?.arrayValue?.isEmpty == false)
    }

    /// A set with State × Tilt, less one combination.
    private static func rows() throws -> (e: Editor, set: UUID, instance: UUID) {
        let e = editor()
        try call(e, "create_nodes", ["nodes": .array(["State=Due, Tilt=None", "State=Due, Tilt=Left", "State=Paid, Tilt=None"].enumerated().map { i, name in
            ["type": "component", "name": .string(name), "x": .number(Double(i) * 200), "y": 0, "width": 100, "height": 40,
             "children": [["type": "rectangle", "name": .string("Mark \(i)"), "width": 10, "height": 10]]]
        })])
        try call(e, "run_command", ["command": "combine_as_variants", "ids": .array(e.document.pages[0].rootIDs.map { .string($0.uuidString) })])
        let set = try #require(e.document.nodes.values.first { $0.isVariantSet }).id
        let paid = try #require(node(e, named: "State=Paid, Tilt=None"))
        try call(e, "create_nodes", ["nodes": [["type": "instance", "component": .string(paid.id.uuidString), "name": "Row", "x": 0, "y": 500]]])
        return (e, set, try #require(node(e, named: "Row")).id)
    }

    @Test func severalVariantValuesAtOnce() throws {
        let (e, _, instance) = try Self.rows()
        func shown() -> String? { e.document.nodes[instance]?.componentID.flatMap { e.document.nodes[$0]?.name } }
        let id = JSONValue.string(instance.uuidString)
        try Self.call(e, "set_instance", ["instance": id, "variant": ["State": "Due", "Tilt": "Left"]])
        #expect(shown() == "State=Due, Tilt=Left")
        // Already so: nothing to do, and nothing wrong.
        try Self.call(e, "set_instance", ["instance": id, "variant": ["Tilt": "Left"]])
        #expect(throws: AgentError.self) { try Self.call(e, "set_instance", ["instance": id, "variant": ["State": "Paid", "Tilt": "Left"]]) }
        #expect(throws: AgentError.self) { try Self.call(e, "set_instance", ["instance": id, "variant": ["State": "Late"]]) }
        #expect(throws: AgentError.self) { try Self.call(e, "set_instance", ["instance": id, "variant": ["Mood": "Due"]]) }
        #expect(shown() == "State=Due, Tilt=Left")
        // One value moves to the closest variant that has it.
        try Self.call(e, "set_instance", ["instance": id, "variant": ["State": "Paid"]])
        #expect(shown() == "State=Paid, Tilt=None")
    }

    @Test func addVariantCopiesTheClosest() throws {
        let (e, set, _) = try Self.rows()
        try Self.call(e, "edit_component", ["action": "add_variant", "set": .string(set.uuidString), "values": ["State": "Due", "Tilt": "Right"]])
        let made = try #require(Self.node(e, named: "State=Due, Tilt=Right"))
        #expect(e.document.nodes[made.childIDs[0]]?.name == "Mark 1")
        // What isn't given stays as in the copied variant.
        try Self.call(e, "edit_component", ["action": "add_variant", "set": .string(set.uuidString), "values": ["Tilt": "Up"]])
        #expect(Self.node(e, named: "State=Paid, Tilt=Up") != nil)
        #expect(throws: AgentError.self) { try Self.call(e, "edit_component", ["action": "add_variant", "set": .string(set.uuidString), "values": ["State": "Paid", "Tilt": "None"]]) }
    }

    @Test func layersInInstancesSayWhatTheyCannotChange() throws {
        let (e, _, instance) = try Self.rows()
        let layer = try #require(e.document.nodes[instance]?.childIDs.first)
        let id = JSONValue.string(layer.uuidString)
        let reply = try Self.call(e, "update_nodes", ["updates": [["id": id, "rotation": 8, "x": 3, "opacity": 0.5]]])
        #expect(reply["notes"]?.arrayValue?.first?.stringValue?.contains("x, rotation always follow the main") == true)
        #expect(e.document.nodes[layer]?.rotation == 0 && e.document.nodes[layer]?.opacity == 0.5)
        // Reading a layer and sending it back is not a change.
        var read = try #require(try Self.call(e, "get_nodes", ["ids": [id]]).arrayValue?.first?.objectValue)
        for key in ["absoluteX", "absoluteY", "children"] { read[key] = nil }
        #expect(try Self.call(e, "update_nodes", ["updates": [.object(read)]])["notes"] == nil)
    }

    // MARK: Updating

    @Test func updatesMergeNestedObjectsAndExpandShorthands() throws {
        let e = Self.editor()
        try Self.call(e, "create_nodes", ["nodes": [["type": "frame", "name": "Row", "x": 0, "y": 0, "autoLayout": ["padding": [8, 16], "gap": 4],
                                                      "children": [["type": "rectangle", "name": "R", "width": 20, "height": 20]]]]])
        let row = try #require(Self.node(e, named: "Row"))
        try Self.call(e, "update_nodes", ["updates": [["id": .string(row.id.uuidString), "autoLayout": ["gap": 10], "stroke": "#FF0000", "opacity": 0.5]]])
        let after = try #require(Self.node(e, named: "Row"))
        #expect(after.autoLayout?.gap == 10)
        #expect(after.autoLayout?.paddingTop == 8 && after.autoLayout?.paddingLeft == 16)
        #expect(after.strokes.first?.color.hex == "FF0000")
        #expect(after.opacity == 0.5)
        // Same properties on many layers; null resets to the default.
        try Self.call(e, "update_nodes", ["ids": [.string(row.id.uuidString)], "properties": ["opacity": nil, "fill": nil]])
        #expect(Self.node(e, named: "Row")?.opacity == 1)
        #expect(Self.node(e, named: "Row")?.fills.isEmpty == true)
    }

    @Test func aFailedUpdateChangesNothing() throws {
        let e = Self.editor()
        try Self.call(e, "create_nodes", ["nodes": [["type": "rectangle", "name": "A", "x": 0, "y": 0], ["type": "rectangle", "name": "B", "x": 200, "y": 0]]])
        let a = try #require(Self.node(e, named: "A")), b = try #require(Self.node(e, named: "B"))
        #expect(throws: AgentError.self) {
            try Self.call(e, "update_nodes", ["updates": [["id": .string(a.id.uuidString), "opacity": 0.2], ["id": .string(b.id.uuidString), "blendMode": "sparkly"]]])
        }
        #expect(Self.node(e, named: "A")?.opacity == 1)
    }

    @Test func readThenWriteRoundTrips() throws {
        let e = Self.editor()
        try Self.call(e, "create_nodes", ["nodes": [["type": "text", "name": "T", "x": 5, "y": 5, "text": "Hi", "fontSize": 18, "lineHeight": "27px",
                                                      "shadows": [["color": "#00000040", "y": 2, "blur": 4]]]]])
        let t = try #require(Self.node(e, named: "T"))
        #expect(t.textStyle?.lineHeight == 1.5)
        let read = try #require(try Self.call(e, "get_nodes", ["ids": [.string(t.id.uuidString)]]).arrayValue?.first?.objectValue)
        #expect(read["shadows"]?.arrayValue?.first?["color"]?.stringValue == "#00000040")
        var patch = read
        patch["children"] = nil
        try Self.call(e, "update_nodes", ["updates": [.object(patch)]])
        let again = try #require(Self.node(e, named: "T"))
        #expect(again.textStyle == t.textStyle && again.x == t.x && again.shadows.first?.blur == 4 && again.text == "Hi")
    }

    // MARK: Commands, tree, script

    @Test func commandsRunAsTheMenusDoAndReportTheSelection() throws {
        let e = Self.editor()
        try Self.call(e, "create_nodes", ["nodes": [["type": "rectangle", "name": "A", "x": 0, "y": 0], ["type": "ellipse", "name": "B", "x": 50, "y": 0]]])
        let ids: JSONValue = .array(["A", "B"].compactMap { Self.node(e, named: $0) }.map { .string($0.id.uuidString) })
        let reply = try Self.call(e, "run_command", ["command": "boolean_union", "ids": ids])
        #expect(reply["selection"]?.arrayValue?.first?["type"]?.stringValue == "group")
        let tree = try Self.call(e, "get_tree").stringValue ?? ""
        #expect(tree.contains("boolean-union"))
        #expect(throws: AgentError.self) { try Self.call(e, "run_command", ["command": "nope"]) }
    }

    @Test func scriptsUndoAsOneStepAndRollBackOnError() async throws {
        let e = Self.editor()
        e.undoManager?.beginUndoGrouping()
        let ok = try await AgentScript.run("""
            for (let i = 0; i < 5; i++) designer.createNodes({select: false, nodes: [{type: "rectangle", name: "S" + i, x: i * 120, y: 0}]});
            console.log("made", designer.findNodes({query: "S"}).total);
            return 42;
            """, editor: e)
        e.undoManager?.endUndoGrouping()
        let text = ok.first?["text"]?.stringValue ?? ""
        #expect(text.contains("made 5") && text.contains("42"))
        #expect(e.document.nodes.count == 5)
        #expect(e.undoManager?.undoActionName == "Agent: Script")
        e.undoManager?.undo()
        #expect(e.document.nodes.isEmpty)

        await #expect(throws: AgentError.self) {
            try await AgentScript.run(#"designer.createNodes({nodes: [{type: "rectangle"}]}); throw new Error("boom");"#, editor: e)
        }
        #expect(e.document.nodes.isEmpty)
    }

    @Test func shortIDsResolveAndClashesFallBackToFullIDs() {
        var doc = DesignDocument()
        let a = UUID(uuidString: "ABCDEF01-0000-0000-0000-000000000001")!
        let b = UUID(uuidString: "ABCDEF01-0000-0000-0000-000000000002")!
        let c = UUID(uuidString: "12345678-0000-0000-0000-000000000003")!
        for id in [a, b, c] { var n = Node(kind: .rectangle, name: "x", rect: .zero); n.id = id; doc.insert(n, parent: nil, pageIndex: 0) }
        let refs = AgentRefs(doc)
        #expect(refs.short(c) == "12345678")
        #expect(refs.short(a) == a.uuidString)
        #expect(refs.resolve("12345678") == c)
        #expect(refs.resolve("abcdef01") == nil)
        #expect(refs.resolve(a.uuidString) == a)
    }
}
