import CoreGraphics
import Foundation

// Figma-style components. A main component is a frame flagged `isComponent`. An instance is a
// frame whose `componentID` names the main; its layers are real nodes (so rendering, hit testing
// and export need no special cases) that mirror the main's layers, each carrying a `sourceID`
// that names the layer it mirrors. Whenever a main changes, `Components.sync` rewrites every
// instance from it, keeping what the instance overrides.

/// The properties of an instance's layer that survive a sync from the main.
nonisolated enum OverrideKey: String, Codable, CaseIterable, Sendable {
    case fills, strokes, text, visible, effects, component
}

extension Node {
    nonisolated var isMainComponent: Bool { kind == .frame && isComponent == true }
    nonisolated var isInstance: Bool { kind == .frame && componentID != nil }
    /// A layer inside an instance that mirrors a layer of the main.
    nonisolated var isInstanceLayer: Bool { sourceID != nil }
    nonisolated var isComponentLike: Bool { isMainComponent || isInstance }
    nonisolated func hasOverride(_ key: OverrideKey) -> Bool { overrides?.contains(key) == true }
    nonisolated var hasOverrides: Bool { overrides?.isEmpty == false }
}

nonisolated enum Components {
    struct SyncResult {
        /// Instance roots that were rewritten.
        var touched: [UUID] = []
        /// Layers were added, removed or reordered (the layer tree changed).
        var structural = false
        var isEmpty: Bool { touched.isEmpty && !structural }
    }

    // MARK: Queries

    static func isEmpty(_ doc: DesignDocument) -> Bool { !doc.nodes.values.contains { $0.isComponent == true || $0.componentID != nil } }

    /// Whether a layer's component links are the same in both states. Nil is a layer that doesn't
    /// exist, which only matters if the other state takes part in components.
    static func sameLinks(_ a: Node?, _ b: Node?) -> Bool {
        func isPlain(_ n: Node) -> Bool {
            n.isComponent != true && n.componentID == nil && n.sourceID == nil && n.swapID == nil
                && n.isComponentSet != true && n.variantValues == nil && n.variantProperties == nil
        }
        guard let a, let b else { return (a ?? b).map(isPlain) ?? true }
        return a.isComponent == b.isComponent && a.componentID == b.componentID && a.sourceID == b.sourceID && a.swapID == b.swapID
            && a.isComponentSet == b.isComponentSet && a.variantValues == b.variantValues && a.variantProperties == b.variantProperties
            && a.componentProps == b.componentProps && a.boundProps == b.boundProps && a.overrides == b.overrides
    }

    /// The main component that is `id` or contains it.
    static func main(containing id: UUID, in doc: DesignDocument) -> UUID? {
        var cur: UUID? = id
        var steps = 0
        while let c = cur, steps < 1024 {
            steps += 1
            if doc.nodes[c]?.isMainComponent == true { return c }
            cur = doc.nodes[c]?.parentID
        }
        return nil
    }

    /// The instance that is `id` or contains it.
    static func instanceRoot(containing id: UUID, in doc: DesignDocument) -> UUID? {
        var cur: UUID? = id
        var steps = 0
        while let c = cur, steps < 1024 {
            steps += 1
            if doc.nodes[c]?.isInstance == true { return c }
            cur = doc.nodes[c]?.parentID
        }
        return nil
    }

    static func mainComponents(in doc: DesignDocument) -> [UUID] {
        var out: [UUID] = []
        for page in doc.pages {
            func walk(_ ids: [UUID]) {
                for id in ids {
                    guard let n = doc.nodes[id] else { continue }
                    if n.isMainComponent { out.append(id) }
                    walk(n.childIDs)
                }
            }
            walk(page.rootIDs)
        }
        return out
    }

    static func instances(of main: UUID, in doc: DesignDocument) -> [UUID] {
        doc.nodes.values.filter { $0.componentID == main }.map(\.id)
    }

    // MARK: Instantiating

    /// A fresh instance of `main`: a copy of its subtree with new ids, where every layer points
    /// back at the layer it copies. The root sits where the main does.
    static func makeInstance(of mainID: UUID, in doc: DesignDocument) -> (root: UUID, nodes: [Node])? {
        guard let m = doc.nodes[mainID], m.isMainComponent else { return nil }
        var out: [Node] = []
        func copy(_ src: UUID, parent: UUID?, isRoot: Bool) -> UUID {
            var n = doc.nodes[src]!
            n.id = UUID()
            n.parentID = parent
            n.isComponent = nil
            n.overrides = nil
            n.clearVariantMeta()
            if isRoot {
                n.componentID = mainID
                n.sourceID = nil
                n.name = displayName(ofMain: mainID, in: doc)
                n.syncedMainSize = CGSize(width: m.width, height: m.height)
                n.exports = []
                n.interactions = nil
                n.flowStart = nil
            } else {
                // Components nested in a component become plain mirrored layers of the instance.
                n.componentID = nil
                n.sourceID = src
                n.syncedMainSize = nil
                n.interactions = nil
            }
            let kids = n.childIDs
            n.childIDs = []
            let index = out.count
            out.append(n)
            out[index].childIDs = kids.map { copy($0, parent: n.id, isRoot: false) }
            return n.id
        }
        let root = copy(mainID, parent: m.parentID, isRoot: true)
        return (root, out)
    }

    /// After cloning a subtree (`cloneSubtree`), turns every cloned main component into an
    /// instance of the original: duplicating a main gives an instance, like Figma's ⌥-drag.
    /// `original` and `clone` are the two roots, whose children correspond by position.
    static func instantiateClonedMains(original: UUID, clone: UUID, in doc: inout DesignDocument) {
        guard let o = doc.nodes[original], doc.nodes[clone] != nil else { return }
        if o.isMainComponent {
            guard var c = doc.nodes[clone] else { return }
            c.isComponent = nil
            c.clearVariantMeta()
            c.componentID = original
            c.sourceID = nil
            c.overrides = nil
            c.exports = []
            c.syncedMainSize = CGSize(width: o.width, height: o.height)
            doc.nodes[clone] = c
            func link(_ src: UUID, _ dst: UUID) {
                guard let s = doc.nodes[src], doc.nodes[dst] != nil else { return }
                doc.nodes[dst]?.sourceID = src
                doc.nodes[dst]?.componentID = nil
                doc.nodes[dst]?.isComponent = nil
                doc.nodes[dst]?.overrides = nil
                doc.nodes[dst]?.syncedMainSize = nil
                doc.nodes[dst]?.clearVariantMeta()
                let dk = doc.nodes[dst]?.childIDs ?? []
                for (a, b) in zip(s.childIDs, dk) { link(a, b) }
            }
            let dk = doc.nodes[clone]?.childIDs ?? []
            for (a, b) in zip(o.childIDs, dk) { link(a, b) }
            return
        }
        // A duplicated component set is no longer a set once its variants became instances.
        if o.isComponentSet == true { doc.nodes[clone]?.clearVariantMeta() }
        let dk = doc.nodes[clone]?.childIDs ?? []
        for (a, b) in zip(o.childIDs, dk) { instantiateClonedMains(original: a, clone: b, in: &doc) }
    }

    /// Re-points component links of cloned nodes at their clones, for copies that take the main
    /// along (a duplicated page): `map` is old id → new id.
    static func remapLinks(in doc: inout DesignDocument, nodes ids: [UUID], map: [UUID: UUID]) {
        for id in ids {
            guard var n = doc.nodes[id] else { continue }
            if let c = n.componentID, let m = map[c] { n.componentID = m }
            if let s = n.sourceID, let m = map[s] { n.sourceID = m }
            doc.nodes[id] = n
        }
    }

    // MARK: Detaching and resetting

    /// Turns an instance into a plain frame: its layers stay as they are, the link is gone.
    static func detach(_ id: UUID, in doc: inout DesignDocument) {
        guard doc.nodes[id]?.componentID != nil else { return }
        doc.nodes[id]?.componentID = nil
        doc.nodes[id]?.syncedMainSize = nil
        doc.nodes[id]?.overrides = nil
        for d in doc.descendants(of: id) {
            doc.nodes[d]?.sourceID = nil
            doc.nodes[d]?.overrides = nil
            doc.nodes[d]?.swapID = nil
        }
    }

    /// Clears the overrides of `id` and everything under it. For an instance root this also
    /// returns it to the main's size. Run `sync` afterwards.
    static func resetOverrides(_ id: UUID, in doc: inout DesignDocument) {
        for n in [id] + doc.descendants(of: id) { doc.nodes[n]?.overrides = nil }
        if let root = doc.nodes[id], let mainID = root.componentID, let m = doc.nodes[mainID] {
            var r = root
            if r.width != m.width || r.height != m.height { AutoLayoutEngine.setSizeKeepingTopLeft(&r, width: m.width, height: m.height) }
            r.syncedMainSize = CGSize(width: m.width, height: m.height)
            doc.nodes[id] = r
        }
    }

    // MARK: Override tracking

    /// Notes which mirrored properties an edit changed. `before` holds the layers as they were
    /// before the edit; only layers that mirror a main (or instance roots) matter.
    static func recordOverrides(in doc: inout DesignDocument, before: [UUID: Node]) {
        // Cached copies of shared-library components are replaced wholesale, never overridden.
        let cached = doc.libraryUse.items.isEmpty ? Set<UUID>() : doc.cachedLibraryNodeIDs
        for (id, old) in before {
            guard !cached.contains(id), var n = doc.nodes[id], n.sourceID != nil || n.componentID != nil else { continue }
            var keys = Set(n.overrides ?? [])
            if n.fills != old.fills || n.bindings(coveredBy: .fills) != old.bindings(coveredBy: .fills) { keys.insert(.fills) }
            if n.strokes != old.strokes || n.strokeSides != old.strokeSides || n.bindings(coveredBy: .strokes) != old.bindings(coveredBy: .strokes) { keys.insert(.strokes) }
            if n.shadows != old.shadows || n.layerBlur != old.layerBlur || n.backgroundBlur != old.backgroundBlur || n.surfaceEffects != old.surfaceEffects || n.effectStyleID != old.effectStyleID { keys.insert(.effects) }
            if n.sourceID != nil {
                // Changing a value back to the main's is no override at all.
                let src = n.sourceID.flatMap { doc.nodes[$0] }
                if n.text != old.text || n.textStyle != old.textStyle || n.textRuns != old.textRuns || n.textStyleID != old.textStyleID {
                    if let src, n.text == src.text, n.textStyle == src.textStyle, n.textRuns == src.textRuns, n.textStyleID == src.textStyleID { keys.remove(.text) } else { keys.insert(.text) }
                }
                if n.isVisible != old.isVisible {
                    if let src, n.isVisible == src.isVisible { keys.remove(.visible) } else { keys.insert(.visible) }
                }
            }
            if keys != Set(n.overrides ?? []) {
                n.overrides = OverrideKey.allCases.filter(keys.contains)
                if n.overrides?.isEmpty == true { n.overrides = nil }
                doc.nodes[id] = n
            }
        }
    }

    /// The layers of `ids` that mirror something, as they are now.
    static func mirroredLayers(_ ids: [UUID], in doc: DesignDocument) -> [UUID: Node] {
        var out: [UUID: Node] = [:]
        for id in ids { if let n = doc.nodes[id], n.sourceID != nil || n.componentID != nil { out[id] = n } }
        return out
    }

    // MARK: Sync

    /// Rewrites instances from their mains. `mains` limits the work to the instances of those
    /// mains (nil: every instance). Instances whose main is gone (or that would contain
    /// themselves) are detached.
    @discardableResult
    static func sync(_ doc: inout DesignDocument, mains: Set<UUID>? = nil) -> SyncResult {
        var result = SyncResult()
        var roots: [UUID] = []
        var swapped: [(layer: UUID, target: UUID)] = []
        var hasVariants = false
        for (id, n) in doc.nodes {
            if n.componentID != nil && n.kind == .frame { roots.append(id) }
            if let t = n.swapID { swapped.append((id, t)) }
            if n.isComponentSet == true || n.variantValues != nil { hasVariants = true }
        }
        if hasVariants, normalizeVariants(&doc) { result.structural = true }
        guard !roots.isEmpty else { return result }
        // An instance that holds a layer swapped to a changed main must follow that main too.
        var mains = mains
        if let wanted = mains {
            for (layer, target) in swapped where wanted.contains(target) {
                if let r = instanceRoot(containing: layer, in: doc), let c = doc.nodes[r]?.componentID { mains?.insert(c) }
            }
        }

        // Instances inside a main component come first, so an instance of that main copies fresh content.
        func insideMain(_ id: UUID) -> Bool { doc.ancestors(of: id).contains { doc.nodes[$0]?.isMainComponent == true } }
        let ordered = roots.sorted { a, b in
            let ia = insideMain(a), ib = insideMain(b)
            if ia != ib { return ia }
            return doc.depth(of: a) > doc.depth(of: b)
        }
        for id in ordered {
            guard let n = doc.nodes[id], let mainID = n.componentID else { continue }
            guard let m = doc.nodes[mainID], m.isMainComponent, !containsItself(id, main: mainID, in: doc) else {
                detach(id, in: &doc)
                result.touched.append(id)
                result.structural = true
                continue
            }
            if let mains, !mains.contains(mainID) { continue }
            let r = syncInstance(id, main: mainID, in: &doc)
            if r.changed { result.touched.append(id) }
            if r.structural { result.structural = true }
        }
        // Instances took the main's values; where they use other modes theirs differ.
        if !doc.variables.isEmpty { doc.applyVariables(result.touched.flatMap { [$0] + doc.descendants(of: $0) }) }
        return result
    }

    /// Would syncing `instance` put it inside itself? (It sits in its own main, or in a main
    /// that its main contains an instance of.)
    static func containsItself(_ instance: UUID, main: UUID, in doc: DesignDocument) -> Bool {
        let hosts = doc.ancestors(of: instance).filter { doc.nodes[$0]?.isMainComponent == true }
        guard !hosts.isEmpty else { return false }
        if hosts.contains(main) { return true }
        var seen = Set<UUID>()
        var queue = [main]
        while let m = queue.popLast() {
            guard seen.insert(m).inserted else { continue }
            for d in doc.descendants(of: m) {
                guard let c = doc.nodes[d]?.componentID else { continue }
                if hosts.contains(c) { return true }
                queue.append(c)
            }
        }
        return false
    }

    private static func syncInstance(_ rootID: UUID, main mainID: UUID, in doc: inout DesignDocument) -> (changed: Bool, structural: Bool) {
        guard let main = doc.nodes[mainID] else { return (false, false) }
        let before = [rootID] + doc.descendants(of: rootID)
        let beforeNodes = Dictionary(uniqueKeysWithValues: before.compactMap { id in doc.nodes[id].map { (id, $0) } })
        var structural = false

        // The root: the main's look, the instance's own place, size, name and layout slot.
        guard let root = doc.nodes[rootID] else { return (false, false) }
        var r = main
        r.id = rootID
        r.parentID = root.parentID
        r.childIDs = root.childIDs
        r.name = root.name
        r.x = root.x; r.y = root.y; r.width = root.width; r.height = root.height
        r.rotation = root.rotation; r.axisTilt = root.axisTilt; r.flipX = root.flipX; r.flipY = root.flipY
        r.opacity = root.opacity; r.blendMode = root.blendMode
        r.isVisible = root.isVisible; r.isLocked = root.isLocked
        r.exports = root.exports
        r.layoutSizing = root.layoutSizing
        r.constraints = root.constraints
        r.isComponent = nil
        r.clearVariantMeta()
        r.boundProps = root.boundProps  // an instance nested in a main can bind a property
        // Interactions belong to the instance itself; the main's are looked up through the link.
        r.interactions = root.interactions
        r.flowStart = root.flowStart
        r.componentID = mainID
        r.sourceID = nil
        r.overrides = root.overrides
        r.variationOf = root.variationOf
        r.variableModes = root.variableModes ?? main.variableModes
        apply(overrides: root.overrides, from: root, to: &r)
        // An instance that was never resized follows its main's size.
        let mainSize = CGSize(width: main.width, height: main.height)
        if let synced = root.syncedMainSize, abs(synced.width - root.width) < 1e-6, abs(synced.height - root.height) < 1e-6 {
            if synced != mainSize || abs(mainSize.width - root.width) > 1e-6 || abs(mainSize.height - root.height) > 1e-6 {
                AutoLayoutEngine.setSizeKeepingTopLeft(&r, width: main.width, height: main.height)
            }
            r.syncedMainSize = mainSize
        } else {
            r.syncedMainSize = root.syncedMainSize ?? mainSize
        }
        doc.nodes[rootID] = r

        // Layers: structure first, then each pair's look and place.
        let ctx = Context(mainRoot: main, instanceID: rootID)
        if reconcile(instance: rootID, main: mainID, ctx: ctx, in: &doc) { structural = true }

        // Layers were placed as in the main; an instance of a different size re-places them by
        // their constraints, as if it had been resized from the main's size.
        if let inst = doc.nodes[rootID], inst.kind == .frame,
           abs(inst.width - main.width) > 1e-6 || abs(inst.height - main.height) > 1e-6 {
            var from = inst
            AutoLayoutEngine.setSizeKeepingTopLeft(&from, width: main.width, height: main.height)
            ConstraintEngine.reflow(frame: rootID, from: from, in: &doc)
        }

        // Text whose content or style changed re-measures; groups refit around their layers.
        for id in doc.descendants(of: rootID).reversed() where doc.nodes[id]?.kind == .group { doc.fitGroup(id) }

        let after = [rootID] + doc.descendants(of: rootID)
        var changed = structural || after.count != before.count
        if !changed { changed = after.contains { doc.nodes[$0] != beforeNodes[$0] } }
        return (changed, structural)
    }

    private struct Context {
        var mainRoot: Node
        var instanceID: UUID
    }

    /// Makes `instance`'s children mirror `main`'s: adds missing layers, drops stale ones, orders
    /// them like the main and refreshes each pair. Returns whether the layer tree changed.
    private static func reconcile(instance iid: UUID, main mid: UUID, ctx: Context, in doc: inout DesignDocument) -> Bool {
        guard let ip = doc.nodes[iid], let mp = doc.nodes[mid] else { return false }
        var structural = false
        let mainKids = Set(mp.childIDs)
        var bySource: [UUID: UUID] = [:]
        var extras: [UUID] = []
        var stale: [UUID] = []
        for c in ip.childIDs {
            guard let s = doc.nodes[c]?.sourceID else { extras.append(c); continue }
            if mainKids.contains(s), bySource[s] == nil { bySource[s] = c }
            else if mainKids.contains(s) {
                // A copy made inside the instance: an ordinary layer from now on.
                for n in [c] + doc.descendants(of: c) { doc.nodes[n]?.sourceID = nil; doc.nodes[n]?.overrides = nil }
                extras.append(c)
            } else { stale.append(c) }
        }
        for c in stale {
            for d in doc.descendants(of: c) { doc.nodes[d] = nil }
            doc.nodes[c] = nil
            structural = true
        }
        var children: [UUID] = []
        for src in mp.childIDs {
            if let existing = bySource[src] { children.append(existing); continue }
            children.append(spawn(from: src, parent: iid, in: &doc))
            structural = true
        }
        children += extras
        if doc.nodes[iid]?.childIDs != children { doc.nodes[iid]?.childIDs = children; structural = true }

        for src in mp.childIDs {
            guard let kid = children.first(where: { doc.nodes[$0]?.sourceID == src }) else { continue }
            mirror(main: src, instanceLayer: kid, ctx: ctx, in: &doc)
            if let y = swappedMain(of: kid, in: doc, avoiding: ctx), let yr = doc.nodes[y] {
                // A nested instance swapped to another component mirrors that component instead.
                if reconcile(instance: kid, main: y, ctx: Context(mainRoot: yr, instanceID: kid), in: &doc) { structural = true }
            } else if reconcile(instance: kid, main: src, ctx: ctx, in: &doc) { structural = true }
        }
        return structural
    }

    /// The component a nested-instance layer was swapped to, if the swap is valid.
    private static func swappedMain(of layer: UUID, in doc: DesignDocument, avoiding ctx: Context) -> UUID? {
        guard let n = doc.nodes[layer], n.hasOverride(.component), let y = n.swapID,
              let m = doc.nodes[y], m.isMainComponent, y != ctx.mainRoot.id, y != doc.nodes[ctx.instanceID]?.componentID,
              !containsItself(layer, main: y, in: doc) else { return nil }
        return y
    }

    /// A new instance layer (and its subtree) mirroring `src`.
    private static func spawn(from src: UUID, parent: UUID, in doc: inout DesignDocument) -> UUID {
        var n = doc.nodes[src]!
        n.id = UUID()
        n.parentID = parent
        n.isComponent = nil
        n.componentID = nil
        n.sourceID = src
        n.overrides = nil
        n.syncedMainSize = nil
        n.clearVariantMeta()
        n.exports = []
        n.interactions = nil
        n.flowStart = nil
        let kids = n.childIDs
        n.childIDs = []
        doc.nodes[n.id] = n
        let id = n.id
        let spawned = kids.map { spawn(from: $0, parent: id, in: &doc) }
        doc.nodes[id]?.childIDs = spawned
        return id
    }

    /// Copies the instance's overridden properties from `old` onto `n`.
    private static func apply(overrides: [OverrideKey]?, from old: Node, to n: inout Node) {
        for key in overrides ?? [] {
            switch key {
            case .fills: n.fills = old.fills; n.takeBindings(coveredBy: key, from: old)
            case .strokes: n.strokes = old.strokes; n.strokeSides = old.strokeSides; n.takeBindings(coveredBy: key, from: old)
            case .text: n.text = old.text; n.textStyle = old.textStyle; n.textRuns = old.textRuns; n.textStyleID = old.textStyleID; n.takeBindings(coveredBy: key, from: old)
            case .visible: n.isVisible = old.isVisible
            case .effects: n.shadows = old.shadows; n.layerBlur = old.layerBlur; n.backgroundBlur = old.backgroundBlur; n.surfaceEffects = old.surfaceEffects; n.effectStyleID = old.effectStyleID
            case .component: n.swapID = old.swapID
            }
        }
    }

    /// One layer of an instance: the main layer's properties, minus the instance's overrides,
    /// placed at the same offset from the instance's top-left as the main layer from the main's.
    private static func mirror(main src: UUID, instanceLayer id: UUID, ctx: Context, in doc: inout DesignDocument) {
        guard let m = doc.nodes[src], let old = doc.nodes[id], let inst = doc.nodes[ctx.instanceID] else { return }
        var n = m
        // A nested instance swapped to another component takes that component's look and size
        // but keeps the slot's place, name and behaviour.
        if old.hasOverride(.component), let y = old.swapID, let ym = doc.nodes[y], ym.isMainComponent, y != ctx.mainRoot.id, !containsItself(id, main: y, in: doc) {
            var l = ym
            l.name = m.name
            l.rotation = m.rotation; l.axisTilt = m.axisTilt; l.flipX = m.flipX; l.flipY = m.flipY
            l.opacity = m.opacity; l.blendMode = m.blendMode; l.isVisible = m.isVisible
            l.constraints = m.constraints; l.layoutSizing = m.layoutSizing
            l.x = m.center.x - ym.width / 2; l.y = m.center.y - ym.height / 2
            n = l
        }
        n.id = id
        n.parentID = old.parentID
        n.childIDs = old.childIDs
        n.isComponent = nil
        n.componentID = nil
        n.sourceID = old.sourceID
        n.overrides = old.overrides
        n.syncedMainSize = nil
        n.clearVariantMeta()
        n.exports = old.exports
        n.isLocked = old.isLocked
        n.interactions = old.interactions
        apply(overrides: old.overrides, from: old, to: &n)

        let mr = ctx.mainRoot
        let plain = mr.axisTilt == nil && inst.axisTilt == nil && mr.rotation == 0 && inst.rotation == 0 && !mr.flipX && !mr.flipY && !inst.flipX && !inst.flipY
        let center: CGPoint
        if plain {
            center = CGPoint(x: m.center.x - mr.x + inst.x, y: m.center.y - mr.y + inst.y)
        } else {
            center = m.center.applying(mr.transform.inverted()).applying(inst.transform)
            n.rotation = normalizeDegrees(m.rotation - mr.rotation + inst.rotation)
            if mr.flipX != inst.flipX { n.flipX.toggle() }
            if mr.flipY != inst.flipY { n.flipY.toggle() }
        }
        n.setCenter(center)
        if n.kind == .text, old.hasOverride(.text) { TextLayout.fit(&n) }
        if n != old { doc.nodes[id] = n }
    }

    // MARK: Paste

    /// Adapts pasted nodes (already given fresh ids via `idMap`, old → new): a main component
    /// whose original is still in the document pastes as an instance of it; every other link
    /// whose target travels with the paste follows the copy.
    static func adaptPaste(_ nodes: inout [UUID: Node], payload: ClipboardPayload, idMap: [UUID: UUID], in doc: DesignDocument) {
        var oldByNew: [UUID: UUID] = [:]
        for (o, n) in idMap { oldByNew[n] = o }
        var convertedOld = Set<UUID>()
        var convertedNew = Set<UUID>()
        for orig in payload.nodes where orig.isMainComponent {
            guard !convertedOld.contains(orig.id), let main = doc.nodes[orig.id], main.isMainComponent,
                  let newRoot = idMap[orig.id], nodes[newRoot] != nil else { continue }
            nodes[newRoot]?.isComponent = nil
            nodes[newRoot]?.componentID = orig.id
            nodes[newRoot]?.sourceID = nil
            nodes[newRoot]?.overrides = nil
            nodes[newRoot]?.exports = []
            nodes[newRoot]?.syncedMainSize = CGSize(width: main.width, height: main.height)
            convertedOld.insert(orig.id)
            convertedNew.insert(newRoot)
            func walk(_ id: UUID) {
                for c in nodes[id]?.childIDs ?? [] {
                    nodes[c]?.sourceID = oldByNew[c]
                    nodes[c]?.componentID = nil
                    nodes[c]?.isComponent = nil
                    nodes[c]?.overrides = nil
                    nodes[c]?.syncedMainSize = nil
                    if let o = oldByNew[c] { convertedOld.insert(o) }
                    convertedNew.insert(c)
                    walk(c)
                }
            }
            walk(newRoot)
        }
        for id in Array(nodes.keys) where !convertedNew.contains(id) {
            if let c = nodes[id]?.componentID, let m = idMap[c], !convertedOld.contains(c) { nodes[id]?.componentID = m }
            if let s = nodes[id]?.sourceID, let m = idMap[s], !convertedOld.contains(s) { nodes[id]?.sourceID = m }
            if let w = nodes[id]?.swapID, let m = idMap[w], !convertedOld.contains(w) { nodes[id]?.swapID = m }
        }
        // A pasted component set whose variants became instances is an ordinary frame again.
        for orig in payload.nodes where orig.isComponentSet == true && doc.nodes[orig.id]?.isComponentSet == true {
            if let newID = idMap[orig.id] { nodes[newID]?.clearVariantMeta() }
        }
    }
}

/// What a layer is in the component system, for the layer list.
nonisolated enum ComponentRole: Equatable, Sendable {
    case none, main, instance
}
