import AppKit

/// SVG for text layers with mixed styling: each laid-out line becomes a `<tspan>` holding one
/// nested `<tspan>` per run, carrying only the properties that differ from the `<text>`.
extension SVGExporter {
    static func fontFamilyAttribute(_ family: String) -> String {
        family == TextStyle.systemFamily
            ? "-apple-system, BlinkMacSystemFont, 'SF Pro Text', system-ui, sans-serif"
            : "'\(escape(family))', sans-serif"
    }

    /// Attributes where `run` departs from the node's defaults. Decorations are written on
    /// every run that has one, since SVG can't switch a parent's decoration off.
    static func runAttributes(_ run: ResolvedRun, base: ResolvedRun) -> String {
        var attrs = ""
        if run.fontFamily != base.fontFamily { attrs += " font-family=\"\(fontFamilyAttribute(run.fontFamily))\"" }
        if run.fontSize != base.fontSize { attrs += " font-size=\"\(f(run.fontSize))\"" }
        if run.weight != base.weight { attrs += " font-weight=\"\(run.weight)\"" }
        if run.italic != base.italic { attrs += " font-style=\"\(run.italic ? "italic" : "normal")\"" }
        if run.color != base.color {
            attrs += " fill=\"\(run.color.svgColor)\""
            if run.color.a < 1 || base.color.a < 1 { attrs += " fill-opacity=\"\(f(run.color.a))\"" }
        }
        if run.letterSpacing != base.letterSpacing { attrs += " letter-spacing=\"\(f(run.letterSpacing))\"" }
        var decoration: [String] = []
        if run.underline { decoration.append("underline") }
        if run.strikethrough { decoration.append("line-through") }
        if !decoration.isEmpty { attrs += " text-decoration=\"\(decoration.joined(separator: " "))\"" }
        return attrs
    }

    /// The `<tspan>` lines of a text layer that has runs.
    static func runLines(_ n: Node, anchorX: CGFloat) -> String {
        let base = ResolvedRun(base: n.textStyle ?? TextStyle(), color: n.baseTextColor)
        var out = ""
        for line in TextLayout.styledLines(n) {
            out += "<tspan x=\"\(f(anchorX))\" y=\"\(f(line.baseline))\">"
            for seg in line.segments {
                let attrs = runAttributes(seg.style, base: base)
                out += attrs.isEmpty ? escape(seg.text) : "<tspan\(attrs)>\(escape(seg.text))</tspan>"
            }
            out += "</tspan>"
        }
        return out
    }
}

extension TextLayout {
    /// Laid-out lines split by run, with baselines in node-local coordinates.
    static func styledLines(_ n: Node) -> [(baseline: CGFloat, segments: [(text: String, style: ResolvedRun)])] {
        let layout = LineLayout(attributed(n), width: layoutWidth(n))
        let manager = layout.manager
        let string = layout.storage.string as NSString
        let segments = n.textSegments()
        var result: [(CGFloat, [(String, ResolvedRun)])] = []
        var index = 0
        while index < manager.numberOfGlyphs {
            var range = NSRange()
            let rect = manager.lineFragmentRect(forGlyphAt: index, effectiveRange: &range)
            var chars = manager.characterRange(forGlyphRange: range, actualGlyphRange: nil)
            while chars.length > 0, let c = Unicode.Scalar(string.character(at: NSMaxRange(chars) - 1)), CharacterSet.newlines.contains(c) {
                chars.length -= 1
            }
            let baseline = rect.minY + manager.location(forGlyphAt: range.location).y
            var parts: [(String, ResolvedRun)] = []
            for seg in segments {
                let hit = NSIntersectionRange(seg.range, chars)
                if hit.length > 0 { parts.append((string.substring(with: hit), seg.style)) }
            }
            result.append((baseline, parts))
            index = NSMaxRange(range)
        }
        return result.map { (baseline: $0.0, segments: $0.1.map { (text: $0.0, style: $0.1) }) }
    }
}
