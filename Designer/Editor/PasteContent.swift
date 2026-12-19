import AppKit
import UniformTypeIdentifiers

extension NSPasteboard.PasteboardType {
    /// Another spelling of SVG markup on a pasteboard.
    static let svgXML = NSPasteboard.PasteboardType("image/svg+xml")
    static let jpeg = NSPasteboard.PasteboardType("public.jpeg")
    static let gif = NSPasteboard.PasteboardType("com.compuserve.gif")
    static let heic = NSPasteboard.PasteboardType("public.heic")
}

/// What a pasteboard (or a drag) holds, in the order Designer prefers it: its own layers, files,
/// SVG markup, a Figma copy's fallback picture, a PDF, a picture, styled text, plain text.
struct PasteDetection {
    enum Content {
        case nodes(ClipboardPayload)
        case files([URL])
        case svg(String)
        case pdf(Data)
        case image(Data)
        case richText(NSAttributedString)
        case text(String)
        /// Nothing Designer can use.
        case none
    }

    enum Kind: String { case nodes, files, svg, pdf, image, richText, text, none }

    var content: Content
    /// The pasteboard carries a Figma copy (its HTML holds a proprietary binary Designer can't read).
    var isFigma: Bool

    var kind: Kind {
        switch content {
        case .nodes: .nodes
        case .files: .files
        case .svg: .svg
        case .pdf: .pdf
        case .image: .image
        case .richText: .richText
        case .text: .text
        case .none: .none
        }
    }

    /// A Figma copy that gave editable vectors (SVG) needs no hint; any other does.
    var suggestsCopyAsSVG: Bool { isFigma && kind != .svg && kind != .nodes }

    // MARK: Detection

    static func detect(_ board: NSPasteboard) -> PasteDetection {
        let html = board.string(forType: .html)
        let figma = html.map(isFigmaHTML) ?? false

        if let data = board.data(forType: .designerNodes), let payload = try? JSONDecoder().decode(ClipboardPayload.self, from: data) {
            return PasteDetection(content: .nodes(payload), isFigma: false)
        }
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            let usable = urls.filter(ImportKit.isSupported)
            if !usable.isEmpty { return PasteDetection(content: .files(usable), isFigma: false) }
        }
        if let svg = svgMarkup(board) { return PasteDetection(content: .svg(svg), isFigma: figma) }
        // A Figma copy's own picture, when it brought one; the HTML itself is a binary Designer can't read.
        if figma {
            if let image = pictureData(board) { return PasteDetection(content: .image(image), isFigma: true) }
            return PasteDetection(content: .none, isFigma: true)
        }
        if let pdf = board.data(forType: .pdf), ImportKit.isPDF(pdf) { return PasteDetection(content: .pdf(pdf), isFigma: false) }
        if let image = pictureData(board) { return PasteDetection(content: .image(image), isFigma: false) }
        if let rich = richText(board, html: html) { return PasteDetection(content: .richText(rich), isFigma: false) }
        if let string = board.string(forType: .string), !string.isEmpty { return PasteDetection(content: .text(string), isFigma: false) }
        return PasteDetection(content: .none, isFigma: false)
    }

    /// Figma's clipboard HTML hides its data in comments: `(figmeta)` and `(figma)` followed by base64.
    static func isFigmaHTML(_ html: String) -> Bool {
        html.contains("(figmeta)") || html.contains("(figma)")
    }

    /// SVG markup from a dedicated type, or plain text that is a whole SVG document.
    static func svgMarkup(_ board: NSPasteboard) -> String? {
        for type in [NSPasteboard.PasteboardType.svg, .svgXML] {
            if let data = board.data(forType: type), let s = String(data: data, encoding: .utf8), SVGImporter.looksLikeSVG(s) { return s }
        }
        if let s = board.string(forType: .string), isSVGDocument(s) { return s }
        return nil
    }

    /// Text that *is* an SVG: it starts with `<svg`, or with an XML prolog / doctype / comment before it.
    /// Code that merely mentions an `<svg>` tag doesn't count.
    static func isSVGDocument(_ s: String) -> Bool {
        let head = s.prefix(2048).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard head.hasPrefix("<svg") || head.hasPrefix("<?xml") || head.hasPrefix("<!doctype svg") || head.hasPrefix("<!--"),
              SVGImporter.looksLikeSVG(String(s.prefix(65536))) else { return false }
        return s.range(of: "</svg", options: .caseInsensitive) != nil || s.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("/>")
    }

    static func pictureData(_ board: NSPasteboard) -> Data? {
        for type in [NSPasteboard.PasteboardType.png, .jpeg, .gif, .heic, .tiff] {
            if let data = board.data(forType: type), !data.isEmpty { return data }
        }
        return nil
    }

    /// Styled text from RTF or HTML, nil when the string is plain.
    static func richText(_ board: NSPasteboard, html: String?) -> NSAttributedString? {
        let attributed: NSAttributedString?
        if let rtf = board.data(forType: .rtf) {
            attributed = try? NSAttributedString(data: rtf, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil)
        } else if let html, html.utf8.count < 2_000_000, let data = html.data(using: .utf8) {
            attributed = try? NSAttributedString(data: data, options: [
                .documentType: NSAttributedString.DocumentType.html, .characterEncoding: String.Encoding.utf8.rawValue,
            ], documentAttributes: nil)
        } else {
            attributed = nil
        }
        guard let attributed, !attributed.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return attributed
    }
}

// MARK: - Styled text

extension Editor {
    /// A text layer from RTF/HTML: the string, with the first character's font and colour as the
    /// layer's style and runs wherever the text differs from it.
    func makeTextNode(from text: NSAttributedString) -> Node? {
        var length = text.length
        let string = text.string as NSString
        while length > 0, let scalar = Unicode.Scalar(string.character(at: length - 1)), CharacterSet.newlines.contains(scalar) { length -= 1 }
        guard length > 0 else { return nil }
        let range = NSRange(location: 0, length: length)

        struct Look: Equatable {
            var family: String
            var size: Double
            var weight: Int
            var italic: Bool
            var color: RGBA
            var underline: Bool
            var strike: Bool
        }
        func look(_ attrs: [NSAttributedString.Key: Any]) -> Look {
            let font = attrs[.font] as? NSFont ?? NSFont.systemFont(ofSize: 16)
            let family = font.familyName ?? TextStyle.systemFamily
            let traits = font.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any]
            let w = (traits?[.weight] as? CGFloat) ?? 0
            let weight = w < -0.7 ? 100 : w < -0.5 ? 200 : w < -0.2 ? 300 : w < 0.12 ? 400 : w < 0.27 ? 500 : w < 0.35 ? 600 : w < 0.5 ? 700 : w < 0.6 ? 800 : 900
            return Look(family: family.hasPrefix(".") || family == "System Font" ? TextStyle.systemFamily : family,
                        size: max(1, Double(font.pointSize)), weight: weight,
                        italic: font.fontDescriptor.symbolicTraits.contains(.italic),
                        color: (attrs[.foregroundColor] as? NSColor).map(RGBA.init(nsColor:)) ?? .black,
                        underline: ((attrs[.underlineStyle] as? Int) ?? 0) != 0, strike: ((attrs[.strikethroughStyle] as? Int) ?? 0) != 0)
        }

        let base = look(text.attributes(at: 0, effectiveRange: nil))
        var style = TextStyle()
        style.fontFamily = base.family
        style.fontSize = base.size
        style.weight = base.weight
        style.italic = base.italic
        style.underline = base.underline
        style.strikethrough = base.strike ? true : nil
        if let p = text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle {
            style.align = p.alignment == .center ? .center : p.alignment == .right ? .right : .left
        }
        var runs: [TextRun] = []
        text.enumerateAttributes(in: range, options: []) { attrs, r, _ in
            let l = look(attrs)
            var run = TextRunStyle()
            if l.family != base.family { run.fontFamily = l.family }
            if l.size != base.size { run.fontSize = l.size }
            if l.weight != base.weight { run.weight = l.weight }
            if l.italic != base.italic { run.italic = l.italic }
            if l.color != base.color { run.color = l.color }
            if l.underline != base.underline { run.underline = l.underline }
            if l.strike != base.strike { run.strikethrough = l.strike }
            runs.append(TextRun(length: r.length, style: run))
        }
        var n = makeNode(.text, rect: .zero)
        n.text = text.string.prefix(length).description
        n.name = String((n.text ?? "").split(separator: "\n").first ?? "Text").prefix(40).description
        n.textStyle = style
        n.fills = [Paint(base.color)]
        n.textRuns = TextRuns.stored(runs, length: length)
        TextLayout.fit(&n)
        return n
    }

    /// A plain-text layer in the default style.
    func makePlainTextNode(_ string: String) -> Node {
        var n = makeNode(.text, rect: .zero)
        n.text = string
        n.name = String(string.split(separator: "\n").first ?? "Text").prefix(40).description
        TextLayout.fit(&n)
        return n
    }
}
