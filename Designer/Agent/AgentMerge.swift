import CoreGraphics
import Foundation

/// Applies what one side changed (`base` → `target`) to a document someone else may have changed
/// since. An agent's work is prepared on a copy, and an agent's undo reverses a step that others
/// have built on, so both land through here.
///
/// Changes to different layers, or to different properties of one layer, combine. Where both
/// sides set the same property the current document wins and the property is reported. Anything
/// that would throw away someone's work (deleting a layer they have changed since) is refused.
nonisolated enum AgentMerge {
    struct Result {
        var document: DesignDocument
        /// Properties left as they are because the current document had changed them too.
        var kept: [String] = []
    }

    static func apply(from base: DesignDocument, to target: DesignDocument, onto current: DesignDocument) throws -> Result {
        if current.hasSameContent(as: base), current.assets.count == base.assets.count {
            return Result(document: target)
        }
        var out = Result(document: current)
        let ids = target.nodes.changes(since: base.nodes)
        let deleted = Set(ids.filter { target.nodes[$0] == nil })

        // Refuse before changing anything.
        for id in deleted {
            guard let was = base.nodes[id], let now = current.nodes[id] else { continue }
            if now.childIDs.contains(where: { !deleted.contains($0) }) {
                throw AgentError("\"\(now.name)\" now holds layers that were added since, so removing it would delete them. Nothing was changed.")
            }
            if edited(was, now) {
                throw AgentError("\"\(now.name)\" has been changed since, so removing it would lose that. Nothing was changed.")
            }
        }

        for (id, data) in target.assets where out.document.assets[id] == nil { out.document.assets[id] = data }
        for id in ids {
            guard let new = target.nodes[id] else { out.document.nodes[id] = nil; continue }
            guard let old = base.nodes[id] else {
                if current.nodes[id] == nil { out.document.nodes[id] = new }
                continue
            }
            guard let now = current.nodes[id] else { continue }   // deleted meanwhile: stays deleted
            if now == old { out.document.nodes[id] = new; continue }
            let (merged, keys) = try fields(old, new, now)
            out.document.nodes[id] = merged
            if !keys.isEmpty { out.kept.append("\"\(now.name)\" (\(keys.joined(separator: ", ")))") }
        }

        mergePages(base, target, &out)
        mergeItems(base.styles.colors, target.styles.colors, &out.document.styles.colors, kept: &out.kept) { $0.name }
        mergeItems(base.styles.texts, target.styles.texts, &out.document.styles.texts, kept: &out.kept) { $0.name }
        mergeItems(base.styles.effects, target.styles.effects, &out.document.styles.effects, kept: &out.kept) { $0.name }
        mergeItems(base.variables.collections, target.variables.collections, &out.document.variables.collections, as: "variable collection", kept: &out.kept) { $0.name }
        mergeItems(base.variables.variables, target.variables.variables, &out.document.variables.variables, as: "variable", kept: &out.kept) { $0.name }
        mergeItems(base.comments, target.comments, &out.document.comments, as: "comment", kept: &out.kept) { String($0.text.prefix(40)) }
        if target.brief != base.brief, current.brief != target.brief {
            if current.brief == base.brief { out.document.brief = target.brief } else { out.kept.append("the brief") }
        }
        if target.codeSync != base.codeSync { out.document.codeSync = target.codeSync }
        if target.libraryUse != base.libraryUse, current.libraryUse == base.libraryUse { out.document.libraryUse = target.libraryUse }

        try repairTree(ids, target: target, in: &out.document)
        followParents(ids, base: base, target: target, in: &out.document)
        for id in ids where out.document.nodes[id]?.kind == .text {
            if var n = out.document.nodes[id], n != target.nodes[id] { TextLayout.fit(&n); out.document.nodes[id] = n }
        }
        for id in ids where out.document.nodes.contains(id) { out.document.refreshGroups(from: id) }
        return out
    }

    /// Whether someone changed the layer itself. Its place and size don't count: those also
    /// follow from edits around it.
    private static func edited(_ a: Node, _ b: Node) -> Bool {
        var b = b
        b.x = a.x; b.y = a.y; b.width = a.width; b.height = a.height
        b.childIDs = a.childIDs
        b.syncedMainSize = a.syncedMainSize
        return a != b
    }

    // MARK: Properties

    /// Properties that only make sense together, so they are taken from one side as a whole.
    private static let units: [Set<String>] = [["text", "textRuns", "importedGlyphs"], ["path", "width", "height"], ["cornerRadius", "cornerRadii"]]

    private static func fields(_ old: Node, _ new: Node, _ now: Node) throws -> (Node, [String]) {
        guard let b = try JSONValue.from(old).objectValue, let t = try JSONValue.from(new).objectValue,
              let c = try JSONValue.from(now).objectValue else { return (now, []) }
        var out = c
        var kept: [String] = []
        let own: Set<String> = ["x", "y", "childIDs"]
        var changed = Set(t.keys).union(b.keys).filter { t[$0] != b[$0] && !own.contains($0) }
        let bound = units.filter { $0.contains("path") ? old.isPathBased : true }
        for unit in bound where !changed.isDisjoint(with: unit) {
            if unit.contains(where: { c[$0] != b[$0] }) {
                if unit.contains(where: { c[$0] != t[$0] }) { kept += unit.intersection(changed).sorted() }
            } else {
                for k in unit { out[k] = t[k] }
            }
            changed.subtract(unit)
        }
        for k in changed.sorted() {
            if c[k] == b[k] { out[k] = t[k] } else if c[k] != t[k] {
                // Sizes that follow from content are worked out again after the merge.
                let derived = (k == "width" || k == "height") && (now.kind == .text || now.kind == .group || now.autoLayout != nil)
                if !derived { kept.append(k) }
            }
        }
        var n = try JSONValue.object(out).decode(Node.self)
        // Moving one side by what the other side moved it keeps both moves.
        n.x = now.x + (new.x - old.x)
        n.y = now.y + (new.y - old.y)
        n.childIDs = list(old.childIDs, new.childIDs, now.childIDs)
        return (n, kept)
    }

    /// Merges an ordered list of ids: additions, removals and, if only one side reordered, the order.
    static func list(_ base: [UUID], _ target: [UUID], _ current: [UUID]) -> [UUID] {
        if current == base || current == target { return target }
        if target == base { return current }
        let was = Set(base), wanted = Set(target)
        var out = current.filter { !was.contains($0) || wanted.contains($0) }
        let shared = Set(out).intersection(was).intersection(wanted)
        let order = target.filter(shared.contains)
        let baseOrder = base.filter(shared.contains)
        if order != baseOrder, out.filter(shared.contains) == baseOrder {
            var next = order.makeIterator()
            out = out.map { shared.contains($0) ? next.next()! : $0 }
        }
        var present = Set(out)
        for (i, id) in target.enumerated() where !was.contains(id) && !present.contains(id) {
            let before = target[..<i].last(where: present.contains).flatMap(out.firstIndex(of:))
            out.insert(id, at: before.map { $0 + 1 } ?? 0)
            present.insert(id)
        }
        return out
    }

    // MARK: Pages and styles

    private static func mergePages(_ base: DesignDocument, _ target: DesignDocument, _ out: inout Result) {
        guard base.pages != target.pages else { return }
        let current = out.document.pages
        func find(_ id: UUID, _ pages: [Page]) -> Page? { pages.first { $0.id == id } }
        var pages: [UUID: Page] = Dictionary(current.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for t in target.pages {
            guard let b = find(t.id, base.pages) else { if pages[t.id] == nil { pages[t.id] = t }; continue }
            guard var c = pages[t.id] else { continue }
            c.rootIDs = list(b.rootIDs, t.rootIDs, c.rootIDs)
            func take<V: Equatable>(_ path: WritableKeyPath<Page, V>, _ label: String) {
                guard b[keyPath: path] != t[keyPath: path], c[keyPath: path] != t[keyPath: path] else { return }
                if c[keyPath: path] == b[keyPath: path] { c[keyPath: path] = t[keyPath: path] } else { out.kept.append("page \"\(c.name)\" (\(label))") }
            }
            take(\.name, "name"); take(\.background, "background"); take(\.guides, "guides"); take(\.presentationBackground, "presentationBackground"); take(\.variableModes, "variable modes")
            pages[t.id] = c
        }
        let order = list(base.pages.map(\.id), target.pages.map(\.id), current.map(\.id))
        // A page someone put layers on since stays, even if the other side removed it.
        let lost = current.filter { p in !order.contains(p.id) && p.rootIDs.contains { out.document.nodes.contains($0) } }
        out.kept += lost.map { "page \"\($0.name)\" (it has new layers)" }
        out.document.pages = (order + lost.map(\.id)).compactMap { pages[$0] }
        if out.document.pages.isEmpty { out.document.pages = Array(current.prefix(1)) }
    }

    private static func mergeItems<T: Identifiable & Equatable>(_ base: [T], _ target: [T], _ current: inout [T], as what: String = "style", kept: inout [String],
                                                                name: (T) -> String) where T.ID == UUID {
        guard base != target else { return }
        let b = Dictionary(base.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let t = Dictionary(target.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let c = Dictionary(current.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        current = list(base.map(\.id), target.map(\.id), current.map(\.id)).compactMap { id in
            guard let now = c[id] else { return t[id] }
            guard let new = t[id], new != b[id], new != now else { return now }
            if now == b[id] { return new }
            kept.append("\(what) \"\(name(now))\"")
            return now
        }
    }

    // MARK: The tree

    /// Makes child lists agree with the layers' own parents again, which are what the merge decided.
    private static func repairTree(_ ids: [UUID], target: DesignDocument, in doc: inout DesignDocument) throws {
        var parents = Set<UUID>()
        for id in ids {
            guard let n = doc.nodes[id] else { continue }
            if n.kind.isContainer { parents.insert(id) }
            if let p = n.parentID {
                guard doc.nodes.contains(p) else {
                    throw AgentError("The layer \"\(n.name)\" belongs in has been deleted since. Nothing was changed.")
                }
                parents.insert(p)
            }
            var seen: Set<UUID> = [id], cur = n.parentID
            while let c = cur {
                guard seen.insert(c).inserted else {
                    throw AgentError("\"\(n.name)\" has been moved in a way that conflicts with this change. Nothing was changed.")
                }
                cur = doc.nodes.parent(of: c)
            }
        }
        for id in target.nodes.changes(since: doc.nodes) {
            if let p = doc.nodes.parent(of: id) { parents.insert(p) }
            if doc.nodes.kind(of: id)?.isContainer == true { parents.insert(id) }
        }
        for p in parents {
            let list = doc.nodes.children(of: p)
            var seen = Set<UUID>()
            let good = list.filter { doc.nodes.parent(of: $0) == p && seen.insert($0).inserted }
            if good != list { doc.nodes[p]?.childIDs = good }
        }
        var rooted = Set<UUID>()
        for i in doc.pages.indices {
            let good = doc.pages[i].rootIDs.filter { doc.nodes.contains($0) && doc.nodes.parent(of: $0) == nil && rooted.insert($0).inserted }
            if good != doc.pages[i].rootIDs { doc.pages[i].rootIDs = good }
        }
        // `ids` come in no particular order; put strays back in the order they paint in.
        for id in target.sortedByZ(ids.filter { doc.nodes.contains($0) }) {
            if let p = doc.nodes.parent(of: id) {
                if !doc.nodes.children(of: p).contains(id) { doc.nodes[p]?.childIDs.append(id) }
            } else if !rooted.contains(id) {
                let page = target.pageIndex(containing: id).flatMap { doc.pageIndex(of: target.pages[$0].id) } ?? 0
                doc.pages[page].rootIDs.append(id)
                rooted.insert(id)
            }
        }
    }

    /// Layers put into a parent that has moved meanwhile move along with it.
    private static func followParents(_ ids: [UUID], base: DesignDocument, target: DesignDocument, in doc: inout DesignDocument) {
        let added = Set(ids.filter { base.nodes[$0] == nil && target.nodes[$0] != nil })
        for id in added {
            guard let p = target.nodes.parent(of: id), !added.contains(p), let there = target.nodes[p], let here = doc.nodes[p],
                  there.kind != .group else { continue }
            let dx = here.x - there.x, dy = here.y - there.y
            if dx != 0 || dy != 0 { doc.translate(id, dx: dx, dy: dy) }
        }
    }
}
