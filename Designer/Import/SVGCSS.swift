import Foundation

/// The CSS of an SVG's `<style>` elements: type, class, id and universal selectors, compound
/// selectors (`path.accent`), attribute selectors, `:first-child`, and descendant (` `), child
/// (`>`) and adjacent (`+`) combinators. Rules cascade by specificity, then source order;
/// `!important` wins over inline `style`. At-rules (`@media`, `@font-face`) are skipped.
nonisolated struct SVGStylesheet {
    struct Compound {
        var tag: String?
        var id: String?
        var classes: [String] = []
        var attributes: [(name: String, op: String, value: String)] = []
        var firstChild = false
        var isRoot = false

        func matches(_ e: XMLTree.Element) -> Bool {
            if let tag, tag != "*", tag != e.name { return false }
            if let id, e.attributes["id"] != id { return false }
            if !classes.isEmpty {
                guard let cls = e.attributes["class"] else { return false }
                let have = cls.split(whereSeparator: { $0.isWhitespace })
                for c in classes where !have.contains(where: { $0 == c }) { return false }
            }
            for a in attributes {
                guard let v = e.attributes[a.name] else { return false }
                switch a.op {
                case "": break
                case "=": if v != a.value { return false }
                case "~=": if !v.split(separator: " ").contains(where: { $0 == a.value }) { return false }
                case "^=": if !v.hasPrefix(a.value) { return false }
                case "$=": if !v.hasSuffix(a.value) { return false }
                case "*=": if !v.contains(a.value) { return false }
                case "|=": if v != a.value && !v.hasPrefix(a.value + "-") { return false }
                default: return false
                }
            }
            if firstChild, e.parent?.children.first !== e { return false }
            if isRoot, e.parent != nil { return false }
            return true
        }
    }

    struct Selector {
        /// Compounds left to right; `combinators[i]` joins compound i-1 to i.
        var compounds: [Compound] = []
        var combinators: [Character] = []
        var specificity = 0

        func matches(_ e: XMLTree.Element) -> Bool { match(compounds.count - 1, e) }

        private func match(_ i: Int, _ e: XMLTree.Element) -> Bool {
            guard compounds[i].matches(e) else { return false }
            if i == 0 { return true }
            switch combinators[i] {
            case ">":
                guard let p = e.parent else { return false }
                return match(i - 1, p)
            case "+":
                guard let p = e.parent, let at = p.children.firstIndex(where: { $0 === e }), at > 0 else { return false }
                return match(i - 1, p.children[at - 1])
            default:
                var a = e.parent
                while let p = a {
                    if match(i - 1, p) { return true }
                    a = p.parent
                }
                return false
            }
        }
    }

    struct Rule {
        var selector: Selector
        var declarations: [(name: String, value: String, important: Bool)]
        var order: Int
    }

    private var rules: [Rule] = []
    private var byID: [String: [Int]] = [:]
    private var byClass: [String: [Int]] = [:]
    private var byTag: [String: [Int]] = [:]
    private var universal: [Int] = []

    var isEmpty: Bool { rules.isEmpty }

    // MARK: Building

    mutating func add(css raw: String) {
        let css = Self.stripComments(raw)
        var i = css.startIndex
        while i < css.endIndex {
            while i < css.endIndex, css[i].isWhitespace { i = css.index(after: i) }
            guard i < css.endIndex else { break }
            if css[i] == "@" {
                i = Self.skipAtRule(css, from: i)
                continue
            }
            guard let open = css[i...].firstIndex(of: "{") else { break }
            let close = Self.matchingBrace(css, open: open) ?? css.endIndex
            let selectorText = String(css[i..<open])
            let body = close > css.index(after: open) ? String(css[css.index(after: open)..<close]) : ""
            let decls = SVGValues.declarationList(body)
            for part in Self.splitSelectors(selectorText) {
                guard let selector = Self.parseSelector(part) else { continue }
                let index = rules.count
                rules.append(Rule(selector: selector, declarations: decls, order: index))
                index_(rule: index, selector)
            }
            i = close < css.endIndex ? css.index(after: close) : css.endIndex
        }
    }

    private mutating func index_(rule index: Int, _ s: Selector) {
        guard let last = s.compounds.last else { return }
        if let id = last.id { byID[id, default: []].append(index) }
        else if let cls = last.classes.first { byClass[cls, default: []].append(index) }
        else if let tag = last.tag, tag != "*" { byTag[tag, default: []].append(index) }
        else { universal.append(index) }
    }

    // MARK: Matching

    /// The element's CSS declarations in cascade order: lowest priority first, `!important` last.
    func declarations(for e: XMLTree.Element) -> (normal: [(String, String)], important: [(String, String)]) {
        guard !rules.isEmpty else { return ([], []) }
        var candidates: [Int] = universal
        if let id = e.attributes["id"], let r = byID[id] { candidates += r }
        if let cls = e.attributes["class"] {
            for c in cls.split(whereSeparator: { $0.isWhitespace }) { if let r = byClass[String(c)] { candidates += r } }
        }
        if let r = byTag[e.name] { candidates += r }
        guard !candidates.isEmpty else { return ([], []) }
        let matched = Set(candidates).filter { rules[$0].selector.matches(e) }
        let ordered = matched.sorted {
            let a = rules[$0], b = rules[$1]
            return a.selector.specificity != b.selector.specificity ? a.selector.specificity < b.selector.specificity : a.order < b.order
        }
        var normal: [(String, String)] = [], important: [(String, String)] = []
        for r in ordered {
            for d in rules[r].declarations {
                if d.important { important.append((d.name, d.value)) } else { normal.append((d.name, d.value)) }
            }
        }
        return (normal, important)
    }

    // MARK: Parsing helpers

    private static func stripComments(_ s: String) -> String {
        guard s.contains("/*") else { return s }
        var out = ""
        var rest = Substring(s)
        while let open = rest.range(of: "/*") {
            out += rest[..<open.lowerBound]
            if let close = rest.range(of: "*/", range: open.upperBound..<rest.endIndex) {
                rest = rest[close.upperBound...]
            } else { rest = ""; break }
        }
        return out + rest
    }

    private static func matchingBrace(_ s: String, open: String.Index) -> String.Index? {
        var depth = 0
        var i = open
        while i < s.endIndex {
            if s[i] == "{" { depth += 1 } else if s[i] == "}" { depth -= 1; if depth == 0 { return i } }
            i = s.index(after: i)
        }
        return nil
    }

    private static func skipAtRule(_ s: String, from: String.Index) -> String.Index {
        var i = from
        while i < s.endIndex {
            if s[i] == ";" { return s.index(after: i) }
            if s[i] == "{" {
                guard let close = matchingBrace(s, open: i) else { return s.endIndex }
                return s.index(after: close)
            }
            i = s.index(after: i)
        }
        return s.endIndex
    }

    private static func splitSelectors(_ s: String) -> [String] {
        var out: [String] = []
        var depth = 0
        var cur = ""
        for ch in s {
            if ch == "(" || ch == "[" { depth += 1 } else if ch == ")" || ch == "]" { depth -= 1 }
            if ch == ",", depth == 0 { out.append(cur); cur = "" } else { cur.append(ch) }
        }
        out.append(cur)
        return out.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    static func parseSelector(_ text: String) -> Selector? {
        var sel = Selector()
        var combinator: Character = " "
        var i = text.startIndex
        var specificity = 0
        func skipSpaces() { while i < text.endIndex, text[i].isWhitespace { i = text.index(after: i) } }
        func ident() -> String {
            var out = ""
            while i < text.endIndex {
                let c = text[i]
                if c.isLetter || c.isNumber || c == "-" || c == "_" || c == "*" || c == "\\" { out.append(c); i = text.index(after: i) } else { break }
            }
            return out
        }
        skipSpaces()
        while i < text.endIndex {
            var c = Compound()
            var any = false
            compound: while i < text.endIndex {
                let ch = text[i]
                switch ch {
                case ".":
                    i = text.index(after: i)
                    c.classes.append(ident()); specificity += 100; any = true
                case "#":
                    i = text.index(after: i)
                    c.id = ident(); specificity += 10_000; any = true
                case "[":
                    guard let close = text[i...].firstIndex(of: "]") else { return nil }
                    let inner = String(text[text.index(after: i)..<close])
                    c.attributes.append(parseAttribute(inner)); specificity += 100; any = true
                    i = text.index(after: close)
                case ":":
                    i = text.index(after: i)
                    if i < text.endIndex, text[i] == ":" { return nil }   // pseudo-elements never match
                    let name = ident()
                    switch name {
                    case "first-child": c.firstChild = true; specificity += 100
                    case "root": c.isRoot = true; specificity += 100
                    default: return nil   // :hover, :not(…) and the rest don't apply to a static import
                    }
                    any = true
                case " ", "\t", "\n", "\r", ">", "+", "~":
                    break compound
                default:
                    guard c.tag == nil, !any else { return nil }
                    let name = ident()
                    guard !name.isEmpty else { return nil }
                    c.tag = name
                    if name != "*" { specificity += 1 }
                    any = true
                }
            }
            guard any else { return nil }
            sel.compounds.append(c)
            sel.combinators.append(combinator)
            skipSpaces()
            combinator = " "
            if i < text.endIndex, ">+~".contains(text[i]) {
                combinator = text[i]
                if combinator == "~" { return nil }
                i = text.index(after: i)
                skipSpaces()
            }
        }
        guard !sel.compounds.isEmpty else { return nil }
        sel.specificity = specificity
        return sel
    }

    private static func parseAttribute(_ inner: String) -> (name: String, op: String, value: String) {
        for op in ["~=", "^=", "$=", "*=", "|=", "="] {
            if let r = inner.range(of: op) {
                let name = inner[..<r.lowerBound].trimmingCharacters(in: .whitespaces)
                let value = inner[r.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
                return (name, op, value)
            }
        }
        return (inner.trimmingCharacters(in: .whitespaces), "", "")
    }
}
