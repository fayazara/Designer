import AppKit

/// Font resolution, attributed strings and measurement for text nodes, with small caches so
/// the canvas never rebuilds fonts while panning.
enum TextLayout {
    private static var fontCache: [String: NSFont] = [:]
    private static var measureCache: [String: CGSize] = [:]

    static let weights: [(Int, String)] = [
        (100, "Thin"), (200, "Extra Light"), (300, "Light"), (400, "Regular"), (500, "Medium"),
        (600, "Semibold"), (700, "Bold"), (800, "Heavy"), (900, "Black"),
    ]

    static func weightName(_ w: Int) -> String { weights.first { $0.0 == w }?.1 ?? "\(w)" }

    static func font(_ s: TextStyle, scale: CGFloat = 1) -> NSFont {
        let size = max(1, CGFloat(s.fontSize) * scale)
        let key = "\(s.fontFamily)|\(s.weight)|\(s.italic)|\(size)"
        if let f = fontCache[key] { return f }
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
        if fontCache.count > 512 { fontCache.removeAll() }
        fontCache[key] = font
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
        let para = NSMutableParagraphStyle()
        para.alignment = s.align == .left ? .left : s.align == .center ? .center : .right
        para.lineBreakMode = .byWordWrapping
        var attrs: [NSAttributedString.Key: Any] = [.font: f, .foregroundColor: color, .paragraphStyle: para]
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
        return attrs
    }

    /// Text with per-run overrides applied. Without runs this is the single-style string the
    /// renderer has always drawn. Runs are normalised to the string's length first.
    static func attributed(_ text: String, style: TextStyle, runs: [TextRun]?, color: RGBA, scale: CGFloat = 1) -> NSAttributedString {
        guard let runs, !runs.isEmpty else {
            return NSAttributedString(string: text, attributes: attributes(style, color: color.nsColor, scale: scale))
        }
        let length = text.utf16.count
        let out = NSMutableAttributedString(string: text)
        var start = 0
        // Largest size per paragraph: the line height and baseline are shared by every run on
        // a line, so mixed sizes align on one baseline.
        for run in TextRuns.normalized(runs, length: length) {
            let r = ResolvedRun(base: style, color: color, run: run.style)
            out.setAttributes(runAttributes(r, like: style, scale: scale), range: NSRange(location: start, length: run.length))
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
            let p = NSMutableParagraphStyle()
            p.alignment = style.align == .left ? .left : style.align == .center ? .center : .right
            p.lineBreakMode = .byWordWrapping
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
        n.width + (n.textStyle?.sizing == .fixedWidth ? 0 : 2)
    }

    // Keep TextKit's storage, manager and container alive together.
    final class LineLayout {
        let storage: NSTextStorage
        let manager = NSLayoutManager()
        let container: NSTextContainer

        init(_ text: NSAttributedString, width: CGFloat) {
            storage = NSTextStorage(attributedString: text)
            container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            manager.addTextContainer(container)
            storage.addLayoutManager(manager)
            manager.ensureLayout(for: container)
        }

        var height: CGFloat { manager.usedRect(for: container).height }

        func draw() {
            manager.drawGlyphs(forGlyphRange: manager.glyphRange(for: container), at: .zero)
        }
    }

    /// Size of `text`; `width` constrains wrapping for fixed-width text.
    static func measure(_ text: String, style: TextStyle, runs: [TextRun]? = nil, width: CGFloat?) -> CGSize {
        let key = "\(text.hashValue)|\(text.count)|\(style.fontFamily)|\(style.fontSize)|\(style.weight)|\(style.italic)|\(style.lineHeight)|\(style.letterSpacing)|\(width ?? -1)|\(runs.map { "\($0.hashValue)" } ?? "")"
        if let s = measureCache[key] { return s }
        var t = text.isEmpty ? " " : text
        if t.hasSuffix("\n") { t += " " }
        let attr = attributed(t, style: style, runs: runs, color: .black)
        let r = attr.boundingRect(
            with: CGSize(width: width ?? .greatestFiniteMagnitude, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        let height = style.lineHeight > 0 || (runs?.isEmpty == false) ? LineLayout(attr, width: width ?? ceil(r.width + 3)).height : r.height
        let size = CGSize(width: width ?? ceil(r.width + 1), height: ceil(height))
        if measureCache.count > 4096 { measureCache.removeAll() }
        measureCache[key] = size
        return size
    }

    /// Resizes a text node to fit its content.
    static func fit(_ n: inout Node) {
        guard n.kind == .text, let style = n.textStyle else { return }
        let center = n.center
        let oldW = n.width, oldH = n.height
        let size = measure(n.text ?? "", style: style, runs: n.textRuns, width: style.sizing == .fixedWidth ? CGFloat(n.width) : nil)
        n.width = size.width
        n.height = size.height
        // Keep the visual anchor stable for rotated text; for unrotated text keep the top-left
        // (or the alignment edge for auto-width text).
        if n.rotation != 0 {
            let local = CGPoint(x: (n.width - oldW) / 2, y: (n.height - oldH) / 2)
            n.setCenter(center + local.rotated(by: radians(n.rotation)))
        } else if style.sizing == .autoWidth {
            switch style.align {
            case .left: break
            case .center: n.x += (oldW - n.width) / 2
            case .right: n.x += oldW - n.width
            }
        }
    }

    static var availableFamilies: [String] = {
        [TextStyle.systemFamily] + NSFontManager.shared.availableFontFamilies.filter { !$0.hasPrefix(".") }
    }()
}
