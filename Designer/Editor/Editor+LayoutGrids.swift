import CoreGraphics
import Foundation

extension Editor {
    /// Edits the layout grids of the selected frames. Grids are an overlay, so no layer tiles
    /// are invalidated. With a key, repeated edits (scrubbing, colour wells) share one undo step.
    func updateLayoutGrids(key: String, name: String, _ body: @escaping (inout [LayoutGrid]) -> Void) {
        let ids = selection.filter { document.nodes[$0]?.kind == .frame }
        guard !ids.isEmpty else { return }
        let apply: (inout DesignDocument) -> Void = { doc in
            for id in ids {
                guard var n = doc.nodes[id] else { continue }
                var grids = n.layoutGrids ?? []
                body(&grids)
                // A frame without grids stays byte-identical to one saved before grids existed.
                n.layoutGrids = grids.isEmpty ? nil : grids
                doc.nodes[id] = n
            }
        }
        if key.isEmpty {
            beginGesture()
            updateInGesture(affecting: [], apply)
            endGesture(name, structure: false)
        } else {
            performCoalesced(key: "grid" + key + ids.map(\.uuidString).joined(), name: name, structure: false, affecting: [], apply)
        }
    }

    func addLayoutGrid(_ kind: LayoutGridKind = .grid) {
        updateLayoutGrids(key: "", name: "Add Layout Grid") { $0.append(LayoutGrid(kind: kind)) }
        showLayoutGrids = true
    }

    /// Visible frames on the current page that carry visible grids.
    func gridFrames() -> [Node] {
        guard showLayoutGrids else { return [] }
        return overlayFrames().grids.compactMap { document.nodes[$0] }
    }

    /// Visible component sets on the current page (their dashed outline is canvas chrome).
    func componentSetFrames() -> [Node] {
        overlayFrames().sets.compactMap { document.nodes[$0] }
    }

    /// One walk of the page per document change, shared by every overlay and by snapping,
    /// instead of a full walk on each redraw.
    private func overlayFrames() -> OverlayFrames {
        if let c = overlayFramesCache, c.version == contentVersion, c.page == currentPageID { return c }
        var grids: [UUID] = [], sets: [UUID] = []
        func walk(_ ids: [UUID]) {
            for id in ids {
                guard let n = document.nodes[id], n.isVisible else { continue }
                if n.kind == .frame {
                    if !n.visibleLayoutGrids.isEmpty { grids.append(id) }
                    if n.isVariantSet { sets.append(id) }
                }
                if n.kind.isContainer { walk(n.childIDs) }
            }
        }
        walk(currentPage.rootIDs)
        let c = OverlayFrames(version: contentVersion, page: currentPageID, grids: grids, sets: sets)
        overlayFramesCache = c
        return c
    }
}

struct OverlayFrames {
    var version: Int
    var page: UUID
    var grids: [UUID]
    var sets: [UUID]
}
