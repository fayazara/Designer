import Foundation

/// The properties a Figma override sets, as Designer's.
nonisolated enum FigmaOverrides {
    private static let plain: [String: [OverrideKey]] = [
        "name": [.name], "visible": [.visible], "opacity": [.opacity], "blendMode": [.blendMode], "proportionsConstrained": [.lockAspect],
        "fillPaints": [.fills], "styleIdForFill": [.fills], "strokePaints": [.strokePaints], "styleIdForStrokeFill": [.strokePaints],
        "strokeWeight": [.strokeWeight], "borderTopWeight": [.strokeWeight], "borderRightWeight": [.strokeWeight],
        "borderBottomWeight": [.strokeWeight], "borderLeftWeight": [.strokeWeight], "borderStrokeWeightsIndependent": [.strokeWeight],
        "strokeAlign": [.strokeAlign], "strokeCap": [.strokeCap], "strokeJoin": [.strokeJoin], "dashPattern": [.strokeDash],
        "effects": [.effects], "styleIdForEffect": [.effects],
        "rectangleTopLeftCornerRadius": [.topLeftRadius], "rectangleTopRightCornerRadius": [.topRightRadius],
        "rectangleBottomRightCornerRadius": [.bottomRightRadius], "rectangleBottomLeftCornerRadius": [.bottomLeftRadius],
        "cornerSmoothing": [.cornerSmoothing], "frameMaskDisabled": [.clipsContent],
        "textData": [.characters], "fontName": [.fontName], "fontSize": [.fontSize], "lineHeight": [.lineHeight], "letterSpacing": [.letterSpacing],
        "styleIdForText": OverrideKey.typography, "paragraphSpacing": [.paragraphSpacing], "paragraphIndent": [.paragraphIndent],
        "textAlignHorizontal": [.textAlign], "textAlignVertical": [.textVerticalAlign], "textCase": [.textCase], "textDecoration": [.textDecoration],
        "textAutoResize": [.textResizing], "textTruncation": [.textTruncation], "maxLines": [.textTruncation],
        "size": [.size], "minSize": [.minWidth, .minHeight], "maxSize": [.maxWidth, .maxHeight],
        "stackMode": [.layoutMode], "stackWrap": [.layoutMode], "stackSpacing": [.gap], "stackCounterSpacing": [.wrapGap],
        "stackPadding": [.paddingTop, .paddingRight, .paddingBottom, .paddingLeft], "stackHorizontalPadding": [.paddingLeft],
        "stackVerticalPadding": [.paddingTop], "stackPaddingRight": [.paddingRight], "stackPaddingBottom": [.paddingBottom],
        "stackPrimaryAlignItems": [.primaryAlign], "stackJustify": [.primaryAlign], "stackCounterAlignItems": [.counterAlign], "stackCounterAlign": [.counterAlign],
        "stackReverseZIndex": [.canvasStacking], "strokesIncludedInLayout": [.layoutStrokes],
        "layoutGrids": [.layoutGrids], "styleIdForGrid": [.layoutGrids], "arcData": [.arc], "count": [.pointCount], "starInnerScale": [.starRatio], "overriddenSymbolID": [.component],
        "variableModeBySetMap": [.variableModes],
    ]

    /// `parentStack` is the direction of the auto layout the layer sits in.
    static func keys(for f: FigNode, parentStack: LayoutDirection?) -> Set<OverrideKey> {
        let fields = f.ownOverrides
        var out = Set(fields.flatMap { plain[$0] ?? [] })
        // The single radius goes along with the four corners, and only counts on its own.
        if fields.contains("cornerRadius"), out.isDisjoint(with: OverrideKey.corners) { out.formUnion(OverrideKey.corners) }
        // Figma says how a layer fills or hugs by axis of the layout; we say it by width and height.
        func sizing(_ field: String, _ direction: LayoutDirection?, primary: Bool) {
            guard fields.contains(field), let direction else { return }
            out.insert((direction == .horizontal) == primary ? .horizontalSizing : .verticalSizing)
        }
        sizing("stackChildPrimaryGrow", parentStack, primary: true)
        sizing("stackChildAlignSelf", parentStack, primary: false)
        let own: LayoutDirection? = switch f["stackMode"]?.string { case "HORIZONTAL": .horizontal; case "VERTICAL": .vertical; default: nil }
        sizing("stackPrimarySizing", own, primary: true)
        sizing("stackCounterSizing", own, primary: false)
        return out
    }
}
