import Foundation
import Observation

/// A proposal: an agent's edits kept beside the document until the user accepts them.
///
/// The draft is a document of its own that follows what the user does meanwhile, so what they
/// review is always "the document as it is now, plus this". Drafts live as long as the window;
/// nothing of them is in the file until they are accepted.
@Observable
final class AgentDraft: Identifiable {
    enum Status { case working, ready }

    let id = UUID()
    var name: String
    /// What the agent says about it.
    var note: String?
    /// Whose it is. An agent that reconnects takes its draft over with `drafts open`.
    var agentID: UUID
    var agentName: String
    /// The comment it answers.
    var commentID: UUID?
    var status = Status.working
    /// What the user asked to have changed last.
    var feedback: String?
    /// The document the draft is compared with: the user's, as last followed.
    @ObservationIgnored private(set) var base: DesignDocument
    @ObservationIgnored private var followed: Int
    /// Where the agent works.
    @ObservationIgnored let editor: Editor

    init(name: String, agent: AgentParticipant, on host: Editor) {
        self.name = name
        agentID = agent.id
        agentName = agent.name
        base = host.document
        followed = host.contentVersion
        editor = Editor(copying: host)
        editor.draftHost = host
    }

    var document: DesignDocument { editor.document }
    var isEmpty: Bool { document.hasSameContent(as: base) }

    /// Brings in what changed in the user's document. Where both changed the same thing the draft
    /// keeps its own, which is what it proposes.
    func follow(_ host: Editor) {
        guard followed != host.contentVersion, !host.isInGesture else { return }
        guard let merged = try? AgentMerge.apply(from: base, to: host.document, onto: document) else { return }
        if !merged.document.hasSameContent(as: document) {
            editor.perform("Follow", landing: true) { $0 = merged.document }
            editor.dropMissingFocus()
        }
        base = host.document
        followed = host.contentVersion
    }

    /// The top-level layers that differ, in page order: those of the draft, then removed ones.
    var changedRoots: [UUID] {
        let old = base, new = document
        func root(_ id: UUID, _ doc: DesignDocument) -> UUID? {
            guard doc.nodes.contains(id) else { return nil }
            var r = id
            while let p = doc.nodes.parent(of: r) { r = p }
            return r
        }
        var now = Set<UUID>(), gone = Set<UUID>()
        for id in new.nodes.changes(since: old.nodes) {
            if let r = root(id, new) { now.insert(r) }
            if let r = root(id, old), !new.nodes.contains(r) { gone.insert(r) }
        }
        return new.sortedByZ(Array(now)).reversed() + old.sortedByZ(Array(gone)).reversed()
    }

    /// What differs, in the words agents read changes in.
    var changes: [AgentChange] {
        var omitted = 0
        return AgentChangeLog.diff(from: base, to: document, by: .agent, limit: AgentChangeLog.limit, omitted: &omitted)
    }
}

extension Editor {
    /// Drafts waiting for the user.
    var readyDrafts: [AgentDraft] { drafts.filter { $0.status == .ready } }

    /// Puts a draft's edits into the document as one step. Returns what was left alone because the
    /// user changed it too.
    @discardableResult
    func acceptDraft(_ draft: AgentDraft) throws -> [String] {
        commitTextEditing()
        draft.follow(self)
        let merged = try AgentMerge.apply(from: draft.base, to: draft.document, onto: document)
        for s in agentStates.values { s.catchUp(self) }
        inOwnUndoGroup {
            perform("Accept Draft", landing: true) { doc in
                doc = merged.document
                if let c = draft.commentID, let i = doc.comments.firstIndex(where: { $0.id == c }) { doc.comments[i].isResolved = true }
            }
        }
        dropMissingFocus()
        for (id, s) in agentStates { if id == draft.agentID { s.absorb(self) } else { s.catchUp(self, by: .agent) } }
        close(draft, "The user accepted your draft \"\(draft.name)\". It is in the document now.")
        return merged.kept
    }

    /// Throws a draft away. `reason` goes to the agent.
    func rejectDraft(_ draft: AgentDraft, reason: String = "") {
        let why = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = "The user discarded your draft \"\(draft.name)\"\(why.isEmpty ? "." : ": \(why)")"
        agentState(draft.agentID)?.lostDraft(draft, message)
        close(draft, message)
    }

    /// Hands a draft back to its agent with what should be different.
    func requestChanges(_ draft: AgentDraft, _ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.status = .working
        draft.feedback = text
        if let s = agentState(draft.agentID) { s.reopen(draft) }
        tell(draft.agentID, "The user looked at your draft \"\(draft.name)\" and asks for changes: \(text.isEmpty ? "(no details)" : text) Your edits go to that draft again; submit it when done.")
    }

    private func close(_ draft: AgentDraft, _ outcome: String) {
        drafts.removeAll { $0 === draft }
        draftOutcomes = Array((draftOutcomes + [outcome]).suffix(10))
        tell(draft.agentID, outcome)
    }

    // MARK: Telling agents

    /// What an agent knows here, also while it is briefly disconnected.
    func agentState(_ id: UUID) -> AgentParticipant.State? { agentStates[id] ?? departedAgents.last { $0.id == id }?.state }

    /// A message for one agent, handed over with its next call or while it waits.
    func tell(_ agent: UUID, _ message: String) { agentState(agent)?.messages.append(message) }
    /// A message for every agent that works here.
    func tellAgents(_ message: String, except: UUID? = nil) {
        for (id, s) in agentStates where id != except { s.messages.append(message) }
    }
}
