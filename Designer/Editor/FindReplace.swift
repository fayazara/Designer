import Foundation

nonisolated struct FindOptions: Equatable, Sendable {
    var matchCase = false
    var wholeWord = false
    var allPages = false
}

/// One occurrence of the search text in a text layer. `range` is in UTF-16 units of the
/// layer's string, like `TextRuns`.
nonisolated struct TextMatch: Equatable, Sendable {
    var nodeID: UUID
    var pageID: UUID
    var range: NSRange
}

nonisolated enum FindReplace {
    /// Non-overlapping occurrences of `find` in `text`, left to right.
    static func ranges(of find: String, in text: String, _ options: FindOptions) -> [NSRange] {
        guard !find.isEmpty, !text.isEmpty else { return [] }
        let ns = text as NSString
        var compare: NSString.CompareOptions = [.literal]
        if !options.matchCase { compare.insert(.caseInsensitive) }
        var out: [NSRange] = []
        var from = 0
        while from < ns.length {
            let r = ns.range(of: find, options: compare, range: NSRange(location: from, length: ns.length - from))
            guard r.location != NSNotFound else { break }
            if !options.wholeWord || isWholeWord(r, in: ns) {
                out.append(r)
                from = NSMaxRange(r)
            } else {
                from = r.location + 1
            }
        }
        return out
    }

    private static func isWordUnit(_ u: unichar) -> Bool {
        guard let s = Unicode.Scalar(u) else { return false }
        return CharacterSet.alphanumerics.contains(s) || s == "_"
    }

    private static func isWholeWord(_ r: NSRange, in ns: NSString) -> Bool {
        if r.location > 0, isWordUnit(ns.character(at: r.location - 1)), isWordUnit(ns.character(at: r.location)) { return false }
        let end = NSMaxRange(r)
        if end < ns.length, isWordUnit(ns.character(at: end)), isWordUnit(ns.character(at: end - 1)) { return false }
        return true
    }

    /// Every occurrence on the current page (or every page), in layer-panel order: top-most
    /// layer first, descending into containers.
    static func matches(of find: String, in doc: DesignDocument, currentPage: UUID, _ options: FindOptions) -> [TextMatch] {
        guard !find.isEmpty else { return [] }
        var out: [TextMatch] = []
        for page in doc.pages where options.allPages || page.id == currentPage {
            func walk(_ ids: [UUID]) {
                for id in ids.reversed() {
                    guard let n = doc.nodes[id] else { continue }
                    if n.kind == .text, let t = n.text {
                        for r in ranges(of: find, in: t, options) { out.append(TextMatch(nodeID: id, pageID: page.id, range: r)) }
                    }
                    walk(n.childIDs)
                }
            }
            walk(page.rootIDs)
        }
        return out
    }

    /// Replaces `matches` in `doc` with `replacement`, keeping each layer's text runs
    /// consistent. Later ranges of one layer are applied first so earlier offsets stay valid.
    ///
    /// With `skipFollowers`, instance layers that follow their main's text (no override of it)
    /// are left for the component sync when the main they mirror is being replaced too, so a
    /// replace-all doesn't turn every instance layer into an override.
    static func apply(_ matches: [TextMatch], replacement: String, in doc: inout DesignDocument, skipFollowers: Bool) {
        var byNode: [UUID: [NSRange]] = [:]
        var order: [UUID] = []
        for m in matches {
            if byNode[m.nodeID] == nil { order.append(m.nodeID) }
            byNode[m.nodeID, default: []].append(m.range)
        }
        let matched = Set(order)
        let newLength = (replacement as NSString).length
        for id in order {
            guard var n = doc.nodes[id], n.kind == .text, let ranges = byNode[id] else { continue }
            if skipFollowers, let src = n.sourceID, !n.hasOverride(.characters), matched.contains(src) { continue }
            var text = n.text ?? ""
            for r in ranges.sorted(by: { $0.location > $1.location }) {
                guard NSMaxRange(r) <= (text as NSString).length else { continue }
                let next = (text as NSString).replacingCharacters(in: r, with: replacement)
                n.replaceText(range: r, newLength: newLength, with: next)
                text = next
            }
            TextLayout.fit(&n)
            doc.nodes[id] = n
            doc.refreshAncestorGroups(of: id)
        }
    }
}
