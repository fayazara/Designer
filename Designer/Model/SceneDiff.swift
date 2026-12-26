import CoreGraphics
import Foundation

/// What has to be drawn again after an edit, found by comparing the document before and after it.
///
/// Every edit, undo and agent batch goes through here, so no caller has to say what it touched
/// (and none can get it wrong). Layers the two documents still share cost nothing to compare.
nonisolated enum SceneDiff {
    /// Page-space areas whose pixels can differ on `page`, or nil when the whole page can.
    static func damage(from old: DesignDocument, to new: DesignDocument, changed: [UUID], page: UUID) -> [CGRect]? {
        guard let before = old.pages.first(where: { $0.id == page }), let after = new.pages.first(where: { $0.id == page }),
              before.background == after.background else { return nil }
        var areas: [CGRect] = []
        func add(_ r: CGRect) { if !r.isNull, !r.isEmpty { areas.append(r) } }
        func painted(_ id: UUID, in doc: DesignDocument) -> CGRect {
            let bounds = doc.visualBounds(id)
            guard let n = doc.nodes[id], n.kind == .text else { return bounds }
            let spill = n.glyphOutset + TextLayout.overflow(n)
            return bounds.insetBy(dx: -spill, dy: -spill)
        }
        func addBoth(_ id: UUID) { add(painted(id, in: old).union(painted(id, in: new))) }

        let changedIDs = Set(changed)
        /// Containers damaged as a whole, which takes care of everything inside them.
        var whole = Set<UUID>()
        for id in changed {
            guard let a = old.nodes[id], let b = new.nodes[id], b.kind.isContainer, a.parentID == b.parentID,
                  a.isVisible || b.isVisible, !paintsSame(a, b) else { continue }
            whole.insert(id)
        }

        for id in changed {
            let a = old.nodes[id], b = new.nodes[id]
            // A mask that appears, goes or moves elsewhere uncovers or hides its siblings.
            if a?.isActiveMask == true || b?.isActiveMask == true,
               a?.isActiveMask != b?.isActiveMask || a?.parentID != b?.parentID {
                for sibling in Set((a.map { children(of: $0.parentID, in: old, page: before) } ?? [])
                    + (b.map { children(of: $0.parentID, in: new, page: after) } ?? [])) { addBoth(sibling) }
            }
            if let a, let b {
                for moved in reordered(a.childIDs, b.childIDs, old: old, new: new) { addBoth(moved) }
                guard a.isVisible || b.isVisible else { continue }
                // A new parent paints the layer elsewhere in the order, even if nothing else changed.
                if a.parentID == b.parentID {
                    if let boolean = booleanAncestor(of: id, in: old) ?? booleanAncestor(of: id, in: new) {
                        if !changedIDs.contains(boolean) || !whole.contains(boolean) { addBoth(boolean) }
                        continue
                    }
                    if paintsSame(a, b) || b.parentID.map(whole.contains) == true { continue }
                }
            }
            for boolean in [booleanAncestor(of: id, in: old), booleanAncestor(of: id, in: new)] { if let boolean { addBoth(boolean) } }
            addBoth(id)
        }
        for moved in reordered(before.rootIDs, after.rootIDs, old: old, new: new) { addBoth(moved) }
        return merged(areas)
    }

    private static func children(of parent: UUID?, in doc: DesignDocument, page: Page) -> [UUID] {
        parent.map { doc.nodes.children(of: $0) } ?? page.rootIDs
    }

    /// The outermost boolean around a layer, which paints it as part of one shape.
    private static func booleanAncestor(of id: UUID, in doc: DesignDocument) -> UUID? {
        doc.ancestors(of: id).last { doc.nodes.isBoolean($0) }
    }

    /// Layers in both lists whose place among the others changed. Layers added or removed are
    /// changes of their own and don't count as moving the rest.
    static func reordered(_ a: [UUID], _ b: [UUID]) -> [UUID] {
        guard a != b else { return [] }
        let inA = Set(a), inB = Set(b)
        let x = a.filter(inB.contains), y = b.filter(inA.contains)
        guard x != y, x.count == y.count else { return [] }
        var lo = 0, hi = x.count
        while x[lo] == y[lo] { lo += 1 }
        while x[hi - 1] == y[hi - 1] { hi -= 1 }
        // One layer sent forward or backward passes the rest, which keep their order.
        if x[(lo + 1)..<hi] == y[lo..<(hi - 1)] { return [x[lo]] }
        if y[(lo + 1)..<hi] == x[lo..<(hi - 1)] { return [y[lo]] }
        return Array(y[lo..<hi])
    }

    private static func reordered(_ a: [UUID], _ b: [UUID], old: DesignDocument, new: DesignDocument) -> [UUID] {
        let moved = reordered(a, b)
        // A mask clips what is above it, so moving one changes layers that stayed put.
        return moved.contains { new.nodes[$0]?.isActiveMask == true } ? b : moved
    }

    /// Whether both states of a layer paint the same pixels, children aside: renaming, locking
    /// or adding an interaction needs no drawing.
    static func paintsSame(_ a: Node, _ b: Node) -> Bool {
        // The usual edit, seen without copying anything.
        if a.kind != .group, a.x != b.x || a.y != b.y || a.width != b.width || a.height != b.height || a.fills != b.fills { return false }
        var a = a
        a.name = b.name
        a.childIDs = b.childIDs
        a.isLocked = b.isLocked
        a.lockAspect = b.lockAspect
        a.exports = b.exports
        a.layoutSizing = b.layoutSizing
        a.layoutGrids = b.layoutGrids
        a.constraints = b.constraints
        a.textStyleID = b.textStyleID
        a.effectStyleID = b.effectStyleID
        a.isComponent = b.isComponent
        a.componentID = b.componentID
        a.sourceID = b.sourceID
        a.overrides = b.overrides
        a.syncedMainSize = b.syncedMainSize
        a.componentScale = b.componentScale
        a.isComponentSet = b.isComponentSet
        a.variantProperties = b.variantProperties
        a.variantValues = b.variantValues
        a.componentProps = b.componentProps
        a.boundProps = b.boundProps
        a.swapID = b.swapID
        a.interactions = b.interactions
        a.flowStart = b.flowStart
        a.overflowScroll = b.overflowScroll
        if a.paintsFirstOnTop == b.paintsFirstOnTop { a.autoLayout = b.autoLayout }
        // A plain group only follows its children's bounds; they report their own changes.
        if a.kind == .group, b.kind == .group, !a.isBoolean, !b.isBoolean, a.backgroundBlur == nil, a.surfaceEffects == nil {
            a.x = b.x; a.y = b.y; a.width = b.width; a.height = b.height
        }
        return a == b
    }

    /// Drops areas inside others when there are few enough to compare, so a tile isn't tested
    /// against every layer of a frame that moved.
    private static func merged(_ areas: [CGRect]) -> [CGRect] {
        guard areas.count > 1, areas.count <= 256 else { return areas }
        var out: [CGRect] = []
        for area in areas.sorted(by: { $0.width * $0.height > $1.width * $1.height }) where !out.contains(where: { $0.contains(area) }) {
            out.append(area)
        }
        return out
    }
}
