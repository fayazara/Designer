import AppKit
import Observation

/// UI state for layer search, find & replace and batch rename. One instance per editor; views
/// observe it directly so typing in a search field doesn't invalidate the whole editor.
@Observable
final class SearchState {
    // Layers panel filter.
    var query = ""
    var types: Set<LayerTypeFilter> = []
    var allPages = false
    /// Bumped to move keyboard focus into the layers search field.
    var focusToken = 0

    var filter: LayerFilter { LayerFilter(query: query, types: types, allPages: allPages) }
    var isFiltering: Bool { filter.isActive }

    // Find & replace.
    var findPresented = false
    var find = ""
    var replacement = ""
    var options = FindOptions()
    var matches: [TextMatch] = []
    /// Index into `matches` of the occurrence last navigated to; nil before the first Next.
    var current: Int?
    var findFocusToken = 0

    // Batch rename.
    var renamePresented = false
}

extension Editor {
    // MARK: Layer search

    /// ⌘F: put the cursor in the layers search field.
    func focusLayerSearch() { search.focusToken &+= 1 }

    func clearLayerSearch() {
        search.query = ""
        search.types = []
    }

    /// Selects `id` (switching page if needed) and brings it into view. The camera only moves
    /// when the layer isn't already comfortably visible.
    func revealLayer(_ id: UUID) {
        guard document.nodes[id] != nil, let pi = document.pageIndex(containing: id) else { return }
        let pageID = document.pages[pi].id
        if pageID != currentPageID { selectPage(pageID) }
        selection = [id]
        scrollIntoView(id)
    }

    func scrollIntoView(_ id: UUID) {
        let r = document.visualBounds(id)
        guard !r.isNull, viewportSize.width > 0 else { return }
        if visiblePageRect.insetBy(dx: 24 / camera.zoom, dy: 24 / camera.zoom).contains(r) { return }
        let fitsAtCurrentZoom = r.width * camera.zoom < viewportSize.width * 0.8 && r.height * camera.zoom < viewportSize.height * 0.8
        if fitsAtCurrentZoom {
            let z = camera.zoom
            setCamera(Camera(origin: CGPoint(x: r.midX - viewportSize.width / 2 / z, y: r.midY - viewportSize.height / 2 / z), zoom: z), animated: true)
        } else if let target = cameraToFit(r, maxZoom: 4) {
            setCamera(target, animated: true)
        }
    }

    // MARK: Find & replace

    func openFindReplace() {
        search.findPresented = true
        search.findFocusToken &+= 1
        // Start from the selected text, like most editors.
        if search.find.isEmpty, selection.count == 1, let n = selectedNodes.first, n.kind == .text, let t = n.text, !t.contains("\n"), t.count <= 80 {
            search.find = t
        }
        refreshFindMatches()
    }

    func closeFindReplace() {
        search.findPresented = false
        onFocusCanvas?()
    }

    /// Recomputes the occurrences. Keeps the cursor on the same layer/offset when it still exists.
    func refreshFindMatches() {
        let s = search
        let previous = s.current.flatMap { $0 < s.matches.count ? s.matches[$0] : nil }
        s.matches = FindReplace.matches(of: s.find, in: document, currentPage: currentPageID, s.options)
        if let previous, let i = s.matches.firstIndex(of: previous) { s.current = i } else { s.current = nil }
    }

    func findNext() { stepFind(+1) }
    func findPrevious() { stepFind(-1) }

    private func stepFind(_ delta: Int) {
        refreshFindMatches()
        let s = search
        guard !s.matches.isEmpty else { return }
        let n = s.matches.count
        let next: Int
        if let c = s.current { next = ((c + delta) % n + n) % n } else { next = delta > 0 ? 0 : n - 1 }
        goToMatch(next)
    }

    func goToMatch(_ index: Int) {
        let s = search
        guard s.matches.indices.contains(index) else { return }
        s.current = index
        let m = s.matches[index]
        commitTextEditing()
        revealLayer(m.nodeID)
    }

    /// Replaces the occurrence last navigated to (the first one if there's none yet), then moves on.
    func replaceCurrent() {
        refreshFindMatches()
        let s = search
        guard !s.matches.isEmpty else { return }
        let index = s.current ?? 0
        let m = s.matches[index]
        commitTextEditing()
        let replacement = s.replacement
        perform("Replace Text") { doc in FindReplace.apply([m], replacement: replacement, in: &doc, skipFollowers: false) }
        // Later matches in the same layer have shifted: recompute, then land on the next one.
        let old = s.matches
        s.matches = FindReplace.matches(of: s.find, in: document, currentPage: currentPageID, s.options)
        s.current = nil
        guard !s.matches.isEmpty else { return }
        var order: [UUID] = []
        for o in old where order.last != o.nodeID { order.append(o.nodeID) }
        let rank = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        let pos = rank[m.nodeID] ?? 0
        let resume = m.range.location + (replacement as NSString).length
        // The next occurrence after the replaced one, wrapping to the first.
        let target = s.matches.firstIndex { cand in
            let r = rank[cand.nodeID] ?? Int.max
            return r > pos || (r == pos && cand.range.location >= resume)
        } ?? 0
        goToMatch(min(target, s.matches.count - 1))
    }

    /// Replaces every occurrence as one undo step. Returns how many were replaced.
    @discardableResult
    func replaceAll() -> Int {
        refreshFindMatches()
        let s = search
        let all = s.matches
        guard !all.isEmpty else { return 0 }
        commitTextEditing()
        let replacement = s.replacement
        perform("Replace All") { doc in FindReplace.apply(all, replacement: replacement, in: &doc, skipFollowers: true) }
        refreshFindMatches()
        return all.count
    }

    // MARK: Rename

    /// The selection in layer-panel order (top-most first, depth-first), for numbering.
    func orderedSelection() -> [UUID] {
        var out: [UUID] = []
        let sel = selection
        func walk(_ ids: [UUID]) {
            for id in ids.reversed() {
                if sel.contains(id) { out.append(id) }
                if let n = document.nodes[id] { walk(n.childIDs) }
            }
        }
        walk(currentPage.rootIDs)
        return out
    }

    /// ⌘R: one layer renames inline in the layers panel; several open the batch rename sheet.
    func beginRename() {
        switch selection.count {
        case 0: return
        case 1: renamingLayerID = selection.first
        default: search.renamePresented = true
        }
    }

    /// Renames the selection (in `orderedSelection()` order) as one undo step.
    func renameSelection(_ spec: RenameSpec) {
        let ids = orderedSelection()
        guard !ids.isEmpty else { return }
        let new = BatchRename.names(for: ids.compactMap { document.nodes[$0]?.name }, spec)
        guard ids.count == new.count else { return }
        let changes = zip(ids, new).filter { document.nodes[$0.0]?.name != $0.1 }
        guard !changes.isEmpty else { return }
        perform("Rename Layers") { doc in
            for (id, name) in changes { doc.nodes[id]?.name = name }
        }
    }
}
