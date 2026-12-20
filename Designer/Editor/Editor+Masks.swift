import AppKit

extension Editor {
    /// Clip by the mask's outline, its painted alpha or its luminance.
    func setMaskType(_ type: MaskType, for id: UUID) {
        perform("Mask Type", structure: false) { doc in
            doc.nodes[id]?.maskType = type == .outline ? nil : type
        }
    }

    /// Every selected top-level layer is already a mask.
    var selectionIsMask: Bool {
        let ids = topLevelSelection
        return !ids.isEmpty && ids.allSatisfy { document.nodes[$0]?.isMask == true }
    }

    /// Use as Mask (⌃⌘M), Figma-style. One layer becomes a mask for the siblings above it;
    /// several layers are wrapped in a group whose bottom-most layer is the mask; layers that
    /// are already masks are released. One undo step either way.
    func toggleMask() {
        let ids = document.sortedByZ(topLevelSelection)
        guard let bottom = ids.first, let top = ids.last else { return }

        if selectionIsMask {
            perform("Remove Mask") { doc in
                for id in ids {
                    doc.nodes[id]?.isMask = nil
                    doc.refreshAncestorGroups(of: id)
                }
            }
            return
        }
        if ids.count == 1 {
            perform("Use as Mask") { doc in
                doc.nodes[bottom]?.isMask = true
                doc.refreshAncestorGroups(of: bottom)
            }
            return
        }
        guard let box = CGRect.union(ids.compactMap { document.nodes[$0]?.aabb }) else { return }
        let group = Node(kind: .group, name: nextName(for: .group), rect: box)
        let parent = document.nodes[top]?.parentID
        let pi = pageIndex
        perform("Use as Mask") { doc in
            let index = doc.siblings(of: top).firstIndex(of: top).map { $0 + 1 }
            doc.insert(group, parent: parent, pageIndex: pi, at: index)
            for id in ids { doc.move(id, toParent: group.id, pageIndex: pi, at: nil) }
            doc.nodes[bottom]?.isMask = true
            doc.refreshGroups(from: group.id)
        }
        selection = [group.id]
    }
}
