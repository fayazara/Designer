import SwiftUI

/// One comment and its replies: what was asked, what the agent said, and its draft to review.
struct CommentThreadView: View {
    let editor: Editor
    let id: UUID
    @State private var text = ""

    var body: some View {
        let _ = editor.contentVersion
        let isNew = editor.commentDraft?.id == id
        VStack(alignment: .leading, spacing: DS.lg) {
            if let c = editor.document.comments.first(where: { $0.id == id }) {
                HStack(spacing: DS.xs) {
                    Text("Comment").font(DS.sectionFont)
                    Spacer()
                    IconButton(symbol: "checkmark", help: c.isOpen ? "Resolve" : "Reopen", isOn: !c.isOpen) { editor.setCommentResolved(id, c.isOpen) }
                    IconButton(symbol: "trash", help: "Delete") { editor.deleteComment(id) }
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: DS.lg) {
                        message(c.agent, c.date, c.text)
                        ForEach(c.replies ?? []) { r in message(r.agent, r.date, r.text) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 280)
                .fixedSize(horizontal: false, vertical: true)
                if let draft = editor.drafts.first(where: { $0.commentID == id }) {
                    if draft.status == .ready {
                        Button("Review “\(draft.name)”") { editor.closeComment(); editor.reviewingDraft = draft }.buttonStyle(PanelButtonStyle())
                    } else {
                        Text("\(draft.agentName) is working on this").font(DS.captionFont).foregroundStyle(DS.secondary)
                    }
                }
            }
            Composer(prompt: isNew ? "Say what should be different" : "Reply", text: $text, help: isNew ? "Add Comment" : "Reply", focusesOnAppear: isNew,
                     onExit: { if isNew { text = ""; editor.unsentReplies[id] = nil }; editor.closeComment() }, send: send)
            Text(editor.listeningAgents > 0 ? "An agent is listening." : "Agents working here see this with their next step.")
                .font(DS.captionFont).foregroundStyle(DS.tertiary)
        }
        .padding(DS.lg)
        .frame(width: 300)
        .background(DS.panel.ignoresSafeArea())
        .onAppear { text = editor.unsentReplies[id] ?? "" }
        .onChange(of: text) { _, t in editor.unsentReplies[id] = t.isEmpty ? nil : t }
    }

    private func send() {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let said = text
        text = ""
        editor.unsentReplies[id] = nil
        if editor.commentDraft?.id == id { editor.postComment(said) } else { editor.reply(to: id, said) }
    }

    private func message(_ agent: String?, _ date: Date, _ text: String) -> some View {
        HStack(alignment: .top, spacing: DS.md) {
            Avatar(agent: agent)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: DS.sm) {
                    Text(agent ?? "You").font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Text(date, format: .relative(presentation: .named)).font(DS.captionFont).foregroundStyle(DS.tertiary).lineLimit(1)
                }
                Text(text).font(DS.bodyFont).lineSpacing(1.5).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 3)
        }
    }
}
