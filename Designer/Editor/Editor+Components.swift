import AppKit

/// An entry of the Components list.
struct ComponentItem: Identifiable, Equatable {
    var id: UUID
    var name: String
    var pageName: String
    var instanceCount: Int
    /// A component set header; its variants follow with `setID` pointing back at it.
    var isSet = false
    var setID: UUID?
}

extension Editor {
    // MARK: Queries

    func nextComponentName() -> String {
        "Component \(document.nodes.values.reduce(0) { $0 + ($1.isMainComponent ? 1 : 0) } + 1)"
    }

    /// The assets list: every main component, with how many instances use it.
    var componentItems: [ComponentItem] {
        _ = structureVersion
        let doc = document
        var counts: [UUID: Int] = [:]
        for n in doc.nodes.values { if let c = n.componentID { counts[c, default: 0] += 1 } }
        var items: [ComponentItem] = []
        for page in doc.pages {
            func walk(_ ids: [UUID]) {
                for id in ids {
                    guard let n = doc.nodes[id] else { continue }
                    if n.isVariantSet {
                        let vs = Components.variants(of: id, in: doc)
                        var header = ComponentItem(id: id, name: n.name, pageName: page.name, instanceCount: vs.reduce(0) { $0 + (counts[$1] ?? 0) })
                        header.isSet = true
                        items.append(header)
                        for v in vs {
                            guard let vn = doc.nodes[v] else { continue }
                            var item = ComponentItem(id: v, name: vn.name, pageName: page.name, instanceCount: counts[v] ?? 0)
                            item.setID = id
                            items.append(item)
                        }
                        // Anything else in the set (nested frames) is walked as usual.
                        walk(n.childIDs.filter { doc.nodes[$0]?.isMainComponent != true })
                        continue
                    }
                    if n.isMainComponent { items.append(ComponentItem(id: id, name: n.name, pageName: page.name, instanceCount: counts[id] ?? 0)) }
                    walk(n.childIDs)
                }
            }
            walk(page.rootIDs)
        }
        return items
    }

    /// Instances the selection is, or sits inside.
    var selectedInstanceRoots: [UUID] {
        var out: [UUID] = []
        for id in document.sortedByZ(Array(selection)) {
            if let r = Components.instanceRoot(containing: id, in: document), !out.contains(r) { out.append(r) }
        }
        return out
    }

    var selectedMainComponents: [UUID] {
        document.sortedByZ(Array(selection)).filter { document.nodes[$0]?.isMainComponent == true }
    }

    var canCreateComponent: Bool {
        let ids = topLevelSelection
        guard !ids.isEmpty else { return false }
        guard !ids.contains(where: { document.nodes[$0]?.isInstanceLayer == true }) else { return false }
        return !ids.allSatisfy { document.nodes[$0]?.isMainComponent == true }
    }

    var canDetachInstance: Bool { !selectedInstanceRoots.isEmpty }
    /// Whether there is anything to reset: changed properties, or an instance at a size or scale
    /// of its own.
    var selectionHasOverrides: Bool {
        !selectionOverrides.isEmpty || selection.contains { id in
            guard let n = document.nodes[id], let m = n.componentID.flatMap({ document.nodes[$0] }) else { return false }
            return n.width != m.width || n.height != m.height || n.componentScale != nil
        }
    }

    // MARK: Commands

    /// ⌥⌘K: a selected plain frame becomes a main component; anything else is wrapped in a new one.
    func createComponent() {
        guard canCreateComponent else { return }
        let ids = document.sortedByZ(topLevelSelection)
        let frames = ids.filter { id in
            guard let n = document.nodes[id] else { return false }
            return n.kind == .frame && n.componentID == nil && n.isComponent != true
        }
        if frames.count == ids.count {
            perform("Create Component") { doc in for id in frames { doc.nodes[id]?.isComponent = true } }
        } else {
            wrapSelection(kind: .frame, component: true)
        }
    }

    /// Adds an instance of a main component to the current page (into the selected frame if
    /// there is one), at the middle of the view.
    func insertInstance(of mainID: UUID) {
        guard let (root, nodes) = Components.makeInstance(of: mainID, in: document).map({ ($0.root, $0.nodes) }),
              let main = document.nodes[mainID] else { return }
        var parent: UUID?
        if selection.count == 1, let s = selection.first, let sn = document.nodes[s], sn.kind == .frame, !sn.isInstanceLayer,
           Components.main(containing: s, in: document) != mainID {
            parent = s
        }
        let target = parent.flatMap { document.nodes[$0]?.center }
            ?? camera.toPage(CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2))
        let d = (target - main.center).rounded
        let pi = pageIndex
        perform("Insert Instance") { doc in
            for n in nodes { doc.nodes[n.id] = n }
            doc.insert(doc.nodes[root]!, parent: parent, pageIndex: pi)
            doc.translate(root, dx: d.x, dy: d.y)
            doc.refreshAncestorGroups(of: root)
        }
        selection = [root]
    }

    /// Instances of the selected main components, beside each main.
    func createInstancesOfSelection() {
        let mains = selectedMainComponents
        guard !mains.isEmpty else { return }
        beginGesture()
        let copies = duplicateInGesture(mains)
        updateInGesture { doc in
            for id in copies {
                guard let n = doc.nodes[id] else { continue }
                if n.parentID == nil { doc.translate(id, dx: n.aabb.width + 40, dy: 0) } else { doc.translate(id, dx: 10, dy: 10) }
                doc.refreshAncestorGroups(of: id)
            }
        }
        selection = Set(copies)
        endGesture("Create Instance")
    }

    func goToMainComponent() {
        guard let root = selectedInstanceRoots.first, let mainID = document.nodes[root]?.componentID,
              document.nodes[mainID] != nil, document.pageIndex(containing: mainID) != nil else { return }
        if let pi = document.pageIndex(containing: mainID) {
            let page = document.pages[pi].id
            if page != currentPageID { selectPage(page) }
        }
        selection = [mainID]
        zoomToSelection()
    }

    func goToMainComponent(_ mainID: UUID) {
        guard document.nodes[mainID] != nil, document.pageIndex(containing: mainID) != nil else { return }
        if let pi = document.pageIndex(containing: mainID), document.pages[pi].id != currentPageID { selectPage(document.pages[pi].id) }
        selection = [mainID]
        zoomToSelection()
    }

    /// Puts the selection back to its main's look: a whole instance, with its size, or only the
    /// selected layers of one.
    func resetAllOverrides() {
        let ids = Array(selection)
        guard selectionHasOverrides else { return }
        perform("Reset All Changes") { doc in
            for id in ids {
                if doc.nodes[id]?.isInstance == true { Components.resetOverrides(id, in: &doc) }
                else { Components.resetOverrides(id, keys: Set(OverrideKey.allCases), in: &doc) }
            }
        }
    }

    /// What can be reset: the selected layers' changes, or a whole instance's for its root.
    var selectionOverrides: [OverrideKey] { Components.overrides(of: Array(selection), in: document) }

    /// The same, as menu entries: properties that read as one share a name.
    var resettableProperties: [(title: String, keys: Set<OverrideKey>)] {
        var out: [(title: String, keys: Set<OverrideKey>)] = []
        for key in selectionOverrides {
            if let i = out.firstIndex(where: { $0.title == key.title }) { out[i].keys.insert(key) } else { out.append((key.title, [key])) }
        }
        return out
    }

    /// Puts properties of the selected layers back to the main's. A menu entry can stand for
    /// several, like the four corners.
    func resetOverrides(_ keys: Set<OverrideKey>) {
        let ids = Array(selection)
        guard !Components.overrides(of: ids, in: document).allSatisfy({ !keys.contains($0) }) else { return }
        let title = Set(keys.map(\.title)).count == 1 ? keys.first!.title : "Changes"
        perform("Reset \(title)") { doc in for id in ids { Components.resetOverrides(id, keys: keys, in: &doc) } }
    }

    /// Whether the selection is instances whose changes can become their mains'.
    var canPushOverrides: Bool {
        !selection.isEmpty && selection.allSatisfy { Components.canPushOverrides($0, in: document) }
    }

    /// Moves the selected instances' changes into their mains, and so into every other instance.
    func pushOverrides() {
        guard canPushOverrides else { return }
        let ids = document.sortedByZ(Array(selection))
        perform("Push Changes to Main Component") { doc in for id in ids { Components.pushOverrides(id, in: &doc) } }
    }

    /// ⌥⌘B: instances become plain frames.
    func detachInstance() {
        let roots = selectedInstanceRoots
        guard !roots.isEmpty else { return }
        perform("Detach Instance") { doc in for r in roots { Components.detach(r, in: &doc) } }
        selection = Set(roots)
    }
}
