import Foundation

/// The gradient fill being edited: the inspector's stops editor is open on it, and the canvas
/// shows its handles. Valid while exactly that layer stays selected.
struct GradientEditState: Equatable {
    var nodeID: UUID
    var fillIndex: Int
    /// The selected stop, an index into the paint's sorted stops.
    var stop: Int
}

extension Editor {
    /// Starts editing fill `fillIndex` of the selected layer; no-op unless one layer is selected.
    func beginGradientEdit(fillIndex: Int, stop: Int = 0) {
        guard selection.count == 1, let id = selection.first, let n = document.nodes[id],
              n.fills.indices.contains(fillIndex), n.fills[fillIndex].kind.isGradient else { gradientEdit = nil; return }
        let next = GradientEditState(nodeID: id, fillIndex: fillIndex, stop: stop)
        if gradientEdit?.nodeID == id, gradientEdit?.fillIndex == fillIndex { return }
        gradientEdit = next
        invalidateCanvas()
    }

    func endGradientEdit() {
        guard gradientEdit != nil else { return }
        gradientEdit = nil
        invalidateCanvas()
    }

    /// The edited layer and paint, when the edit still applies: the layer is the lone selection
    /// and the fill is an enabled gradient.
    var gradientTarget: (node: Node, paint: Paint, state: GradientEditState)? {
        guard let state = gradientEdit, selection == [state.nodeID], let n = document.nodes[state.nodeID],
              n.fills.indices.contains(state.fillIndex), n.fills[state.fillIndex].kind.isGradient,
              n.fills[state.fillIndex].isEnabled else { return nil }
        return (n, n.fills[state.fillIndex], state)
    }

    func selectGradientStop(_ index: Int) {
        guard var s = gradientEdit, s.stop != index else { return }
        s.stop = index
        gradientEdit = s
        invalidateCanvas()
    }

    /// Edits the gradient fill of one layer without registering undo; call between
    /// `beginGesture` and `endGesture` for drags.
    func updateGradientInGesture(_ id: UUID, fill: Int, _ body: (inout Paint) -> Void) {
        updateInGesture(structure: false, affecting: [id]) { doc in
            guard doc.nodes[id]?.fills.indices.contains(fill) == true else { return }
            body(&doc.nodes[id]!.fills[fill])
        }
    }

    /// Removes the selected stop of the edited gradient (Delete key); false when it can't be removed.
    @discardableResult
    func removeSelectedGradientStop() -> Bool {
        guard let t = gradientTarget, t.paint.sortedStops.count > 2 else { return false }
        let stop = t.state.stop
        perform("Remove Gradient Stop", structure: false) { doc in
            _ = doc.nodes[t.node.id]?.fills[t.state.fillIndex].removeStop(at: stop)
        }
        selectGradientStop(max(0, min(stop, t.paint.sortedStops.count - 2)))
        return true
    }
}
