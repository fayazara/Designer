import Foundation

extension Editor {
    /// Sets how the selected layers follow their frame along an axis. Layers without constraints
    /// (not inside a frame, in an auto-layout flow, or part of a boolean) are skipped.
    func setConstraint(_ axis: Axis, _ kind: ConstraintKind) {
        let ids = selection.filter { ConstraintEngine.hasConstraints($0, in: document) }
        guard !ids.isEmpty else { return }
        update(Array(ids), key: "", name: "Constraints") { n in
            var c = n.resolvedConstraints
            c[axis] = kind
            n.constraints = c.isDefault ? nil : c
        }
    }

    /// Does the whole selection have constraints to show?
    var selectionHasConstraints: Bool {
        _ = contentVersion
        return !selection.isEmpty && selection.allSatisfy { ConstraintEngine.hasConstraints($0, in: document) }
    }
}
