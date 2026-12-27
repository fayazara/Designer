//  What the user says and decides, on its way to agents.
//
//  An agent hears it in up to three ways, so it is never lost and seldom late:
//  - with the reply to its next call, which always works;
//  - at once, while it holds `wait_for_user`;
//  - as an MCP event (`io.modelcontextprotocol/events`), which can wake a client that is idle.
//
//  A client that got an event may still not have shown it to its model, so the message also comes
//  with the next reply. Only then does the user read "Seen".

import AppKit
import Foundation
import Observation

/// One thing the user said or decided.
struct AgentNews: Identifiable {
    enum Kind: String, CaseIterable {
        case comment, reply
        case draftAccepted = "draft_accepted", draftDiscarded = "draft_discarded", changesRequested = "changes_requested"
        /// About the agent's own standing here; not something the user did.
        case notice
    }

    let id = UUID()
    var kind = Kind.notice
    /// The whole message, as the agent reads it.
    var text: String
    /// The user's own words.
    var said: String?
    var commentID: UUID?
    /// The comment or the reply in it that these words are.
    var messageID: UUID?
    var draftID: UUID?
    var date = Date()

    /// False once the user took it back: the comment was deleted or resolved before anyone read it.
    func isCurrent(in doc: DesignDocument) -> Bool {
        guard kind == .comment || kind == .reply, let commentID else { return true }
        return doc.comments.contains { $0.id == commentID && $0.isOpen }
    }
}

/// How far a message of the user's has got.
struct AgentReceipt: Equatable {
    enum Stage: Int { case waiting, sent, seen }
    var stage = Stage.waiting
    var agent: String?
    var agentID: UUID?
    var date = Date()
}

/// The event stream every connected agent can subscribe to.
@Observable
final class AgentEvents {
    static let shared = AgentEvents()

    static let feedback = "user.feedback"
    static let extensionID = "io.modelcontextprotocol/events"
    static let subscriptionKey = "io.modelcontextprotocol/subscriptionId"
    private static let logLimit = 200
    private static let pollInterval = 3_000.0

    /// Event types are described once, for `events/list`.
    static let definitions: [JSONValue] = [[
        "name": .string(feedback),
        "title": "What the user says in Designer",
        "description": "The user commented on a layer, replied to a comment, or accepted, discarded or asked for changes to your draft. One subscription covers all of it. Subscribe when you start working in a document, so the user can point at things and get an answer without going back to your chat.",
        "delivery": ["push", "poll"],
        "inputSchema": ["type": "object", "properties": [
            "document": ["type": "string", "description": "Only this document's id (from list_documents). Leave it out for every open document."],
        ], "additionalProperties": false],
        "payloadSchema": ["type": "object", "properties": [
            "kind": ["type": "string", "enum": .array(AgentNews.Kind.allCases.filter { $0 != .notice }.map { .string($0.rawValue) })],
            "message": ["type": "string", "description": "What happened, in a sentence, with the ids to use."],
            "text": ["type": "string", "description": "The user's own words."],
            "document": ["type": "object", "properties": ["id": ["type": "string"], "title": ["type": "string"]]],
            "layer": ["type": "object", "properties": ["id": ["type": "string"], "name": ["type": "string"]]],
            "comment": ["type": "string", "description": "For the comments and drafts tools."],
            "draft": ["type": "string"],
        ], "required": ["kind", "message", "document"]],
    ]]

    // MARK: Who is there

    private struct Listener {
        var agent: AgentParticipant
        var document: String?
        /// Nil for a client that polls.
        var deliver: ((Entry) -> Void)?

        func hears(_ e: Entry) -> Bool { (e.audience == nil || e.audience == agent.id) && (document == nil || document == e.document) }
    }

    private var listeners: [UUID: Listener] = [:]
    /// Agents with an open connection, by what they call themselves.
    private(set) var connected: [UUID: String] = [:]
    @ObservationIgnored private var polls: [UUID: Task<Void, Never>] = [:]

    func connect(_ agent: AgentParticipant) { if connected[agent.id] != agent.name { connected[agent.id] = agent.name } }
    func disconnect(_ agent: AgentParticipant) {
        connected[agent.id] = nil
        polls.removeValue(forKey: agent.id)?.cancel()
        listeners[agent.id] = nil
    }

    /// The agents that will hear about this document right away.
    func listening(to document: String) -> [String] {
        listeners.values.filter { $0.document == nil || $0.document == document }.map(\.agent.name).sorted()
    }

    // MARK: The log

    private struct Entry {
        var number: Int
        var audience: UUID?
        var document: String
        var occurrence: [String: JSONValue]
        var date: Date
    }

    /// Cursors from another launch mean nothing here.
    @ObservationIgnored private let launch = String(UUID().uuidString.prefix(8))
    @ObservationIgnored private var log: [Entry] = []
    @ObservationIgnored private var last = 0

    private func cursor(_ n: Int) -> JSONValue { .string("\(launch)-\(n)") }

    /// Where a client left off, and whether some of what came after is gone.
    private func position(_ params: JSONValue) -> (after: Int, truncated: Bool) {
        guard let given = params["cursor"]?.stringValue else { return (last, false) }
        let parts = given.split(separator: "-")
        guard parts.count == 2, parts[0] == launch, let n = Int(parts[1]), (0...last).contains(n) else { return (last, true) }
        var after = max(n, last - log.count)
        if let age = params["maxAgeMs"]?.doubleValue {
            let limit = Date(timeIntervalSinceNow: -age / 1000)
            while after < last, let e = log.first(where: { $0.number == after + 1 }), e.date < limit { after += 1 }
        }
        return (after, after > n)
    }

    /// Sends news to whoever subscribed. Returns the names of those it was pushed to.
    @discardableResult
    func publish(_ news: AgentNews, in editor: Editor, to audience: UUID? = nil) -> [String] {
        guard news.kind != .notice else { return [] }
        let doc = editor.document, documentID = doc.documentID.uuidString
        let layer = news.commentID.flatMap { id in doc.comments.first { $0.id == id }?.nodeID }.flatMap { doc.nodes[$0] }
        last += 1
        let entry = Entry(number: last, audience: audience, document: documentID, occurrence: [
            "eventId": .string(news.id.uuidString), "name": .string(Self.feedback), "timestamp": .string(news.date.ISO8601Format()),
            "data": JSONValue.compact([
                "kind": .string(news.kind.rawValue), "message": .string(news.text), "text": .optional(news.said),
                "document": ["id": .string(documentID), "title": .string(AgentWorkspace.shared.title(of: editor))],
                "layer": layer.map { ["id": .string(AgentRefs(doc).short($0.id)), "name": .string($0.name)] } ?? .null,
                "comment": .optional(news.commentID.map(AgentHandlers.short)), "draft": .optional(news.draftID.map(AgentHandlers.short)),
            ]),
        ], date: news.date)
        log.append(entry)
        if log.count > Self.logLimit { log.removeFirst(log.count - Self.logLimit) }
        let hearing = listeners.values.filter { $0.hears(entry) && $0.deliver != nil }
        for l in hearing { l.deliver?(entry) }
        return hearing.map(\.agent.name).sorted()
    }

    // MARK: Requests

    /// Why a subscription can't be made, if it can't.
    private static func problem(_ params: JSONValue) -> (code: Int, message: String, data: JSONValue?)? {
        let name = params["name"]?.stringValue ?? ""
        guard name == feedback else { return (-32023, "Unknown event: \(name)", ["kind": "event"]) }
        let args = params["arguments"] ?? [:]
        guard args.isNull || args.objectValue != nil else { return (-32602, "arguments must be an object", nil) }
        for (key, value) in args.objectValue ?? [:] {
            guard key == "document" else { return (-32602, "Unknown argument: \(key)", nil) }
            guard value.isNull || value.stringValue.flatMap(UUID.init) != nil else { return (-32602, "document must be an id from list_documents", nil) }
        }
        return nil
    }

    func refusal(_ id: JSONValue, _ params: JSONValue) -> JSONValue? {
        Self.problem(params).map { AgentProtocol.error(id, code: $0.code, message: $0.message, data: $0.data) }
    }

    private func document(_ params: JSONValue) -> String? { params["arguments"]?["document"]?.stringValue?.uppercased() }

    func poll(_ params: JSONValue, as agent: AgentParticipant) -> JSONValue {
        let (after, truncated) = position(params)
        let listener = Listener(agent: agent, document: document(params))
        let waiting = log.filter { $0.number > after && listener.hears($0) }
        let batch = waiting.prefix(max(1, params["maxEvents"]?.intValue ?? Self.logLimit))
        let hasMore = batch.count < waiting.count
        // It listens as long as it keeps asking.
        listeners[agent.id] = listener
        polls[agent.id]?.cancel()
        polls[agent.id] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(Self.pollInterval * 4))
            if !Task.isCancelled { self?.listeners[agent.id] = nil; self?.polls[agent.id] = nil }
        }
        return ["events": .array(batch.map { .object($0.occurrence) }), "cursor": cursor(hasMore ? batch.last!.number : last),
                "truncated": .bool(truncated), "hasMore": .bool(hasMore), "nextPollMs": .number(Self.pollInterval)]
    }

    /// Holds a push subscription until its request is cancelled.
    func stream(_ id: JSONValue, _ params: JSONValue, as agent: AgentParticipant, notify: @escaping (JSONValue) -> Void) async {
        func send(_ kind: String, _ values: [String: JSONValue]) {
            var values = values
            values["_meta"] = [Self.subscriptionKey: id]
            notify(["jsonrpc": "2.0", "method": .string("notifications/events/\(kind)"), "params": .object(values)])
        }
        let beat = min(max(params["heartbeatMs"]?.doubleValue ?? 30_000, 5_000), 60_000)
        let (after, truncated) = position(params)
        send("active", ["cursor": cursor(after), "truncated": .bool(truncated), "heartbeatMs": .number(beat)])
        let listener = Listener(agent: agent, document: document(params)) { [weak self] entry in
            guard let self else { return }
            send("event", entry.occurrence.merging(["cursor": self.cursor(entry.number)]) { $1 })
        }
        // What was said while nobody listened comes along, also when the client starts from now.
        let waiting = Set(AgentWorkspace.shared.editors.flatMap { $0.takeWaiting(for: agent, in: listener.document) }.map(\.uuidString))
        for e in log where listener.hears(e) && (e.number > after || waiting.contains(e.occurrence["eventId"]?.stringValue ?? "")) { listener.deliver?(e) }
        let key = UUID()
        listeners[key] = listener
        defer { listeners[key] = nil }
        while !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(beat)) } catch { return }
            send("heartbeat", ["cursor": cursor(last)])
        }
    }
}

// MARK: - Telling agents

extension Editor {
    /// What an agent knows here, also while it is briefly disconnected.
    func agentState(_ id: UUID) -> AgentParticipant.State? { agentStates[id] ?? departedAgents.last { $0.id == id }?.state }

    /// News for one agent. Returns who it was pushed to.
    @discardableResult
    func tell(_ agent: UUID, _ news: AgentNews) -> [String] {
        agentState(agent)?.news.append(news)
        return AgentEvents.shared.publish(news, in: self, to: agent)
    }

    /// News for every agent that works here, or comes to.
    func tellAgents(_ news: AgentNews) {
        for s in agentStates.values { s.news.append(news) }
        for d in departedAgents { d.state.news.append(news) }
        unheard.append(news)
        let sent = AgentEvents.shared.publish(news, in: self)
        if let id = news.messageID { receipts[id] = AgentReceipt(stage: sent.isEmpty ? .waiting : .sent, agent: sent.first) }
    }

    /// Ends the wait of the agents that took a comment on, now that the user settled it without them.
    /// Nobody idle is woken for it, and one that never saw the comment has nothing to forget.
    func tellResolved(_ c: DesignComment) {
        let took = drafts.filter { $0.commentID == c.id }.map(\.agentID) + document.userMessages(in: c).compactMap { receipts[$0]?.agentID }
        for id in Set(took) {
            agentState(id)?.news.append(.init(text: "The user resolved comment [\(AgentHandlers.short(c.id))] (\"\(c.text.prefix(60))\"). Nothing more is needed on it."))
        }
    }

    /// Drafts of an agent the user still has to decide on. One for a resolved comment can wait.
    func undecidedDrafts(of agent: UUID) -> [AgentDraft] {
        drafts.filter { d in d.agentID == agent && !document.comments.contains { $0.id == d.commentID && !$0.isOpen } }
    }

    /// News no agent was sent or told yet, now on its way to one that just subscribed.
    func takeWaiting(for agent: AgentParticipant, in subscription: String?) -> [UUID] {
        guard subscription == nil || subscription == document.documentID.uuidString else { return [] }
        return unheard.filter { n in
            guard let id = n.messageID, n.isCurrent(in: document), receipts[id]?.stage == .waiting else { return false }
            receipts[id] = AgentReceipt(stage: .sent, agent: agent.name)
            return true
        }.map(\.id)
    }

    /// An agent was handed these messages of the user's.
    func markSeen(_ messages: [UUID], by agent: AgentParticipant) {
        for id in messages where receipts[id]?.stage != .seen { receipts[id] = AgentReceipt(stage: .seen, agent: agent.name, agentID: agent.id) }
        unheard.removeAll { $0.messageID.map(messages.contains) ?? false }
    }

    // MARK: What the user is told

    /// What will happen to something the user says now.
    enum AgentReach: Equatable {
        /// Somebody hears it at once.
        case listening(String)
        /// Somebody is at work here and gets it with their next step.
        case working(String)
        /// Connected, but it takes a message in their own chat to get them going.
        case idle(String)
        case nobody
    }

    var agentReach: AgentReach {
        func names(_ all: [String]) -> String {
            var seen = Set<String>()
            return all.filter { seen.insert($0).inserted }.prefix(2).formatted(.list(type: .and))
        }
        let listeners = waitingAgents + AgentEvents.shared.listening(to: document.documentID.uuidString)
        if !listeners.isEmpty { return .listening(names(listeners)) }
        if !presence.workers.isEmpty { return .working(names(presence.workers.map(\.name))) }
        let connected = AgentEvents.shared.connected.values.filter { $0 != AgentParticipant.unnamed }.sorted()
        return connected.isEmpty ? .nobody : .idle(names(connected))
    }

    /// An agent said something the user hasn't looked at.
    func noteAgentSpoke(in comments: [UUID]) {
        let news = comments.filter { $0 != openCommentID }
        if !news.isEmpty { unreadComments.formUnion(news); invalidateCanvas() }
        Self.callForUser()
    }

    /// One bounce in the Dock when the user is elsewhere.
    static func callForUser() { if NSApp?.isActive == false { NSApp.requestUserAttention(.informationalRequest) } }

    /// What to give an agent that isn't listening, so it can start from a cold chat.
    func handover(_ comment: UUID?) -> String {
        let title = AgentWorkspace.shared.title(of: self), id = document.documentID.uuidString
        let about = comment.flatMap { c in document.comments.first { $0.id == c } }.map { c in
            "comment \(AgentHandlers.short(c.id)) (\"\((c.replies?.last { $0.agent == nil }?.text ?? c.text).prefix(300))\")"
        } ?? "my open comments"
        return "Use the Designer tools on the document \"\(title)\" (\(id)). Take care of \(about): list the comments, look at the layer, make the change in a draft for that comment and submit it. Then wait for my decision (wait_for_user, unless you are subscribed to user.feedback). If I ask for changes, make them and submit again. Once I have accepted or discarded it, or resolved the comment, you are done: finish your turn and don't keep listening."
    }
}

extension DesignDocument {
    /// The user's messages in a comment, by id.
    func userMessages(in c: DesignComment) -> [UUID] {
        (c.agent == nil ? [c.id] : []) + (c.replies ?? []).filter { $0.agent == nil }.map(\.id)
    }

    /// Comments an agent said something in since `old`.
    func commentsAnswered(since old: DesignDocument) -> [UUID] {
        guard comments != old.comments else { return [] }
        func said(_ c: DesignComment) -> Int { (c.agent == nil ? 0 : 1) + (c.replies ?? []).filter { $0.agent != nil }.count }
        let before = Dictionary(old.comments.map { ($0.id, said($0)) }, uniquingKeysWith: { a, _ in a })
        return comments.filter { said($0) > before[$0.id, default: 0] }.map(\.id)
    }
}
