import AppKit

nonisolated extension TextLayout {
    private static let baselinesLock = NSLock()
    nonisolated(unsafe) private static var baselines: [String: Double] = [:]

    /// Distance from the top of a text layer to its first line's baseline (what Figma's
    /// "Align baselines" lines up). Independent of the layer's width.
    static func firstBaseline(of n: Node) -> Double {
        let style = n.textStyle ?? TextStyle()
        let text = n.text ?? ""
        let key = "\(text.hashValue)|\(text.count)|\(style.hashValue)|\(n.textRuns.map { "\($0.hashValue)" } ?? "")"
        if let v = baselinesLock.withLock({ baselines[key] }) { return v }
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
        baselinesLock.withLock {
            if baselines.count > 2048 { baselines.removeAll() }
            baselines[key] = value
        }
        return value
    }
}
