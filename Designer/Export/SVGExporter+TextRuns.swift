import AppKit

/// SVG for text layers with mixed styling: each laid-out line becomes a `<tspan>` holding one
/// nested `<tspan>` per run, carrying only the properties that differ from the `<text>`.
nonisolated extension SVGExporter {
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

    /// The `<tspan>` lines of a text layer that has runs or Type-details options, preceded by the
    /// list markers.
    static func runLines(_ n: Node, anchorX: CGFloat) -> String {
        let base = ResolvedRun(base: n.textStyle ?? TextStyle(), color: n.baseTextColor)
        let advanced = n.needsLineLayout
        let layout = TextLayout.styledLayout(n)
        var out = ""
        for m in layout.markers {
            var style = m.style
            style.underline = false
            style.strikethrough = false
            out += "<tspan x=\"\(f(m.rightEdge))\" y=\"\(f(m.baseline))\" text-anchor=\"end\"\(runAttributes(style, base: base))>\(escape(m.text))</tspan>"
        }
        for line in layout.lines {
            out += "<tspan x=\"\(f(advanced ? line.anchorX : anchorX))\" y=\"\(f(line.baseline))\">"
            for seg in line.segments {
                let attrs = runAttributes(seg.style, base: base)
                out += attrs.isEmpty ? escape(seg.text) : "<tspan\(attrs)>\(escape(seg.text))</tspan>"
            }
            out += "</tspan>"
        }
        return out
    }
}

/// A laid-out line of a text layer for export: where to anchor it and what it says, split by run.
struct StyledLine {
    var baseline: CGFloat
    /// Where the line's alignment edge sits (left edge, centre or right edge of the glyphs).
    var anchorX: CGFloat
    var segments: [(text: String, style: ResolvedRun)]
}

struct StyledMarker {
    var text: String
    var rightEdge: CGFloat
    var baseline: CGFloat
    var style: ResolvedRun
}

nonisolated extension TextLayout {
    /// Laid-out lines split by run, with baselines in node-local coordinates (vertical alignment
    /// applied), truncated lines ending in an ellipsis, and the list markers.
    static func styledLayout(_ n: Node) -> (lines: [StyledLine], markers: [StyledMarker]) {
        let layout = TextLayout.layout(n)
        let manager = layout.manager
        let string = layout.storage.string as NSString
        let segments = n.textSegments()
        let align = n.textStyle?.align ?? .left
        let dy = layout.verticalOffset
        var lines: [StyledLine] = []
        var index = 0
        while index < manager.numberOfGlyphs {
            var range = NSRange()
            let rect = manager.lineFragmentRect(forGlyphAt: index, effectiveRange: &range)
            let used = manager.lineFragmentUsedRect(forGlyphAt: index, effectiveRange: nil)
            var chars = manager.characterRange(forGlyphRange: range, actualGlyphRange: nil)
            let cut = manager.truncatedGlyphRange(inLineFragmentForGlyphAt: index)
            let truncated = cut.location != NSNotFound
            if truncated {
                let end = manager.characterIndexForGlyph(at: cut.location)
                chars.length = max(0, end - chars.location)
            }
            while chars.length > 0, let c = Unicode.Scalar(string.character(at: NSMaxRange(chars) - 1)), CharacterSet.newlines.contains(c) {
                chars.length -= 1
            }
            let baseline = rect.minY + manager.location(forGlyphAt: range.location).y + dy
            var parts: [(text: String, style: ResolvedRun)] = []
            for seg in segments {
                let hit = NSIntersectionRange(seg.range, chars)
                if hit.length > 0 { parts.append((string.substring(with: hit), seg.style)) }
            }
            if truncated {
                let style = parts.last?.style ?? segments.last?.style ?? ResolvedRun(base: n.textStyle ?? TextStyle(), color: n.baseTextColor)
                if var last = parts.popLast() {
                    // Don't leave a dangling space before the ellipsis.
                    while last.text.last == " " { last.text.removeLast() }
                    last.text += "\u{2026}"
                    parts.append(last)
                } else {
                    parts.append(("\u{2026}", style))
                }
            }
            let anchor = align == .left ? used.minX : align == .center ? used.midX : used.maxX
            lines.append(StyledLine(baseline: baseline, anchorX: anchor, segments: parts))
            index = NSMaxRange(range)
        }
        let markers = layout.markers.map { m in
            StyledMarker(text: m.text, rightEdge: m.rightEdge, baseline: m.baseline + dy,
                         style: (segments.first { NSLocationInRange(m.paragraph.location, $0.range) } ?? segments[0]).style)
        }
        return (lines, markers)
    }

    /// Laid-out lines split by run, with baselines in node-local coordinates.
    static func styledLines(_ n: Node) -> [(baseline: CGFloat, segments: [(text: String, style: ResolvedRun)])] {
        styledLayout(n).lines.map { (baseline: $0.baseline, segments: $0.segments) }
    }
}
