import AppKit

/// How a clipboard payload lands: ⌘V, ⇧⌘V (Paste in Place) or ⇧⌘R (Paste to Replace).
enum PasteMode: Sendable { case normal, inPlace, replace }

extension Editor {
    /// Matches the payload's pictures to ones this document already holds; the rest are new.
    func importAssets(_ assets: [String: Data]) -> (map: [UUID: UUID], new: [UUID: Data]) {
        var map: [UUID: UUID] = [:]
        var new: [UUID: Data] = [:]
        for (k, v) in assets {
            guard let old = UUID(uuidString: k) else { continue }
            if document.assets[old] == v { map[old] = old }
            else if let same = document.assets.first(where: { $0.value.count == v.count && $0.value == v })?.key { map[old] = same }
            else { let id = UUID(); map[old] = id; new[id] = v }
        }
        return (map, new)
    }

    /// One fresh copy of the payload: new ids throughout, components adapted.
    private func instantiate(_ payload: ClipboardPayload, assetMap: [UUID: UUID]) -> (nodes: [UUID: Node], roots: [UUID]) {
        var map: [UUID: UUID] = [:]
        for n in payload.nodes { map[n.id] = UUID() }
        var nodes: [UUID: Node] = [:]
        for var n in payload.nodes {
            n.id = map[n.id]!
            n.parentID = n.parentID.flatMap { map[$0] }
            n.childIDs = n.childIDs.compactMap { map[$0] }
            n.remapAssets(assetMap)
            nodes[n.id] = n
        }
        // Pasting a main component next to its original makes an instance; links to mains that
        // travel with the paste follow the copies.
        Components.adaptPaste(&nodes, payload: payload, idMap: map, in: document)
        return (nodes, payload.roots.compactMap { map[$0] })
    }

    /// Where a paste goes: into a selected frame (at the end), otherwise next to the selected
    /// layer in its parent, directly above it, which in an auto-layout frame means right after it.
    func pasteTarget(for payload: ClipboardPayload) -> (parent: UUID?, index: Int?) {
        let brings = payload.nodes.contains { $0.isMainComponent || $0.isInstance }
        // Components don't paste into their own main (that would nest them in themselves).
        func allowed(_ parent: UUID) -> Bool {
            guard let p = document.nodes[parent], p.kind == .frame || p.kind == .group else { return false }
            if p.isInstance || p.isInstanceLayer { return false }
            return !(brings && Components.main(containing: parent, in: document) != nil)
        }
        guard var top = document.sortedByZ(topLevelSelection).last, document.nodes[top] != nil else { return (nil, nil) }
        // Layers of an instance mirror the main; paste beside the instance instead.
        while let n = document.nodes[top], n.isInstanceLayer, let p = n.parentID { top = p }
        if let n = document.nodes[top], n.kind == .frame, allowed(top) { return (top, nil) }
        let parent = document.nodes[top]?.parentID
        if let parent, !allowed(parent) { return (nil, nil) }
        let index = document.siblings(of: top).firstIndex(of: top).map { $0 + 1 }
        return (parent, index)
    }

    func pastePayload(_ payload: ClipboardPayload, mode: PasteMode = .normal) {
        let (assetMap, newAssets) = importAssets(payload.assets)
        let pi = pageIndex
        if mode == .replace {
            let targets = document.sortedByZ(topLevelSelection).filter { document.nodes[$0]?.isInstanceLayer == false }
            if !targets.isEmpty {
                let copies = targets.map { _ in instantiate(payload, assetMap: assetMap) }
                var newRoots: [UUID] = []
                perform("Paste to Replace") { doc in
                    for (n, nodes) in newAssets { doc.assets[n] = nodes }
                    if let styles = payload.styles { doc.merge(styles: styles) }
                    for (target, copy) in zip(targets, copies) {
                        guard let t = doc.nodes[target],
                              let box = CGRect.union(copy.roots.compactMap { copy.nodes[$0]?.aabb }) else { continue }
                        let center = t.aabb.center
                        let parent = t.parentID
                        let index = (doc.siblings(of: target).firstIndex(of: target) ?? 0) + 1
                        for (_, n) in copy.nodes { doc.nodes[n.id] = n }
                        for (i, r) in copy.roots.enumerated() {
                            doc.insert(doc.nodes[r]!, parent: parent, pageIndex: pi, at: index + i)
                            doc.translate(r, dx: center.x - box.midX, dy: center.y - box.midY)
                            doc.refreshAncestorGroups(of: r)
                            newRoots.append(r)
                        }
                        doc.delete(target)
                    }
                    doc.syncStyles()
                }
                selection = Set(newRoots)
                return
            }
        }

        let copy = instantiate(payload, assetMap: assetMap)
        guard let box = CGRect.union(copy.roots.compactMap { copy.nodes[$0]?.aabb }) else { return }
        let (parent, index) = pasteTarget(for: payload)

        // ⌘V keeps the original position when it is on screen (or inside the target frame);
        // otherwise the paste lands in the middle of what you're looking at. ⇧⌘V never moves.
        var offset = CGPoint.zero
        if mode != .inPlace {
            if let parent, let f = document.nodes[parent], f.kind == .frame {
                if !f.aabb.intersects(box) { offset = f.aabb.center - box.center }
            } else if !visiblePageRect.intersects(box) {
                offset = visiblePageRect.center - box.center
            }
            offset = offset.rounded
        }
        perform(mode == .inPlace ? "Paste in Place" : "Paste") { doc in
            for (k, v) in newAssets { doc.assets[k] = v }
            // Styles come along by id; one this document already has keeps its own value.
            if let styles = payload.styles { doc.merge(styles: styles) }
            for (_, n) in copy.nodes { doc.nodes[n.id] = n }
            for (i, r) in copy.roots.enumerated() {
                doc.insert(doc.nodes[r]!, parent: parent, pageIndex: pi, at: index.map { $0 + i })
                doc.translate(r, dx: offset.x, dy: offset.y)
                doc.refreshAncestorGroups(of: r)
            }
            doc.syncStyles()
        }
        selection = Set(copy.roots)
    }

    func pasteInPlace() { paste(mode: .inPlace) }
    func pasteToReplace() { paste(mode: .replace) }
}
