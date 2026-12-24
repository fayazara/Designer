import AppKit
import Foundation
import Testing
@testable import DesignerRendering

/// Agents coming, going and being seen at work.
@MainActor
struct AgentPresenceTests {
    private let editor = Editor(document: DesignDocument())
    private let undo = UndoManager()

    init() { editor.undoManager = undo }

    private func agent(_ name: String = "claude-code") -> AgentParticipant {
        let a = AgentParticipant()
        a.introduce(["name": .string(name)])
        return a
    }

    @discardableResult
    private func call(_ name: String, _ args: JSONValue = [:], as agent: AgentParticipant) async throws -> String {
        try await AgentTools.call(name, AgentArguments(args), on: editor, as: agent).compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
    }

    private func build(_ name: String, x: Double = 0, as agent: AgentParticipant) async throws {
        try await call("create_nodes", ["nodes": [["type": "rectangle", "name": .string(name), "x": .number(x), "y": 0, "width": 10, "height": 10]]], as: agent)
    }

    private var names: Set<String> { Set(editor.document.nodes.values.map(\.name)) }

    // MARK: Coming back

    @Test func aReturningAgentUndoesItsEarlierSteps() async throws {
        let first = agent()
        try await build("A", as: first)
        try await build("B", as: first)
        first.leave([editor])
        editor.inOwnUndoGroup { editor.perform("Edit") { doc in for id in Array(doc.nodes.values.map(\.id)) { doc.nodes[id]!.y = 50 } } }
        let again = agent()
        try await call("undo", as: again)
        #expect(names == ["A"])
        try await call("redo", as: again)
        #expect(names == ["A", "B"])
        #expect(editor.departedAgents.isEmpty)
    }

    @Test func otherAgentsDontGetThoseSteps() async throws {
        let first = agent()
        try await build("A", as: first)
        // Still connected, so a second one of the same name is somebody else.
        #expect(try await call("undo", as: agent()).contains("Nothing of yours"))
        first.leave([editor])
        #expect(try await call("undo", as: agent("codex")).contains("Nothing of yours"))
        #expect(try await call("undo", as: AgentParticipant()).contains("Nothing of yours"))
        #expect(names == ["A"])
    }

    @Test func aDraftWaitsForItsAgent() async throws {
        let first = agent()
        try await call("drafts", ["action": "start", "name": "Idea"], as: first)
        try await build("A", as: first)
        first.leave([editor])
        let again = agent()
        #expect(try await call("get_document", as: again).contains("still open"))
        try await build("B", as: again)
        #expect(names.isEmpty)
        #expect(editor.drafts.first?.agentID == again.id)
        try await call("undo", as: again)
        try await call("undo", as: again)
        #expect(editor.drafts.first?.isEmpty == true)
    }

    @Test func decisionsReachAnAgentThatWasAway() async throws {
        let first = agent()
        try await call("drafts", ["action": "start", "name": "Idea"], as: first)
        try await build("A", as: first)
        first.leave([editor])
        editor.rejectDraft(editor.drafts[0], reason: "too loud")
        let again = agent()
        await #expect(throws: AgentError.self) { try await build("B", as: again) }
        #expect(names.isEmpty)
        try await build("B", as: again)
        #expect(names == ["B"])
    }

    // MARK: Being seen

    @Test func workersComeAndGo() async throws {
        editor.presence.linger = .milliseconds(60)
        let a = agent()
        try await call("get_document", as: a)
        #expect(editor.presence.workers.map(\.name) == ["Claude Code"])
        try await build("A", as: a)
        #expect(editor.presence.workers.count == 1)
        for _ in 0..<100 where !editor.presence.workers.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(editor.presence.workers.isEmpty)
    }

    @Test func aReconnectKeepsItsPlace() async throws {
        let a = agent(), b = agent("codex")
        try await call("get_document", as: a)
        try await call("get_document", as: b)
        a.leave([editor])
        try await call("get_document", as: agent())
        #expect(editor.presence.workers.map(\.name) == ["Claude Code", "Codex"])
        #expect(AgentPill.text(editor.presence.workers) == "Claude Code and Codex are working")
    }

    @Test func pointsAtTheTopmostChanges() async throws {
        let a = agent()
        try await call("create_nodes", ["nodes": [["type": "frame", "name": "Card", "width": 100, "height": 100, "children": [["type": "rectangle", "name": "R", "width": 10, "height": 10]]]]], as: a)
        let id = { (n: String) in editor.document.nodes.values.first { $0.name == n }!.id }
        #expect(editor.presence.lastChanged == [id("Card")])
        try await call("update_nodes", ["updates": [["id": .string(id("R").uuidString), "fill": "#FF0000"]]], as: a)
        #expect(editor.presence.lastChanged == [id("R")])
    }

    @Test func showingTheWorkGoesThereAndKeepsTheSelection() async throws {
        editor.viewportSize = CGSize(width: 800, height: 600)
        let a = agent()
        try await build("A", x: 5000, as: a)
        editor.perform("Edit") { $0.pages.append(Page(name: "Other")) }
        editor.selectPage(editor.document.pages[1].id)
        editor.showAgentWork()
        #expect(editor.pageIndex == 0 && editor.selection.isEmpty)
        #expect(editor.visiblePageRect.contains(CGPoint(x: 5005, y: 5)))
    }

    @Test func pointsAtWhatTheChangeIsAbout() async throws {
        let a = agent()
        try await call("create_nodes", ["nodes": [["type": "frame", "name": "Card", "width": 200, "autoLayout": ["direction": "column", "padding": 10], "children": [["type": "text", "name": "T", "text": "Hi", "fontSize": 12]]]]], as: a)
        let id = { (n: String) in editor.document.nodes.values.first { $0.name == n }!.id }
        // The card grows with its text, but the text is what changed.
        try await call("update_nodes", ["updates": [["id": .string(id("T").uuidString), "text": "Hi there", "fontSize": 40]]], as: a)
        #expect(editor.presence.lastChanged == [id("T")])
        try await call("create_nodes", ["parent": .string(id("Card").uuidString), "nodes": [["type": "text", "name": "New", "text": "More"]]], as: a)
        #expect(editor.presence.lastChanged == [id("New")])
    }

    // MARK: Several copies of the app

    @Test func quittingOneCopyLeavesTheOthersReachable() async throws {
        let folder = URL(filePath: "/tmp/designer-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "a.sock")
        func canConnect() -> Bool { AgentSocket.connect(to: url).map { close($0); return true } ?? false }
        let one = AgentServer(url: url), two = AgentServer(url: url)
        one.start()
        two.start()
        #expect(!one.isReachable && two.isReachable)
        one.stop()
        #expect(two.isReachable && canConnect())
        one.start()
        #expect(one.isReachable && !two.isReachable)
        one.stop()
        // The one left notices by itself.
        for _ in 0..<150 where !two.isReachable { try await Task.sleep(for: .milliseconds(20)) }
        #expect(two.isReachable && canConnect())
        two.stop()
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func aCrashedCopysSocketIsReplaced() throws {
        let folder = URL(filePath: "/tmp/designer-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "a.sock")
        let server = AgentServer(url: url)
        server.start()
        // A socket file with nobody behind it.
        unlink(url.path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        #expect(AgentSocket.withAddress(of: url) { bind(fd, $0, $1) } == 0)
        close(fd)
        #expect(!server.isReachable)
        server.takeOver(checkingForLife: true)
        #expect(server.isReachable)
        server.stop()
    }
}
