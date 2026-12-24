import AppKit

nonisolated extension TextLayout {
    private struct BaselineKey: Hashable { let text: String, style: TextStyle, runs: [TextRun]? }
    private static let baselines = BoundedCache<BaselineKey, Double>(limit: 4096)

    /// Distance from the top of a text layer to its first line's baseline (what Figma's
    /// "Align baselines" lines up). Independent of the layer's width.
    static func firstBaseline(of n: Node) -> Double {
        let style = n.textStyle ?? TextStyle()
        let text = n.text ?? ""
        let key = BaselineKey(text: text, style: style, runs: n.textRuns)
        if let known = baselines[key] { return known }
        let attr = attributed(text.isEmpty ? " " : text, style: style, runs: n.textRuns, color: .black)
        let layout = LineLayout(attr, width: 1_000_000)
        let m = layout.manager
        var value: Double
        if m.numberOfGlyphs > 0 {
            let fragment = m.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
            value = Double(fragment.minY + m.location(forGlyphAt: 0).y)
        } else {
            value = Double(font(style).ascender)
        }
        value = max(value, 0)
        baselines[key] = value
        return value
    }
}
