import Foundation

/// Figma-style batch rename: a "Rename to" pattern with tokens, then an optional Match →
/// Replace on the result.
///
/// Tokens: `$&` the current name; `$n`, `$nn`, `$nnn` a number zero-padded to 1, 2 or 3 digits.
nonisolated struct RenameSpec: Equatable, Sendable {
    var pattern = "$&"
    var start = 1
    /// Ascending: the top layer gets `start` and numbers grow downwards. Descending: the top
    /// layer gets the highest number and the bottom one gets `start`.
    var descending = false
    var match = ""
    var replace = ""
    var matchCase = false
}

nonisolated enum BatchRename {
    /// New names for `names` (already in layer-panel order, top first).
    static func names(for names: [String], _ spec: RenameSpec) -> [String] {
        let count = names.count
        return names.enumerated().map { i, old in
            let number = spec.descending ? spec.start + (count - 1 - i) : spec.start + i
            return name(old, number: number, spec)
        }
    }

    static func name(_ old: String, number: Int, _ spec: RenameSpec) -> String {
        var result = expand(spec.pattern, current: old, number: number)
        if !spec.match.isEmpty {
            let opts: String.CompareOptions = spec.matchCase ? [.literal] : [.literal, .caseInsensitive]
            result = result.replacingOccurrences(of: spec.match, with: spec.replace, options: opts)
        }
        let trimmed = result.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? old : trimmed
    }

    static func expand(_ pattern: String, current: String, number: Int) -> String {
        var out = ""
        let chars = Array(pattern)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "$", i + 1 < chars.count {
                if chars[i + 1] == "&" { out += current; i += 2; continue }
                if chars[i + 1] == "n" {
                    var width = 1
                    while width < 3, i + 1 + width < chars.count, chars[i + 1 + width] == "n" { width += 1 }
                    out += pad(number, width: width)
                    i += 1 + width
                    continue
                }
            }
            out.append(c)
            i += 1
        }
        return out
    }

    private static func pad(_ n: Int, width: Int) -> String {
        let s = String(abs(n))
        return (n < 0 ? "-" : "") + String(repeating: "0", count: max(0, width - s.count)) + s
    }
}
