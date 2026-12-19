import AppKit

/// A style toggle with a keyboard shortcut while editing text.
enum TextToggle {
    case bold, italic, underline, strikethrough

    /// The edit a toggle makes over `runs`: switched off when every run already has it,
    /// otherwise switched on everywhere.
    func prop(over runs: [ResolvedRun]) -> TextProp {
        switch self {
        case .bold: .weight(runs.allSatisfy { $0.weight >= 600 } ? 400 : 700)
        case .italic: .italic(!runs.allSatisfy(\.italic))
        case .underline: .underline(!runs.allSatisfy(\.underline))
        case .strikethrough: .strikethrough(!runs.allSatisfy(\.strikethrough))
        }
    }
}

extension TextRunStyle {
    /// Overlays the properties `other` sets.
    mutating func overlay(_ other: TextRunStyle) {
        if let v = other.fontFamily { fontFamily = v }
        if let v = other.weight { weight = v }
        if let v = other.fontSize { fontSize = v }
        if let v = other.italic { italic = v }
        if let v = other.color { color = v }
        if let v = other.letterSpacing { letterSpacing = v }
        if let v = other.underline { underline = v }
        if let v = other.strikethrough { strikethrough = v }
        if let v = other.list { list = v }
    }
}

extension Editor {
    /// What a style edit applies to: the highlighted characters while editing text inline,
    /// otherwise the whole layer (nil).
    private var activeTextRange: NSRange? {
        guard let id = editingTextID, selection == [id], let r = editingTextRange, r.length > 0 else { return nil }
        return r
    }

    private func textNodes(_ nodes: [Node]) -> [Node] { nodes.filter { $0.kind == .text } }

    /// The resolved styles under the current selection (or highlighted range), for the
    /// inspector: equal values show as is, differing ones as "Mixed".
    func resolvedTextRuns(for nodes: [Node]) -> [ResolvedRun] {
        textNodes(nodes).flatMap { n in
            n.resolvedRuns(in: editingTextID == n.id && selection == [n.id] ? activeTextRange : nil)
        }
    }

    /// Applies one property to the highlighted range, or to every selected text layer.
    func setTextProp(_ prop: TextProp, name: String, key: String = "") {
        if let id = editingTextID, selection == [id], isInGesture {
            let range = activeTextRange
            updateInGesture(affecting: [id]) { doc in
                guard var n = doc.nodes[id] else { return }
                n.setTextProp(prop, range: range)
                TextLayout.fit(&n)
                doc.nodes[id] = n
                doc.refreshAncestorGroups(of: id)
            }
            return
        }
        updateSelection(key: key, name: name) { n in
            guard n.kind == .text else { return }
            n.setTextProp(prop)
        }
    }

    func toggleTextProp(_ toggle: TextToggle, name: String) {
        setTextProp(toggle.prop(over: resolvedTextRuns(for: selectedNodes)), name: name)
    }

    /// How the text colour row should look: nil for the ordinary fill rows, otherwise the one
    /// colour of the range, or `.some(nil)` when it varies.
    func textColorOverride(for nodes: [Node]) -> RGBA?? {
        let texts = textNodes(nodes)
        guard !texts.isEmpty, texts.count == nodes.count else { return nil }
        let partial = texts.count == 1 && activeTextRange.map { $0.length < texts[0].textLength } == true
        guard partial || texts.contains(where: \.hasColorRuns) else { return nil }
        let colors = resolvedTextRuns(for: nodes).map(\.color)
        guard let first = colors.first else { return nil }
        return colors.allSatisfy({ $0 == first }) ? .some(first) : .some(nil)
    }
}
