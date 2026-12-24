import CoreGraphics
import Foundation

/// Finds the other cards when one card was edited, and makes the same edit on them.
///
/// Layers are similar when they play the same part in things that repeat: the title of each card
/// in a list, the button on each screen. A change carries over only where the other layer had the
/// same value before, so what was different on purpose stays different.
nonisolated enum SimilarLayers {
    // MARK: Matching

    /// "Card 12" and "Card copy" → "card"
    static func base(_ name: String) -> String {
        name.lowercased().replacingOccurrences(of: #"([\s_-]*(copy|\d+))+$"#, with: "", options: .regularExpression)
    }

    /// Is `b` a repetition of `a`: the same thing by name, or built of the same pieces?
    private static func repeats(_ a: UUID, _ b: UUID, _ doc: DesignDocument) -> Bool {
        guard a != b, let x = doc.nodes[a], let y = doc.nodes[b], x.kind == y.kind, x.booleanOp == y.booleanOp else { return false }
        if let m = x.componentID, m == y.componentID { return true }
        let sameName = !base(x.name).isEmpty && base(x.name) == base(y.name)
        if x.childIDs.isEmpty || y.childIDs.isEmpty {
            guard x.childIDs.isEmpty, y.childIDs.isEmpty, sameName else { return false }
            return x.kind == .text || (abs(x.width - y.width) <= 1 && abs(x.height - y.height) <= 1)
        }
        let kindsX = x.childIDs.map { doc.nodes.kind(of: $0) }, kindsY = y.childIDs.map { doc.nodes.kind(of: $0) }
        if kindsX == kindsY, sameName || kindsX.count >= 2 { return true }
        guard sameName else { return false }
        // One more or one less layer in it, as when it was just edited.
        return abs(kindsX.count - kindsY.count) <= 1 && !Set(kindsX).isDisjoint(with: Set(kindsY))
    }

    /// The child among `candidates` that stands where `id` stands among the children of `parent`.
    static func match(_ id: UUID, of parent: UUID, among candidates: [UUID], _ doc: DesignDocument) -> UUID? {
        guard let n = doc.nodes[id] else { return nil }
        let own = doc.nodes.children(of: parent)
        func isSame(_ c: UUID) -> Bool { doc.nodes[c]?.name == n.name && doc.nodes[c]?.kind == n.kind }
        let named = candidates.filter(isSame), mine = own.filter(isSame)
        if let i = mine.firstIndex(of: id), named.count == mine.count { return named[i] }
        guard let i = own.firstIndex(of: id) else { return nil }
        if candidates.indices.contains(i), doc.nodes.kind(of: candidates[i]) == n.kind { return candidates[i] }
        let sameKind = candidates.filter { doc.nodes.kind(of: $0) == n.kind }
        return sameKind.count == 1 && own.filter({ doc.nodes.kind(of: $0) == n.kind }).count == 1 ? sameKind[0] : nil
    }

    /// Every layer that plays the part of `id`, itself first.
    static func family(of id: UUID, in doc: DesignDocument) -> [UUID] {
        guard doc.nodes.contains(id) else { return [] }
        var out = [id], seen: Set<UUID> = [id]
        func add(_ c: UUID, siblings: [UUID]) {
            if seen.insert(c).inserted { out.append(c) }
            for s in siblings where !seen.contains(s) && repeats(c, s, doc) { seen.insert(s); out.append(s) }
        }
        guard let parent = doc.nodes.parent(of: id) else {
            add(id, siblings: doc.siblings(of: id))
            return out
        }
        for p in family(of: parent, in: doc) {
            let kids = doc.nodes.children(of: p)
            if p == parent { add(id, siblings: kids) } else if let c = match(id, of: parent, among: kids, doc) { add(c, siblings: kids) }
        }
        return out
    }

    /// The outermost layer around `id` that repeats: the whole card.
    static func repeated(around id: UUID, in doc: DesignDocument) -> UUID? {
        ([id] + doc.ancestors(of: id)).last { a in doc.siblings(of: a).contains { repeats(a, $0, doc) } }
    }

    // MARK: What was just edited

    struct Edit {
        var before: DesignDocument
        /// The card that was edited.
        var root: UUID
        /// Its layers that were changed, added or removed.
        var ids: [UUID]
    }

    /// The edits someone just made to one repeated thing, told from the documents before each of
    /// the last steps. Stops at the last step that was about something else.
    static func lastEdit(in doc: DesignDocument, history: [DesignDocument], near selection: Set<UUID>) -> Edit? {
        var root: UUID?
        var before: DesignDocument?
        var after = doc
        for old in history.reversed() {
            let changed = after.nodes.changes(since: old.nodes).filter { matters($0, old, after) }
            defer { after = old }
            // A step that only moved the selection or touched a style.
            if changed.isEmpty { continue }
            if root == nil {
                let around = changed.compactMap { id in repeated(around: old.nodes.contains(id) ? id : after.nodes.parent(of: id) ?? id, in: old) }
                guard let r = around.first, old.nodes.contains(r), doc.nodes.contains(r) else { return nil }
                root = r
            }
            guard let root, old.nodes.contains(root), changed.allSatisfy({ inside($0, root, old) || inside($0, root, after) }) else { break }
            before = old
        }
        guard let root, let before else { return nil }
        if !selection.isEmpty, !selection.contains(where: { inside($0, root, doc) || doc.isAncestor($0, of: root) }) { return nil }
        let ids = doc.nodes.changes(since: before.nodes).filter { matters($0, before, doc) && (inside($0, root, before) || inside($0, root, doc)) }
        return ids.isEmpty ? nil : Edit(before: before, root: root, ids: ids)
    }

    private static func inside(_ id: UUID, _ root: UUID, _ doc: DesignDocument) -> Bool { id == root || doc.isAncestor(root, of: id) }

    /// Leaves out layers that only moved or grew because of something else.
    private static func matters(_ id: UUID, _ old: DesignDocument, _ new: DesignDocument) -> Bool {
        guard let a = old.nodes[id], let b = new.nodes[id] else { return true }
        return !delta(a, b, old, new).isEmpty
    }

    // MARK: Changes

    /// Never carried over: identity, and what tells the repetitions apart.
    private static let personal: Set<String> = ["id", "name", "parentID", "childIDs", "x", "y", "width", "height", "sourceID", "overrides", "syncedMainSize", "componentScale",
                                                "importedGlyphs", "variationOf", "interactions", "flowStart", "componentID", "isComponent", "path"]

    /// A layer's properties without the ids of its paints and effects.
    private static func properties(_ n: Node) -> [String: JSONValue] {
        func plain(_ v: JSONValue) -> JSONValue {
            switch v {
            case .object(let o): .object(o.filter { $0.key != "id" }.mapValues(plain))
            case .array(let a): .array(a.map(plain))
            default: v
            }
        }
        return ((try? JSONValue.from(n))?.objectValue ?? [:]).mapValues(plain)
    }

    private struct Delta {
        var keys: [String] = []
        var move = CGPoint.zero
        var width = false, height = false
        var isEmpty: Bool { keys.isEmpty && move == .zero && !width && !height }
    }

    private static func place(_ n: Node, _ doc: DesignDocument) -> CGPoint {
        guard let p = n.parentID.flatMap({ doc.nodes[$0] }) else { return CGPoint(x: n.x, y: n.y) }
        return CGPoint(x: n.x - p.x, y: n.y - p.y)
    }

    private static func delta(_ a: Node, _ b: Node, _ old: DesignDocument, _ new: DesignDocument) -> Delta {
        var d = Delta()
        let x = properties(a), y = properties(b)
        d.keys = Set(x.keys).union(y.keys).filter { !personal.contains($0) && x[$0] != y[$0] }.sorted()
        if b.kind == .group { return d }
        let flows = b.parentID.flatMap { new.nodes[$0]?.autoLayout } != nil && b.layoutSizing?.absolute != true
        // Where a whole card sits is its own business.
        if !flows, a.parentID == b.parentID, a.parentID != nil {
            let p = place(a, old), q = place(b, new)
            if abs(p.x - q.x) > 0.01 || abs(p.y - q.y) > 0.01 { d.move = CGPoint(x: q.x - p.x, y: q.y - p.y) }
        }
        let s = b.layoutSizing ?? LayoutSizing()
        let ownWidth = s.horizontal == .fixed && !(b.kind == .text && b.textStyle?.sizing == .autoWidth)
        let ownHeight = s.vertical == .fixed && !(b.kind == .text && b.textStyle?.sizing != .fixedSize)
        d.width = ownWidth && abs(a.width - b.width) > 0.01
        d.height = ownHeight && abs(a.height - b.height) > 0.01
        return d
    }

    struct Outcome {
        var document: DesignDocument
        /// The layers that were given the change.
        var changed: [UUID] = []
        /// Layers whose own value was different before, so it stays: name and property.
        var kept: [String] = []
        var properties: Set<String> = []
    }

    /// Makes the edit on everything similar. `force` names properties to copy as they are now,
    /// whatever the others had.
    static func carry(_ edit: Edit, onto doc: DesignDocument, force: Set<String> = []) -> Outcome {
        var out = Outcome(document: doc)
        let old = edit.before
        let mine = Set(edit.ids)
        var touched = Set<UUID>()

        for id in edit.ids {
            if let b = doc.nodes[id], old.nodes.contains(id) {
                let a = old.nodes[id]!
                var d = delta(a, b, old, doc)
                if !force.isEmpty { d = Delta(); d.keys = force.subtracting(["width", "height"]).sorted(); d.width = force.contains("width"); d.height = force.contains("height") }
                guard !d.isEmpty else { continue }
                let was = properties(a), full = (try? JSONValue.from(b))?.objectValue ?? [:]
                for t in family(of: id, in: old) where t != id && !mine.contains(t) {
                    guard let now = out.document.nodes[t], let then = old.nodes[t] else { continue }
                    // Instances follow their main by themselves.
                    if let source = then.sourceID, source == id || mine.contains(source) { continue }
                    let theirs = properties(then)
                    guard var json = (try? JSONValue.from(now))?.objectValue else { continue }
                    var did: [String] = []
                    for k in d.keys {
                        guard !force.isEmpty || theirs[k] == was[k] else { out.kept.append("\"\(now.name)\" (\(k))"); continue }
                        if properties(now)[k] == properties(b)[k] { continue }
                        json[k] = full[k]
                        did.append(k)
                    }
                    guard var n = did.isEmpty ? now : try? JSONValue.object(json).decode(Node.self) else { continue }
                    if !force.isEmpty, n.variableBindings != nil || b.variableBindings != nil {
                        // What is copied brings the variables it follows.
                        func isCopied(_ key: String) -> Bool { VariableSlot(key).map { force.contains(property(of: $0)) } ?? false }
                        var all = (n.variableBindings ?? [:]).filter { !isCopied($0.key) }
                        all.merge((b.variableBindings ?? [:]).filter { isCopied($0.key) }) { _, new in new }
                        n.variableBindings = all.isEmpty ? nil : all
                    }
                    let sameWidth = abs(then.width - a.width) < 0.01, sameHeight = abs(then.height - a.height) < 0.01
                    let w = d.width && (sameWidth || !force.isEmpty) ? b.width : n.width
                    let h = d.height && (sameHeight || !force.isEmpty) ? b.height : n.height
                    let before = n
                    if w != n.width || h != n.height {
                        AutoLayoutEngine.setSizeKeepingTopLeft(&n, width: w, height: h)
                        if n.isPathBased, let p = n.path { n.path = scaled(p, before, n) }
                        did.append("size")
                    }
                    if n.kind == .text { TextLayout.fit(&n) }
                    let p = place(a, old), q = place(then, old)
                    let moves = d.move != .zero && abs(p.x - q.x) < 0.5 && abs(p.y - q.y) < 0.5
                    if moves { did.append("position") }
                    guard !did.isEmpty else { continue }
                    out.document.nodes[t] = n
                    if n.kind == .frame, before.width != n.width || before.height != n.height { ConstraintEngine.reflow(frame: t, from: before, in: &out.document) }
                    if moves { out.document.translate(t, dx: d.move.x, dy: d.move.y) }
                    out.document.refreshGroups(from: t)
                    if touched.insert(t).inserted { out.changed.append(t) }
                    out.properties.formUnion(did)
                }
            } else if force.isEmpty, let made = doc.nodes[id], let parent = made.parentID, old.nodes.contains(parent), doc.nodes.contains(parent) {
                // Added: a copy goes to the same place in each of the others.
                let index = doc.nodes.children(of: parent).firstIndex(of: id)
                for t in family(of: parent, in: old) where t != parent && out.document.nodes[t]?.kind.isContainer == true && out.document.nodes[t]?.isInstanceLayer != true && out.document.nodes[t]?.isInstance != true {
                    guard let clone = doc.cloneSubtree(id), let page = out.document.pageIndex(containing: t), let from = doc.nodes[parent], let to = out.document.nodes[t] else { continue }
                    for n in clone.nodes { out.document.nodes[n.id] = n }
                    out.document.insert(out.document.nodes[clone.root]!, parent: t, pageIndex: page, at: index)
                    Components.instantiateClonedMains(original: id, clone: clone.root, in: &out.document)
                    out.document.translate(clone.root, dx: to.x - from.x, dy: to.y - from.y)
                    out.document.refreshGroups(from: t)
                    out.changed.append(clone.root)
                    out.properties.insert("added \"\(made.name)\"")
                }
            } else if force.isEmpty, !doc.nodes.contains(id), let gone = old.nodes[id], let parent = gone.parentID, doc.nodes.contains(parent) {
                for t in family(of: id, in: old) where t != id && !mine.contains(t) && out.document.nodes[t] != nil && out.document.nodes[t]?.isInstanceLayer != true {
                    if let p = out.document.nodes.parent(of: t) { out.changed.append(p) }
                    out.document.delete(t)
                    out.properties.insert("removed \"\(gone.name)\"")
                }
            }
        }
        return out
    }

    /// The stored names of properties given in an agent's words.
    static func stored(_ names: [String]) -> Set<String> {
        let alias = ["fill": "fills", "color": "fills", "stroke": "strokes", "strokewidth": "strokes", "gap": "autoLayout", "padding": "autoLayout", "layout": "autoLayout",
                     "font": "textStyle", "fontsize": "textStyle", "fontweight": "textStyle", "fontfamily": "textStyle", "lineheight": "textStyle", "letterspacing": "textStyle", "textalign": "textStyle",
                     "shadow": "shadows", "effects": "shadows", "sizing": "layoutSizing", "visible": "isVisible"]
        let known = ["fills", "strokes", "strokeSides", "autoLayout", "textStyle", "shadows", "layoutSizing", "isVisible", "cornerRadius", "opacity", "text", "width", "height",
                     "constraints", "layerBlur", "backgroundBlur", "blendMode", "rotation", "clipsContent", "textRuns", "layoutGrids"]
        return Set(names.compactMap { n in alias[n.lowercased()] ?? known.first { $0.caseInsensitiveCompare(n) == .orderedSame } })
    }

    /// The stored property a variable slot belongs to.
    private static func property(of slot: VariableSlot) -> String {
        switch slot {
        case .fill: "fills"
        case .stroke, .strokeWidth: "strokes"
        case .gap, .paddingTop, .paddingRight, .paddingBottom, .paddingLeft: "autoLayout"
        case .cornerRadius: "cornerRadius"
        case .fontSize: "textStyle"
        case .opacity: "opacity"
        }
    }

    private static func scaled(_ path: VectorPath, _ before: Node, _ after: Node) -> VectorPath {
        var p = path
        let sx = before.width > 0.0001 ? after.width / before.width : 1, sy = before.height > 0.0001 ? after.height / before.height : 1
        p.points = p.points.map { $0.scaled(sx: sx, sy: sy) }
        return p
    }
}
