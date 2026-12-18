import CoreGraphics
import Foundation

extension Editor {
    /// Guides on the current page.
    var pageGuides: [Guide] { currentPage.guides ?? [] }

    /// Guides that layers snap to: they only exist visually (and for snapping) while rulers are shown.
    var snappableGuides: [Guide] { showRulers ? pageGuides : [] }

    @discardableResult
    func addGuide(vertical: Bool, position: CGFloat) -> UUID {
        let guide = Guide(vertical: vertical, position: position)
        editGuides("Add Guide") { $0.append(guide) }
        return guide.id
    }

    func moveGuide(_ id: UUID, to position: CGFloat) {
        guard let current = pageGuides.first(where: { $0.id == id }), current.position != position else { return }
        editGuides("Move Guide") { guides in
            if let i = guides.firstIndex(where: { $0.id == id }) { guides[i].position = position }
        }
    }

    func removeGuide(_ id: UUID) {
        guard pageGuides.contains(where: { $0.id == id }) else { return }
        editGuides("Delete Guide") { $0.removeAll { $0.id == id } }
    }

    /// One undo step that touches only the guide list, so no layer tiles are invalidated.
    private func editGuides(_ name: String, _ body: (inout [Guide]) -> Void) {
        let page = pageIndex
        beginGesture()
        updateInGesture(affecting: []) { doc in
            var guides = doc.pages[page].guides ?? []
            body(&guides)
            // A page without guides stays byte-identical to one saved before guides existed.
            doc.pages[page].guides = guides.isEmpty ? nil : guides
        }
        endGesture(name, structure: false)
    }
}
