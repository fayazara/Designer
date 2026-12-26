import AppKit

/// Font resolution, attributed strings and measurement for text nodes, with small caches so
/// the canvas never rebuilds fonts while panning.
nonisolated enum TextLayout {
    private struct FontKey: Hashable {
        let family: String, weight: Int, italic: Bool, size: CGFloat
        let openType: OpenTypeFeatures?
    }
    private struct MeasureKey: Hashable {
        let text: String, style: TextStyle, runs: [TextRun]?, width: CGFloat?
    }
    private static let fonts = BoundedCache<FontKey, NSFont>(limit: 1024)
    private static let sizes = BoundedCache<MeasureKey, CGSize>(limit: 8192)

    static let weights: [(Int, String)] = [
        (100, "Thin"), (200, "Extra Light"), (300, "Light"), (400, "Regular"), (500, "Medium"),
        (600, "Semibold"), (700, "Bold"), (800, "Heavy"), (900, "Black"),
    ]

    static func weightName(_ w: Int) -> String { weights.first { $0.0 == w }?.1 ?? "\(w)" }

    static func font(_ s: TextStyle, scale: CGFloat = 1) -> NSFont {
        let size = max(1, CGFloat(s.fontSize) * scale)
        let key = FontKey(family: s.fontFamily, weight: s.weight, italic: s.italic, size: size, openType: s.openType)
        if let f = fonts[key] { return f }
        // NSFontManager belongs to AppKit. Only a cold lookup needs the main thread.
        if Thread.isMainThread {
            let face: CTFont = MainActor.assumeIsolated { resolve(s, size: size, key: key) as CTFont }
            return face as NSFont
        }
        return DispatchQueue.main.sync { resolve(s, size: size, key: key) }
    }

    @MainActor private static func resolve(_ s: TextStyle, size: CGFloat, key: FontKey) -> NSFont {
        var font: NSFont
        if s.fontFamily == TextStyle.systemFamily {
            font = NSFont.systemFont(ofSize: size, weight: systemWeight(s.weight))
        } else {
            let traits: NSFontTraitMask = s.italic ? .italicFontMask : []
            font = NSFontManager.shared.font(withFamily: s.fontFamily, traits: traits, weight: managerWeight(s.weight), size: size)
                ?? NSFont.systemFont(ofSize: size, weight: systemWeight(s.weight))
        }
        if s.italic && s.fontFamily == TextStyle.systemFamily {
            font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
        }
        if let features = s.openType, !features.isEmpty { font = applying(features, to: font) }
        fonts[key] = font
        return font
    }

    private static func systemWeight(_ w: Int) -> NSFont.Weight {
        switch w {
        case ..<150: .ultraLight
        case ..<250: .thin
        case ..<350: .light
        case ..<450: .regular
        case ..<550: .medium
        case ..<650: .semibold
        case ..<750: .bold
        case ..<850: .heavy
        default: .black
        }
    }

    private static func managerWeight(_ w: Int) -> Int {
        switch w {
        case ..<150: 2
        case ..<250: 3
        case ..<350: 4
        case ..<450: 5
        case ..<550: 6
        case ..<650: 8
        case ..<750: 9
        case ..<850: 10
        default: 11
        }
    }

    static func attributes(_ s: TextStyle, color: NSColor, scale: CGFloat = 1) -> [NSAttributedString.Key: Any] {
        let f = font(s, scale: scale)
        let list = s.currentList
        let para = paragraphStyle(s, list: list, fontSize: f.pointSize, scale: scale)
        var attrs: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: color, .paragraphStyle: para]
        if list != .none { attrs[.designerList] = list.rawValue }
        if s.lineHeight > 0 {
            let natural = f.ascender - f.descender + f.leading
            let lh = CGFloat(s.lineHeight * s.fontSize) * scale
            para.minimumLineHeight = lh
            para.maximumLineHeight = lh
            // Centre glyphs in the line like Figma rather than pinning them to the bottom.
            attrs[.baselineOffset] = (lh - natural) / 2
        }
        if s.letterSpacing != 0 { attrs[.kern] = CGFloat(s.letterSpacing) * scale }
        if s.underline { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if s.strikethrough == true { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        return attrs
    }

    static func textColor(_ n: Node) -> NSColor {
        (n.fills.first { $0.isEnabled }?.color ?? .black).nsColor
    }

    static func attributed(_ n: Node, scale: CGFloat = 1) -> NSAttributedString {
        attributed(n.text ?? "", style: n.textStyle ?? TextStyle(), runs: n.textRuns, color: n.baseTextColor, scale: scale)
    }

    /// Character attributes of one run (no paragraph style or baseline shift).
    static func runAttributes(_ r: ResolvedRun, like base: TextStyle, scale: CGFloat = 1) -> [NSAttributedString.Key: Any] {
        var attrs = attributes(r.textStyle(like: base), color: r.color.nsColor, scale: scale)
        attrs[.paragraphStyle] = nil
        attrs[.baselineOffset] = nil
        attrs[.designerList] = nil
        return attrs
    }

    /// Text with per-run overrides applied. Without runs this is the single-style string the
    /// renderer has always drawn. Runs are normalised to the string's length first.
    static func attributed(_ source: String, style: TextStyle, runs: [TextRun]?, color: RGBA, scale: CGFloat = 1) -> NSAttributedString {
        let text = style.currentCase.apply(source)
        guard let runs, !runs.isEmpty else {
            return NSAttributedString(string: text, attributes: attributes(style, color: color.nsColor, scale: scale))
        }
        let length = text.utf16.count
        let out = NSMutableAttributedString(string: text)
        var start = 0
        // Each run's list kind, to give a paragraph the kind of its first character.
        var listRuns: [(range: NSRange, list: TextListKind)] = []
        // Largest size per paragraph: the line height and baseline are shared by every run on
        // a line, so mixed sizes align on one baseline.
        for run in TextRuns.normalized(runs, length: length) {
            let r = ResolvedRun(base: style, color: color, run: run.style)
            out.setAttributes(runAttributes(r, like: style, scale: scale), range: NSRange(location: start, length: run.length))
            listRuns.append((NSRange(location: start, length: run.length), r.list))
            start += run.length
        }
        let ns = out.string as NSString
        var location = 0
        while location < ns.length {
            let para = ns.paragraphRange(for: NSRange(location: location, length: 0))
            var biggest = 0.0
            var big: NSFont?
            out.enumerateAttribute(.font, in: para) { value, _, _ in
                if let f = value as? NSFont, Double(f.pointSize) >= biggest { biggest = Double(f.pointSize); big = f }
            }
            let list = listRuns.first { NSLocationInRange(para.location, $0.range) }?.list ?? .none
            let p = paragraphStyle(style, list: list, fontSize: CGFloat(biggest), scale: scale)
            if list != .none { out.addAttribute(.designerList, value: list.rawValue, range: para) }
            var offset: CGFloat?
            if style.lineHeight > 0, let big {
                let lh = CGFloat(style.lineHeight * biggest)
                p.minimumLineHeight = lh
                p.maximumLineHeight = lh
                offset = (lh - (big.ascender - big.descender + big.leading)) / 2
            }
            out.addAttribute(.paragraphStyle, value: p, range: para)
            if let offset { out.addAttribute(.baselineOffset, value: offset, range: para) }
            location = NSMaxRange(para)
        }
        return out
    }

    static func layoutWidth(_ n: Node) -> CGFloat {
        n.width + (n.textStyle?.sizing.wraps == true ? 0 : 2)
    }

    /// TextKit drops a negative baseline offset, so lines tighter than the font sit too high.
    /// Puts their baseline where the offset asks. Every layout manager that lays out a text
    /// layer needs this delegate, or its glyphs won't line up with the canvas.
    final class TightLines: NSObject, NSLayoutManagerDelegate, Sendable {
        static let shared = TightLines()

        func layoutManager(_ manager: NSLayoutManager, shouldSetLineFragmentRect rect: UnsafeMutablePointer<NSRect>,
                           lineFragmentUsedRect used: UnsafeMutablePointer<NSRect>, baselineOffset: UnsafeMutablePointer<CGFloat>,
                           in container: NSTextContainer, forGlyphRange glyphs: NSRange) -> Bool {
            let index = manager.characterIndexForGlyph(at: glyphs.location)
            guard let storage = manager.textStorage, index < storage.length,
                  let offset = storage.attribute(.baselineOffset, at: index, effectiveRange: nil) as? CGFloat, offset < 0 else { return false }
            baselineOffset.pointee -= offset
            return true
        }
    }

    // Keep TextKit's storage, manager and container alive together.
    final class LineLayout {
        let storage: NSTextStorage
        let manager = NSLayoutManager()
        let container: NSTextContainer
        /// How far the text is pushed down inside a fixed-size box (vertical alignment).
        private(set) var verticalOffset: CGFloat = 0

        /// - Parameters:
        ///   - height: the box height of a fixed-size layer; limits the container when truncating
        ///     and gives vertical alignment its free space.
        ///   - truncate/maxLines: end the last visible line with an ellipsis; `maxLines` 0 is unlimited.
        init(_ text: NSAttributedString, width: CGFloat, height: CGFloat? = nil, truncate: Bool = false, maxLines: Int = 0,
             align: TextVerticalAlign? = nil) {
            storage = NSTextStorage(attributedString: text)
            let limit = truncate ? height : nil
            container = NSTextContainer(size: CGSize(width: width, height: limit ?? .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            if truncate {
                container.lineBreakMode = .byTruncatingTail
                container.maximumNumberOfLines = max(0, maxLines)
            }
            manager.backgroundLayoutEnabled = false
            manager.delegate = TightLines.shared
            manager.addTextContainer(container)
            storage.addLayoutManager(manager)
            manager.ensureLayout(for: container)
            if let height, let align { verticalOffset = max(0, (height - self.height) * align.factor) }
        }

        var height: CGFloat { manager.usedRect(for: container).height }

        /// Right edge of the laid-out text (indents included); the natural width of auto-width text.
        var usedWidth: CGFloat { manager.usedRect(for: container).maxX }

        func draw() {
            let origin = CGPoint(x: 0, y: verticalOffset)
            manager.drawGlyphs(forGlyphRange: manager.glyphRange(for: container), at: origin)
            TextLayout.drawMarkers(TextLayout.markers(manager: manager, storage: storage), origin: origin)
        }

        /// List markers in layout coordinates (before the vertical offset).
        var markers: [ListMarker] { TextLayout.markers(manager: manager, storage: storage) }
    }

    /// The layout of a text layer exactly as it is drawn and exported.
    static func layout(_ n: Node) -> LineLayout {
        let s = n.textStyle ?? TextStyle()
        let boxed = s.sizing == .fixedSize
        return LineLayout(attributed(n), width: layoutWidth(n), height: boxed ? CGFloat(n.height) : nil,
                          truncate: s.truncates, maxLines: s.lineLimit, align: boxed ? (s.verticalAlign ?? .top) : nil)
    }

    /// Size of `text`; `width` constrains wrapping for fixed-width text.
    static func measure(_ text: String, style: TextStyle, runs: [TextRun]? = nil, width: CGFloat?) -> CGSize {
        let key = MeasureKey(text: text, style: style, runs: runs, width: width)
        if let known = sizes[key] { return known }
        var t = text.isEmpty ? " " : text
        if t.hasSuffix("\n") { t += " " }
        let hasLists = runs?.contains { $0.style.list != nil } ?? false
        let size: CGSize
        if style.usesTypeDetails || hasLists {
            // Natural width is measured left-aligned in an effectively unbounded container, so
            // alignment can't shift it.
            var measured = style
            if width == nil { measured.align = .left }
            let attr = attributed(t, style: measured, runs: runs, color: .black)
            let layout = LineLayout(attr, width: width ?? 1_000_000, truncate: style.truncates, maxLines: style.lineLimit)
            size = CGSize(width: width ?? ceil(layout.usedWidth + 1), height: ceil(layout.height))
        } else {
            let attr = attributed(t, style: style, runs: runs, color: .black)
            let r = attr.boundingRect(
                with: CGSize(width: width ?? .greatestFiniteMagnitude, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading]
            )
            let height = style.lineHeight > 0 || runs?.isEmpty == false ? LineLayout(attr, width: width ?? ceil(r.width + 3)).height : r.height
            size = CGSize(width: width ?? ceil(r.width + 1), height: ceil(height))
        }
        sizes[key] = size
        return size
    }

    /// Resizes a text node to fit its content.
    static func fit(_ n: inout Node) {
        guard n.kind == .text, let style = n.textStyle else { return }
        if n.importedGlyphs?.matches(n) == true { return }
        let center = n.center
        let oldW = n.width, oldH = n.height
        let size = measure(n.text ?? "", style: style, runs: n.textRuns, width: style.sizing.wraps ? CGFloat(n.width) : nil)
        // A fixed-size box keeps both dimensions; the other modes follow the text.
        if style.sizing != .fixedSize {
            n.width = size.width
            n.height = size.height
        }
        // Keep the visual anchor stable for rotated text; for unrotated text keep the top-left
        // (or the alignment edge for auto-width text).
        if n.rotation != 0 || n.axisTilt != nil {
            let delta = CGSize(width: (n.width - oldW) / 2, height: (n.height - oldH) / 2).applying(n.transform)
            n.setCenter(CGPoint(x: center.x + delta.width, y: center.y + delta.height))
        } else if style.sizing == .autoWidth {
            switch style.align {
            case .left: break
            case .center: n.x += (oldW - n.width) / 2
            case .right: n.x += oldW - n.width
            }
        }
    }

    @MainActor static var availableFamilies: [String] = {
        [TextStyle.systemFamily] + NSFontManager.shared.availableFontFamilies.filter { !$0.hasPrefix(".") }
    }()
}
