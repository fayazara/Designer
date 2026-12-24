import CoreGraphics
import Foundation

/// Who made a change an agent is told about.
nonisolated enum AgentChangeAuthor: String { case user, agent = "another agent" }

/// One layer, page or style someone else changed, in the words agents read layers in.
nonisolated struct AgentChange {
    enum Kind: String { case added, removed, changed }
    var id: UUID
    var kind: Kind
    var type: String
    var name: String
    /// Names of the layers around it, outermost first.
    var path: String
    /// Property → its value before and after.
    var properties: [String: (from: JSONValue, to: JSONValue)] = [:]
    var by: AgentChangeAuthor
}

/// Collects what others changed between an agent's calls. The person redoing an agent's work by
/// hand is the clearest feedback it can get, so it has to be able to see it.
struct AgentChangeLog {
    private(set) var changes: [UUID: AgentChange] = [:]
    private var order: [UUID] = []
    /// Layers that changed beyond the ones described here.
    private(set) var omitted = 0
    /// Something was added since the agent was last told there is something to see.
    private(set) var hasNews = false

    static let limit = 300

    var isEmpty: Bool { changes.isEmpty && omitted == 0 }
    var ordered: [AgentChange] { order.compactMap { changes[$0] } }

    mutating func add(from old: DesignDocument, to new: DesignDocument, by author: AgentChangeAuthor) {
        for change in Self.diff(from: old, to: new, by: author, limit: Self.limit, omitted: &omitted) { merge(change) }
    }

    /// Two changes to one layer read as one, from the first state to the last.
    private mutating func merge(_ next: AgentChange) {
        hasNews = true
        guard var known = changes[next.id] else {
            changes[next.id] = next
            order.append(next.id)
            return
        }
        switch (known.kind, next.kind) {
        case (.added, .removed), (.removed, .added):
            changes[next.id] = nil
            order.removeAll { $0 == next.id }
            return
        case (.added, _): known.name = next.name; known.path = next.path
        case (_, .removed): known = next
        default:
            for (key, value) in next.properties {
                let from = known.properties[key]?.from ?? value.from
                known.properties[key] = from == value.to ? nil : (from, value.to)
            }
            known.name = next.name; known.path = next.path; known.by = next.by
            if known.properties.isEmpty {
                changes[next.id] = nil
                order.removeAll { $0 == next.id }
                return
            }
        }
        changes[next.id] = known
    }

    mutating func clear() { self = AgentChangeLog() }

    /// One line saying there is something to look at, once per batch of news.
    mutating func notice() -> String? {
        defer { hasNews = false }
        guard hasNews, !isEmpty else { return nil }
        let all = ordered
        let shown = all.prefix(5).map { c -> String in
            switch c.kind {
            case .added: "added \"\(c.name)\""
            case .removed: "removed \"\(c.name)\""
            case .changed: "\"\(c.name)\" (\(c.properties.keys.sorted().prefix(4).joined(separator: ", ")))"
            }
        }
        let who = Set(all.map(\.by)) == [.agent] ? "Another agent" : all.contains { $0.by == .agent } ? "The user and another agent" : "The user"
        let more = all.count + omitted - shown.count
        return "\(who) changed the document since you last looked: \(shown.joined(separator: "; "))\(more > 0 ? "; and \(more) more" : ""). get_changes shows the values. Keep these edits unless asked otherwise."
    }

    // MARK: Comparing

    /// What differs, leaving out what only follows from something else: layers carried along by
    /// their parent, sizes and places auto layout works out, and instances following their main.
    static func diff(from old: DesignDocument, to new: DesignDocument, by author: AgentChangeAuthor, limit: Int, omitted: inout Int) -> [AgentChange] {
        var out: [AgentChange] = []
        let ids = new.nodes.changes(since: old.nodes)
        if !ids.isEmpty {
            let changed = Set(ids)
            let mine = ids.filter { !isConsequence($0, changed, old, new) }
            let kept = mine.prefix(limit)
            omitted += mine.count - kept.count
            let inNew = new.sortedByZ(kept.filter { new.nodes.contains($0) })
            let refs = kept.isEmpty ? (AgentRefs(DesignDocument()), AgentRefs(DesignDocument())) : (AgentRefs(old), AgentRefs(new))
            for id in inNew + kept.filter({ !new.nodes.contains($0) }) {
                if let c = compare(id, old, new, refs, by: author) { out.append(c) }
            }
        }
        if old.pages != new.pages { out += pages(old, new, by: author) }
        if old.styles != new.styles {
            out += styles(old.styles.colors, new.styles.colors, type: "color style", by: author) { $0.name }
            out += styles(old.styles.texts, new.styles.texts, type: "text style", by: author) { $0.name }
            out += styles(old.styles.effects, new.styles.effects, type: "effect style", by: author) { $0.name }
        }
        if old.variables != new.variables {
            out += styles(old.variables.collections, new.variables.collections, type: "variable collection", by: author) { $0.name }
            out += styles(old.variables.variables, new.variables.variables, type: "variable", by: author) { $0.name }
        }
        if old.brief != new.brief {
            var c = AgentChange(id: new.documentID, kind: .changed, type: "brief", name: "Brief", path: "", by: author)
            c.properties["text"] = (.optional(old.brief), .optional(new.brief))
            out.append(c)
        }
        return out
    }

    private static func isConsequence(_ id: UUID, _ changed: Set<UUID>, _ old: DesignDocument, _ new: DesignDocument) -> Bool {
        guard let a = old.nodes[id], let b = new.nodes[id] else {
            // Added or removed with its parent: the parent stands for it.
            guard let parent = (new.nodes[id] ?? old.nodes[id])?.parentID else { return false }
            return old.nodes.contains(id) ? !new.nodes.contains(parent) : !old.nodes.contains(parent)
        }
        if b.isInstanceLayer, let source = b.sourceID, changed.contains(source) { return true }
        if a.parentID == b.parentID {
            var moved = b
            moved.x = a.x; moved.y = a.y
            if moved == a {
                guard let p = b.parentID, let pa = old.nodes[p], let pb = new.nodes[p] else { return false }
                if pb.autoLayout != nil, b.layoutSizing?.absolute != true { return true }
                return abs((b.x - a.x) - (pb.x - pa.x)) < 0.01 && abs((b.y - a.y) - (pb.y - pa.y)) < 0.01
            }
        }
        return false
    }

    private static func path(_ id: UUID, _ doc: DesignDocument) -> String {
        doc.ancestors(of: id).reversed().compactMap { doc.nodes[$0]?.name }.joined(separator: " / ")
    }

    private static func compare(_ id: UUID, _ old: DesignDocument, _ new: DesignDocument, _ refs: (AgentRefs, AgentRefs), by: AgentChangeAuthor) -> AgentChange? {
        guard let b = new.nodes[id] else {
            guard let a = old.nodes[id] else { return nil }
            return AgentChange(id: id, kind: .removed, type: a.kind.rawValue, name: a.name, path: path(id, old), by: by)
        }
        guard let a = old.nodes[id] else {
            return AgentChange(id: id, kind: .added, type: b.kind.rawValue, name: b.name, path: path(id, new), by: by)
        }
        var props: [String: (from: JSONValue, to: JSONValue)] = [:]
        var from = AgentNodeCodec.describe(id, in: old, refs: refs.0)?.objectValue ?? [:]
        var to = AgentNodeCodec.describe(id, in: new, refs: refs.1)?.objectValue ?? [:]
        var skip: Set<String> = ["id", "type", "children", "absoluteX", "absoluteY", "componentName"]
        if let p = b.parentID, new.nodes[p]?.autoLayout != nil, a.parentID == b.parentID, b.layoutSizing?.absolute != true { skip.formUnion(["x", "y"]) }
        let sizing = b.layoutSizing ?? LayoutSizing()
        if sizing.horizontal != .fixed || (b.kind == .text && b.textStyle?.sizing == .autoWidth) { skip.insert("width") }
        if sizing.vertical != .fixed || (b.kind == .text && b.textStyle?.sizing != .fixedSize) { skip.insert("height") }
        if b.kind == .group, a.childIDs != b.childIDs { skip.formUnion(["x", "y", "width", "height"]) }
        for k in skip { from[k] = nil; to[k] = nil }
        for k in Set(from.keys).union(to.keys) where from[k] != to[k] { props[k] = (from[k] ?? .null, to[k] ?? .null) }
        if a.parentID != b.parentID {
            func name(_ p: UUID?, _ d: DesignDocument) -> JSONValue { .string(p.flatMap { d.nodes[$0]?.name } ?? "page") }
            props["parent"] = (name(a.parentID, old), name(b.parentID, new))
        }
        let shared = Set(a.childIDs).intersection(b.childIDs)
        let before = a.childIDs.filter(shared.contains), after = b.childIDs.filter(shared.contains)
        if before != after {
            props["childOrder"] = (.array(before.map { .string(old.nodes[$0]?.name ?? "") }), .array(after.map { .string(new.nodes[$0]?.name ?? "") }))
        }
        guard !props.isEmpty else { return nil }
        return AgentChange(id: id, kind: .changed, type: b.kind.rawValue, name: b.name, path: path(id, new), properties: props, by: by)
    }

    private static func pages(_ old: DesignDocument, _ new: DesignDocument, by: AgentChangeAuthor) -> [AgentChange] {
        var out: [AgentChange] = []
        func change(_ p: Page, _ kind: AgentChange.Kind) -> AgentChange { AgentChange(id: p.id, kind: kind, type: "page", name: p.name, path: "", by: by) }
        for p in new.pages {
            guard let was = old.pages.first(where: { $0.id == p.id }) else { out.append(change(p, .added)); continue }
            var c = change(p, .changed)
            if was.name != p.name { c.properties["name"] = (.string(was.name), .string(p.name)) }
            if was.background != p.background { c.properties["background"] = (.string("#" + was.background.hex), .string("#" + p.background.hex)) }
            if !c.properties.isEmpty { out.append(c) }
        }
        for p in old.pages where !new.pages.contains(where: { $0.id == p.id }) { out.append(change(p, .removed)) }
        return out
    }

    private static func styles<T: Codable & Identifiable & Equatable>(_ old: [T], _ new: [T], type: String, by: AgentChangeAuthor,
                                                                      name: (T) -> String) -> [AgentChange] where T.ID == UUID {
        guard old != new else { return [] }
        let refs = AgentRefs(DesignDocument())
        let was = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let now = Set(new.map(\.id))
        var out: [AgentChange] = []
        for s in new {
            guard let before = was[s.id] else { out.append(AgentChange(id: s.id, kind: .added, type: type, name: name(s), path: "", by: by)); continue }
            guard before != s, let a = (try? JSONValue.from(before))?.objectValue, let b = (try? JSONValue.from(s))?.objectValue else { continue }
            var c = AgentChange(id: s.id, kind: .changed, type: type, name: name(s), path: "", by: by)
            for k in Set(a.keys).union(b.keys) where a[k] != b[k] {
                c.properties[k] = (a[k].map { AgentNodeCodec.present($0, key: k, refs: refs) } ?? .null, b[k].map { AgentNodeCodec.present($0, key: k, refs: refs) } ?? .null)
            }
            out.append(c)
        }
        for s in old where !now.contains(s.id) { out.append(AgentChange(id: s.id, kind: .removed, type: type, name: name(s), path: "", by: by)) }
        return out
    }
}
