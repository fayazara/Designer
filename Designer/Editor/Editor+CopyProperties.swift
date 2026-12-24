import AppKit

extension NSPasteboard.PasteboardType {
    static let designerProperties = NSPasteboard.PasteboardType("com.fayazahmed.designer.properties")
}

/// A layer's look, copied with ⌥⌘C and applied with ⌥⌘V. It carries what the look refers to
/// (image fills, shared styles) so it works across documents.
nonisolated struct PropertiesPayload: Codable {
    var kind: NodeKind
    var fills: [Paint]
    var strokes: [Stroke]
    var shadows: [Shadow]
    var layerBlur: Blur?
    var backgroundBlur: Blur?
    var surfaceEffects: SurfaceEffects?
    var opacity: Double
    var blendMode: BlendMode
    var cornerRadius: Double?
    var cornerRadii: CornerRadii?
    var cornerSmoothing: Double?
    var strokeSides: StrokeSides?
    var textStyle: TextStyle?
    var textStyleID: UUID?
    var effectStyleID: UUID?
    var assets: [String: Data] = [:]
    var styles: StyleLibrary?
}

extension Editor {
    /// The look of the first selected layer (lowest in z order).
    func propertiesPayload() -> PropertiesPayload? {
        guard let n = selectedNodes.first else { return nil }
        var assets: [String: Data] = [:]
        for ref in n.assetRefs { if let data = document.assets[ref] { assets[ref.uuidString] = data } }
        let used = document.stylesUsed(by: [n])
        return PropertiesPayload(
            kind: n.kind, fills: n.fills, strokes: n.strokes, shadows: n.shadows,
            layerBlur: n.layerBlur, backgroundBlur: n.backgroundBlur, surfaceEffects: n.surfaceEffects, opacity: n.opacity, blendMode: n.blendMode,
            cornerRadius: n.kind.supportsCornerRadius ? n.cornerRadius : nil,
            cornerRadii: n.kind.supportsIndependentCorners ? n.cornerRadii : nil,
            cornerSmoothing: n.kind.supportsIndependentCorners ? n.cornerSmoothing : nil,
            strokeSides: n.kind.supportsIndependentCorners ? n.strokeSides : nil,
            textStyle: n.kind == .text ? (n.textStyle ?? TextStyle()) : nil,
            textStyleID: n.kind == .text ? n.textStyleID : nil,
            effectStyleID: n.effectStyleID,
            assets: assets, styles: used.isEmpty ? nil : used)
    }

    func copyProperties() {
        guard let payload = propertiesPayload(), let data = try? JSONEncoder().encode(payload) else { return }
        let board = NSPasteboard.general
        board.clearContents()
        board.setData(data, forType: .designerProperties)
    }

    func pasteProperties() {
        guard let data = NSPasteboard.general.data(forType: .designerProperties),
              let payload = try? JSONDecoder().decode(PropertiesPayload.self, from: data) else { return }
        applyProperties(payload)
    }

    /// Applies a copied look to every selected layer as one undo step.
    func applyProperties(_ payload: PropertiesPayload) {
        let ids = document.sortedByZ(Array(selection))
        guard !ids.isEmpty else { return }
        let (assetMap, newAssets) = importAssets(payload.assets)
        perform("Paste Properties") { doc in
            for (k, v) in newAssets { doc.assets[k] = v }
            if let styles = payload.styles { doc.merge(styles: styles) }
            for id in ids {
                guard var n = doc.nodes[id] else { continue }
                n.fills = payload.fills.map { var p = $0; p.id = UUID(); if let r = p.imageRef { p.imageRef = assetMap[r] ?? r }; return p }
                n.strokes = payload.strokes.map { var s = $0; s.id = UUID(); return s }
                n.shadows = payload.shadows.map { var s = $0; s.id = UUID(); return s }
                n.layerBlur = payload.layerBlur
                n.backgroundBlur = payload.backgroundBlur
                n.surfaceEffects = payload.surfaceEffects
                n.effectStyleID = payload.effectStyleID
                n.opacity = payload.opacity
                n.blendMode = payload.blendMode
                if let r = payload.cornerRadius, n.kind.supportsCornerRadius {
                    n.setCornerRadius(r)
                    if n.kind.supportsIndependentCorners { n.cornerRadii = payload.cornerRadii; n.cornerSmoothing = payload.cornerSmoothing }
                }
                if n.kind.supportsIndependentCorners { n.strokeSides = payload.strokeSides }
                if n.kind == .text, let ts = payload.textStyle {
                    n.textStyle = ts
                    n.textStyleID = payload.textStyleID
                    n.textRuns = nil
                    TextLayout.fit(&n)
                }
                doc.nodes[id] = n
                doc.refreshAncestorGroups(of: id)
            }
            doc.syncStyles()
        }
    }
}
