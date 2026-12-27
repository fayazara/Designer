import SwiftUI

/// One comment as a conversation: what was asked, what the agent said, and what it proposes, to
/// decide on right here.
struct CommentThreadView: View {
    let editor: Editor
    let id: UUID
    @State private var text = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let width: CGFloat = 332
    private static let padding: CGFloat = 14
    private static var inner: CGFloat { width - padding * 2 }

    private var comment: DesignComment? { editor.document.comments.first { $0.id == id } }

    /// The user's last message, if nobody has answered it.
    private func unanswered(_ c: DesignComment) -> UUID? {
        guard c.isOpen else { return nil }
        let last = c.replies?.last.map { ($0.id, $0.agent) } ?? (c.id, c.agent)
        return last.1 == nil ? last.0 : nil
    }

    private struct Work {
        var ready: AgentDraft?
        var working: AgentDraft?
        /// The last word is the user's, and no agent has it yet.
        var isWaiting = false
    }

    private func work(_ c: DesignComment) -> Work {
        let draft = editor.drafts.first { $0.commentID == id }, last = unanswered(c)
        let isUnread = last.map { editor.receipts[$0]?.stage != .seen } ?? false
        if let draft, draft.status == .ready { return Work(ready: draft) }
        // A draft sent back is worked on only once its agent knows.
        if let draft, draft.feedback == nil || !isUnread { return Work(working: draft) }
        return Work(isWaiting: isUnread)
    }

    var body: some View {
        let _ = editor.contentVersion
        VStack(alignment: .leading, spacing: DS.lg) {
            if let c = comment {
                let work = work(c)
                header(c, work)
                messages(c, work)
                if let draft = work.ready {
                    DraftProposal(editor: editor, draft: draft, width: Self.inner, text: $text)
                } else {
                    if work.working != nil { original(c) }
                    Composer(prompt: "Reply", text: $text, help: "Reply", onExit: { editor.closeComment() }, send: send)
                    if work.isWaiting { CommentReachView(editor: editor, id: id, isWaiting: true) }
                }
            } else {
                Composer(prompt: "Say what should be different", text: $text, help: "Add Comment", focusesOnAppear: true,
                         onExit: { text = ""; editor.unsentReplies[id] = nil; editor.closeComment() }, send: send)
                CommentReachView(editor: editor, id: id, isWaiting: false)
            }
        }
        .padding(Self.padding)
        .frame(width: Self.width)
        .background(DS.panel.ignoresSafeArea())
        .onAppear { text = editor.unsentReplies[id] ?? "" }
        .onChange(of: text) { _, t in editor.unsentReplies[id] = t.isEmpty ? nil : t }
    }

    // MARK: Who, and what is going on

    @ViewBuilder private func header(_ c: DesignComment, _ work: Work) -> some View {
        let draft = work.ready ?? work.working
        let agent = editor.drafts.first { $0.commentID == id }?.agentName ?? c.replies?.last { $0.agent != nil }?.agent ?? c.agent
        HStack(spacing: 10) {
            Avatar(agent: agent, size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(work.ready?.name ?? agent ?? "Your comment").font(.system(size: 13, weight: .semibold)).lineLimit(1)
                if let working = work.working {
                    ShineText(text: "Working on this", isShining: !reduceMotion).fixedSize()
                        .accessibilityLabel("\(working.agentName) is working on this")
                } else if let ready = work.ready {
                    Text("Proposed by \(ready.agentName)").font(.system(size: 11)).foregroundStyle(DS.secondary).lineLimit(1)
                } else {
                    Text(c.isOpen ? c.replies?.last?.date ?? c.date : c.date, format: .relative(presentation: .named)).font(.system(size: 11)).foregroundStyle(DS.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            // In words: a bare checkmark beside a message field reads as "send". Beside Accept it
            // would be a second way to say yes, so there it is in the menu.
            if draft == nil {
                Button(c.isOpen ? "Resolve" : "Reopen") { editor.setCommentResolved(id, c.isOpen) }
                    .controlSize(.small)
                    .help(c.isOpen ? "Done with this comment" : "Give it back to agents")
            }
            Menu {
                if let ready = work.ready { Button("Discard Proposal") { editor.rejectDraft(ready) } }
                if draft != nil { Button("Resolve Comment") { editor.setCommentResolved(id, true) } }
                if draft != nil { Divider() }
                Button("Delete Comment", role: .destructive) { editor.deleteComment(id) }
            } label: {
                Image(icon: "ellipsis").font(.system(size: 13)).foregroundStyle(DS.secondary)
                    .frame(width: DS.iconButton, height: DS.iconButton).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("More").accessibilityLabel("More")
        }
    }

    // MARK: What was said

    private func messages(_ c: DesignComment, _ work: Work) -> some View {
        let last = unanswered(c)
        // What the agent says about its draft is its latest message.
        let note = work.ready?.note.flatMap { n in c.replies?.last?.text == n ? nil : n }
        return ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                message(c.agent, c.date, c.text, status: c.id == last ? status(c.id) : nil)
                ForEach(c.replies ?? []) { r in message(r.agent, r.date, r.text, status: r.id == last ? status(r.id) : nil) }
                if let note { message(work.ready?.agentName, nil, note, status: nil) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultScrollAnchor(.bottom)
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: work.ready == nil ? 280 : 170)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Where the user's last message got to. Once a draft is under way, that says more.
    private func status(_ message: UUID) -> String? {
        guard let r = editor.receipts[message], !editor.drafts.contains(where: { $0.commentID == id && ($0.feedback == nil || r.stage == .seen) }) else { return nil }
        switch r.stage {
        case .waiting: return "Waiting for an agent"
        case .sent: return "Sent to \(r.agent ?? "agent")"
        case .seen: return "Seen by \(r.agent ?? "agent")"
        }
    }

    /// The user's words in a bubble on the right, an agent's as plain text on the left.
    @ViewBuilder private func message(_ agent: String?, _ date: Date?, _ text: String, status: String?) -> some View {
        let words = Text(text).font(DS.bodyFont).lineSpacing(1.5).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            .help(date.map { "\(agent ?? "You"), \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "")
        if agent == nil {
            VStack(alignment: .trailing, spacing: 3) {
                words.padding(.horizontal, 11).padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: DS.radiusLG, style: .continuous).fill(DS.fieldFill))
                if let status {
                    Text(status).font(DS.captionFont).foregroundStyle(DS.secondary).padding(.trailing, DS.xs)
                        .contentTransition(.opacity).animation(.easeOut(duration: 0.2), value: status)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 40)
        } else {
            words.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The part of the design the agent has in hand, where it is small enough to show.
    @ViewBuilder private func original(_ c: DesignComment) -> some View {
        if let place = c.nodeID.flatMap({ ChangePlace.showing($0, in: editor.document) }) {
            let a = DraftProposal.arrangement(place, Self.inner)
            if a.scale >= DraftProposal.smallest {
                OriginalPicture(place: place, doc: editor.document, size: a.size, version: editor.contentVersion)
            }
        }
    }

    private func send() {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let said = text
        text = ""
        editor.unsentReplies[id] = nil
        if editor.commentDraft?.id == id { editor.postComment(said) } else { editor.reply(to: id, said) }
    }
}

private struct OriginalPicture: View {
    let place: ChangePlace
    let doc: DesignDocument
    let size: CGSize
    let version: Int
    @State private var shot: LayerShot?

    var body: some View {
        LayerStage(shot: shot, fills: true, radius: DS.radiusMD).frame(width: size.width, height: size.height).accessibilityHidden(true)
            .task(id: version) {
                if shot != nil { try? await Task.sleep(for: .milliseconds(200)) }
                guard !Task.isCancelled else { return }
                let screen = place.newRoot ?? .zero
                let drawn = await LayerPicture.draw(place.root, doc, area: place.window(for: size).offsetBy(dx: screen.minX, dy: screen.minY), width: size.width)
                if !Task.isCancelled { shot = drawn }
            }
    }
}

/// Says honestly who hears a comment and when, and offers a way on when nobody does.
struct CommentReachView: View {
    let editor: Editor
    let id: UUID
    let isWaiting: Bool
    @State private var copied = false

    var body: some View {
        let reach = editor.agentReach
        VStack(alignment: .leading, spacing: DS.md) {
            Text(Self.text(reach)).font(DS.captionFont).foregroundStyle(DS.secondary).fixedSize(horizontal: false, vertical: true)
            if isWaiting, Self.needsHelp(reach) {
                HStack(spacing: DS.sm) {
                    if ClaudeCodeLink.isAvailable {
                        Button("Open Claude Code") { ClaudeCodeLink.open(prompt: editor.handover(id)) }
                            .help("Starts a new session with this comment filled in. Press Return there to send it.")
                    }
                    Button(copied ? "Copied" : "Copy Prompt") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(editor.handover(id), forType: .string)
                        copied = true
                        Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                    }
                    .help("Paste it into the chat with your agent")
                }
                .buttonStyle(PanelButtonStyle())
            }
        }
        .animation(.easeOut(duration: 0.2), value: reach)
    }

    static func needsHelp(_ reach: Editor.AgentReach) -> Bool {
        switch reach {
        case .listening, .working: false
        case .idle, .nobody: true
        }
    }

    static func text(_ reach: Editor.AgentReach) -> String {
        switch reach {
        case .listening(let who): "\(who) can hear you."
        case .working(let who): "\(who) gets this with the next step."
        case .idle(let who): "\(who) is connected but not listening. It gets this when you next message it."
        case .nobody: "No agent is connected. The next one to work here gets this."
        }
    }
}

/// Claude Code's own link, which opens it in a terminal with a prompt filled in, not sent.
enum ClaudeCodeLink {
    static func url(prompt: String) -> URL? {
        var c = URLComponents(string: "claude-cli://open")
        c?.queryItems = [URLQueryItem(name: "q", value: String(prompt.prefix(5000)))]
        // A form decoder would read a bare + as a space.
        let query = c?.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        c?.percentEncodedQuery = query
        return c?.url
    }

    static var isAvailable: Bool { url(prompt: "").flatMap(NSWorkspace.shared.urlForApplication(toOpen:)) != nil }
    static func open(prompt: String) { if let url = url(prompt: prompt) { NSWorkspace.shared.open(url) } }
}
