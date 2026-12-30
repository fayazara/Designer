import AppKit
import Foundation

/// One connected agent. It works beside the user rather than through their hands: its calls run
/// on a copy of the editor and arrive in the document as finished steps, so they leave the
/// user's selection, page and view alone; it can undo its own steps and nobody else's; and it is
/// told what others changed between its calls.
@MainActor
final class AgentParticipant {
    nonisolated let id = UUID()

    /// What the client calls itself, e.g. "Claude Code".
    var name = AgentParticipant.unnamed
    nonisolated static let unnamed = "Agent"
    private var isKnown: Bool { name != Self.unnamed }

    /// It connects anew for every call, as the command line does, so a closed connection doesn't
    /// mean it left.
    private(set) var isPassing = false
    nonisolated static let passingKey = "designer/connectsPerCall"

    nonisolated init() {}

    /// "claude-code" → "Claude Code", "gemini-cli-mcp-client" → "Gemini"
    func introduce(_ client: JSONValue?) {
        if client?[Self.passingKey]?.boolValue == true { isPassing = true }
        guard let raw = client?["title"]?.stringValue ?? client?["name"]?.stringValue, !raw.isEmpty else { return }
        if let brand = AgentBrand(raw), brand != .claude { name = brand.name; return }
        name = raw.contains(where: \.isUppercase) ? raw : raw.split(whereSeparator: { "-_ ".contains($0) }).map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    /// What this agent knows and did in one document. The editor owns it, so it goes with the window.
    final class State {
        /// The document as this agent last saw it, to find what others changed.
        fileprivate var seen: DesignDocument
        fileprivate var seenVersion: Int
        var others = AgentChangeLog()
        fileprivate var done: [Step] = []
        fileprivate var undone: [Step] = []
        /// Things the user said or decided that the agent hasn't been told yet.
        var news: [AgentNews] = []
        /// The draft its edits go to instead of the document.
        private(set) weak var draft: AgentDraft?
        /// Set when that draft was thrown away while it was being worked on.
        private var lost: String?

        func reopen(_ draft: AgentDraft?) { self.draft = draft; lost = nil }
        func lostDraft(_ d: AgentDraft, _ message: String) { if draft === d { draft = nil; lost = message } }
        /// The next edit was meant for a draft that is gone, so it must not land in the document.
        func refuseIfLost() throws {
            guard let message = lost else { return }
            lost = nil
            news.removeAll { $0.text == message }
            throw AgentError("\(message) Nothing was changed. Further edits go straight to the document unless you start a new draft.")
        }

        fileprivate var isWorthKeeping: Bool { !done.isEmpty || !undone.isEmpty || !news.isEmpty || draft != nil }

        /// Whether there is something to say that the user hasn't taken back.
        func hasNews(in editor: Editor) -> Bool { news.contains { $0.isCurrent(in: editor.document) } }

        /// Hands over what the agent hasn't been told. From here the user reads "Seen".
        func takeNews(in editor: Editor, for agent: AgentParticipant) -> [String] {
            let current = news.filter { $0.isCurrent(in: editor.document) }
            news = []
            editor.markSeen(current.compactMap(\.messageID), by: agent)
            return current.map(\.text)
        }

        fileprivate init(_ editor: Editor) {
            seen = editor.document
            seenVersion = editor.contentVersion
        }

        /// Notes everything up to now as someone else's work.
        func catchUp(_ editor: Editor, by author: AgentChangeAuthor = .user) {
            guard seenVersion != editor.contentVersion else { return }
            others.add(from: seen, to: editor.document, by: author)
            absorb(editor)
        }

        /// Takes the document as it is, without anything to report.
        func absorb(_ editor: Editor) {
            seen = editor.document
            seenVersion = editor.contentVersion
        }
    }

    /// An edit this agent made. `mark` and `before` are the undo stack's marks after and before
    /// it, which tell whether it is still the last thing that happened.
    fileprivate struct Step {
        var name: String
        var from: DesignDocument
        var to: DesignDocument
        var before: Int
        var mark: Int
    }

    private static let stepLimit = 100

    func state(for editor: Editor) -> State {
        if let known = editor.agentStates[id] { return known }
        let new = returned(to: editor) ?? State(editor)
        // Said while nobody was here to hear it.
        for n in editor.unheard where !new.news.contains(where: { $0.id == n.id }) { new.news.append(n) }
        editor.agentStates[id] = new
        return new
    }

    /// What an agent that disconnected left in a document. Clients drop and reopen connections as
    /// they like; to the agent it is the same conversation, and its steps are still its own.
    struct Departed {
        var id: UUID
        var name: String
        var state: State
        var date: Date
    }
    /// After this, a connection of the same name is taken for a new conversation.
    static let returnLimit = Duration.seconds(30 * 60)
    private static let departedLimit = 4

    private func returned(to editor: Editor) -> State? {
        let limit = Date(timeIntervalSinceNow: -Double(Self.returnLimit.components.seconds))
        editor.departedAgents.removeAll { $0.date < limit }
        guard isKnown, let i = editor.departedAgents.lastIndex(where: { $0.name == name }) else { return nil }
        let before = editor.departedAgents.remove(at: i)
        // What happened while it was away was someone else's doing.
        before.state.catchUp(editor)
        for d in editor.drafts where d.agentID == before.id { d.agentID = id }
        if !isPassing, let d = before.state.draft { before.state.news.append(AgentNews(text: "You reconnected. Your draft \"\(d.name)\" is still open, and your edits go to it.")) }
        return before.state
    }

    /// The connection closed.
    func leave(_ editors: [Editor]? = nil) {
        for editor in editors ?? AgentWorkspace.shared.editors {
            if !isPassing { editor.presence.left(id) }
            depart(from: editor)
            // A draft nobody finished and that holds nothing isn't worth keeping.
            for d in editor.drafts where !isPassing && d.agentID == id && d.status == .working && d.isEmpty {
                editor.agentState(id)?.lostDraft(d, "Your draft \"\(d.name)\" was empty and closed when you disconnected.")
                editor.drafts.removeAll { $0 === d }
            }
            for d in editor.drafts { depart(from: d.editor) }
        }
    }

    private func depart(from editor: Editor) {
        guard let state = editor.agentStates.removeValue(forKey: id), isKnown, isPassing || state.isWorthKeeping else { return }
        editor.departedAgents.append(Departed(id: id, name: name, state: state, date: Date()))
        if editor.departedAgents.count > Self.departedLimit { editor.departedAgents.removeFirst() }
    }

    // MARK: Calls

    func catchUp(_ editor: Editor) { state(for: editor).catchUp(editor) }
    func absorb(_ editor: Editor) { state(for: editor).absorb(editor) }

    /// Where this agent's edits to a document go: its open draft, or the document itself.
    func workplace(_ editor: Editor) -> Editor {
        guard let draft = state(for: editor).draft, editor.drafts.contains(where: { $0 === draft }) else { return editor }
        draft.follow(editor)
        // "The selection" and "this page" are the user's in a draft too.
        let e = draft.editor
        if e.currentPageID != editor.currentPageID, e.document.pageIndex(of: editor.currentPageID) != nil { e.selectPage(editor.currentPageID) }
        let selection = editor.selection.filter { e.document.nodes.contains($0) }
        if e.selection != selection { e.selection = selection }
        return e
    }

    /// Runs one editing tool on a copy of the editor and commits what it did.
    func edit(_ editor: Editor, _ body: (AgentHandlers) throws -> [JSONValue]) async throws -> [JSONValue] {
        try await Self.waitForUser(editor)
        let h = AgentHandlers(editor: Editor(copying: editor), host: editor)
        let base = h.editor.document
        let reply = try body(h)
        return reply + (try commit(h, base: base))
    }

    /// Brings what was done on a copy into the document as one undo step. Returns notes about it.
    func commit(_ h: AgentHandlers, base: DesignDocument, name: String? = nil) throws -> [JSONValue] {
        let editor = h.host
        var notes: [JSONValue] = []
        if h.editor.contentVersion != 0 {
            let merged = try AgentMerge.apply(from: base, to: h.editor.document, onto: editor.document)
            if !merged.kept.isEmpty {
                notes.append(.text("The user changed these at the same time, so their values were kept: \(merged.kept.joined(separator: "; "))."))
            }
            let title = name ?? h.editor.lastActionName ?? "Edit"
            let from = editor.document
            if land(merged.document, on: editor, name: title.hasPrefix("Agent: ") ? title : "Agent: \(title)") {
                if let report = Self.check(from: from, to: editor.document) { notes.append(.text(report)) }
            }
        }
        h.reveal.apply(to: editor)
        return notes
    }

    /// Makes `document` the editor's, as one step of this agent's. False when nothing differs.
    @discardableResult
    private func land(_ document: DesignDocument, on editor: Editor, name: String) -> Bool {
        let mine = state(for: editor)
        let others = editor.otherStates(than: id)
        mine.catchUp(editor)
        for s in others { s.catchUp(editor) }
        let from = editor.document, before = editor.undoMark
        let answered = document.commentsAnswered(since: from)
        guard !Self.same(from, document) else { return false }
        editor.inOwnUndoGroup { editor.perform(name, landing: true) { $0 = document } }
        editor.dropMissingFocus()
        (editor.draftHost ?? editor).lastAgentEdit = (name: self.name, date: Date())
        mine.absorb(editor)
        for s in others { s.catchUp(editor, by: .agent) }
        mine.done.append(Step(name: name, from: from, to: editor.document, before: before, mark: editor.undoMark))
        if mine.done.count > Self.stepLimit { mine.done.removeFirst() }
        mine.undone.removeAll()
        if !answered.isEmpty { editor.noteAgentSpoke(in: answered) }
        editor.presence.changed(from: from, to: editor.document)
        return true
    }

    private static func same(_ a: DesignDocument, _ b: DesignDocument) -> Bool { a.hasSameContent(as: b) }

    // MARK: Undo

    /// Undoes (or redoes) this agent's own last steps, leaving everything others did in place.
    func undo(_ editor: Editor, steps: Int, redo: Bool) async throws -> [JSONValue] {
        try await Self.waitForUser(editor)
        let s = state(for: editor)
        s.catchUp(editor)
        var done: [String] = [], kept: [String] = []
        for _ in 0..<max(1, steps) {
            guard var step = redo ? s.undone.last : s.done.last else { break }
            let others = editor.otherStates(than: id)
            for o in others { o.catchUp(editor) }
            let mark = editor.undoMark, start = editor.document
            var note = ""
            let isLast = step.mark == mark && (redo ? editor.undoManager?.canRedo : editor.undoManager?.canUndo) == true
            if isLast {
                // Nothing happened since, so it can simply come off the document's own undo stack.
                if redo { editor.undoManager?.redo() } else { editor.undoManager?.undo() }
            } else {
                let (from, to) = redo ? (step.from, step.to) : (step.to, step.from)
                let merged: AgentMerge.Result
                do { merged = try AgentMerge.apply(from: from, to: to, onto: editor.document) } catch {
                    // Steps already undone stay undone; say where it stopped.
                    if done.isEmpty { throw error }
                    kept.append("\(step.name): \(error.localizedDescription)")
                    break
                }
                kept += merged.kept
                if Self.same(merged.document, editor.document) { note = " (nothing left to change)" } else {
                    editor.inOwnUndoGroup { editor.perform("Agent: \(redo ? "Redo" : "Undo")", landing: true) { $0 = merged.document } }
                }
            }
            editor.dropMissingFocus()
            if redo { s.undone.removeLast() } else { s.done.removeLast() }
            // The step beneath is now the last thing that happened, if it was right before this one.
            if isLast {
                if redo, let i = s.undone.indices.last, s.undone[i].mark == step.before { s.undone[i].mark = editor.undoMark }
                if !redo, let i = s.done.indices.last, s.done[i].mark == step.before { s.done[i].mark = editor.undoMark }
            }
            step.before = mark
            step.mark = editor.undoMark
            if redo { s.done.append(step) } else { s.undone.append(step) }
            s.absorb(editor)
            for o in others { o.catchUp(editor, by: .agent) }
            editor.presence.changed(from: start, to: editor.document)
            done.append(step.name + note)
        }
        guard !done.isEmpty else {
            return [.text(redo ? "Nothing of yours to redo." : "Nothing of yours to undo in this document. Undo only reaches your own steps; the user undoes theirs with ⌘Z.")]
        }
        var text = "\(redo ? "Redid" : "Undid"): \(done.joined(separator: ", "))."
        if !kept.isEmpty { text += " Changed by others since, so left as they are: \(kept.joined(separator: "; "))." }
        return [.text(text)]
    }

    // MARK: Checks

    /// How many changed layers are looked at after an edit; `check_design` has no such limit.
    private static let checkLimit = 300

    /// Problems an edit brought in. Ones that were there before aren't this edit's business.
    private static func check(from old: DesignDocument, to new: DesignDocument) -> String? {
        let ids = new.nodes.changes(since: old.nodes).filter { new.nodes.contains($0) }.prefix(checkLimit)
        guard !ids.isEmpty else { return nil }
        let ordered = new.sortedByZ(Array(ids))
        let found = AgentChecks.run(ordered, in: new)
        guard !found.isEmpty else { return nil }
        let known = Set(AgentChecks.run(ordered.filter { old.nodes.contains($0) }, in: old).map(\.key))
        let fresh = found.filter { !known.contains($0.key) }
        guard !fresh.isEmpty else { return nil }
        return "Worth checking after this edit:\n" + AgentChecks.report(fresh, in: new, refs: AgentRefs(new), limit: 8)
    }

    // MARK: Taking turns

    /// Waits for a drag or a burst of typing to finish: an edit landing in the middle would become
    /// part of the user's step, or be thrown away with it.
    static func waitForUser(_ editor: Editor) async throws {
        var waited = 0.0, quiet = 0.0
        var version = editor.contentVersion
        while editor.isInGesture {
            let isTyping = editor.editingTextID != nil
            // A text box left open while the user is in another app, or has stopped typing.
            if isTyping, NSApp?.isActive != true || quiet >= 2 || waited >= 15 {
                editor.commitTextEditing()
                if !editor.isInGesture { return }
            }
            guard waited < 15 else { throw AgentError("The user is in the middle of an edit. Nothing was changed; try again in a moment.") }
            try await Task.sleep(for: .milliseconds(50))
            waited += 0.05
            quiet = version == editor.contentVersion ? quiet + 0.05 : 0
            version = editor.contentVersion
        }
        editor.commitTextEditing()
    }
}

extension Editor {
    /// What other agents know of this document, also those between two connections.
    func otherStates(than id: UUID) -> [AgentParticipant.State] {
        agentStates.filter { $0.key != id }.map(\.value) + departedAgents.map(\.state)
    }
}

/// What a tool wants the user to see once its work is in the document.
@MainActor
final class AgentReveal {
    var page: UUID?
    var selection: Set<UUID>?
    var zooms = false

    func apply(to editor: Editor) {
        if let page, editor.document.pageIndex(of: page) != nil { editor.selectPage(page) }
        if let selection {
            let ids = selection.filter { editor.document.nodes.contains($0) }
            if let first = ids.first, let i = editor.document.pageIndex(containing: first) { editor.selectPage(editor.document.pages[i].id) }
            editor.selection = ids.filter { editor.document.pageIndex(containing: $0) == editor.pageIndex }
        }
        if zooms { editor.zoomToSelection() }
        page = nil; selection = nil; zooms = false
    }
}
