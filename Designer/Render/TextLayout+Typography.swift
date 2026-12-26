import AppKit
import CoreText

/// Paragraph options, list markers and OpenType features of the text pipeline.
extension NSAttributedString.Key {
    /// Marks the paragraphs that are list items; the value is a `TextListKind` raw value.
    nonisolated static let designerList = NSAttributedString.Key("designer.list")
}

/// A list marker positioned by the layout: drawn right-aligned to `rightEdge`, on `baseline`.
nonisolated struct ListMarker {
    var text: String
    var kind: TextListKind
    /// 1-based position among consecutive numbered paragraphs (0 for bullets).
    var number: Int
    var paragraph: NSRange
    var rightEdge: CGFloat
    var baseline: CGFloat
    var font: NSFont
    var color: NSColor
}

nonisolated extension TextLayout {
    // MARK: Paragraphs

    /// Width reserved for a list marker, as a multiple of the font size.
    static let listIndentEm: CGFloat = 1.5
    /// Space between a marker and its text, as a multiple of the font size.
    static let markerGapEm: CGFloat = 0.4

    static func paragraphStyle(_ s: TextStyle, list: TextListKind, fontSize: CGFloat, scale: CGFloat) -> NSMutableParagraphStyle {
        let para = NSMutableParagraphStyle()
        para.alignment = s.align == .left ? .left : s.align == .center ? .center : .right
        para.lineBreakMode = .byWordWrapping
        para.paragraphSpacing = CGFloat(s.spacingBetweenParagraphs) * scale
        let indent = CGFloat(s.firstLineIndent) * scale
        if list != .none {
            // The whole item hangs behind its marker; the paragraph indent nests the list.
            let head = indent + fontSize * listIndentEm
            para.headIndent = head
            para.firstLineHeadIndent = head
        } else {
            para.firstLineHeadIndent = indent
        }
        return para
    }

    // MARK: List markers

    /// Markers of every laid-out list paragraph. Numbered items count consecutive numbered
    /// paragraphs; any other paragraph restarts the count.
    static func markers(manager: NSLayoutManager, storage: NSTextStorage) -> [ListMarker] {
        let string = storage.string as NSString
        var out: [ListMarker] = []
        var counter = 0
        var location = 0
        while location < string.length {
            let para = string.paragraphRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(para)
            guard let raw = storage.attribute(.designerList, at: para.location, effectiveRange: nil) as? String,
                  let kind = TextListKind(rawValue: raw), kind != .none else { counter = 0; continue }
            counter = kind == .number ? counter + 1 : 0
            let glyph = manager.glyphIndexForCharacter(at: para.location)
            // Paragraphs cut off by a line limit have no layout and no marker.
            guard glyph < manager.numberOfGlyphs, manager.textContainer(forGlyphAt: glyph, effectiveRange: nil) != nil else { continue }
            let rect = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let font = storage.attribute(.font, at: para.location, effectiveRange: nil) as? NSFont ?? .systemFont(ofSize: 16)
            let color = storage.attribute(.foregroundColor, at: para.location, effectiveRange: nil) as? NSColor ?? .black
            let head = (storage.attribute(.paragraphStyle, at: para.location, effectiveRange: nil) as? NSParagraphStyle)?.headIndent ?? 0
            out.append(ListMarker(
                text: kind == .bullet ? "\u{2022}" : "\(counter).", kind: kind, number: kind == .number ? counter : 0, paragraph: para,
                rightEdge: head - font.pointSize * markerGapEm,
                baseline: rect.minY + manager.location(forGlyphAt: glyph).y, font: font, color: color))
        }
        return out
    }

    /// Draws markers into the current graphics context (flipped or not).
    static func drawMarkers(_ markers: [ListMarker], origin: CGPoint) {
        guard !markers.isEmpty, let gc = NSGraphicsContext.current else { return }
        let ctx = gc.cgContext
        ctx.saveGState()
        ctx.textMatrix = gc.isFlipped ? CGAffineTransform(scaleX: 1, y: -1) : .identity
        for m in markers {
            // Core Text defaults to black, which is transparent in the Metal glyph mask.
            let line = CTLineCreateWithAttributedString(NSAttributedString(
                string: m.text, attributes: [.font: m.font, .foregroundColor: m.color]))
            let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            ctx.textPosition = CGPoint(x: origin.x + m.rightEdge - width, y: origin.y + m.baseline)
            CTLineDraw(line, ctx)
        }
        ctx.restoreGState()
    }

    // MARK: Vertical alignment

    /// How far a fixed-size layer's text sits below the top of the box.
    @MainActor static func verticalOffset(_ n: Node) -> CGFloat {
        guard n.kind == .text, let s = n.textStyle, s.sizing == .fixedSize, let align = s.verticalAlign, align != .top else { return 0 }
        let size = measure(n.text ?? "", style: s, runs: n.textRuns, width: CGFloat(n.width))
        return max(0, CGFloat(n.height) - size.height) * align.factor
    }

    /// How much taller the text is than its fixed-size box, which doesn't clip it.
    static func overflow(_ n: Node) -> CGFloat {
        guard n.kind == .text, let s = n.textStyle, s.sizing == .fixedSize, !s.truncates else { return 0 }
        return max(0, measure(n.text ?? "", style: s, runs: n.textRuns, width: CGFloat(n.width)).height - CGFloat(n.height))
    }

    // MARK: OpenType

    /// The features a font can switch on, in the order the inspector lists them.
    enum Feature: CaseIterable, Hashable {
        case tabularNumbers, proportionalNumbers, liningFigures, oldstyleFigures, ligatures, slashedZero, fractions, smallCaps

        var title: String {
            switch self {
            case .tabularNumbers: "Tabular numbers"
            case .proportionalNumbers: "Proportional numbers"
            case .liningFigures: "Lining figures"
            case .oldstyleFigures: "Oldstyle figures"
            case .ligatures: "Ligatures"
            case .slashedZero: "Slashed zero"
            case .fractions: "Fractions"
            case .smallCaps: "Small caps"
            }
        }

        /// Core Text (AAT) feature type and the selector that switches the feature on.
        var aat: (type: Int, selector: Int) {
            switch self {
            case .tabularNumbers: (6, 0)      // kNumberSpacingType, kMonospacedNumbersSelector
            case .proportionalNumbers: (6, 1) // kProportionalNumbersSelector
            case .liningFigures: (21, 1)      // kNumberCaseType, kUpperCaseNumbersSelector
            case .oldstyleFigures: (21, 0)    // kLowerCaseNumbersSelector
            case .ligatures: (1, 2)           // kLigaturesType, kCommonLigaturesOnSelector
            case .slashedZero: (14, 4)        // kTypographicExtrasType, kSlashedZeroOnSelector
            case .fractions: (11, 2)          // kFractionsType, kDiagonalFractionsSelector
            case .smallCaps: (37, 1)          // kLowerCaseType, kLowerCaseSmallCapsSelector
            }
        }
    }

    @MainActor private static var selectorCache: [String: Set<Int>] = [:]

    /// (type << 16 | selector) pairs the font reports through Core Text.
    @MainActor private static func selectors(of font: NSFont) -> Set<Int> {
        if let hit = selectorCache[font.fontName] { return hit }
        var out = Set<Int>()
        let features = CTFontCopyFeatures(font as CTFont) as? [[String: Any]] ?? []
        for feature in features {
            guard let type = (feature[kCTFontFeatureTypeIdentifierKey as String] as? NSNumber)?.intValue else { continue }
            for selector in feature[kCTFontFeatureTypeSelectorsKey as String] as? [[String: Any]] ?? [] {
                if let id = (selector[kCTFontFeatureSelectorIdentifierKey as String] as? NSNumber)?.intValue { out.insert(type << 16 | id) }
            }
        }
        if selectorCache.count > 256 { selectorCache.removeAll() }
        selectorCache[font.fontName] = out
        return out
    }

    @MainActor private static func supports(_ feature: Feature, in font: NSFont) -> Bool {
        let available = selectors(of: font)
        if feature == .ligatures { return available.contains(1 << 16 | 2) || available.contains(1 << 16 | 3) }
        return available.contains(feature.aat.type << 16 | feature.aat.selector)
    }

    /// The OpenType features Core Text can apply to the font `style` resolves to. Anything
    /// else must not be offered.
    @MainActor static func supportedFeatures(for style: TextStyle) -> Set<Feature> {
        var plain = style
        plain.openType = nil
        let f = font(plain)
        return Set(Feature.allCases.filter { supports($0, in: f) })
    }

    /// Core Text feature settings for `features`, limited to what `font` supports.
    @MainActor static func featureSettings(_ features: OpenTypeFeatures, for font: NSFont) -> [[NSFontDescriptor.FeatureKey: Int]] {
        var wanted: [(Feature, Int)] = []
        switch features.numbers {
        case .tabular: wanted.append((.tabularNumbers, Feature.tabularNumbers.aat.selector))
        case .proportional: wanted.append((.proportionalNumbers, Feature.proportionalNumbers.aat.selector))
        case nil: break
        }
        switch features.figures {
        case .lining: wanted.append((.liningFigures, Feature.liningFigures.aat.selector))
        case .oldstyle: wanted.append((.oldstyleFigures, Feature.oldstyleFigures.aat.selector))
        case nil: break
        }
        if features.ligatures == false { wanted.append((.ligatures, 3)) }  // kCommonLigaturesOffSelector
        if features.slashedZero == true { wanted.append((.slashedZero, Feature.slashedZero.aat.selector)) }
        if features.fractions == true { wanted.append((.fractions, Feature.fractions.aat.selector)) }
        if features.smallCaps == true { wanted.append((.smallCaps, Feature.smallCaps.aat.selector)) }
        return wanted.filter { supports($0.0, in: font) }.map {
            [.typeIdentifier: $0.0.aat.type, .selectorIdentifier: $0.1]
        }
    }

    @MainActor static func applying(_ features: OpenTypeFeatures, to font: NSFont) -> NSFont {
        let settings = featureSettings(features, for: font)
        guard !settings.isEmpty else { return font }
        let descriptor = font.fontDescriptor.addingAttributes([.featureSettings: settings])
        return NSFont(descriptor: descriptor, size: font.pointSize) ?? font
    }
}
