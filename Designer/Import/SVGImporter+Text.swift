import CoreGraphics
import Foundation

/// `<text>` and `<tspan>`: one text layer per `<text>`, a line per absolutely positioned
/// `<tspan>`, and a run wherever a `<tspan>` styles its text differently.
nonisolated extension SVGBuilder {
    private struct Piece {
        var text: String
        var style: SVGStyle
    }

    private struct Line {
        var baseline: CGFloat
        var pieces: [Piece] = []
        var hasText: Bool { pieces.contains { !$0.text.isEmpty } }
    }

    func visitText(_ e: Element, _ ctx: Ctx, props: [String: String], m: CGAffineTransform, opacity: Double, fx: Effects) -> [UUID] {
        if ctx.style.hidden { return [] }
        let a = e.attributes
        let vp = ctx.viewport, fs = ctx.style.fontSize
        func first(_ s: String?, _ ref: CGFloat) -> CGFloat? { s.flatMap { SVGValues.lengthList($0, reference: ref, fontSize: fs).first } }

        var anchorX = first(a["x"], vp.width) ?? 0
        let y0 = first(a["y"], vp.height) ?? 0
        anchorX += first(a["dx"], vp.width) ?? 0
        var lines = [Line(baseline: y0 + (first(a["dy"], vp.height) ?? 0))]
        var spaceBefore = true
        var anchorLocked = false

        func add(_ raw: String, _ style: SVGStyle, preserve: Bool) {
            var t = ""
            if preserve {
                t = String(raw.map { $0.isNewline || $0 == "\t" ? " " : $0 })
            } else {
                for ch in raw {
                    if ch.isWhitespace { if !spaceBefore { t.append(" "); spaceBefore = true } }
                    else { t.append(ch); spaceBefore = false }
                }
            }
            if !t.isEmpty { lines[lines.count - 1].pieces.append(Piece(text: t, style: style)) }
        }

        func walk(_ el: Element, _ style: SVGStyle, preserve: Bool) {
            for c in el.content {
                switch c {
                case .text(let s):
                    add(s, style, preserve: preserve)
                case .element(let child):
                    guard child.name == "tspan" || child.name == "a" || child.name == "textPath" else { continue }
                    let cp = properties(child)
                    if cp["display"]?.trimmingCharacters(in: .whitespaces) == "none" { continue }
                    var cs = style
                    applyStyle(cp, to: &cs, ctx: ctx)
                    if child.name == "textPath" { note("Text on a path imports as straight text") }
                    let cx = first(child.attributes["x"], vp.width), cy = first(child.attributes["y"], vp.height)
                    let cdy = first(child.attributes["dy"], vp.height)
                    let started = lines[lines.count - 1].hasText
                    if !started {
                        // Positions the (still empty) line.
                        if let cy { lines[lines.count - 1].baseline = cy }
                        if let cdy { lines[lines.count - 1].baseline += cdy }
                        if let cx, !anchorLocked { anchorX = cx + (first(child.attributes["dx"], vp.width) ?? 0) }
                    } else if (cy != nil && abs(cy! - lines[lines.count - 1].baseline) > 0.01) || (cx != nil && (cdy ?? 0) != 0) {
                        // A new baseline starts a new line.
                        let base = lines[lines.count - 1].baseline
                        lines.append(Line(baseline: (cy ?? base) + (cdy ?? 0)))
                        spaceBefore = true
                    }
                    if lines[lines.count - 1].hasText || cy != nil { anchorLocked = true }
                    let childPreserve = child.attributes["xml:space"].map { $0 == "preserve" } ?? preserve
                    walk(child, cs, preserve: childPreserve)
                }
            }
        }
        walk(e, ctx.style, preserve: a["xml:space"] == "preserve")

        // Trim each line's trailing space and drop lines with nothing left.
        for i in lines.indices {
            while let last = lines[i].pieces.last, last.text.allSatisfy({ $0 == " " }) { lines[i].pieces.removeLast() }
            if var last = lines[i].pieces.last, last.text.hasSuffix(" "), !(a["xml:space"] == "preserve") {
                last.text.removeLast()
                lines[i].pieces[lines[i].pieces.count - 1] = last
            }
        }
        lines = lines.filter { $0.hasText }
        guard let firstLine = lines.first else { return [] }

        // The layer.
        let k = sqrt(abs(m.a * m.d - m.b * m.c))
        let base = ctx.style
        var style = TextStyle()
        style.fontFamily = Self.family(base.fontFamily)
        style.fontSize = Double(base.fontSize * k)
        style.weight = base.fontWeight
        style.italic = base.italic
        style.letterSpacing = Double(base.letterSpacing * k)
        style.align = base.anchor == "middle" ? .center : base.anchor == "end" ? .right : .left
        style.underline = base.underline
        style.strikethrough = base.strikethrough ? true : nil
        style.sizing = .autoWidth
        if lines.count > 1, base.fontSize > 0 {
            let spacing = (lines[lines.count - 1].baseline - firstLine.baseline) / CGFloat(lines.count - 1)
            if spacing > 0 { style.lineHeight = (Double(spacing / base.fontSize) * 1000).rounded() / 1000 }
        }

        let string = lines.map { $0.pieces.map(\.text).joined() }.joined(separator: "\n")
        func color(_ s: SVGStyle) -> RGBA? {
            makePaint(s.fill, opacity: s.fillOpacity, style: s, node: nil, bbox: .zero, ctm: m, viewport: vp, isText: true)?.color
        }
        let baseColor = color(base)
        var runs: [TextRun] = []
        for (i, line) in lines.enumerated() {
            for piece in line.pieces {
                var r = TextRunStyle()
                let s = piece.style
                let family = Self.family(s.fontFamily)
                if family != style.fontFamily { r.fontFamily = family }
                if s.fontSize != base.fontSize { r.fontSize = Double(s.fontSize * k) }
                if s.fontWeight != base.fontWeight { r.weight = s.fontWeight }
                if s.italic != base.italic { r.italic = s.italic }
                if s.letterSpacing != base.letterSpacing { r.letterSpacing = Double(s.letterSpacing * k) }
                if s.underline != base.underline { r.underline = s.underline }
                if s.strikethrough != base.strikethrough { r.strikethrough = s.strikethrough }
                if let c = color(s), c != baseColor { r.color = c }
                runs.append(TextRun(length: piece.text.utf16.count, style: r))
            }
            if i < lines.count - 1, !runs.isEmpty { runs[runs.count - 1].length += 1 }   // the line break
        }

        var n = Node(kind: .text, name: layerName(e, fallback: String(string.split(separator: "\n").first ?? "Text").prefix(40).description),
                     rect: CGRect(x: 0, y: 0, width: 10, height: Double(style.fontSize)))
        if e.attributes["id"] == nil, e.attributes["data-name"] == nil, let name = ctx.name { n.name = name }
        n.text = string
        n.textStyle = style
        n.textRuns = TextRuns.stored(runs, length: string.utf16.count)
        applyPaints(&n, style: base, ctm: m, bbox: .zero, isLine: false, viewport: vp, isText: true)
        guard !n.fills.isEmpty || !n.strokes.isEmpty else { return [] }
        if n.fills.isEmpty { n.fills = [Paint(.clear)] }
        let rotation = abs(degrees(atan2(m.b, m.a))) < 1e-7 ? 0 : degrees(atan2(m.b, m.a))
        n.rotation = rotation
        n.opacity = opacity
        n.blendMode = fx.blend
        if let f = fx.filter ?? ctx.filter { apply(f, to: &n, ctm: m) }
        placements[n.id] = SVGImporter.TextPlacement(
            anchor: CGPoint(x: anchorX, y: firstLine.baseline).applying(m), rotation: rotation,
            alignFactor: base.anchor == "middle" ? 0.5 : base.anchor == "end" ? 1 : 0)
        return emit(n, ctm: m, ctx: ctx, fx: fx, bbox: nil)
    }

    /// The first usable family of a CSS `font-family` list; generic and system families become
    /// the system font.
    static func family(_ css: String) -> String {
        for part in css.split(separator: ",") {
            let name = part.trimmingCharacters(in: CharacterSet(charactersIn: " '\"\t\n"))
            guard !name.isEmpty else { continue }
            switch name.lowercased() {
            case "sans-serif", "system-ui", "ui-sans-serif", "-apple-system", "blinkmacsystemfont", "sf pro", "sf pro text",
                 "sf pro display", "sf pro rounded", ".sf ns", ".applesystemuifont", "default":
                return TextStyle.systemFamily
            case "serif", "ui-serif": return "Times New Roman"
            case "monospace", "ui-monospace": return "Menlo"
            default: return name
            }
        }
        return TextStyle.systemFamily
    }
}

nonisolated extension SVGImporter {
    /// Sizes the imported text layers and puts each where its `<text>` anchor was. Needs TextKit,
    /// so it runs on the main actor after the (background) parse.
    @MainActor
    static func finalizeText(_ result: inout Result) {
        guard !result.textPlacements.isEmpty else { return }
        var index: [UUID: Int] = [:]
        for (i, n) in result.nodes.enumerated() { index[n.id] = i }
        for (id, p) in result.textPlacements {
            guard let i = index[id] else { continue }
            var n = result.nodes[i]
            let rotation = n.rotation
            n.rotation = 0
            TextLayout.fit(&n)
            let baseline = TextLayout.lines(n).first?.baseline ?? CGFloat(n.height) * 0.8
            n.rotation = rotation
            // The anchor sits at (alignment edge, first baseline) of the layer; rotation is about its centre.
            let local = CGPoint(x: CGFloat(n.width) * p.alignFactor - CGFloat(n.width) / 2, y: baseline - CGFloat(n.height) / 2)
            let offset = local.rotated(by: radians(rotation))
            n.setCenter(CGPoint(x: p.anchor.x - offset.x, y: p.anchor.y - offset.y))
            result.nodes[i] = n
        }
        result.textPlacements = [:]
        SVGBuilder.fitGroups(&result.nodes)
    }
}
