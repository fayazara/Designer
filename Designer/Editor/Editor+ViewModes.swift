import Foundation

/// View menu commands: outline mode, pixel preview, Hide UI and stepping through frames.
extension Editor {
    func toggleOutlineMode() { viewMode.outline.toggle() }

    func setPixelPreview(_ mode: PixelPreview) { viewMode.pixelPreview = mode }

    /// ⌘\: hide or restore the sidebars, toolbar and tool dock.
    func toggleHideUI() { chrome.toggleUI() }

    /// ⌥1 style toggle for the layers sidebar.
    func toggleLayersPanel() { chrome.setLayers(!chrome.showsLayers) }

    func toggleInspectorPanel() { chrome.setInspector(!chrome.showsInspector) }

    // MARK: Frames

    /// Visible top-level frames of the page in reading order (N / ⇧N).
    var frameStepOrder: [UUID] {
        let frames = currentPage.rootIDs.compactMap { id -> (id: UUID, rect: CGRect)? in
            guard let n = document.nodes[id], n.kind == .frame, n.isVisible else { return nil }
            return (id, n.aabb)
        }
        return FrameOrder.readingOrder(frames)
    }

    /// The top-level layer containing the selection's first layer.
    private var selectedTopLevel: UUID? {
        guard var id = document.sortedByZ(Array(selection)).first else { return nil }
        while let parent = document.nodes[id]?.parentID { id = parent }
        return id
    }

    /// N (next) / ⇧N (previous): select the neighbouring top-level frame and zoom to it.
    func stepFrame(forward: Bool) {
        let order = frameStepOrder
        guard let target = FrameOrder.step(order, from: selectedTopLevel, forward: forward) else { return }
        selection = [target]
        zoomToSelection()
    }
}
