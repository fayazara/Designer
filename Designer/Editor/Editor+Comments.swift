import CoreGraphics
import Foundation

/// Comments: notes pinned to layers that agents pick up as tasks. The user's own edits to them
/// are told to every agent working here.
extension Editor {
    var openComments: [DesignComment] { document.comments.filter(\.isOpen) }

    /// Pins of this page, with where they point.
    var commentPins: [(comment: DesignComment, point: CGPoint)] {
        guard !document.comments.isEmpty else { return [] }
        return document.comments.compactMap { c in
            guard c.isOpen || c.id == openCommentID, let at = document.anchor(of: c), at.pageID == currentPageID else { return nil }
            return (c, at.point)
        }
    }

    /// Starts a comment at a point of the page, on the layer under it. It joins the document once
    /// it has text.
    func beginComment(at point: CGPoint, on id: UUID?) {
        commentDraft = makeComment(at: point, on: id, text: "", agent: nil)
        openCommentID = commentDraft?.id
        tool = .move
    }

    func makeComment(at point: CGPoint, on id: UUID?, text: String, agent: String?) -> DesignComment {
        let n = id.flatMap { document.nodes[$0] }
        return DesignComment(pageID: currentPageID, nodeID: n?.id, offset: n.map { CGPoint(x: point.x - $0.x, y: point.y - $0.y) } ?? .zero,
                             pagePoint: point, agent: agent, text: text)
    }

    func postComment(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var c = commentDraft else { return }
        commentDraft = nil
        guard !text.isEmpty else { openCommentID = nil; return }
        c.text = text
        perform("Add Comment", structure: false) { $0.comments.append(c) }
        tellAgents(.init(kind: .comment, text: "New comment from the user [\(c.id.uuidString.prefix(8))]\(place(c)): \(text)", said: text, commentID: c.id, messageID: c.id))
    }

    func reply(to id: UUID, _ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let c = document.comments.first(where: { $0.id == id }) else { return }
        let reply = DesignComment.Reply(text: text)
        editComment(id, "Reply") { $0.replies = ($0.replies ?? []) + [reply]; $0.isResolved = nil }
        tellAgents(.init(kind: .reply, text: "The user replied to comment [\(id.uuidString.prefix(8))]\(place(c)) (\"\(c.text.prefix(60))\"): \(text)", said: text, commentID: id, messageID: reply.id))
    }

    func setCommentResolved(_ id: UUID, _ resolved: Bool) {
        editComment(id, resolved ? "Resolve Comment" : "Reopen Comment") { $0.isResolved = resolved ? true : nil }
        guard resolved else { return }
        if openCommentID == id { openCommentID = nil }
        if let c = document.comments.first(where: { $0.id == id }) { tellResolved(c) }
    }

    func deleteComment(_ id: UUID) {
        if openCommentID == id { openCommentID = nil }
        perform("Delete Comment", structure: false) { $0.comments.removeAll { $0.id == id } }
    }

    func editComment(_ id: UUID, _ name: String, _ body: (inout DesignComment) -> Void) {
        perform(name, structure: false) { doc in
            if let i = doc.comments.firstIndex(where: { $0.id == id }) { body(&doc.comments[i]) }
        }
    }

    func closeComment() {
        commentDraft = nil
        openCommentID = nil
    }

    private func place(_ c: DesignComment) -> String {
        guard let id = c.nodeID, let n = document.nodes[id] else { return "" }
        return " on \"\(n.name)\" [\(AgentRefs(document).short(id))]"
    }
}
