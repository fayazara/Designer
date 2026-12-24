import CoreGraphics
import Foundation

// What the people and agents working on a document leave for each other: comments pinned to
// layers, and where a component lives in code.

/// A note on the canvas. Open ones are the agents' to-do list.
nonisolated struct DesignComment: Codable, Identifiable, Equatable, Sendable {
    struct Reply: Codable, Identifiable, Equatable, Sendable {
        var id = UUID()
        /// The agent's name; nil is the user.
        var agent: String?
        var text: String
        var date = Date()
    }

    var id = UUID()
    var pageID: UUID
    /// The layer it is about; nil (or a layer since deleted) leaves it at its place on the page.
    var nodeID: UUID?
    /// Where its pin sits, from the layer's top-left.
    var offset: CGPoint
    /// Where it was put on the page, for when it has no layer.
    var pagePoint: CGPoint
    /// The agent's name; nil is the user.
    var agent: String?
    var text: String
    var date = Date()
    var replies: [Reply]?
    var isResolved: Bool?

    var isOpen: Bool { isResolved != true }
}

/// The source a component is built from.
nonisolated struct CodeLink: Codable, Equatable, Sendable {
    /// The file, relative to the project, e.g. "src/components/Button.tsx".
    var path: String
    /// The component's name in code, e.g. "Button".
    var symbol: String?
}

/// When design and code last agreed (see `code_sync`).
nonisolated struct CodeSyncPoint: Codable, Equatable, Sendable {
    /// The saved version that holds the design as it was.
    var version: UUID
    var date = Date()
    var note: String?
}

extension DesignDocument {
    /// Where a comment's pin points on the page, or nil when it is on a page that is gone.
    nonisolated func anchor(of c: DesignComment) -> (pageID: UUID, point: CGPoint)? {
        if let id = c.nodeID, let n = nodes[id], let page = pageIndex(containing: id) {
            return (pages[page].id, CGPoint(x: n.x + c.offset.x, y: n.y + c.offset.y))
        }
        return pageIndex(of: c.pageID).map { (pages[$0].id, c.pagePoint) }
    }

    /// Everything but the pictures is the same in both.
    nonisolated func hasSameContent(as other: DesignDocument) -> Bool {
        nodes == other.nodes && pages == other.pages && styles == other.styles && libraryUse == other.libraryUse
            && variables == other.variables && comments == other.comments && brief == other.brief && codeSync == other.codeSync
    }
}
