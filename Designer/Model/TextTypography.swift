import CoreGraphics
import Foundation

/// Figma's "Type details": paragraph spacing and indent, lists, case, vertical alignment,
/// truncation and OpenType features. The stored values live on `TextStyle` (layer-wide) and,
/// for lists, on `TextRunStyle` (per paragraph); everything is optional so older documents
/// decode unchanged.

/// Render-time case transform. The text keeps its original casing.
nonisolated enum TextCase: String, Codable, CaseIterable, Sendable {
    case original, upper, lower, title

    var title: String {
        switch self {
        case .original: "Original"
        case .upper: "Uppercase"
        case .lower: "Lowercase"
        case .title: "Title Case"
        }
    }

    /// The transformed string, with the same UTF-16 length as `s`: a character whose case form
    /// has a different length (ß → SS) stays as typed, so style runs keep lining up.
    func apply(_ s: String) -> String {
        guard self != .original else { return s }
        var out = ""
        out.reserveCapacity(s.utf16.count)
        var atWordStart = true
        for ch in s {
            let str = String(ch)
            var t = str
            switch self {
            case .original: break
            case .upper: t = str.uppercased()
            case .lower: t = str.lowercased()
            case .title: if atWordStart && ch.isLetter { t = str.uppercased() }
            }
            out += t.utf16.count == str.utf16.count ? t : str
            atWordStart = !(ch.isLetter || ch.isNumber || ch == "'" || ch == "\u{2019}")
        }
        return out
    }
}

nonisolated enum TextListKind: String, Codable, CaseIterable, Sendable {
    case none, bullet, number
}

nonisolated enum TextVerticalAlign: String, Codable, CaseIterable, Sendable {
    case top, middle, bottom

    /// Share of the free vertical space placed above the text.
    var factor: CGFloat { self == .top ? 0 : self == .middle ? 0.5 : 1 }
}

/// OpenType features a layer can switch on. Unset means "the font's default".
nonisolated struct OpenTypeFeatures: Codable, Hashable, Sendable {
    enum Numbers: String, Codable, Sendable { case tabular, proportional }
    enum Figures: String, Codable, Sendable { case lining, oldstyle }

    var numbers: Numbers?
    var figures: Figures?
    /// false turns the font's standard ligatures off.
    var ligatures: Bool?
    var slashedZero: Bool?
    var fractions: Bool?
    var smallCaps: Bool?

    var isEmpty: Bool { self == OpenTypeFeatures() }

    /// CSS `font-feature-settings` for SVG export.
    var cssSettings: String {
        var out: [String] = []
        if let numbers { out.append("'\(numbers == .tabular ? "tnum" : "pnum")' 1") }
        if let figures { out.append("'\(figures == .lining ? "lnum" : "onum")' 1") }
        if ligatures == false { out.append("'liga' 0, 'clig' 0") }
        if slashedZero == true { out.append("'zero' 1") }
        if fractions == true { out.append("'frac' 1") }
        if smallCaps == true { out.append("'smcp' 1") }
        return out.joined(separator: ", ")
    }
}

nonisolated extension TextStyle {
    var spacingBetweenParagraphs: Double { paragraphSpacing ?? 0 }
    var firstLineIndent: Double { paragraphIndent ?? 0 }
    var currentCase: TextCase { textCase ?? .original }
    var currentList: TextListKind { list ?? .none }
    var truncates: Bool { truncate == true }
    /// Maximum lines when truncating; 0 means no limit.
    var lineLimit: Int { truncates ? max(0, maxLines ?? 0) : 0 }

    /// Any of the Type-details options that only TextKit's layout can honour.
    var usesTypeDetails: Bool {
        spacingBetweenParagraphs != 0 || firstLineIndent != 0 || currentList != .none || truncates || sizing == .fixedSize
    }

    /// Does this style need TextKit's own layout (rather than plain string drawing)?
    var usesLineLayout: Bool { lineHeight > 0 || usesTypeDetails }
}

nonisolated extension Node {
    /// Text that must be laid out with TextKit: custom line height, paragraph options, lists
    /// (per-paragraph), truncation or a fixed box.
    var needsLineLayout: Bool {
        guard kind == .text else { return false }
        return (textStyle ?? TextStyle()).usesLineLayout || (textRuns?.contains { $0.style.list != nil } ?? false)
    }
}
