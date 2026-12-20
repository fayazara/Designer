import AppKit

/// Type-details edits: lists (per paragraph) and the layer-level options.
extension Editor {
    /// The paragraphs covering `range` (a caret counts), or nil when there is no paragraph to
    /// hold a list (empty text, or a caret on the empty line after a final newline).
    static func paragraphs(covering range: NSRange, in text: String) -> NSRange? {
        let s = text as NSString
        guard s.length > 0 else { return nil }
        let lo = min(range.location, s.length)
        let hi = min(NSMaxRange(range), s.length)
        let start = s.paragraphRange(for: NSRange(location: min(lo, s.length - 1), length: 0)).location
        let end = hi > lo ? NSMaxRange(s.paragraphRange(for: NSRange(location: hi - 1, length: 0)))
                          : NSMaxRange(s.paragraphRange(for: NSRange(location: min(lo, s.length - 1), length: 0)))
        // A caret on the empty last line has no paragraph of its own.
        if lo == s.length, s.character(at: s.length - 1) == 10 { return nil }
        return NSRange(location: start, length: end - start)
    }

    /// The paragraph range list edits apply to while editing a single layer inline.
    private func editingParagraphRange(_ n: Node) -> NSRange? {
        Editor.paragraphs(covering: editingTextRange ?? NSRange(location: 0, length: 0), in: n.text ?? "")
    }

    private var isEditingSingleText: Bool {
        guard let id = editingTextID else { return false }
        return selection == [id] && isInGesture
    }

    /// The list kinds under the selection: the paragraphs at the caret/highlight while editing,
    /// otherwise every paragraph of the selected text layers.
    func listKinds(for nodes: [Node]) -> [TextListKind] {
        nodes.filter { $0.kind == .text }.flatMap { n -> [TextListKind] in
            guard editingTextID == n.id, selection == [n.id] else {
                return n.resolvedRuns(in: nil).map(\.list)
            }
            if let range = editingParagraphRange(n) { return n.resolvedRuns(in: range).map(\.list) }
            return [emptyParagraphList ?? n.textSegments().last?.style.list ?? .none]
        }
    }

    /// Toggles a list: off when every paragraph in reach already has it, otherwise on.
    func toggleList(_ kind: TextListKind) {
        let current = listKinds(for: selectedNodes)
        setList(!current.isEmpty && current.allSatisfy { $0 == kind } ? .none : kind)
    }

    func setList(_ kind: TextListKind) {
        if let id = editingTextID, isEditingSingleText {
            guard let n = document.nodes[id] else { return }
            if n.textLength == 0 {
                setTextProp(.list(kind), name: "List")
                return
            }
            guard let range = editingParagraphRange(n) else {
                emptyParagraphList = kind
                invalidateCanvas()
                return
            }
            updateInGesture(affecting: [id]) { doc in
                guard var n = doc.nodes[id] else { return }
                n.setTextProp(.list(kind), range: range)
                TextLayout.fit(&n)
                doc.nodes[id] = n
                doc.refreshAncestorGroups(of: id)
            }
            return
        }
        updateSelection(key: "", name: "List") { n in
            guard n.kind == .text else { return }
            n.setTextProp(.list(kind))
        }
    }

    /// Edits layer-level type details on every selected text layer.
    func updateTextStyle(_ name: String, key: String = "", _ body: @escaping (inout TextStyle) -> Void) {
        updateSelection(key: key, name: name) { n in
            guard n.kind == .text else { return }
            var s = n.textStyle ?? TextStyle()
            body(&s)
            n.textStyle = s
            // Fixed size is a box of its own: it can't also be Fill-width or Hug in auto layout.
            if s.sizing == .autoWidth, n.layoutSizing?.horizontal == .fill { n.layoutSizing?.horizontal = .hug }
        }
    }
}
