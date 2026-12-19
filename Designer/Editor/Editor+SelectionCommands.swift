import Foundation

extension Editor {
    /// Every layer on the current page a command may select: visible and not locked.
    private var selectableIDs: [UUID] {
        var out: [UUID] = []
        func walk(_ ids: [UUID]) {
            for id in ids {
                guard let n = document.nodes[id], n.isVisible, !n.isLocked else { continue }
                out.append(id)
                walk(n.childIDs)
            }
        }
        walk(currentPage.rootIDs)
        return out
    }

    private func selectable(_ id: UUID) -> Bool {
        document.nodes[id].map { $0.isVisible && !$0.isLocked } ?? false
    }

    /// The layers sharing the selection's parent, the context ⌘A and ⇧⌘A work in.
    private var contextSiblings: [UUID] {
        let parent = selection.first.flatMap { document.nodes[$0]?.parentID }
        return document.children(of: parent, pageIndex: pageIndex).filter(selectable)
    }

    func selectNone() { selection = [] }

    func selectInverse() {
        selection = Set(contextSiblings).subtracting(selection)
    }

    // MARK: Same …

    /// Selects every layer whose look matches the first selected layer's.
    private func selectSimilar(where test: (Node, Node) -> Bool) {
        guard let source = selectedNodes.first else { return }
        let ids = selectableIDs.filter { id in document.nodes[id].map { test(source, $0) } ?? false }
        if !ids.isEmpty { selection = Set(ids) }
    }

    var canSelectSame: Bool { !selection.isEmpty }

    func selectSameFill() { selectSimilar { $0.hasVisibleFill && $0.fills.sameLook(as: $1.fills) } }
    func selectSameStroke() { selectSimilar { $0.hasVisibleStroke && $0.strokes.sameLook(as: $1.strokes) } }
    func selectSameEffect() {
        selectSimilar { a, b in
            (!a.shadows.isEmpty || a.layerBlur != nil || a.backgroundBlur != nil || a.surfaceEffects != nil)
                && a.shadows.sameLook(as: b.shadows) && a.layerBlur == b.layerBlur
                && a.backgroundBlur == b.backgroundBlur && a.surfaceEffects == b.surfaceEffects && a.effectStyleID == b.effectStyleID
        }
    }
    func selectSameFont() {
        selectSimilar { a, b in
            guard a.kind == .text, b.kind == .text, let x = a.textStyle, let y = b.textStyle else { return false }
            return x.fontFamily == y.fontFamily && x.fontSize == y.fontSize && x.weight == y.weight && x.italic == y.italic
        }
    }

    /// The component a selected layer belongs to: itself when it is a main component or an
    /// instance, otherwise the instance or main it sits inside.
    private var selectedComponentID: UUID? {
        for id in document.sortedByZ(Array(selection)) {
            for cur in [id] + document.ancestors(of: id) {
                guard let n = document.nodes[cur] else { continue }
                if n.isMainComponent { return n.id }
                if n.isInstance { return n.componentID }
            }
        }
        return nil
    }

    var canSelectSameInstance: Bool { selectedComponentID != nil }

    func selectSameInstance() {
        guard let main = selectedComponentID else { return }
        let ids = selectableIDs.filter { document.nodes[$0]?.isInstance == true && document.nodes[$0]?.componentID == main }
        if !ids.isEmpty { selection = Set(ids) }
    }

    /// Same name and type, like Figma's ⌥⌘A.
    func selectAllMatching() {
        selectSimilar { $0.name == $1.name && $0.kind == $1.kind }
    }

    // MARK: Siblings

    /// Tab / ⇧Tab: the next layer down (or up) the layer list in the same parent, wrapping around.
    func selectSibling(forward: Bool) {
        guard let anchor = (forward ? document.sortedByZ(Array(selection)).first : document.sortedByZ(Array(selection)).last) else {
            // Nothing selected: start at the top of the layer list.
            let list = document.children(of: nil, pageIndex: pageIndex).filter(selectable)
            if let first = forward ? list.last : list.first { selection = [first] }
            return
        }
        let list = document.siblings(of: anchor).filter(selectable)
        guard list.count > 1, let i = list.firstIndex(of: anchor) else { return }
        // The layer list shows the topmost layer first, and `childIDs` runs bottom to top.
        let next = forward ? (i - 1 + list.count) % list.count : (i + 1) % list.count
        selection = [list[next]]
    }
}

extension Array where Element == Paint {
    /// Same paints, ignoring their ids.
    nonisolated func sameLook(as other: [Paint]) -> Bool {
        count == other.count && zip(self, other).allSatisfy { a, b in var a = a; a.id = b.id; return a == b }
    }
}

extension Array where Element == Stroke {
    nonisolated func sameLook(as other: [Stroke]) -> Bool {
        count == other.count && zip(self, other).allSatisfy { a, b in var a = a; a.id = b.id; return a == b }
    }
}

extension Array where Element == Shadow {
    nonisolated func sameLook(as other: [Shadow]) -> Bool {
        count == other.count && zip(self, other).allSatisfy { a, b in var a = a; a.id = b.id; return a == b }
    }
}
