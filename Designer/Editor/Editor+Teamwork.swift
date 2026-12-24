import CoreGraphics
import Foundation

/// The user's side of working with agents: options, repeating an edit, stress tests.
extension Editor {
    /// Runs an edit that can refuse, saying why in the notice at the top of the canvas.
    private func attempt(_ name: String, _ body: (inout DesignDocument) throws -> UUID?) {
        commitTextEditing()
        var copy = document
        do {
            let result = try body(&copy)
            perform(name) { $0 = copy }
            dropMissingFocus()
            if let result { selection = [result] }
        } catch { showNotice(error.localizedDescription) }
    }

    // MARK: Options

    private var singleSelection: UUID? { selection.count == 1 ? selection.first : nil }

    var canDuplicateAsOption: Bool {
        guard let id = singleSelection, let n = document.nodes[id] else { return false }
        return n.kind.isContainer && !n.isInstanceLayer
    }

    /// The selected layer, when it is an alternative to another.
    var selectedOption: UUID? { singleSelection.flatMap { Exploration.original(of: $0, in: document) == nil ? nil : $0 } }

    /// Where a part of one option can go: the original and the other options.
    var optionTargets: [(id: UUID, name: String)] {
        guard let id = singleSelection, let f = Exploration.family(of: id, in: document), f.member != id else { return [] }
        return ([f.original] + f.options).filter { $0 != f.member }.compactMap { o in document.nodes[o].map { (o, $0.name) } }
    }

    func duplicateAsOption() {
        guard let id = singleSelection else { return }
        // Another option of an option is one more for the original.
        let original = Exploration.original(of: id, in: document) ?? id
        attempt("Duplicate as Option") { doc in
            let count = Exploration.options(of: original, in: doc).count
            return try Exploration.add(["Option \(count + 2)"], to: original, in: &doc).first
        }
    }

    func keepSelectedOption() {
        guard let id = selectedOption else { return }
        attempt("Keep Option") { try Exploration.keep(id, in: &$0) }
    }

    func useSelection(in option: UUID) {
        guard let id = singleSelection else { return }
        attempt("Use in Option") { try Exploration.take(id, into: option, in: &$0) }
    }

    // MARK: Similar layers

    /// What repeating the last change would do; nil when nothing alike is left to change.
    nonisolated static func similar(in doc: DesignDocument, history: [DesignDocument], near: Set<UUID>) -> SimilarLayers.Outcome? {
        guard let edit = SimilarLayers.lastEdit(in: doc, history: history, near: near) else { return nil }
        let result = SimilarLayers.carry(edit, onto: doc)
        return result.changed.isEmpty ? nil : result
    }

    func applyLastChangeToSimilar() {
        commitTextEditing()
        guard let result = Self.similar(in: document, history: recentDocuments, near: selection) else {
            showNotice("Nothing similar to change", detail: "Edit one card, row or screen first, then repeat the change on the ones like it.")
            return
        }
        perform("Apply to Similar") { $0 = result.document }
        let kept = result.kept.count
        showNotice("Changed \(result.changed.count) similar layer\(result.changed.count == 1 ? "" : "s")",
                   detail: kept == 0 ? nil : "\(kept) value\(kept == 1 ? " was" : "s were") different before and stayed.")
    }

    // MARK: Stress test

    var canStressTest: Bool { singleSelection.flatMap { document.nodes[$0]?.kind.isContainer } ?? false }
    func beginStressTest() { if canStressTest { stressTestID = singleSelection } }

    // MARK: Comments

    /// Starts a comment at the top right of the selected layer.
    func commentOnSelection() {
        guard let id = singleSelection ?? topLevelSelection.first, let n = document.nodes[id] else { tool = .comment; return }
        beginComment(at: CGPoint(x: n.aabb.maxX, y: n.aabb.minY), on: id)
    }
}
