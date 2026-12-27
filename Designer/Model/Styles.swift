import CoreGraphics
import Foundation

// MARK: - Shared styles

/// A named colour. Fills and strokes can link to one with `styleID`.
nonisolated struct ColorStyle: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var color: RGBA
    /// The shared library this is a cached copy of; nil for the document's own styles.
    var libraryID: UUID?
}

/// A named set of type properties, applied to a whole text layer: family, weight, size,
/// line height, letter spacing, paragraph spacing and case. Alignment, sizing, lists, italic and
/// underline stay on the layer.
nonisolated struct TypeStyle: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var fontFamily = TextStyle.systemFamily
    var fontSize: Double = 16
    var weight: Int = 400
    /// Line height as a multiple of the font size; 0 means automatic.
    var lineHeight: Double = 0
    var letterSpacing: Double = 0
    /// Optional so styles saved before these existed still decode.
    var paragraphSpacing: Double?
    var textCase: TextCase?
    /// The shared library this is a cached copy of; nil for the document's own styles.
    var libraryID: UUID?

    init(name: String, from style: TextStyle = TextStyle()) {
        self.name = name
        fontFamily = style.fontFamily; fontSize = style.fontSize; weight = style.weight
        lineHeight = style.lineHeight; letterSpacing = style.letterSpacing
        paragraphSpacing = style.paragraphSpacing; textCase = style.textCase
    }

    /// `style` with this style's properties written over it.
    func applied(to style: TextStyle?) -> TextStyle {
        var s = style ?? TextStyle()
        s.fontFamily = fontFamily; s.fontSize = fontSize; s.weight = weight
        s.lineHeight = lineHeight; s.letterSpacing = letterSpacing
        s.paragraphSpacing = paragraphSpacing; s.textCase = textCase
        return s
    }

    /// Does `style` already carry this style's properties?
    func matches(_ style: TextStyle?) -> Bool { applied(to: style) == (style ?? TextStyle()) }
}

/// A named list of shadows and blurs, applied to a whole layer.
nonisolated struct EffectStyle: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var shadows: [Shadow] = []
    var layerBlur: Blur?
    var backgroundBlur: Blur?
    /// Noise and texture. Optional so styles saved before they existed still decode.
    var surface: SurfaceEffects?
    /// The shared library this is a cached copy of; nil for the document's own styles.
    var libraryID: UUID?

    init(name: String, shadows: [Shadow] = [], layerBlur: Blur? = nil, backgroundBlur: Blur? = nil, surface: SurfaceEffects? = nil) {
        self.name = name
        self.shadows = shadows; self.layerBlur = layerBlur; self.backgroundBlur = backgroundBlur; self.surface = surface
    }

    init(name: String, from node: Node) {
        self.init(name: name, shadows: node.shadows, layerBlur: node.layerBlur, backgroundBlur: node.backgroundBlur, surface: node.surfaceEffects)
    }

    /// Writes the effects onto `node`. A background blur needs a shape to frost, so layers
    /// without one skip it, exactly as the inspector's own menu does.
    func apply(to node: inout Node) {
        node.shadows = shadows
        node.layerBlur = layerBlur
        node.backgroundBlur = node.supportsBackgroundBlur ? backgroundBlur : nil
        node.surfaceEffects = surface
    }

    func matches(_ node: Node) -> Bool {
        var probe = node
        apply(to: &probe)
        return probe.shadows == node.shadows && probe.layerBlur == node.layerBlur && probe.backgroundBlur == node.backgroundBlur
            && probe.surfaceEffects == node.surfaceEffects
    }
}

/// The document's shared styles. Optional in the file: a document without any omits the key,
/// and older documents (which lack it) decode to an empty library.
nonisolated struct StyleLibrary: Codable, Equatable, Sendable {
    var colors: [ColorStyle] = []
    var texts: [TypeStyle] = []
    var effects: [EffectStyle] = []

    init() {}

    private enum CodingKeys: String, CodingKey { case colors, texts, effects }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        colors = try c.decodeIfPresent([ColorStyle].self, forKey: .colors) ?? []
        texts = try c.decodeIfPresent([TypeStyle].self, forKey: .texts) ?? []
        effects = try c.decodeIfPresent([EffectStyle].self, forKey: .effects) ?? []
    }

    var isEmpty: Bool { colors.isEmpty && texts.isEmpty && effects.isEmpty }

    func color(_ id: UUID?) -> ColorStyle? { id.flatMap { id in colors.first { $0.id == id } } }
    func text(_ id: UUID?) -> TypeStyle? { id.flatMap { id in texts.first { $0.id == id } } }
    func effect(_ id: UUID?) -> EffectStyle? { id.flatMap { id in effects.first { $0.id == id } } }
}

// MARK: - Naming

/// "Group/Name" naming: everything before the last slash is the group.
nonisolated enum StyleName {
    static func split(_ name: String) -> (group: String?, leaf: String) {
        guard let slash = name.lastIndex(of: "/") else { return (nil, name) }
        let group = name[..<slash].trimmingCharacters(in: .whitespaces)
        let leaf = name[name.index(after: slash)...].trimmingCharacters(in: .whitespaces)
        return (group.isEmpty ? nil : group, leaf.isEmpty ? name : leaf)
    }

    /// First free "Base N" among `taken`.
    static func unique(_ base: String, among taken: [String]) -> String {
        var i = 1
        while taken.contains("\(base) \(i)") { i += 1 }
        return "\(base) \(i)"
    }
}

// MARK: - Use

extension Node {
    /// Every style id this layer links to.
    nonisolated var linkedStyleIDs: [UUID] {
        fills.compactMap(\.styleID) + strokes.compactMap(\.styleID) + [textStyleID, effectStyleID].compactMap { $0 }
    }
}

extension DesignDocument {
    /// The layers linked to the style `id`, whichever kind of style it is.
    nonisolated func users(ofStyle id: UUID) -> [UUID] {
        nodes.values.filter { $0.linkedStyleIDs.contains(id) }.map(\.id)
    }

    /// A library of just the styles `nodes` link to, for copying between documents.
    nonisolated func stylesUsed(by nodes: [Node]) -> StyleLibrary {
        let used = Set(nodes.flatMap(\.linkedStyleIDs))
        var lib = StyleLibrary()
        lib.colors = styles.colors.filter { used.contains($0.id) }
        lib.texts = styles.texts.filter { used.contains($0.id) }
        lib.effects = styles.effects.filter { used.contains($0.id) }
        return lib
    }

    /// Adds the styles of `library` this document doesn't have yet, matched by id; a style the
    /// document already has keeps its own value.
    nonisolated mutating func merge(styles library: StyleLibrary) {
        // A copy of a shared-library style stays one only where that library is known.
        func known(_ id: UUID?) -> UUID? { id.flatMap { l in libraryUse.libraries.contains { $0.id == l } ? l : nil } }
        for var s in library.colors where !styles.colors.contains(where: { $0.id == s.id }) { s.libraryID = known(s.libraryID); styles.colors.append(s) }
        for var s in library.texts where !styles.texts.contains(where: { $0.id == s.id }) { s.libraryID = known(s.libraryID); styles.texts.append(s) }
        for var s in library.effects where !styles.effects.contains(where: { $0.id == s.id }) { s.libraryID = known(s.libraryID); styles.effects.append(s) }
    }

    /// `node` with the look of the styles it links to, and without links to styles that are gone.
    nonisolated func followingStyles(_ node: Node) -> Node {
        var n = node
        for i in n.fills.indices {
            guard let sid = n.fills[i].styleID else { continue }
            if let s = styles.color(sid), n.fills[i].kind == .solid { n.fills[i].color = s.color } else { n.fills[i].styleID = nil }
        }
        for i in n.strokes.indices {
            guard let sid = n.strokes[i].styleID else { continue }
            if let s = styles.color(sid) { n.strokes[i].color = s.color } else { n.strokes[i].styleID = nil }
        }
        if let sid = n.textStyleID {
            if let s = styles.text(sid), n.kind == .text { n.textStyle = s.applied(to: n.textStyle); n.clearRunsCoveredByTextStyle() } else { n.textStyleID = nil }
        }
        if let sid = n.effectStyleID {
            if let s = styles.effect(sid) { s.apply(to: &n) } else { n.effectStyleID = nil }
        }
        return n
    }

    /// Rewrites every layer's linked values from the library, and unlinks layers whose style no
    /// longer exists (they keep the last value). Returns the layers that changed.
    @discardableResult
    nonisolated mutating func syncStyles() -> [UUID] {
        var changed: [UUID] = []
        for id in Array(nodes.keys) {
            guard let before = nodes[id], !before.linkedStyleIDs.isEmpty else { continue }
            var n = followingStyles(before)
            guard n != before else { continue }
            if n.kind == .text { TextLayout.fit(&n) }
            nodes[id] = n
            changed.append(id)
        }
        for id in changed { refreshAncestorGroups(of: id) }
        return changed
    }
}
