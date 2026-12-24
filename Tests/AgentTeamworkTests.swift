import AppKit
import Foundation
import Testing
@testable import DesignerRendering

/// An agent and the user in one document: neither gets in the other's way, and each can see and
/// undo what is theirs.
@MainActor
struct AgentTeamworkTests {
    private final class Desk {
        let editor: Editor
        let undo = UndoManager()
        let agent = AgentParticipant()
        init(_ doc: DesignDocument = DesignDocument()) {
            editor = Editor(document: doc)
            editor.undoManager = undo
        }

        /// A user action, in an undo step of its own as an event would make it.
        func user(_ name: String = "Edit", _ body: (inout DesignDocument) -> Void) {
            editor.inOwnUndoGroup { editor.perform(name, body) }
        }

        func blocks(_ name: String, _ args: JSONValue = [:], as other: AgentParticipant? = nil) async throws -> [String] {
            try await AgentTools.call(name, AgentArguments(args), on: editor, as: other ?? agent).compactMap { $0["text"]?.stringValue }
        }

        @discardableResult
        func call(_ name: String, _ args: JSONValue = [:], as other: AgentParticipant? = nil) async throws -> String {
            try await blocks(name, args, as: other).joined(separator: "\n")
        }

        subscript(_ name: String) -> Node? { editor.document.nodes.values.first { $0.name == name } }
        func id(_ name: String) -> JSONValue { .string(self[name]!.id.uuidString) }
        func set(_ name: String, _ body: (inout Node) -> Void) { let id = self[name]!.id; user { body(&$0.nodes[id]!) } }
    }

    private static func box(_ name: String, _ rect: CGRect, _ kind: NodeKind = .rectangle, fill: String = "FFFFFF") -> Node {
        var n = Node(kind: kind, name: name, rect: rect)
        n.fills = [Paint(RGBA(hex: fill)!)]
        return n
    }

    private static func label(_ name: String, _ text: String, at p: CGPoint, color: String = "000000") -> Node {
        var n = Node(kind: .text, name: name, rect: CGRect(origin: p, size: CGSize(width: 10, height: 10)))
        n.text = text
        n.textStyle = TextStyle()
        n.fills = [Paint(RGBA(hex: color)!)]
        TextLayout.fit(&n)
        return n
    }

    private static func document(_ children: [Node], in frame: Node? = nil) -> DesignDocument {
        var doc = DesignDocument()
        if let frame { doc.insert(frame, parent: nil, pageIndex: 0) }
        for c in children { doc.insert(c, parent: frame?.id, pageIndex: 0) }
        return doc
    }

    // MARK: Staying out of the way

    @Test func editsLeaveTheUsersSelectionAndPageAlone() async throws {
        let d = Desk(Self.document([Self.box("A", CGRect(x: 0, y: 0, width: 50, height: 50)), Self.box("B", CGRect(x: 100, y: 0, width: 50, height: 50))]))
        let mine = d["A"]!.id, page = d.editor.currentPageID
        d.editor.selection = [mine]
        try await d.call("create_nodes", ["nodes": [["type": "frame", "name": "New", "x": 300, "y": 0]]])
        try await d.call("duplicate_nodes", ["ids": [d.id("B")]])
        try await d.call("run_command", ["command": "select_all", "ids": [d.id("B")]])
        let made = try await d.blocks("manage_pages", ["action": "create", "name": "Drafts"])
        #expect(made[0].contains("\"userIsOn\":\"Page 1\""))
        try await d.call("create_nodes", ["page": "Drafts", "nodes": [["type": "rectangle", "name": "Draft"]]])
        #expect(d.editor.document.pages[1].rootIDs == [d["Draft"]!.id])
        #expect(d.editor.selection == [mine] && d.editor.currentPageID == page)

        try await d.call("create_nodes", ["page": "Drafts", "select": true, "nodes": [["type": "rectangle", "name": "Shown"]]])
        #expect(d.editor.selection == [d["Shown"]!.id] && d.editor.currentPage.name == "Drafts")
    }

    @Test func commandsOnTheUsersSelectionLeaveThemWithTheResult() async throws {
        let d = Desk(Self.document([Self.box("A", CGRect(x: 0, y: 0, width: 50, height: 50)), Self.box("B", CGRect(x: 100, y: 0, width: 50, height: 50))]))
        d.editor.selection = [d["A"]!.id, d["B"]!.id]
        try await d.call("run_command", ["command": "group"])
        let group = try #require(d.editor.document.nodes.values.first { $0.kind == .group })
        #expect(d.editor.selection == [group.id])
        #expect(d.undo.undoActionName.hasPrefix("Agent: "))
        try await d.call("delete_nodes", ["ids": [.string(group.id.uuidString)]])
        #expect(d.editor.selection.isEmpty)
    }

    @Test func anEditWaitsForTheUsersDrag() async throws {
        let d = Desk(Self.document([Self.box("A", CGRect(x: 0, y: 0, width: 50, height: 50)), Self.box("B", CGRect(x: 100, y: 0, width: 50, height: 50))]))
        let a = d["A"]!.id
        d.editor.beginGesture()
        async let edit = d.call("update_nodes", ["updates": [["id": d.id("B"), "fill": "#FF0000"]]])
        try await Task.sleep(for: .milliseconds(120))
        d.editor.updateInGesture { $0.nodes[a]?.x = 40 }
        #expect(d["B"]!.fills[0].color.hex == "FFFFFF")
        d.editor.cancelGesture()
        _ = try await edit
        #expect(d["B"]!.fills[0].color.hex == "FF0000")
        #expect(d["A"]!.x == 0)
    }

    // MARK: Undo

    @Test func undoReversesOnlyTheAgentsOwnSteps() async throws {
        let d = Desk(Self.document([Self.box("Card", CGRect(x: 0, y: 0, width: 100, height: 100)), Self.box("Other", CGRect(x: 200, y: 0, width: 50, height: 50))]))
        try await d.call("update_nodes", ["updates": [["id": d.id("Card"), "fill": "#FF0000", "opacity": 0.5, "x": 10]]])
        d.set("Card") { $0.x += 100; $0.name = "Hero" }
        d.set("Hero") { $0.opacity = 0.8 }
        d.set("Other") { $0.fills[0].color = .black }

        let reply = try await d.call("undo")
        #expect(d["Hero"]!.fills[0].color.hex == "FFFFFF")
        #expect(d["Hero"]!.x == 100, "the agent's 10 is taken back, the user's 100 stays")
        #expect(d["Hero"]!.opacity == 0.8 && reply.contains("opacity"))
        #expect(d["Other"]!.fills[0].color.hex == "000000")
        #expect(try await d.call("undo").contains("Nothing of yours"))

        try await d.call("redo")
        #expect(d["Hero"]!.fills[0].color.hex == "FF0000")
        // The user can still walk all the way back.
        while d.undo.canUndo { d.undo.undo() }
        #expect(d["Card"]!.x == 0 && d["Card"]!.opacity == 1 && d["Other"]!.fills[0].color.hex == "FFFFFF")
    }

    @Test func undoWithNothingInBetweenUsesTheDocumentsOwnStack() async throws {
        let d = Desk(Self.document([Self.box("A", CGRect(x: 0, y: 0, width: 50, height: 50))]))
        d.set("A") { $0.y = 5 }
        for x in [10, 20, 30] { try await d.call("update_nodes", ["updates": [["id": d.id("A"), "x": .number(Double(x))]]]) }
        try await d.call("undo", ["steps": 2])
        #expect(d["A"]!.x == 10 && d.undo.canRedo)
        try await d.call("redo", ["steps": 2])
        #expect(d["A"]!.x == 30 && !d.undo.canRedo)
        try await d.call("undo", ["steps": 9])
        #expect(d["A"]!.x == 0 && d["A"]!.y == 5)
        #expect(d.undo.undoActionName == "Edit")
    }

    @Test func undoWontDeleteWhatTheUserBuiltOn() async throws {
        let d = Desk()
        try await d.call("create_nodes", ["nodes": [["type": "frame", "name": "Screen", "x": 0, "y": 0, "width": 200, "height": 200]]])
        let screen = d["Screen"]!.id
        d.user { $0.insert(Self.box("Mine", CGRect(x: 10, y: 10, width: 20, height: 20)), parent: screen, pageIndex: 0) }
        await #expect(throws: AgentError.self) { try await d.call("undo") }
        #expect(d["Screen"] != nil && d["Mine"] != nil)
        // Without it the step can go.
        let mine = d["Mine"]!.id
        d.user { $0.delete(mine) }
        try await d.call("undo")
        #expect(d["Screen"] == nil && d.editor.document.pages[0].rootIDs.isEmpty)
    }

    @Test func undoingADeletionPutsLayersBackWhereTheyBelong() async throws {
        var frame = Self.box("Frame", CGRect(x: 0, y: 0, width: 300, height: 100), .frame)
        frame.clipsContent = true
        let d = Desk(Self.document(["A", "B", "C"].enumerated().map { Self.box($1, CGRect(x: $0 * 60, y: 0, width: 50, height: 50)) }, in: frame))
        try await d.call("delete_nodes", ["ids": [d.id("B")]])
        let id = d["Frame"]!.id
        d.user { $0.translate(id, dx: 500, dy: 0); $0.insert(Self.box("D", CGRect(x: 700, y: 0, width: 50, height: 50)), parent: id, pageIndex: 0) }
        try await d.call("undo")
        #expect(d["Frame"]!.childIDs.map { d.editor.document.nodes[$0]!.name } == ["A", "B", "C", "D"])
        #expect(d["B"]!.x == 560, "it follows its frame")
    }

    @Test func twoAgentsUndoTheirOwnWork() async throws {
        let d = Desk(Self.document([Self.box("A", CGRect(x: 0, y: 0, width: 50, height: 50))]))
        let second = AgentParticipant()
        try await d.call("get_document", as: second)
        try await d.call("update_nodes", ["updates": [["id": d.id("A"), "opacity": 0.5]]])
        let news = try await d.call("update_nodes", ["updates": [["id": d.id("A"), "rotation": 45]]], as: second)
        #expect(news.contains("Another agent changed"))
        try await d.call("undo")
        #expect(d["A"]!.opacity == 1 && d["A"]!.rotation == 45)
    }

    // MARK: Scripts

    @Test func scriptsMergeWithWhatTheUserDoesMeanwhile() async throws {
        let d = Desk(Self.document([Self.box("A", CGRect(x: 0, y: 0, width: 50, height: 50)), Self.box("B", CGRect(x: 100, y: 0, width: 50, height: 50))]))
        let slow = "const t = Date.now(); while (Date.now() - t < 400) {}"
        let ok = Task { try await d.call("run_script", ["code": .string("designer.updateNodes({updates: [{id: \"\(d["A"]!.id)\", fill: \"#00FF00\"}]}); \(slow) return 'ok'")]) }
        try await Task.sleep(for: .milliseconds(150))
        d.set("A") { $0.name = "Renamed" }
        #expect(try await ok.value.contains("ok"))
        #expect(d["Renamed"]!.fills[0].color.hex == "00FF00")

        let failing = Task { try await d.call("run_script", ["code": .string("designer.deleteNodes({ids: [\"\(d["B"]!.id)\"]}); \(slow) throw new Error('no')")]) }
        try await Task.sleep(for: .milliseconds(150))
        d.set("B") { $0.opacity = 0.3 }
        await #expect(throws: AgentError.self) { _ = try await failing.value }
        #expect(d["B"]!.opacity == 0.3, "a failed script doesn't take the user's edit with it")
        d.undo.undo()
        #expect(d["B"]!.opacity == 1)
    }

    // MARK: What changed

    @Test func theAgentIsToldWhatTheUserChanged() async throws {
        var frame = Self.box("Card", CGRect(x: 0, y: 0, width: 300, height: 200), .frame)
        frame.clipsContent = true
        let d = Desk(Self.document([Self.box("Photo", CGRect(x: 10, y: 10, width: 50, height: 50)), Self.box("Button", CGRect(x: 10, y: 100, width: 80, height: 30))], in: frame))
        #expect(try await d.call("get_changes").contains("Nobody"))
        try await d.call("update_nodes", ["updates": [["id": d.id("Button"), "fill": "#2563EB"]]])
        #expect(try await d.call("get_changes").contains("Nobody"), "its own edits aren't news")

        let card = d["Card"]!.id
        d.user { $0.translate(card, dx: 40, dy: 0) }
        d.set("Button") { $0.fills[0].color = RGBA(hex: "1D4ED8")!; $0.x += 2 }
        let first = try await d.blocks("get_tree"), second = try await d.blocks("get_tree")
        #expect(first.count == 2 && first[1].contains("\"Button\"") && !first[1].contains("Photo"))
        #expect(second.count == 1, "said once, not on every call")

        let raw = try await d.blocks("get_changes")[0]
        let changes = try JSONValue.decoder.decode(JSONValue.self, from: Data(raw.utf8))["changes"]?.arrayValue ?? []
        #expect(Set(changes.compactMap { $0["name"]?.stringValue }) == ["Card", "Button"], "the photo only went along")
        let button = changes.first { $0["name"]?.stringValue == "Button" }?["properties"]
        #expect(button?["x"]?["from"]?.doubleValue == 10 && button?["x"]?["to"]?.doubleValue == 12)
        #expect(button?["fills"]?["to"]?.compactString.contains("#1D4ED8") == true)
        #expect(try await d.call("get_changes").contains("Nobody"))

        // Back and forth leaves nothing to tell.
        d.set("Photo") { $0.opacity = 0.2 }
        try await d.call("get_tree")
        d.set("Photo") { $0.opacity = 1 }
        #expect(try await d.call("get_changes").contains("Nobody"))
    }

    // MARK: Checks

    @Test func checksFindWhatAnEyeMisses() throws {
        var frame = Self.box("Screen", CGRect(x: 0, y: 0, width: 300, height: 300), .frame)
        frame.clipsContent = true
        var cut = Self.label("Cut", "One two three four five six", at: CGPoint(x: 20, y: 20))
        cut.textStyle?.sizing = .fixedSize; cut.width = 60; cut.height = 20
        let doc = {
            var doc = Self.document([
                cut,
                Self.label("Outside", "Runs past the edge", at: CGPoint(x: 240, y: 80)),
                Self.label("Pale", "Hard to read", at: CGPoint(x: 20, y: 120), color: "BBBBBB"),
                Self.label("Fine", "Easy to read", at: CGPoint(x: 20, y: 160)),
                Self.label("Under", "Two labels", at: CGPoint(x: 20, y: 200)),
                Self.label("Over", "in one place", at: CGPoint(x: 26, y: 204)),
                Self.box("Left", CGRect(x: 150, y: 220, width: 40, height: 40), fill: "2563EB"),
                Self.box("Nudged", CGRect(x: 151.5, y: 263, width: 90, height: 20), fill: "2463EA"),
            ], in: frame)
            doc.styles.colors = [ColorStyle(name: "Primary", color: RGBA(hex: "2563EB")!)]
            return doc
        }()
        let issues = AgentChecks.run(Array(doc.nodes.keys), in: doc)
        func names(_ rule: AgentChecks.Rule) -> Set<String> { Set(issues.filter { $0.rule == rule }.map { doc.nodes[$0.id]!.name }) }
        #expect(names(.clippedText) == ["Cut", "Outside"])
        #expect(names(.contrast) == ["Pale"])
        #expect(issues.filter { $0.rule == .overlap }.count == 1)
        #expect(names(.misaligned).isSubset(of: ["Left", "Nudged"]) && !names(.misaligned).isEmpty)
        #expect(names(.offStyle) == ["Left", "Nudged"])
    }

    @Test func contrastLooksAtWhatIsReallyBehind() {
        func ratioIssue(_ under: [Node], page: String = "FFFFFF") -> Bool {
            var doc = Self.document(under + [Self.label("T", "White words", at: CGPoint(x: 20, y: 20), color: "FFFFFF")])
            doc.pages[0].background = RGBA(hex: page)!
            let id = doc.nodes.values.first { $0.name == "T" }!.id
            return AgentChecks.run([id], in: doc).contains { $0.rule == .contrast }
        }
        let area = CGRect(x: 0, y: 0, width: 300, height: 100)
        var gradient = Self.box("G", area); gradient.fills[0].kind = .linear
        var veil = Self.box("V", area, fill: "000000"); veil.fills[0].color.a = 0.8
        var faint = veil; faint.id = UUID(); faint.fills[0].color.a = 0.1
        #expect(ratioIssue([]))
        #expect(!ratioIssue([], page: "111111"))
        #expect(!ratioIssue([Self.box("D", area, fill: "1E3A8A")]))
        #expect(!ratioIssue([veil]))
        #expect(ratioIssue([faint]))
        #expect(!ratioIssue([gradient]), "can't tell, so it says nothing")
        #expect(!ratioIssue([Self.box("Half", CGRect(x: 0, y: 0, width: 40, height: 100), fill: "000000")]))
    }

    @Test func editsReportOnlyTheProblemsTheyBringIn() async throws {
        let frame = Self.box("Screen", CGRect(x: 0, y: 0, width: 300, height: 300), .frame)
        let d = Desk(Self.document([Self.label("Old", "Was pale before", at: CGPoint(x: 20, y: 20), color: "CCCCCC"),
                                    Self.label("New", "Readable", at: CGPoint(x: 20, y: 100))], in: frame))
        #expect(try await d.blocks("update_nodes", ["updates": [["id": d.id("Old"), "opacity": 0.95]]]).count == 1)
        let reply = try await d.call("update_nodes", ["updates": [["id": d.id("New"), "fill": "#DDDDDD"]]])
        #expect(reply.contains("low-contrast: \"New\"") && !reply.contains("\"Old\""))
        #expect(try await d.call("check_design").contains("\"Old\""))
    }

    @Test func letterspaceAndLineSpaceArentMistakes() {
        // A keypad digit's tall line box reaches over the letters under it, but the glyphs don't touch.
        var digit = Self.label("9", "9", at: CGPoint(x: 100, y: 100))
        digit.textStyle?.fontSize = 36; TextLayout.fit(&digit)
        let doc = Self.document([digit, Self.label("WXYZ", "WXYZ", at: CGPoint(x: 95, y: digit.y + digit.height - 5))])
        #expect(!AgentChecks.run(Array(doc.nodes.keys), in: doc).contains { $0.rule == .overlap })
    }

    // MARK: Merging

    @Test func mergedListsKeepBothSides() {
        let ids = (0..<6).map { _ in UUID() }
        let (a, b, c, x, y) = (ids[0], ids[1], ids[2], ids[3], ids[4])
        #expect(AgentMerge.list([a, b, c], [a, x, b, c], [a, b, c, y]) == [a, x, b, c, y])
        #expect(AgentMerge.list([a, b, c], [a, c], [y, a, b, c]) == [y, a, c])
        #expect(AgentMerge.list([a, b, c], [c, b, a], [a, b, y, c]) == [c, b, y, a])
        #expect(AgentMerge.list([a, b, c], [a, b, c, x], [b, a]) == [b, x, a] || AgentMerge.list([a, b, c], [a, b, c, x], [b, a]) == [b, a, x])
    }

    @Test func mergeKeepsTheTreeWhole() throws {
        let p = Self.box("P", CGRect(x: 0, y: 0, width: 200, height: 200), .frame), q = Self.box("Q", CGRect(x: 300, y: 0, width: 200, height: 200), .frame)
        var base = Self.document([p, q])
        let kids = (0..<4).map { Self.box("K\($0)", CGRect(x: $0 * 20, y: 0, width: 10, height: 10)) }
        for k in kids { base.insert(k, parent: p.id, pageIndex: 0) }
        // Both move the same layer, to different places; each moves another; pages gain and lose.
        var target = base, current = base
        target.move(kids[0].id, toParent: q.id, pageIndex: 0, at: nil)
        target.move(kids[1].id, toParent: nil, pageIndex: 0, at: nil)
        target.pages.append(Page(name: "T"))
        current.move(kids[0].id, toParent: nil, pageIndex: 0, at: nil)
        current.move(kids[2].id, toParent: q.id, pageIndex: 0, at: nil)
        current.delete(kids[3].id)
        current.pages.append(Page(name: "C"))
        let out = try AgentMerge.apply(from: base, to: target, onto: current).document
        var reached: [UUID] = out.pages.flatMap(\.rootIDs)
        var i = 0
        while i < reached.count { reached += out.nodes[reached[i]]!.childIDs; i += 1 }
        #expect(reached.count == Set(reached).count && Set(reached) == out.nodes.keys)
        for n in out.nodes.values { for c in n.childIDs { #expect(out.nodes[c]?.parentID == n.id) } }
        #expect(out.nodes[kids[0].id]?.parentID == nil && out.nodes[kids[2].id]?.parentID == q.id)
        #expect(Set(out.pages.map(\.name)) == ["Page 1", "T", "C"])

        // Nested into each other by the two sides: refused, not a loop.
        target = base; current = base
        target.move(p.id, toParent: q.id, pageIndex: 0, at: nil)
        current.move(q.id, toParent: p.id, pageIndex: 0, at: nil)
        #expect(throws: AgentError.self) { try AgentMerge.apply(from: base, to: target, onto: current) }
    }
}
