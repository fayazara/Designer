import CoreGraphics
import Foundation

/// Puts a design through what real content does to it, and reports only what breaks that was fine
/// before. Everything happens on a copy.
nonisolated enum StressTest {
    enum Case: String, CaseIterable, Identifiable, Sendable {
        case longText = "long-text"
        case longerLanguage = "longer-language"
        case largeText = "large-text"
        case empty
        case dark
        case narrow
        var id: String { rawValue }

        var title: String {
            switch self {
            case .longText: "Long text"
            case .longerLanguage: "Longer language"
            case .largeText: "Large text size"
            case .empty: "Nothing in it"
            case .dark: "Dark mode"
            case .narrow: "Small screen"
            }
        }

        var detail: String {
            switch self {
            case .longText: "Every text twice as long, as names and titles can be."
            case .longerLanguage: "Every text about 35% longer, as German usually is. Made-up letters, not a translation."
            case .largeText: "Every text 30% larger, as people set it on their devices."
            case .empty: "Lists without items and pictures that didn’t load."
            case .dark: "The Dark mode of your variables."
            case .narrow: "The narrowest screen of its kind."
            }
        }
    }

    struct Result: Identifiable, Sendable {
        var test: Case
        /// Problems that weren't there before.
        var issues: [AgentChecks.Issue] = []
        /// The design in that state, to draw `root` from.
        var document: DesignDocument
        /// Why it couldn't be run.
        var skipped: String?
        var id: String { test.rawValue }
    }

    static func run(_ root: UUID, in doc: DesignDocument, cases: [Case] = Case.allCases) -> [Result] {
        let ids = [root] + doc.descendants(of: root)
        let known = Set(AgentChecks.run(ids, in: doc).map(\.key))
        return cases.map { test in
            var d = doc
            var extra: [AgentChecks.Issue] = []
            if let reason = prepare(test, root, &d, &extra) { return Result(test: test, document: doc, skipped: reason) }
            AutoLayoutEngine.solve(&d, ids: [root] + d.descendants(of: root))
            let found = AgentChecks.run([root] + d.descendants(of: root), in: d).filter { !known.contains($0.key) }
            return Result(test: test, issues: extra + found, document: d)
        }
    }

    /// Changes the copy for a case. Returns why it can't be run, if so.
    private static func prepare(_ test: Case, _ root: UUID, _ doc: inout DesignDocument, _ issues: inout [AgentChecks.Issue]) -> String? {
        guard let frame = doc.nodes[root] else { return "The layer is gone." }
        let inside = doc.descendants(of: root)
        let texts = ([root] + inside).filter { id in
            guard let n = doc.nodes[id], n.kind == .text, let t = n.text else { return false }
            return t.contains(where: \.isLetter)
        }
        func rewrite(_ body: (inout Node) -> Void) {
            for id in texts {
                guard var n = doc.nodes[id] else { continue }
                body(&n)
                TextLayout.fit(&n)
                doc.nodes[id] = n
                doc.refreshAncestorGroups(of: id)
            }
        }
        switch test {
        case .longText:
            guard !texts.isEmpty else { return "There is no text in it." }
            rewrite { n in setText(&n, (n.text ?? "") + " " + (n.text ?? "")) }
        case .longerLanguage:
            guard !texts.isEmpty else { return "There is no text in it." }
            rewrite { n in setText(&n, lengthened(n.text ?? "")) }
        case .largeText:
            guard !texts.isEmpty else { return "There is no text in it." }
            rewrite { n in
                n.textStyle?.fontSize *= 1.3
                n.textRuns = n.textRuns?.map { r in var r = r; if let s = r.style.fontSize { r.style.fontSize = s * 1.3 }; return r }
            }
        case .empty: return empty(root, inside, &doc, &issues)
        case .dark: return dark(root, inside, &doc, &issues)
        case .narrow:
            let width: Double = frame.width <= 500 ? 320 : frame.width <= 1100 ? 744 : 1024
            guard frame.kind == .frame, frame.width > width + 1 else { return "It is already that narrow." }
            var n = frame
            AutoLayoutEngine.setSizeKeepingTopLeft(&n, width: width, height: frame.height)
            doc.nodes[root] = n
            ConstraintEngine.reflow(frame: root, from: frame, in: &doc)
        }
        return nil
    }

    private static func setText(_ n: inout Node, _ text: String) {
        n.text = text
        if let runs = n.textRuns, let last = runs.last {
            // The last style carries on over what was added.
            let covered = runs.dropLast().reduce(0) { $0 + $1.length }
            var tail = last
            tail.length = max(0, text.utf16.count - covered)
            n.textRuns = runs.dropLast() + [tail]
        }
    }

    /// "Save changes" → "Säve chängeses" and so on: longer words, still readable.
    static func lengthened(_ text: String) -> String {
        let marks: [Character: Character] = ["a": "ä", "o": "ö", "u": "ü", "A": "Ä", "O": "Ö", "U": "Ü"]
        return text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            line.split(separator: " ", omittingEmptySubsequences: false).map { word -> String in
                guard word.contains(where: \.isLetter) else { return String(word) }
                let extra = max(1, Int((Double(word.count) * 0.35).rounded()))
                let letters = word.filter(\.isLetter)
                let tail = String(String(repeating: String(letters.suffix(2)), count: extra).prefix(extra)).lowercased()
                let end = word.lastIndex(where: \.isLetter)!
                return String(word[...end].map { marks[$0] ?? $0 }) + tail + word[word.index(after: end)...]
            }.joined(separator: " ")
        }.joined(separator: "\n")
    }

    /// Takes the items out of every list and the pictures out of their places.
    private static func empty(_ root: UUID, _ inside: [UUID], _ doc: inout DesignDocument, _ issues: inout [AgentChecks.Issue]) -> String? {
        let before = doc
        var lists: [UUID] = [], pictures = false
        for id in [root] + inside {
            guard doc.nodes.contains(id), let n = before.nodes[id] else { continue }
            if n.kind == .frame, n.autoLayout != nil {
                // Three or more of the same with something inside is a list, not a row of buttons.
                let groups = Dictionary(grouping: n.childIDs.filter { !before.nodes.children(of: $0).isEmpty }) { c -> String in
                    // Rows with two texts or more are a list even when each is named after its content.
                    let kinds = before.descendants(of: c).map { before.nodes.kind(of: $0)?.rawValue ?? "" }
                    if kinds.filter({ $0 == "text" }).count >= 2 { return kinds.joined(separator: " ") }
                    return "\(SimilarLayers.base(before.nodes[c]?.name ?? ""))|\(before.nodes.children(of: c).map { before.nodes.kind(of: $0)?.rawValue ?? "" })"
                }
                if let items = groups.values.first(where: { $0.count >= 3 }) {
                    for i in items { doc.delete(i) }
                    if doc.nodes.contains(id) { lists.append(id) }
                }
            }
            if doc.nodes.contains(id) {
                if n.kind == .image { doc.nodes[id]?.imageRef = nil; pictures = true }
                if n.fills.contains(where: { $0.kind == .image }) { doc.nodes[id]?.fills = n.fills.filter { $0.kind != .image }; pictures = true }
            }
        }
        guard !lists.isEmpty || pictures else { return "It has no lists or pictures." }
        for id in lists where !doc.descendants(of: id).contains(where: { [.text, .image].contains(doc.nodes.kind(of: $0)) }) {
            issues.append(.init(rule: .emptyState, id: id, message: "shows nothing when it has no items; it needs an empty state"))
        }
        return nil
    }

    private static func dark(_ root: UUID, _ inside: [UUID], _ doc: inout DesignDocument, _ issues: inout [AgentChecks.Issue]) -> String? {
        let choices = doc.variables.collections.compactMap { c in c.modes.first { DesignTokens.isDark($0.name) }.map { (c.id, $0.id) } }
        guard !choices.isEmpty else { return "There are no variables with a Dark mode." }
        for id in [root] + inside where doc.nodes[id]?.variableModes != nil { doc.nodes[id]?.variableModes = nil }
        doc.nodes[root]?.variableModes = Dictionary(choices.map { ($0.0.uuidString, $0.1) }, uniquingKeysWith: { a, _ in a })
        doc.applyVariables([root] + inside)
        guard let whole = doc.nodes[root] else { return nil }
        for id in [root] + inside {
            guard let n = doc.nodes[id], n.kind != .text, let p = n.fills.last(where: \.isEnabled), p.kind == .solid, p.color.a > 0.9,
                  n.variable(for: .fill(n.fills.count - 1)) == nil, 0.299 * p.color.r + 0.587 * p.color.g + 0.114 * p.color.b > 0.8,
                  n.width * n.height > whole.width * whole.height * 0.15 else { continue }
            issues.append(.init(rule: .staysLight, id: id, message: "stays \(p.color.css) in dark mode; its fill follows no variable"))
        }
        return nil
    }
}
