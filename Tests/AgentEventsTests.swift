import AppKit
import Foundation
import SwiftUI
import Testing
@testable import DesignerRendering

/// What the user says reaching agents: as events, with replies, across restarts, and what the
/// user is told about it.
@MainActor
struct AgentEventsTests {
    private let editor = Editor(document: DesignDocument())
    private let undo = UndoManager()

    init() { editor.undoManager = undo }

    private var documentID: JSONValue { .string(editor.document.documentID.uuidString) }

    private func agent(_ name: String = "claude-code") -> AgentParticipant {
        let a = AgentParticipant()
        a.introduce(["name": .string(name)])
        return a
    }

    @discardableResult
    private func call(_ name: String, _ args: JSONValue = [:], as agent: AgentParticipant) async throws -> String {
        try await AgentTools.call(name, AgentArguments(args), on: editor, as: agent).compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
    }

    @discardableResult
    private func comment(_ text: String) -> UUID {
        editor.beginComment(at: CGPoint(x: 10, y: 10), on: nil)
        editor.postComment(text)
        return editor.document.comments.last!.id
    }

    private func request(_ method: String, _ params: JSONValue, as agent: AgentParticipant) async -> JSONValue? {
        await AgentProtocol.handle(["jsonrpc": "2.0", "id": 7, "method": .string(method), "params": params], as: agent)
    }

    private func subscribe(_ agent: AgentParticipant, cursor: JSONValue = nil) async throws -> (Task<Void, Never>, () -> [JSONValue]) {
        final class Box { var all: [JSONValue] = [] }
        let box = Box()
        let params: JSONValue = ["name": .string(AgentEvents.feedback), "arguments": ["document": documentID], "cursor": cursor]
        let task = Task { await AgentEvents.shared.stream(7, params, as: agent) { box.all.append($0) } }
        for _ in 0..<100 where box.all.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        return (task, { box.all })
    }

    private func short(_ id: UUID) -> JSONValue { .string(AgentHandlers.short(id)) }

    // MARK: Protocol

    @Test func eventsAreOfferedOnlyToClientsThatKnowThem() async throws {
        let a = agent()
        let modern = await request("server/discover", [:], as: a)
        #expect(modern?["result"]?["capabilities"]?["extensions"]?[AgentEvents.extensionID] != nil)
        let legacy = await request("initialize", ["protocolVersion": "2025-11-25"], as: a)
        #expect(legacy?["result"]?["capabilities"]?["extensions"] == nil)
        let list = await request("events/list", [:], as: a)
        let type = try #require(list?["result"]?["events"]?.arrayValue?.first)
        #expect(type["name"]?.stringValue == AgentEvents.feedback && type["inputSchema"]?["type"]?.stringValue == "object" && type["payloadSchema"] != nil)
        #expect(type["delivery"] == ["push", "poll"] && list?["result"]?["resultType"]?.stringValue == "complete")
        #expect(await request("events/poll", ["name": "nope"], as: a)?["error"]?["code"]?.intValue == -32023)
        #expect(await request("events/poll", ["name": .string(AgentEvents.feedback), "arguments": ["page": "x"]], as: a)?["error"]?["code"]?.intValue == -32602)
    }

    @Test func aCommentIsPushedAndThenSeen() async throws {
        let a = agent()
        #expect(editor.agentReach != .listening("Claude Code"))
        let (task, sent) = try await subscribe(a)
        #expect(sent()[0]["method"]?.stringValue == "notifications/events/active")
        #expect(editor.agentReach == .listening("Claude Code"))
        let id = comment("Bigger logo")
        let event = try #require(sent().last)
        #expect(event["method"]?.stringValue == "notifications/events/event")
        #expect(event["params"]?["_meta"]?[AgentEvents.subscriptionKey]?.intValue == 7)
        let data = event["params"]?["data"]
        #expect(data?["kind"]?.stringValue == "comment" && data?["text"]?.stringValue == "Bigger logo" && data?["comment"] == short(id))
        #expect(data?["document"]?["id"] == documentID && event["params"]?["cursor"]?.stringValue != nil)
        // Pushing isn't reading: "Seen" waits until the agent is back.
        #expect(editor.receipts[id]?.stage == .sent)
        #expect(try await call("get_tree", as: a).contains("Bigger logo"))
        #expect(editor.receipts[id]?.stage == .seen && editor.receipts[id]?.agent == "Claude Code")
        #expect(try await !call("get_tree", as: a).contains("Bigger logo"))
        task.cancel()
        await task.value
        #expect(editor.agentReach != .listening("Claude Code"))
        let count = sent().count
        comment("After")
        #expect(sent().count == count)
    }

    @Test func aStreamPicksUpWhereItLeftOff() async throws {
        let a = agent()
        let (first, sent) = try await subscribe(a)
        comment("One")
        let cursor = try #require(sent().last?["params"]?["cursor"])
        first.cancel()
        await first.value
        comment("Two")
        let (second, more) = try await subscribe(a, cursor: cursor)
        #expect(more().dropFirst().compactMap { $0["params"]?["data"]?["text"]?.stringValue } == ["Two"])
        #expect(more()[0]["params"]?["truncated"]?.boolValue == false)
        second.cancel()
        let (third, none) = try await subscribe(a, cursor: "gone-4")
        #expect(none().count == 1 && none()[0]["params"]?["truncated"]?.boolValue == true)
        third.cancel()
    }

    @Test func pollingGetsTheSameInBatches() async throws {
        let a = agent()
        func poll(_ cursor: JSONValue, max: Int = 10) async -> JSONValue {
            await request("events/poll", ["name": .string(AgentEvents.feedback), "arguments": ["document": documentID], "cursor": cursor, "maxEvents": .number(Double(max))], as: a)?["result"] ?? .null
        }
        let start = await poll(nil)
        #expect(start["events"] == [] && start["cursor"]?.stringValue != nil)
        #expect(editor.agentReach == .listening("Claude Code"))
        comment("One")
        comment("Two")
        let one = await poll(start["cursor"]!, max: 1)
        #expect(one["events"]?.arrayValue?.count == 1 && one["hasMore"]?.boolValue == true)
        let two = await poll(one["cursor"]!)
        #expect(two["events"]?.arrayValue?.first?["data"]?["text"]?.stringValue == "Two" && two["hasMore"]?.boolValue == false)
        AgentEvents.shared.disconnect(a)
        #expect(editor.agentReach != .listening("Claude Code"))
    }

    @Test func aDecisionReachesOnlyTheAgentItIsFor() async throws {
        let mine = agent(), other = agent("codex")
        let (t1, toMine) = try await subscribe(mine)
        let (t2, toOther) = try await subscribe(other)
        try await call("drafts", ["action": "start", "name": "Idea"], as: mine)
        try await call("create_nodes", ["nodes": [["type": "rectangle", "name": "A", "width": 10, "height": 10]]], as: mine)
        try await call("drafts", ["action": "submit"], as: mine)
        editor.requestChanges(editor.drafts[0], "Rounder")
        #expect(toMine().last?["params"]?["data"]?["kind"]?.stringValue == "changes_requested")
        try await call("drafts", ["action": "submit"], as: mine)
        try editor.acceptDraft(editor.drafts[0])
        #expect(toMine().last?["params"]?["data"]?["kind"]?.stringValue == "draft_accepted")
        #expect(toOther().count == 1)
        t1.cancel()
        t2.cancel()
    }

    // MARK: Never lost, never stale

    @Test func whatIsSaidToNobodyWaitsForTheFirstAgent() async throws {
        let id = comment("Anyone?")
        #expect(editor.receipts[id]?.stage == .waiting)
        #expect(try await call("get_document", as: agent()).contains("Anyone?"))
        #expect(editor.receipts[id]?.stage == .seen)
        #expect(try await !call("get_document", as: agent("codex")).contains("Anyone?"))
    }

    @Test func subscribingBringsWhatWasSaidBefore() async throws {
        AgentWorkspace.shared.register(editor, window: nil)
        defer { AgentWorkspace.shared.unregister(editor) }
        let id = comment("Before you came")
        editor.setCommentResolved(comment("Settled since"), true)
        let (one, sent) = try await subscribe(agent())
        #expect(sent().compactMap { $0["params"]?["data"]?["text"]?.stringValue } == ["Before you came"])
        #expect(editor.receipts[id]?.stage == .sent)
        one.cancel()
        // Only once.
        let (two, none) = try await subscribe(agent())
        #expect(none().count == 1)
        two.cancel()
    }

    @Test func anAgentThatDroppedOutHearsWhatWasSaidMeanwhile() async throws {
        let first = agent()
        try await call("create_nodes", ["nodes": [["type": "rectangle", "name": "A", "width": 10, "height": 10]]], as: first)
        first.leave([editor])
        comment("While you were out")
        let reply = try await call("get_tree", as: agent())
        #expect(reply.components(separatedBy: "New comment from the user").count == 2)
    }

    /// A comment resolved or taken back before anyone read it is no task any more.
    @Test func aCommentTakenBackIsNotDelivered() async throws {
        let a = agent()
        try await call("get_tree", as: a)
        editor.setCommentResolved(comment("Never mind"), true)
        comment("Nor this")
        undo.undo()
        #expect(try await !call("get_tree", as: a).contains("New comment"))
        editor.deleteComment(comment("Or this"))
        #expect(try await call("wait_for_user", ["timeout": 1], as: a).contains("Nothing from the user"))
    }

    /// The agent waits for the decision, not for ever after.
    @Test func aDecisionEndsTheWait() async throws {
        let a = agent(), id = comment("Fix this")
        func submit(_ name: String) async throws {
            try await call("create_nodes", ["nodes": [["type": "rectangle", "name": .string(name), "width": 10, "height": 10]]], as: a)
            try await call("drafts", ["action": "submit"], as: a)
        }
        func wait() async throws -> String { try await call("wait_for_user", ["timeout": 1], as: a) }
        try await call("comments", ["action": "list"], as: a)
        try await call("drafts", ["action": "start", "comment": short(id)], as: a)
        try await submit("A")
        #expect(try await wait().contains("still theirs to decide"))
        editor.requestChanges(editor.drafts[0], "Bigger")
        let asked = try await wait()
        #expect(asked.contains("Bigger") && !asked.contains("finish"))
        try await submit("B")
        try editor.acceptDraft(editor.readyDrafts[0])
        let accepted = try await wait()
        #expect(accepted.contains("accepted your draft") && accepted.contains("don't wait again"))
        #expect(try await wait().contains("Finish, unless"))
    }

    @Test func resolvingACommentEndsTheWaitOfWhoTookItOn() async throws {
        let a = agent(), other = agent("codex"), id = comment("Fix this")
        try await call("comments", ["action": "list"], as: a)
        editor.setCommentResolved(id, true)
        let said = try await call("wait_for_user", ["timeout": 1], as: a)
        #expect(said.contains("resolved comment") && said.contains("don't wait again"))
        #expect(try await !call("get_tree", as: other).contains("resolved comment"))
    }

    @Test func listingCommentsIsHearingThem() async throws {
        let a = agent()
        try await call("get_tree", as: a)
        let id = comment("Once is enough")
        let reply = try await call("comments", ["action": "list"], as: a)
        #expect(reply.components(separatedBy: "Once is enough").count == 2)
        #expect(editor.receipts[id]?.stage == .seen)
    }

    @Test func twoAgentsDontTakeTheSameComment() async throws {
        let one = agent(), two = agent("codex")
        let id = comment("Fix this")
        try await call("drafts", ["action": "start", "comment": short(id)], as: one)
        await #expect(throws: AgentError.self) { try await call("drafts", ["action": "start", "comment": short(id)], as: two) }
        // One that is gone no longer holds it.
        one.leave([editor])
        try await call("drafts", ["action": "start", "comment": short(id)], as: two)
    }

    @Test func anAnswerIsUnreadUntilOpened() async throws {
        let a = agent(), id = comment("Why blue?")
        editor.closeComment()
        try await call("comments", ["action": "reply", "comment": short(id), "text": "Brand colour"], as: a)
        #expect(editor.unreadComments == [id])
        editor.openCommentID = id
        #expect(editor.unreadComments.isEmpty)
        try await call("comments", ["action": "reply", "comment": short(id), "text": "Shall I change it?"], as: a)
        #expect(editor.unreadComments.isEmpty)
    }

    @Test func theHandoverSurvivesALink() throws {
        let id = comment("Use 50% & \"more\" space + air #1")
        let text = editor.handover(id)
        #expect(text.contains(AgentHandlers.short(id)) && text.contains(editor.document.documentID.uuidString))
        #expect(text.contains("finish your turn") && !text.contains("Then keep listening"))
        let url = try #require(ClaudeCodeLink.url(prompt: text))
        #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == text)
        // A form decoder reads a bare + as a space.
        #expect(!url.absoluteString.contains("+"))
    }

    // MARK: The relay

    private nonisolated final class Output: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        func add(_ d: Data) { lock.withLock { data.append(d) } }
        var messages: [JSONValue] { lock.withLock { data }.split(separator: 0x0A).compactMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0)) } }
    }

    private func until(_ what: String, _ done: () -> Bool) async throws {
        for _ in 0..<500 where !done() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(done(), "\(what)")
    }

    @Test func aSubscriptionOutlivesTheAppAndRequestsDont() async throws {
        let folder = URL(filePath: "/tmp/designer-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "a.sock"), out = Output()
        AgentWorkspace.shared.register(editor, window: nil)
        defer { AgentWorkspace.shared.unregister(editor) }
        let relay = RelayConnection(url: url, canLaunch: false, retry: 0.02) { out.add($0) }
        func send(_ m: JSONValue) async -> Bool { let line = m.compactString; return await Task.detached { relay.forward(line) }.value }
        let events = { out.messages.filter { $0["method"]?.stringValue == "notifications/events/event" } }
        let active = { out.messages.filter { $0["method"]?.stringValue == "notifications/events/active" }.count }
        let subscription: JSONValue = ["jsonrpc": "2.0", "id": 1, "method": "events/stream", "params": ["name": .string(AgentEvents.feedback), "arguments": ["document": documentID]]]

        // Subscribing before Designer runs doesn't fail, and doesn't need it.
        #expect(await send(subscription))
        try await until("held by the relay") { active() == 1 }
        var server = AgentServer(url: url)
        server.start()
        try await until("handed to the app") { active() == 2 }
        comment("First")
        try await until("first event") { events().count == 1 }

        // Hear the comment first, or waiting would return with it at once.
        #expect(await send(["jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": ["name": "get_tree", "arguments": ["document": documentID]]]))
        try await until("answered") { out.messages.contains { $0["id"]?.intValue == 5 && $0["result"] != nil } }
        // A call the app never answers.
        #expect(await send(["jsonrpc": "2.0", "id": "w", "method": "tools/call", "params": ["name": "wait_for_user", "arguments": ["timeout": 60, "document": documentID]]]))
        try await until("waiting") { editor.listeningAgents == 1 }
        server.stop()
        try await until("answered with an error") { out.messages.contains { $0["id"]?.stringValue == "w" && $0["error"] != nil } }

        server = AgentServer(url: url)
        server.start()
        try await until("subscribed again") { active() == 3 }
        comment("Second")
        try await until("second event") { events().count == 2 }
        #expect(events().compactMap { $0["params"]?["data"]?["text"]?.stringValue } == ["First", "Second"])

        #expect(await send(["jsonrpc": "2.0", "method": "notifications/cancelled", "params": ["requestId": 1]]))
        try await until("unsubscribed") { AgentEvents.shared.listening(to: editor.document.documentID.uuidString).isEmpty }
        server.stop()
        try await Task.sleep(for: .milliseconds(100))
        #expect(await !send(["jsonrpc": "2.0", "id": 2, "method": "ping"]))
        #expect(active() == 3)
    }

    @Test func theRelayFindsTheIdOfAReply() throws {
        for id: JSONValue in [5, "a\"b,c"] {
            let line = try (["jsonrpc": "2.0", "id": id, "result": ["id": 9]] as JSONValue).encodedLine().dropLast()
            #expect(RelayConnection.answered(Data(line)) == id)
            #expect(RelayConnection.answered(try Data(AgentProtocol.error(id, code: -1, message: "x").encodedLine().dropLast())) == id)
        }
        #expect(RelayConnection.answered(try Data((["jsonrpc": "2.0", "method": "notifications/x", "params": ["id": 1]] as JSONValue).encodedLine())) == nil)
    }

    // MARK: Looks

    /// Draws the thread in each state; written out when DESIGNER_TEST_OUTPUT is set.
    @Test func theThreadShowsEveryState() async throws {
        let a = agent()
        func draw(_ name: String, _ id: UUID) throws {
            let view = NSHostingView(rootView: CommentThreadView(editor: editor, id: id))
            view.appearance = NSAppearance(named: .aqua)
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: view.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            #expect(view.bounds.width == CommentThreadView.width && view.bounds.height > 60)
            guard let folder = ProcessInfo.processInfo.environment["DESIGNER_TEST_OUTPUT"], let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: "comment-\(name).png"))
        }
        editor.beginComment(at: .zero, on: nil)
        try draw("1-new", editor.openCommentID!)
        editor.postComment("Can we make the logo something else?")
        let id = editor.document.comments[0].id
        try draw("2-waiting", id)
        let (task, _) = try await subscribe(a)
        try draw("3-listening", id)
        try await call("comments", ["action": "list"], as: a)
        try draw("4-seen", id)
        try await call("drafts", ["action": "start", "comment": short(id), "name": "New logo mark"], as: a)
        try draw("5-working", id)
        try await call("create_nodes", ["nodes": [["type": "rectangle", "name": "A", "width": 10, "height": 10]]], as: a)
        try await call("drafts", ["action": "submit"], as: a)
        try await call("comments", ["action": "reply", "comment": short(id), "text": "Here is an S drawn as one track."], as: a)
        try draw("6-ready", id)
        task.cancel()
    }
}
