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

    @ObservationIgnored private var reviewed: (base: Int, draft: Int, review: DraftReview)?
    /// What to show the user of it, worked out again when either document changed.
    var review: DraftReview {
        if let r = reviewed, r.base == followed, r.draft == editor.contentVersion { return r.review }
        var review = DraftReview(from: base, to: document, changes: changes)
        if let c = commentID, let layer = base.comments.first(where: { $0.id == c })?.nodeID { review.lead(with: layer, in: base) }
        reviewed = (followed, editor.contentVersion, review)
        return review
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
        let states = agentStates.map { ($0.key, $0.value) } + departedAgents.map { ($0.id, $0.state) }
        for (_, s) in states { s.catchUp(self) }
        inOwnUndoGroup {
            perform("Accept Draft", landing: true) { doc in
                doc = merged.document
                if let c = draft.commentID, let i = doc.comments.firstIndex(where: { $0.id == c }) { doc.comments[i].isResolved = true }
            }
        }
        dropMissingFocus()
        for (id, s) in states { if id == draft.agentID { s.absorb(self) } else { s.catchUp(self, by: .agent) } }
        close(draft, .init(kind: .draftAccepted, text: "The user accepted your draft \"\(draft.name)\". It is in the document now."))
        return merged.kept
    }

    /// Throws a draft away. `reason` goes to the agent.
    func rejectDraft(_ draft: AgentDraft, reason: String = "") {
        let why = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = "The user discarded your draft \"\(draft.name)\"\(why.isEmpty ? "." : ": \(why)")"
        agentState(draft.agentID)?.lostDraft(draft, message)
        close(draft, .init(kind: .draftDiscarded, text: message, said: why.isEmpty ? nil : why))
    }

    /// Hands a draft back to its agent with what should be different.
    func requestChanges(_ draft: AgentDraft, _ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.status = .working
        draft.feedback = text
        if let s = agentState(draft.agentID) { s.reopen(draft) }
        // Asked for in answer to a comment, it is part of that conversation.
        var message: UUID?
        if !text.isEmpty, let c = draft.commentID, document.comments.contains(where: { $0.id == c }) {
            let reply = DesignComment.Reply(text: text)
            editComment(c, "Reply") { $0.replies = ($0.replies ?? []) + [reply] }
            message = reply.id
        }
        let sent = tell(draft.agentID, .init(kind: .changesRequested, text: "The user looked at your draft \"\(draft.name)\" and asks for changes: \(text.isEmpty ? "(no details)" : text) Your edits go to that draft again; submit it when done.", said: text.isEmpty ? nil : text,
                                  commentID: draft.commentID, messageID: message, draftID: draft.id))
        if let message { receipts[message] = AgentReceipt(stage: sent.isEmpty ? .waiting : .sent, agent: sent.first) }
        invalidateCanvas()
    }

    private func close(_ draft: AgentDraft, _ outcome: AgentNews) {
        drafts.removeAll { $0 === draft }
        draftOutcomes = Array((draftOutcomes + [outcome.text]).suffix(10))
        var outcome = outcome
        outcome.draftID = draft.id
        outcome.commentID = draft.commentID
        tell(draft.agentID, outcome)
        invalidateCanvas()
    }
}
