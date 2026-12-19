import Foundation

/// Shared styles. A layer keeps its own copy of a linked value (so rendering and export never
/// look styles up) plus the id it follows; every edit here rewrites the copies in the same
/// undo step, so the document is always consistent.
extension Editor {
    var styles: StyleLibrary { document.styles }

    // MARK: Library edits

    /// One style-library edit: the library changes, every layer that follows it is rewritten,
    /// and it is a single undo step. Repeated edits with the same `key` merge (colour drags).
    private func editLibrary(name: String, key: String?, _ body: @escaping (inout StyleLibrary) -> Void) {
        let users = document.styledNodeIDs
        let apply: (inout DesignDocument) -> Void = { doc in
            body(&doc.styles)
            doc.syncStyles()
        }
        if let key { performCoalesced(key: key, name: name, structure: false, affecting: users, apply) }
        else { perform(name, structure: false, apply) }
    }

    func updateColorStyle(_ id: UUID, color: RGBA) {
        guard let s = styles.color(id), s.color != color else { return }
        editLibrary(name: "Edit Color Style", key: "style-color-\(id)") { lib in
            if let i = lib.colors.firstIndex(where: { $0.id == id }) { lib.colors[i].color = color }
        }
    }

    func updateTypeStyle(_ id: UUID, key: String = "", _ change: @escaping (inout TypeStyle) -> Void) {
        guard let s = styles.text(id) else { return }
        var probe = s
        change(&probe)
        guard probe != s else { return }
        editLibrary(name: "Edit Text Style", key: key.isEmpty ? nil : "style-text-\(id)\(key)") { lib in
            if let i = lib.texts.firstIndex(where: { $0.id == id }) { change(&lib.texts[i]) }
        }
    }

    func updateEffectStyle(_ id: UUID, key: String = "", _ change: @escaping (inout EffectStyle) -> Void) {
        guard let s = styles.effect(id) else { return }
        var probe = s
        change(&probe)
        guard probe != s else { return }
        editLibrary(name: "Edit Effect Style", key: key.isEmpty ? nil : "style-effect-\(id)\(key)") { lib in
            if let i = lib.effects.firstIndex(where: { $0.id == id }) { change(&lib.effects[i]) }
        }
    }

    func renameStyle(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        perform("Rename Style", structure: false) { doc in
            if let i = doc.styles.colors.firstIndex(where: { $0.id == id }) { doc.styles.colors[i].name = trimmed }
            if let i = doc.styles.texts.firstIndex(where: { $0.id == id }) { doc.styles.texts[i].name = trimmed }
            if let i = doc.styles.effects.firstIndex(where: { $0.id == id }) { doc.styles.effects[i].name = trimmed }
        }
    }

    /// Removes a style. Layers that used it keep its last value and stop following anything.
    func deleteStyle(_ id: UUID) {
        editLibrary(name: "Delete Style", key: nil) { lib in
            lib.colors.removeAll { $0.id == id }
            lib.texts.removeAll { $0.id == id }
            lib.effects.removeAll { $0.id == id }
        }
    }

    // MARK: Creating

    /// A new standalone colour style (from the Local styles list). Returns its id.
    @discardableResult
    func addColorStyle(name: String? = nil, color: RGBA = .shapeDefault) -> UUID {
        let s = ColorStyle(name: name ?? StyleName.unique("Color", among: styles.colors.map(\.name)), color: color)
        perform("New Color Style", structure: false) { $0.styles.colors.append(s) }
        return s.id
    }

    @discardableResult
    func addTypeStyle(name: String? = nil, from style: TextStyle = TextStyle()) -> UUID {
        let s = TypeStyle(name: name ?? StyleName.unique("Text", among: styles.texts.map(\.name)), from: style)
        perform("New Text Style", structure: false) { $0.styles.texts.append(s) }
        return s.id
    }

    @discardableResult
    func addEffectStyle(name: String? = nil, shadows: [Shadow]? = nil) -> UUID {
        let s = EffectStyle(name: name ?? StyleName.unique("Effect", among: styles.effects.map(\.name)), shadows: shadows ?? [Shadow()])
        perform("New Effect Style", structure: false) { $0.styles.effects.append(s) }
        return s.id
    }

    // MARK: Fills and strokes

    /// Creates a colour style from the selection's fill `index` and links every selected layer's
    /// fill there to it.
    @discardableResult
    func createColorStyleFromFill(_ index: Int, name: String) -> UUID? {
        guard let color = selectedNodes.first(where: { index < $0.fills.count })?.fills[index].color else { return nil }
        return createColorStyle(name: name, color: color) { n, s in
            if index < n.fills.count, n.fills[index].kind == .solid { n.fills[index].styleID = s }
        }
    }

    @discardableResult
    func createColorStyleFromStroke(_ index: Int, name: String) -> UUID? {
        guard let color = selectedNodes.first(where: { index < $0.strokes.count })?.strokes[index].color else { return nil }
        return createColorStyle(name: name, color: color) { n, s in
            if index < n.strokes.count { n.strokes[index].styleID = s }
        }
    }

    private func createColorStyle(name: String, color: RGBA, link: @escaping (inout Node, UUID) -> Void) -> UUID {
        let style = ColorStyle(name: name.isEmpty ? StyleName.unique("Color", among: styles.colors.map(\.name)) : name, color: color)
        let ids = Array(selection)
        perform("Create Color Style", structure: false) { doc in
            doc.styles.colors.append(style)
            for id in ids { if var n = doc.nodes[id] { link(&n, style.id); doc.nodes[id] = n } }
            doc.syncStyles()
        }
        return style.id
    }

    func applyColorStyle(_ id: UUID, toFill index: Int) {
        guard let s = styles.color(id) else { return }
        updateSelection(key: "", name: "Apply Color Style") { n in
            guard index < n.fills.count else { return }
            n.fills[index].kind = .solid
            n.fills[index].styleID = id
            n.fills[index].color = s.color
        }
    }

    func applyColorStyle(_ id: UUID, toStroke index: Int) {
        guard let s = styles.color(id) else { return }
        updateSelection(key: "", name: "Apply Color Style") { n in
            guard index < n.strokes.count else { return }
            n.strokes[index].styleID = id
            n.strokes[index].color = s.color
        }
    }

    func detachFillStyle(_ index: Int) {
        updateSelection(key: "", name: "Detach Style") { n in if index < n.fills.count { n.fills[index].styleID = nil } }
    }

    func detachStrokeStyle(_ index: Int) {
        updateSelection(key: "", name: "Detach Style") { n in if index < n.strokes.count { n.strokes[index].styleID = nil } }
    }

    // MARK: Text

    @discardableResult
    func createTypeStyleFromSelection(name: String) -> UUID? {
        guard let first = selectedNodes.first(where: { $0.kind == .text }) else { return nil }
        let style = TypeStyle(name: name.isEmpty ? StyleName.unique("Text", among: styles.texts.map(\.name)) : name, from: first.textStyle ?? TextStyle())
        let ids = Array(selection)
        perform("Create Text Style", structure: false) { doc in
            doc.styles.texts.append(style)
            for id in ids where doc.nodes[id]?.kind == .text { doc.nodes[id]?.textStyleID = style.id }
            doc.syncStyles()
        }
        return style.id
    }

    func applyTypeStyle(_ id: UUID) {
        guard let s = styles.text(id) else { return }
        updateSelection(key: "", name: "Apply Text Style") { n in
            guard n.kind == .text else { return }
            n.textStyle = s.applied(to: n.textStyle)
            n.textStyleID = id
            n.clearRunsCoveredByTextStyle()
            // A fixed-width text keeps its width; auto-width refits in `update`.
            if n.textStyle?.sizing == .autoWidth, n.layoutSizing?.horizontal == .fill { n.layoutSizing?.horizontal = .hug }
        }
    }

    func detachTypeStyle() {
        updateSelection(key: "", name: "Detach Style") { $0.textStyleID = nil }
    }

    // MARK: Effects

    @discardableResult
    func createEffectStyleFromSelection(name: String) -> UUID? {
        guard let first = selectedNodes.first else { return nil }
        let style = EffectStyle(name: name.isEmpty ? StyleName.unique("Effect", among: styles.effects.map(\.name)) : name, from: first)
        let ids = Array(selection)
        perform("Create Effect Style", structure: false) { doc in
            doc.styles.effects.append(style)
            for id in ids { doc.nodes[id]?.effectStyleID = style.id }
            doc.syncStyles()
        }
        return style.id
    }

    func applyEffectStyle(_ id: UUID) {
        guard let s = styles.effect(id) else { return }
        updateSelection(key: "", name: "Apply Effect Style") { n in
            s.apply(to: &n)
            n.effectStyleID = id
        }
    }

    func detachEffectStyle() {
        updateSelection(key: "", name: "Detach Style") { $0.effectStyleID = nil }
    }
}
