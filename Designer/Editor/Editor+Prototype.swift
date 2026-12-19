import AppKit
import Foundation

/// The inspector's Design / Prototype switch (Figma's two tabs).
enum InspectorMode: String, CaseIterable, Identifiable {
    case design, prototype
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

/// One interaction of one layer, as picked on the canvas or in the inspector.
struct ConnectionRef: Equatable {
    var node: UUID
    var interaction: UUID
}

/// Per-window prototype state that is neither observed nor saved.
final class PrototypeRuntime {
    /// The arrows of the current page, rebuilt only when the document changes.
    var cache: (version: Int, page: UUID, items: [PrototypeConnection])?
    var presenter: PresentController?
}

extension Editor {
    var isPrototyping: Bool { inspectorMode == .prototype }

    // MARK: Connections

    /// Arrows to draw: empty outside Prototype mode; otherwise cached per document version, so
    /// redraws (camera moves, hovering) never walk the document.
    var prototypeConnections: [PrototypeConnection] {
        guard isPrototyping else { return [] }
        if let c = prototype.cache, c.version == contentVersion, c.page == currentPageID { return c.items }
        let items = PrototypeGeometry.connections(in: document, pageIndex: pageIndex)
        prototype.cache = (contentVersion, currentPageID, items)
        return items
    }

    func connection(_ ref: ConnectionRef) -> PrototypeConnection? {
        prototypeConnections.first { $0.source == ref.node && $0.interaction == ref.interaction }
    }

    /// Where dropping an arrow at `p` would point: a top-level frame (navigate), or another
    /// variant of the source's component set (change to).
    func prototypeTarget(at p: CGPoint, source: UUID) -> (id: UUID, action: InteractionActionKind)? {
        if let deepest = frame(at: p), document.nodes[deepest]?.isMainComponent == true,
           let set = Components.setContaining(deepest, in: document),
           let main = Components.main(containing: source, in: document), main != deepest,
           Components.setContaining(main, in: document) == set {
            return (deepest, .changeTo)
        }
        if let top = PrototypeGeometry.frame(at: p, in: document, pageIndex: pageIndex) { return (top, .navigate) }
        return nil
    }

    // MARK: Editing interactions

    func interactions(of id: UUID) -> [Interaction] { document.nodes[id]?.interactions ?? [] }

    @discardableResult
    func addInteraction(_ interaction: Interaction, to id: UUID) -> Bool {
        guard document.nodes[id] != nil else { return false }
        perform("Add Interaction", structure: false) { doc in
            var list = doc.nodes[id]?.interactions ?? []
            list.append(interaction)
            doc.nodes[id]?.interactions = list
        }
        selectedConnection = ConnectionRef(node: id, interaction: interaction.id)
        return true
    }

    /// A new interaction from a dragged arrow: navigate to a frame, or change to a variant.
    func connect(_ source: UUID, to target: UUID, action: InteractionActionKind) {
        var i = Interaction(trigger: .onClick, action: action, target: target)
        if action == .changeTo { i.animation = TransitionAnimation(kind: .smartAnimate, direction: .left, easing: .easeOut, duration: 200) }
        addInteraction(i, to: source)
    }

    /// An interaction with no destination frame ("Back", "Close overlay").
    func connectWithoutTarget(_ source: UUID, action: InteractionActionKind) {
        addInteraction(Interaction(trigger: .onClick, action: action, target: nil), to: source)
    }

    func updateInteraction(_ node: UUID, _ id: UUID, name: String = "Edit Interaction", _ change: @escaping (inout Interaction) -> Void) {
        guard let i = document.nodes[node]?.interactions?.firstIndex(where: { $0.id == id }) else { return }
        performCoalesced(key: "interaction-\(id)", name: name, affecting: [node]) { doc in
            guard var list = doc.nodes[node]?.interactions, list.indices.contains(i) else { return }
            change(&list[i])
            doc.nodes[node]?.interactions = list
        }
    }

    func removeInteraction(_ node: UUID, _ id: UUID) {
        guard document.nodes[node]?.interactions?.contains(where: { $0.id == id }) == true else { return }
        perform("Delete Interaction", structure: false) { doc in
            var list = doc.nodes[node]?.interactions ?? []
            list.removeAll { $0.id == id }
            doc.nodes[node]?.interactions = list.isEmpty ? nil : list
        }
        if selectedConnection?.interaction == id { selectedConnection = nil }
    }

    func retarget(_ ref: ConnectionRef, to target: UUID, action: InteractionActionKind) {
        updateInteraction(ref.node, ref.interaction, name: "Change Interaction Target") {
            $0.target = target
            if ($0.action == .navigate && action == .changeTo) || ($0.action == .changeTo && action == .navigate) { $0.action = action }
        }
    }

    func deleteSelectedConnection() -> Bool {
        guard let ref = selectedConnection else { return false }
        removeInteraction(ref.node, ref.interaction)
        return true
    }

    // MARK: Flows, scrolling, presentation

    /// Frames of the selection that can start a flow (top-level frames).
    var selectedFlowFrames: [UUID] {
        selection.filter { document.nodes[$0]?.kind == .frame && document.nodes[$0]?.parentID == nil }
    }

    func setFlowStart(_ frames: [UUID], enabled: Bool) {
        let frames = frames.filter { document.nodes[$0] != nil }
        guard !frames.isEmpty else { return }
        perform(enabled ? "Add Flow Starting Point" : "Remove Flow Starting Point", structure: false) { doc in
            for id in frames {
                if enabled {
                    if doc.nodes[id]?.flowStart == nil {
                        let name = Prototype.nextFlowName(in: doc)
                        doc.nodes[id]?.flowStart = name
                    }
                } else {
                    doc.nodes[id]?.flowStart = nil
                }
            }
        }
    }

    func renameFlow(_ frame: UUID, to name: String) {
        guard !name.isEmpty else { return }
        performCoalesced(key: "flow-name-\(frame)", name: "Rename Flow", affecting: [frame]) { $0.nodes[frame]?.flowStart = name }
    }

    func setOverflowScrolling(_ frames: [UUID], to value: OverflowScrolling) {
        performCoalesced(key: "overflow-scroll", name: "Overflow Scrolling", affecting: frames) { doc in
            for id in frames { doc.nodes[id]?.overflowScroll = value == .none ? nil : value }
        }
    }

    func setPresentationBackground(_ color: RGBA?) {
        let i = pageIndex
        performCoalesced(key: "present-bg-\(currentPageID)", name: "Presentation Background", structure: false) { $0.pages[i].presentationBackground = color }
    }

    // MARK: Present

    /// Opens the Present window on the selected frame (or the first flow).
    func present() {
        commitTextEditing()
        guard let session = PrototypeSession(document: document, pageIndex: pageIndex, selection: Array(selection)) else {
            NSSound.beep()
            return
        }
        prototype.presenter?.close()
        let controller = PresentController(session: session, background: currentPage.presentationBackground ?? PresentController.defaultBackground)
        controller.onClose = { [weak self, weak controller] in
            if self?.prototype.presenter === controller { self?.prototype.presenter = nil }
        }
        prototype.presenter = controller
        controller.show()
    }
}
