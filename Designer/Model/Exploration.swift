import CoreGraphics
import Foundation

/// Trying several directions for one design side by side. An option is a top-level copy that
/// remembers what it is an alternative to (`Node.variationOf`); in the end one of them takes the
/// original's place, and the original keeps its identity, so links and instances survive.
nonisolated enum Exploration {
    /// The original an option was made from, if both are still on the same page.
    static func original(of option: UUID, in doc: DesignDocument) -> UUID? {
        guard let o = doc.nodes[option]?.variationOf, doc.nodes.parent(of: option) == nil, doc.nodes.contains(o),
              let page = doc.pageIndex(containing: option), doc.pageIndex(containing: o) == page else { return nil }
        return o
    }

    /// The alternatives to a layer, left to right.
    static func options(of original: UUID, in doc: DesignDocument) -> [UUID] {
        guard let page = doc.pageIndex(containing: original) else { return [] }
        return doc.pages[page].rootIDs.filter { doc.nodes[$0]?.variationOf == original }
            .sorted { (doc.nodes[$0]!.x, doc.nodes[$0]!.y) < (doc.nodes[$1]!.x, doc.nodes[$1]!.y) }
    }

    /// The original and options a layer belongs to: being one of them, or inside one.
    static func family(of id: UUID, in doc: DesignDocument) -> (member: UUID, original: UUID, options: [UUID])? {
        for a in [id] + doc.ancestors(of: id) {
            if let o = original(of: a, in: doc) { return (a, o, options(of: o, in: doc)) }
            let all = options(of: a, in: doc)
            if !all.isEmpty { return (a, a, all) }
        }
        return nil
    }

    /// Adds a copy of `original` for each name, in a row to the right of everything beside it.
    static func add(_ names: [String], to original: UUID, in doc: inout DesignDocument) throws -> [UUID] {
        guard let o = doc.nodes[original], let page = doc.pageIndex(containing: original) else { throw AgentError("That layer is gone.") }
        guard o.kind.isContainer else { throw AgentError("\"\(o.name)\" is a \(o.kind.rawValue). Options are made of frames and groups.") }
        guard !o.isInstanceLayer else { throw AgentError("\"\(o.name)\" is inside an instance. Explore its main component instead.") }
        let box = doc.visualBounds(original)
        var x = doc.pages[page].rootIDs.map { doc.visualBounds($0) }.filter { $0.minY < box.maxY && $0.maxY > box.minY }.map(\.maxX).max() ?? box.maxX
        var made: [UUID] = []
        for name in names {
            guard let clone = doc.cloneSubtree(original) else { continue }
            for n in clone.nodes { doc.nodes[n.id] = n }
            if o.isMainComponent {
                // The alternative to a component is a plain frame until it is kept.
                doc.nodes[clone.root]?.isComponent = nil
                doc.nodes[clone.root]?.clearVariantMeta()
                for (a, b) in zip(o.childIDs, doc.nodes.children(of: clone.root)) { Components.instantiateClonedMains(original: a, clone: b, in: &doc) }
            } else { Components.instantiateClonedMains(original: original, clone: clone.root, in: &doc) }
            guard var root = doc.nodes[clone.root] else { continue }
            root.name = "\(o.name) — \(name)"
            root.variationOf = original
            root.flowStart = nil
            root.layoutSizing = o.parentID == nil ? root.layoutSizing : pinned(root.layoutSizing)
            doc.insert(root, parent: nil, pageIndex: page)
            let gap = max(80, (box.width * 0.1).rounded())
            doc.translate(root.id, dx: (x + gap - box.minX).rounded(), dy: 0)
            x += gap + box.width
            made.append(root.id)
        }
        return made
    }

    /// Filling only means something in the parent the original sits in.
    private static func pinned(_ s: LayoutSizing?) -> LayoutSizing? {
        guard var s else { return nil }
        if s.horizontal == .fill { s.horizontal = .fixed }
        if s.vertical == .fill { s.vertical = .fixed }
        s.absolute = false
        return s
    }

    /// Puts an option in the original's place and removes the other options. The original layer
    /// stays, with the option's look and contents.
    @discardableResult
    static func keep(_ option: UUID, in doc: inout DesignDocument) throws -> UUID {
        guard let id = original(of: option, in: doc), let old = doc.nodes[id], var new = doc.nodes[option] else {
            throw AgentError("That isn't an option of anything on its page any more.")
        }
        for other in options(of: id, in: doc) where other != option { doc.delete(other) }
        doc.translate(option, dx: old.x - new.x, dy: old.y - new.y)
        for c in doc.nodes.children(of: id) {
            for d in doc.descendants(of: c) { doc.nodes[d] = nil }
            doc.nodes[c] = nil
        }
        let children = doc.nodes.children(of: option)
        doc.detach(option)
        doc.nodes[option] = nil
        for c in children { doc.nodes[c]?.parentID = id }
        new.id = id; new.parentID = old.parentID; new.childIDs = children
        new.x = old.x; new.y = old.y
        new.name = old.name
        new.variationOf = old.variationOf
        new.isComponent = old.isComponent; new.componentProps = old.componentProps; new.boundProps = old.boundProps
        new.isComponentSet = old.isComponentSet; new.variantProperties = old.variantProperties; new.variantValues = old.variantValues
        new.flowStart = old.flowStart; new.exports = old.exports; new.constraints = old.constraints
        new.usageNote = old.usageNote; new.codeLink = old.codeLink
        new.isLocked = old.isLocked
        if old.parentID != nil { new.layoutSizing = old.layoutSizing }
        doc.nodes[id] = new
        doc.refreshGroups(from: id)
        return id
    }

    // MARK: Mixing

    /// The layer of `target` that plays the part `id` plays in `root`: the same path of names and
    /// places, or else the only one of its name and kind.
    static func counterpart(of id: UUID, in root: UUID, within target: UUID, _ doc: DesignDocument) -> UUID? {
        if id == root { return target }
        var path = [id]
        while let p = doc.nodes.parent(of: path.last!), p != root { path.append(p) }
        var at: UUID? = target, from = root
        for step in path.reversed() {
            at = at.flatMap { SimilarLayers.match(step, of: from, among: doc.nodes.children(of: $0), doc) }
            from = step
        }
        if let at { return at }
        guard let n = doc.nodes[id] else { return nil }
        let named = doc.descendants(of: target).filter { doc.nodes[$0]?.name == n.name && doc.nodes[$0]?.kind == n.kind }
        return named.count == 1 ? named[0] : nil
    }

    /// Copies a layer of one option into another, over `replacing` or the layer in the same role.
    /// Without either it goes to the same place in the target. Returns the copy.
    @discardableResult
    static func take(_ layer: UUID, into target: UUID, replacing: UUID? = nil, in doc: inout DesignDocument) throws -> UUID {
        guard let n = doc.nodes[layer], let t = doc.nodes[target], t.kind == .frame else { throw AgentError("Take a layer into a frame.") }
        guard let source = ([layer] + doc.ancestors(of: layer)).last, source != layer else { throw AgentError("Take a layer from inside a design, not the whole design.") }
        guard !doc.isAncestor(target, of: layer), layer != target, !doc.isAncestor(layer, of: target) else { throw AgentError("That layer is already in \"\(t.name)\".") }
        let root = family(of: layer, in: doc)?.member ?? source
        let slot = replacing ?? counterpart(of: layer, in: root, within: target, doc)
        guard let clone = doc.cloneSubtree(layer) else { throw AgentError("Couldn't copy \"\(n.name)\".") }
        for c in clone.nodes { doc.nodes[c.id] = c }
        Components.instantiateClonedMains(original: layer, clone: clone.root, in: &doc)
        // A layer of an instance copied out of it is a plain layer.
        if doc.nodes[clone.root]?.isInstanceLayer == true {
            for id in [clone.root] + doc.descendants(of: clone.root) { doc.nodes[id]?.sourceID = nil; doc.nodes[id]?.overrides = nil }
        }
        guard let page = doc.pageIndex(containing: target) else { throw AgentError("That frame is gone.") }
        if let slot, let old = doc.nodes[slot], slot != target {
            guard doc.isAncestor(target, of: slot) else { throw AgentError("\"\(old.name)\" isn't in \"\(t.name)\".") }
            guard !old.isInstanceLayer else { throw AgentError("\"\(old.name)\" is inside an instance; its layers can't be replaced.") }
            let index = doc.siblings(of: slot).firstIndex(of: slot)
            let parent = old.parentID
            doc.delete(slot)
            guard parent.map({ doc.nodes.contains($0) }) ?? true else { throw AgentError("Replacing \"\(old.name)\" would empty its group.") }
            doc.insert(doc.nodes[clone.root]!, parent: parent, pageIndex: page, at: index)
            let now = doc.nodes[clone.root]!
            doc.translate(clone.root, dx: old.x - now.x, dy: old.y - now.y)
        } else {
            let from = doc.nodes[root] ?? n
            doc.insert(doc.nodes[clone.root]!, parent: target, pageIndex: page)
            doc.translate(clone.root, dx: t.x - from.x, dy: t.y - from.y)
        }
        doc.refreshGroups(from: clone.root)
        return clone.root
    }
}
