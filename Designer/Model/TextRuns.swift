import CoreGraphics
import Foundation

/// Per-range text styling. A text node keeps one `TextStyle` (plus its first fill) as the
/// defaults; `Node.textRuns` optionally overrides individual properties for stretches of the
/// string. Every field is optional — nil means "inherit the node's value" — and the whole
/// array is optional, so older documents decode unchanged.
nonisolated struct TextRunStyle: Codable, Hashable, Sendable {
    var fontFamily: String?
    var weight: Int?
    var fontSize: Double?
    var italic: Bool?
    var color: RGBA?
    var letterSpacing: Double?
    var underline: Bool?
    var strikethrough: Bool?
    /// List kind of the paragraph this run starts (read from a paragraph's first character).
    var list: TextListKind?

    var isEmpty: Bool { self == TextRunStyle() }
}

/// A stretch of `length` UTF-16 units. Runs are stored in order and, once normalised, cover
/// the string exactly.
nonisolated struct TextRun: Codable, Hashable, Sendable {
    var length: Int
    var style: TextRunStyle = TextRunStyle()
}

/// One property edit, applicable to a run or to a node's defaults.
nonisolated enum TextProp: Sendable {
    case family(String), weight(Int), size(Double), italic(Bool), color(RGBA)
    case letterSpacing(Double), underline(Bool), strikethrough(Bool), list(TextListKind)

    func set(on s: inout TextRunStyle) {
        switch self {
        case .family(let v): s.fontFamily = v
        case .weight(let v): s.weight = v
        case .size(let v): s.fontSize = v
        case .italic(let v): s.italic = v
        case .color(let v): s.color = v
        case .letterSpacing(let v): s.letterSpacing = v
        case .underline(let v): s.underline = v
        case .strikethrough(let v): s.strikethrough = v
        case .list(let v): s.list = v
        }
    }

    func clear(on s: inout TextRunStyle) {
        switch self {
        case .family: s.fontFamily = nil
        case .weight: s.weight = nil
        case .size: s.fontSize = nil
        case .italic: s.italic = nil
        case .color: s.color = nil
        case .letterSpacing: s.letterSpacing = nil
        case .underline: s.underline = nil
        case .strikethrough: s.strikethrough = nil
        case .list: s.list = nil
        }
    }
}

/// A run's style with every inherited value filled in.
nonisolated struct ResolvedRun: Hashable, Sendable {
    var fontFamily: String
    var weight: Int
    var fontSize: Double
    var italic: Bool
    var color: RGBA
    var letterSpacing: Double
    var underline: Bool
    var strikethrough: Bool
    var list: TextListKind

    init(base: TextStyle, color: RGBA, run: TextRunStyle = TextRunStyle()) {
        fontFamily = run.fontFamily ?? base.fontFamily
        weight = run.weight ?? base.weight
        fontSize = run.fontSize ?? base.fontSize
        italic = run.italic ?? base.italic
        self.color = run.color ?? color
        letterSpacing = run.letterSpacing ?? base.letterSpacing
        underline = run.underline ?? base.underline
        strikethrough = run.strikethrough ?? base.strikethrough ?? false
        list = run.list ?? base.list ?? .none
    }

    /// The font-affecting subset as a `TextStyle`, for font lookup and measurement.
    func textStyle(like base: TextStyle) -> TextStyle {
        var s = base
        s.fontFamily = fontFamily
        s.weight = weight
        s.fontSize = fontSize
        s.italic = italic
        s.letterSpacing = letterSpacing
        s.underline = underline
        s.strikethrough = strikethrough
        s.list = list == .none ? nil : list
        return s
    }
}

/// Pure run-list algebra. All offsets are UTF-16 units, matching `NSRange`.
nonisolated enum TextRuns {
    /// Covers exactly `length` units: pads or trims the tail, drops empty runs and merges
    /// neighbours with equal styles. A zero-length string has no runs.
    static func normalized(_ runs: [TextRun]?, length: Int) -> [TextRun] {
        guard length > 0 else { return [] }
        var out: [TextRun] = []
        var covered = 0
        for run in runs ?? [] where run.length > 0 && covered < length {
            let n = min(run.length, length - covered)
            covered += n
            append(TextRun(length: n, style: run.style), to: &out)
        }
        if covered < length { append(TextRun(length: length - covered, style: out.last?.style ?? TextRunStyle()), to: &out) }
        return out
    }

    private static func append(_ run: TextRun, to out: inout [TextRun]) {
        if let last = out.last, last.style == run.style { out[out.count - 1].length += run.length } else { out.append(run) }
    }

    /// The form worth storing: nil when nothing overrides the node's own style.
    static func stored(_ runs: [TextRun], length: Int) -> [TextRun]? {
        let n = normalized(runs, length: length)
        return n.allSatisfy { $0.style.isEmpty } ? nil : n
    }

    /// Splits so that `offset` falls on a run boundary.
    private static func split(_ runs: inout [TextRun], at offset: Int) {
        var start = 0
        for i in runs.indices {
            let end = start + runs[i].length
            if offset > start && offset < end {
                var tail = runs[i]
                tail.length = end - offset
                runs[i].length = offset - start
                runs.insert(tail, at: i + 1)
                return
            }
            start = end
        }
    }

    /// Edits the style of `range`, leaving the rest alone.
    static func apply(_ runs: [TextRun]?, length: Int, range: NSRange, _ edit: (inout TextRunStyle) -> Void) -> [TextRun] {
        var list = normalized(runs, length: length)
        let lo = max(0, range.location), hi = min(length, NSMaxRange(range))
        guard lo < hi else { return list }
        split(&list, at: lo)
        split(&list, at: hi)
        var start = 0
        for i in list.indices {
            if start >= lo && start + list[i].length <= hi { edit(&list[i].style) }
            start += list[i].length
        }
        return normalized(list, length: length)
    }

    /// Adjusts the list for `range` of the old string having been replaced by `newLength`
    /// units. Inserted text takes the style of the character before the edit (or the first
    /// character when typing at the very start); the replaced text's own style wins when
    /// the replacement overwrites something.
    static func replace(_ runs: [TextRun]?, oldLength: Int, range: NSRange, newLength: Int) -> [TextRun] {
        let list = normalized(runs, length: oldLength)
        let lo = min(max(0, range.location), oldLength)
        let hi = min(oldLength, max(lo, NSMaxRange(range)))
        let inherited: TextRunStyle
        if hi > lo { inherited = style(in: list, at: lo) }
        else if lo > 0 { inherited = style(in: list, at: lo - 1) }
        else { inherited = list.first?.style ?? TextRunStyle() }

        var out: [TextRun] = []
        var start = 0
        for run in list {
            let end = start + run.length
            if lo > start { append(TextRun(length: min(end, lo) - start, style: run.style), to: &out) }
            start = end
            if end >= lo { break }
        }
        if newLength > 0 { append(TextRun(length: newLength, style: inherited), to: &out) }
        start = 0
        for run in list {
            let end = start + run.length
            if end > hi { append(TextRun(length: end - max(start, hi), style: run.style), to: &out) }
            start = end
        }
        return normalized(out, length: oldLength - (hi - lo) + newLength)
    }

    private static func style(in runs: [TextRun], at offset: Int) -> TextRunStyle {
        var start = 0
        for run in runs {
            if offset < start + run.length { return run.style }
            start += run.length
        }
        return runs.last?.style ?? TextRunStyle()
    }

    /// Smallest edit that turns `old` into `new`, as (replaced range in old, new length).
    static func diff(_ old: String, _ new: String) -> (range: NSRange, newLength: Int) {
        let a = Array(old.utf16), b = Array(new.utf16)
        var prefix = 0
        while prefix < a.count && prefix < b.count && a[prefix] == b[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < a.count - prefix && suffix < b.count - prefix && a[a.count - 1 - suffix] == b[b.count - 1 - suffix] { suffix += 1 }
        return (NSRange(location: prefix, length: a.count - prefix - suffix), b.count - prefix - suffix)
    }
}

nonisolated extension Node {
    /// The colour text is drawn in where no run overrides it.
    nonisolated var baseTextColor: RGBA { fills.first { $0.isEnabled }?.color ?? .black }

    var textLength: Int { (text ?? "").utf16.count }

    var hasTextRuns: Bool { !(textRuns ?? []).isEmpty }

    var hasColorRuns: Bool { textRuns?.contains { $0.style.color != nil } ?? false }

    /// The largest font size on any run, for padding and effects.
    var maxFontSize: Double {
        let base = textStyle?.fontSize ?? 16
        return max(base, textRuns?.compactMap(\.style.fontSize).max() ?? base)
    }

    /// Ordered, gap-free segments covering the whole string with inherited values resolved.
    /// Always at least one segment, even for an empty string.
    func textSegments() -> [(range: NSRange, style: ResolvedRun)] {
        let base = textStyle ?? TextStyle()
        let color = baseTextColor
        let length = textLength
        let runs = TextRuns.normalized(textRuns, length: length)
        if runs.isEmpty { return [(NSRange(location: 0, length: length), ResolvedRun(base: base, color: color))] }
        var start = 0
        return runs.map { run in
            defer { start += run.length }
            return (NSRange(location: start, length: run.length), ResolvedRun(base: base, color: color, run: run.style))
        }
    }

    /// The resolved styles touched by `range`; every segment when `range` is nil. A caret
    /// (empty range) reports the style of the character before it.
    func resolvedRuns(in range: NSRange?) -> [ResolvedRun] {
        let segments = textSegments()
        guard let range else { return segments.map(\.style) }
        if range.length == 0 {
            let i = max(0, range.location - 1)
            return [(segments.first { NSLocationInRange(i, $0.range) } ?? segments[segments.count - 1]).style]
        }
        let hit = segments.filter { NSIntersectionRange($0.range, range).length > 0 }
        return (hit.isEmpty ? segments : hit).map(\.style)
    }

    /// Sets a property on `range`, or on the whole layer when the range is nil/empty or spans
    /// everything. A whole-layer change moves the node's default and clears that property
    /// from every run, so nothing conflicting survives.
    mutating func setTextProp(_ prop: TextProp, range: NSRange? = nil) {
        let length = textLength
        if let range, range.length > 0, !(range.location <= 0 && NSMaxRange(range) >= length) {
            textRuns = TextRuns.stored(TextRuns.apply(textRuns, length: length, range: range) { prop.set(on: &$0) }, length: length)
            canonicalizeTextRuns()
            return
        }
        var style = textStyle ?? TextStyle()
        switch prop {
        case .family(let v): style.fontFamily = v
        case .weight(let v): style.weight = v
        case .size(let v): style.fontSize = v
        case .italic(let v): style.italic = v
        case .letterSpacing(let v): style.letterSpacing = v
        case .underline(let v): style.underline = v
        case .strikethrough(let v): style.strikethrough = v
        case .list(let v): style.list = v == .none ? nil : v
        case .color(let c):
            if let i = fills.firstIndex(where: { $0.isEnabled }) { fills[i].color = c } else { fills.insert(Paint(c), at: 0) }
        }
        textStyle = style
        if var runs = textRuns {
            for i in runs.indices { prop.clear(on: &runs[i].style) }
            textRuns = runs
        }
        canonicalizeTextRuns()
    }

    /// Brings `textRuns` to its canonical form: covering the text, with values equal to the
    /// node's defaults dropped, and nil when nothing is left.
    mutating func canonicalizeTextRuns() {
        guard let runs = textRuns else { return }
        let base = textStyle ?? TextStyle()
        let color = baseTextColor
        var list = TextRuns.normalized(runs, length: textLength)
        for i in list.indices {
            var s = list[i].style
            if s.fontFamily == base.fontFamily { s.fontFamily = nil }
            if s.weight == base.weight { s.weight = nil }
            if s.fontSize == base.fontSize { s.fontSize = nil }
            if s.italic == base.italic { s.italic = nil }
            if s.color == color { s.color = nil }
            if s.letterSpacing == base.letterSpacing { s.letterSpacing = nil }
            if s.underline == base.underline { s.underline = nil }
            if s.strikethrough == (base.strikethrough ?? false) { s.strikethrough = nil }
            if s.list == (base.list ?? TextListKind.none) { s.list = nil }
            list[i].style = s
        }
        textRuns = TextRuns.stored(list, length: textLength)
    }

    /// Updates the runs after `range` of the text was replaced by `newLength` units; call it
    /// with the node's text still the *old* string, then assign the new text.
    mutating func replaceText(range: NSRange, newLength: Int, with newText: String) {
        if hasTextRuns {
            let replaced = TextRuns.replace(textRuns, oldLength: textLength, range: range, newLength: newLength)
            text = newText
            textRuns = TextRuns.stored(replaced, length: textLength)
        } else {
            text = newText
        }
    }

    /// Scales run sizes and letter spacing along with the rest of the layer.
    mutating func scaleTextRuns(by k: Double) {
        guard var runs = textRuns else { return }
        for i in runs.indices {
            runs[i].style.fontSize = runs[i].style.fontSize.map { $0 * k }
            runs[i].style.letterSpacing = runs[i].style.letterSpacing.map { $0 * k }
        }
        textRuns = runs
    }
}

nonisolated extension Node {
    /// Drops the run overrides a shared text style controls (family, weight, size, letter
    /// spacing), so a linked layer reads exactly like its style. Colour and decorations stay.
    mutating func clearRunsCoveredByTextStyle() {
        guard let runs = textRuns else { return }
        let cleared = runs.map { r -> TextRun in
            var r = r
            r.style.fontFamily = nil; r.style.weight = nil; r.style.fontSize = nil; r.style.letterSpacing = nil
            return r
        }
        textRuns = TextRuns.stored(TextRuns.normalized(cleared, length: textLength), length: textLength)
    }
}
