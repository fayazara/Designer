import CoreGraphics
import CryptoKit
import Foundation

// Team-library-style shared libraries, local first. A document that publishes itself writes a
// snapshot (its components' subtrees, the images they need and its styles) to a shared folder;
// other documents enable that library, and everything they use from it is cached inside the
// document: remote component subtrees sit beside the pages as unattached "cached mains" (so
// `Components.sync` mirrors instances from them like from any local main, offline and without
// reading files while editing) and library styles are cached in `styles` with their `libraryID`.

// MARK: - Document state

/// A document that has published itself as a library.
nonisolated struct LibraryPublishInfo: Codable, Equatable, Sendable {
    var name: String
    var version: Int
    var publishedAt: Date?
}

/// A library a document knows, and the snapshot version its cached copies come from.
nonisolated struct LibrarySubscription: Codable, Equatable, Identifiable, Sendable {
    /// The id of the publishing document.
    var id: UUID
    var name: String
    var version: Int
    var isEnabled = true
    /// Where it was added from when it isn't in the shared folder.
    var path: String?
}

/// A published component (or component set) copied into the document. Its subtree lives in
/// `DesignDocument.nodes` under `id`, unattached to any page.
nonisolated struct CachedLibraryItem: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var libraryID: UUID
    var name: String
    /// Content hash of the published copy this was taken from.
    var hash: String
    var version: Int
    /// Every main component in the subtree (a set's variants, or the component itself).
    var mains: [UUID]
    /// Cached only because another cached component contains an instance of it.
    var isDependency = false
    /// The library dropped it and the removal was accepted: instances keep rendering from here.
    var isRemoved = false
}

nonisolated struct LibraryUsage: Codable, Equatable, Sendable {
    var libraries: [LibrarySubscription] = []
    var items: [CachedLibraryItem] = []
    /// Cached styles whose removal from the library was accepted.
    var removedStyles: [UUID] = []

    var isEmpty: Bool { libraries.isEmpty && items.isEmpty && removedStyles.isEmpty }

    func subscription(_ id: UUID) -> LibrarySubscription? { libraries.first { $0.id == id } }
    func item(_ id: UUID) -> CachedLibraryItem? { items.first { $0.id == id } }
    func item(forMain main: UUID) -> CachedLibraryItem? { items.first { $0.mains.contains(main) } }
    var enabled: [LibrarySubscription] { libraries.filter(\.isEnabled) }

    private enum CodingKeys: String, CodingKey { case libraries, items, removedStyles }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        libraries = try c.decodeIfPresent([LibrarySubscription].self, forKey: .libraries) ?? []
        items = try c.decodeIfPresent([CachedLibraryItem].self, forKey: .items) ?? []
        removedStyles = try c.decodeIfPresent([UUID].self, forKey: .removedStyles) ?? []
    }
}

// MARK: - Published data

nonisolated struct LibraryVariantInfo: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
}

/// What the library lists about one component or set; the nodes live in the snapshot.
nonisolated struct LibraryComponentInfo: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var isSet: Bool
    /// A set's variants, first is what inserting the set creates.
    var variants: [LibraryVariantInfo] = []
    /// Published only because a published component contains an instance of it.
    var isDependency = false
    var hash: String

    /// The main an instance is made of.
    var insertableMain: UUID { variants.first?.id ?? id }
}

nonisolated struct LibraryChange: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable { case added, changed, removed }
    var id: UUID
    var name: String
    var kind: Kind
    var isStyle: Bool
}

/// The small part of a library that is read often: what it offers, with styles in full.
nonisolated struct LibraryManifest: Codable, Equatable, Identifiable, Sendable {
    var formatVersion = 1
    var id: UUID
    var name: String
    var version: Int
    var publishedAt: Date?
    var components: [LibraryComponentInfo] = []
    var styles = StyleLibrary()
    /// What changed since the previous version.
    var changes: [LibraryChange] = []

    var listedComponents: [LibraryComponentInfo] { components.filter { !$0.isDependency } }
    func component(_ id: UUID) -> LibraryComponentInfo? { components.first { $0.id == id } }
    func component(containingMain main: UUID) -> LibraryComponentInfo? {
        components.first { $0.id == main || $0.variants.contains { $0.id == main } }
    }
}

/// A published library: the manifest, every component subtree and the images they need.
nonisolated struct LibrarySnapshot: Codable, Equatable, Sendable {
    var manifest: LibraryManifest
    /// Component id → its subtree, root first, moved so the root sits at the origin.
    var nodes: [String: [Node]] = [:]
    var assets: [String: Data] = [:]

    func nodes(of id: UUID) -> [Node]? { nodes[id.uuidString] }
}

// MARK: - Building a snapshot

nonisolated extension LibrarySnapshot {
    /// The library `doc` publishes: every main component (a set as a whole), what those contain
    /// instances of, and the document's own styles. `previous` is the last published manifest,
    /// which the change list and version numbering follow.
    static func build(from doc: DesignDocument, name: String, previous: LibraryManifest?, version: Int? = nil, date: Date = Date()) -> LibrarySnapshot {
        func unitRoot(of main: UUID) -> UUID { Components.setContaining(main, in: doc) ?? main }
        var roots: [UUID] = []
        var seen = Set<UUID>()
        for m in Components.mainComponents(in: doc) {
            let r = unitRoot(of: m)
            if seen.insert(r).inserted { roots.append(r) }
        }
        let listed = Set(roots)
        // Components that published ones contain instances of ride along, unlisted.
        var queue = roots
        while let r = queue.popLast() {
            for id in [r] + doc.descendants(of: r) {
                guard let n = doc.nodes[id] else { continue }
                for target in [n.componentID, n.swapID].compactMap({ $0 }) {
                    guard doc.nodes[target]?.isMainComponent == true else { continue }
                    let tr = unitRoot(of: target)
                    if seen.insert(tr).inserted { roots.append(tr); queue.append(tr) }
                }
            }
        }

        var snapshot = LibrarySnapshot(manifest: LibraryManifest(id: doc.documentID, name: name, version: 1))
        for r in roots {
            guard let root = doc.nodes[r] else { continue }
            var list: [Node] = []
            func walk(_ id: UUID) {
                guard var n = doc.nodes[id] else { return }
                n.x -= root.x; n.y -= root.y
                if id == r { n.parentID = nil; n.exports = [] }
                list.append(n)
                for c in n.childIDs { walk(c) }
            }
            walk(r)
            for n in list { for ref in n.assetRefs { if let d = doc.assets[ref] { snapshot.assets[ref.uuidString] = d } } }
            var info = LibraryComponentInfo(id: r, name: root.name, isSet: root.isVariantSet, hash: hash(of: list))
            if root.isVariantSet { info.variants = Components.variants(of: r, in: doc).compactMap { v in doc.nodes[v].map { LibraryVariantInfo(id: v, name: $0.name) } } }
            info.isDependency = !listed.contains(r)
            snapshot.manifest.components.append(info)
            snapshot.nodes[r.uuidString] = list
        }
        var styles = doc.styles
        styles.colors.removeAll { $0.libraryID != nil }
        styles.texts.removeAll { $0.libraryID != nil }
        styles.effects.removeAll { $0.libraryID != nil }
        snapshot.manifest.styles = styles
        snapshot.manifest.version = version ?? (previous.map { $0.version + 1 } ?? 1)
        snapshot.manifest.publishedAt = date
        snapshot.manifest.changes = LibraryDiff.changes(from: previous, to: snapshot.manifest)
        return snapshot
    }

    static func hash(of nodes: [Node]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(nodes) else { return "" }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Diff

nonisolated enum LibraryDiff {
    /// What publishing `new` over `old` adds, changes and removes (everything is added when there is no `old`).
    static func changes(from old: LibraryManifest?, to new: LibraryManifest) -> [LibraryChange] {
        var out: [LibraryChange] = []
        let oldComponents = Dictionary(old?.components.map { ($0.id, $0) } ?? [], uniquingKeysWith: { a, _ in a })
        for c in new.components {
            if let o = oldComponents[c.id] {
                if o.hash != c.hash || o.name != c.name { out.append(LibraryChange(id: c.id, name: c.name, kind: .changed, isStyle: false)) }
            } else { out.append(LibraryChange(id: c.id, name: c.name, kind: .added, isStyle: false)) }
        }
        for o in old?.components ?? [] where !new.components.contains(where: { $0.id == o.id }) {
            out.append(LibraryChange(id: o.id, name: o.name, kind: .removed, isStyle: false))
        }
        func styles<S: Identifiable & Equatable>(_ new: [S], _ old: [S], name: (S) -> String) where S.ID == UUID {
            let oldByID = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            for s in new {
                if let o = oldByID[s.id] { if o != s { out.append(LibraryChange(id: s.id, name: name(s), kind: .changed, isStyle: true)) } }
                else { out.append(LibraryChange(id: s.id, name: name(s), kind: .added, isStyle: true)) }
            }
            for o in old where !new.contains(where: { $0.id == o.id }) { out.append(LibraryChange(id: o.id, name: name(o), kind: .removed, isStyle: true)) }
        }
        let o = old?.styles ?? StyleLibrary()
        styles(new.styles.colors, o.colors) { $0.name }
        styles(new.styles.texts, o.texts) { $0.name }
        styles(new.styles.effects, o.effects) { $0.name }
        return out
    }
}

// MARK: - Cached copies in a document

extension StyleLibrary {
    /// The document's own styles, without cached library copies.
    nonisolated var local: StyleLibrary {
        var l = self
        l.colors.removeAll { $0.libraryID != nil }
        l.texts.removeAll { $0.libraryID != nil }
        l.effects.removeAll { $0.libraryID != nil }
        return l
    }

    nonisolated func hasStyle(_ id: UUID) -> Bool { color(id) != nil || text(id) != nil || effect(id) != nil }

    /// The library a cached style came from.
    nonisolated func libraryID(ofStyle id: UUID) -> UUID? {
        color(id)?.libraryID ?? text(id)?.libraryID ?? effect(id)?.libraryID
    }
}

/// One thing an enabled library has changed that this document has a copy of.
nonisolated struct LibraryUpdate: Identifiable, Equatable, Sendable {
    var id: UUID
    var libraryID: UUID
    var libraryName: String
    var name: String
    var kind: LibraryChange.Kind
    var isStyle: Bool
}

extension DesignDocument {
    /// Every node id inside a cached library subtree.
    nonisolated var cachedLibraryNodeIDs: Set<UUID> {
        var out = Set<UUID>()
        for item in libraryUse.items {
            out.insert(item.id)
            out.formUnion(descendants(of: item.id))
        }
        return out
    }

    /// The cached items something still uses: instances in the document (or in a kept item).
    nonisolated func liveLibraryUsage() -> LibraryUsage {
        var usage = libraryUse
        guard !usage.items.isEmpty else { return usage }
        let cached = cachedLibraryNodeIDs
        var keep = Set<UUID>()
        func mark(_ target: UUID?) {
            guard let target, let item = libraryUse.item(forMain: target) ?? libraryUse.item(target) else { return }
            keep.insert(item.id)
        }
        for (id, n) in nodes where !cached.contains(id) { mark(n.componentID); mark(n.swapID) }
        var queue = Array(keep)
        while let r = queue.popLast() {
            for id in [r] + descendants(of: r) {
                guard let n = nodes[id] else { continue }
                for t in [n.componentID, n.swapID].compactMap({ $0 }) {
                    guard let item = libraryUse.item(forMain: t) ?? libraryUse.item(t), keep.insert(item.id).inserted else { continue }
                    queue.append(item.id)
                }
            }
        }
        usage.items = usage.items.filter { keep.contains($0.id) && nodes[$0.id] != nil }
        return usage
    }

    /// Changes the enabled libraries made that this document hasn't taken yet. `manifests` holds
    /// the libraries that are currently available; a missing library has nothing to offer.
    nonisolated func pendingLibraryUpdates(manifests: [UUID: LibraryManifest]) -> [LibraryUpdate] {
        var out: [LibraryUpdate] = []
        for sub in libraryUse.enabled {
            guard let m = manifests[sub.id] else { continue }
            for item in libraryUse.items where item.libraryID == sub.id {
                if let info = m.component(item.id) {
                    if info.hash != item.hash || item.isRemoved { out.append(LibraryUpdate(id: item.id, libraryID: sub.id, libraryName: m.name, name: info.name, kind: .changed, isStyle: false)) }
                } else if !item.isRemoved {
                    out.append(LibraryUpdate(id: item.id, libraryID: sub.id, libraryName: m.name, name: item.name, kind: .removed, isStyle: false))
                }
            }
            func styles<S: Identifiable & Equatable>(cached: [S], remote: [S], libraryID: (S) -> UUID?, name: (S) -> String) where S.ID == UUID {
                let remoteByID = Dictionary(remote.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                for s in cached where libraryID(s) == sub.id {
                    if let r = remoteByID[s.id] {
                        if !sameValue(r, s) { out.append(LibraryUpdate(id: s.id, libraryID: sub.id, libraryName: m.name, name: name(r), kind: .changed, isStyle: true)) }
                    } else if !libraryUse.removedStyles.contains(s.id) {
                        out.append(LibraryUpdate(id: s.id, libraryID: sub.id, libraryName: m.name, name: name(s), kind: .removed, isStyle: true))
                    }
                }
                for r in remote where !cached.contains(where: { $0.id == r.id }) && !libraryUse.removedStyles.contains(r.id) {
                    out.append(LibraryUpdate(id: r.id, libraryID: sub.id, libraryName: m.name, name: name(r), kind: .added, isStyle: true))
                }
            }
            styles(cached: self.styles.colors, remote: m.styles.colors, libraryID: { $0.libraryID }, name: { $0.name })
            styles(cached: self.styles.texts, remote: m.styles.texts, libraryID: { $0.libraryID }, name: { $0.name })
            styles(cached: self.styles.effects, remote: m.styles.effects, libraryID: { $0.libraryID }, name: { $0.name })
        }
        return out
    }
}

/// Is the cached copy `a` (which carries a libraryID) the same as the published `b`?
private nonisolated func sameValue<S: Equatable>(_ remote: S, _ cached: S) -> Bool {
    if let r = remote as? ColorStyle, var c = cached as? ColorStyle { c.libraryID = nil; return r == c }
    if let r = remote as? TypeStyle, var c = cached as? TypeStyle { c.libraryID = nil; return r == c }
    if let r = remote as? EffectStyle, var c = cached as? EffectStyle { c.libraryID = nil; return r == c }
    return remote == cached
}

// MARK: - Editing the cache

nonisolated enum LibraryCache {
    /// Starts using a library: remembers it and caches its styles.
    static func enable(_ manifest: LibraryManifest, path: String? = nil, in doc: inout DesignDocument) {
        if let i = doc.libraryUse.libraries.firstIndex(where: { $0.id == manifest.id }) {
            doc.libraryUse.libraries[i].isEnabled = true
            doc.libraryUse.libraries[i].name = manifest.name
            if let path { doc.libraryUse.libraries[i].path = path }
        } else {
            doc.libraryUse.libraries.append(LibrarySubscription(id: manifest.id, name: manifest.name, version: manifest.version, path: path))
        }
        for s in manifest.styles.colors where doc.styles.color(s.id) == nil { var c = s; c.libraryID = manifest.id; doc.styles.colors.append(c) }
        for s in manifest.styles.texts where doc.styles.text(s.id) == nil { var c = s; c.libraryID = manifest.id; doc.styles.texts.append(c) }
        for s in manifest.styles.effects where doc.styles.effect(s.id) == nil { var c = s; c.libraryID = manifest.id; doc.styles.effects.append(c) }
        doc.libraryUse.removedStyles.removeAll { id in manifest.styles.hasStyle(id) }
        if let i = doc.libraryUse.libraries.firstIndex(where: { $0.id == manifest.id }) {
            // Taking every style brings it fully up to date with the styles; components follow the review.
            if doc.pendingLibraryUpdates(manifests: [manifest.id: manifest]).isEmpty { doc.libraryUse.libraries[i].version = manifest.version }
        }
    }

    /// Stops offering a library. Its components and styles that nothing uses go; the ones in use stay cached.
    static func disable(_ id: UUID, in doc: inout DesignDocument) {
        guard let i = doc.libraryUse.libraries.firstIndex(where: { $0.id == id }) else { return }
        doc.libraryUse.libraries[i].isEnabled = false
        pruneStyles(of: id, in: &doc)
        prune(&doc)
    }

    /// Drops cached components nothing uses.
    static func prune(_ doc: inout DesignDocument) {
        let live = doc.liveLibraryUsage()
        let dead = doc.libraryUse.items.filter { item in !live.items.contains { $0.id == item.id } }
        for item in dead {
            for d in doc.descendants(of: item.id) { doc.nodes[d] = nil }
            doc.nodes[item.id] = nil
        }
        doc.libraryUse.items = live.items
    }

    /// Drops cached styles of a library that no layer links to.
    static func pruneStyles(of library: UUID, in doc: inout DesignDocument) {
        let used = Set(doc.nodes.values.flatMap(\.linkedStyleIDs))
        doc.styles.colors.removeAll { $0.libraryID == library && !used.contains($0.id) }
        doc.styles.texts.removeAll { $0.libraryID == library && !used.contains($0.id) }
        doc.styles.effects.removeAll { $0.libraryID == library && !used.contains($0.id) }
    }

    /// Copies the published component `id` (and what it contains instances of) into the document,
    /// or refreshes the copy it already has. Returns false if the snapshot lacks it or an
    /// unrelated layer already uses its id.
    @discardableResult
    static func cache(_ id: UUID, from snapshot: LibrarySnapshot, isDependency: Bool = false, in doc: inout DesignDocument) -> Bool {
        guard let info = snapshot.manifest.component(id), let nodes = snapshot.nodes(of: id), !nodes.isEmpty else { return false }
        let library = snapshot.manifest.id
        let existing = doc.libraryUse.item(id)
        if existing == nil, doc.nodes[id] != nil { return false }
        if let existing, existing.libraryID != library { return true }
        if existing != nil { for d in doc.descendants(of: id) { doc.nodes[d] = nil }; doc.nodes[id] = nil }
        for n in nodes { doc.nodes[n.id] = n }
        for n in nodes { for ref in n.assetRefs where doc.assets[ref] == nil { if let d = snapshot.assets[ref.uuidString] { doc.assets[ref] = d } } }
        var item = CachedLibraryItem(id: id, libraryID: library, name: info.name, hash: info.hash, version: snapshot.manifest.version,
                                     mains: nodes.filter(\.isMainComponent).map(\.id))
        item.isDependency = isDependency && (existing?.isDependency ?? true)
        if let i = doc.libraryUse.items.firstIndex(where: { $0.id == id }) { doc.libraryUse.items[i] = item } else { doc.libraryUse.items.append(item) }
        // Cached styles the subtree links to must exist, or syncStyles would unlink them.
        for target in Set(nodes.flatMap { [$0.componentID, $0.swapID].compactMap { $0 } }) {
            guard let dep = snapshot.manifest.component(containingMain: target), dep.id != id else { continue }
            if doc.libraryUse.item(dep.id) == nil { cache(dep.id, from: snapshot, isDependency: true, in: &doc) }
        }
        return true
    }

    /// Takes one published change: a component or style is brought up to date (or its removal
    /// acknowledged). Run `doc.syncStyles()` and `Components.sync` afterwards (the editor does).
    static func apply(_ update: LibraryUpdate, manifest: LibraryManifest, snapshot: LibrarySnapshot?, in doc: inout DesignDocument) {
        if update.isStyle {
            let lib = update.libraryID
            switch update.kind {
            case .removed:
                if !doc.libraryUse.removedStyles.contains(update.id) { doc.libraryUse.removedStyles.append(update.id) }
            case .changed, .added:
                if var s = manifest.styles.color(update.id) {
                    s.libraryID = lib
                    if let i = doc.styles.colors.firstIndex(where: { $0.id == s.id }) { doc.styles.colors[i] = s } else { doc.styles.colors.append(s) }
                } else if var s = manifest.styles.text(update.id) {
                    s.libraryID = lib
                    if let i = doc.styles.texts.firstIndex(where: { $0.id == s.id }) { doc.styles.texts[i] = s } else { doc.styles.texts.append(s) }
                } else if var s = manifest.styles.effect(update.id) {
                    s.libraryID = lib
                    if let i = doc.styles.effects.firstIndex(where: { $0.id == s.id }) { doc.styles.effects[i] = s } else { doc.styles.effects.append(s) }
                }
                doc.libraryUse.removedStyles.removeAll { $0 == update.id }
            }
            return
        }
        guard let i = doc.libraryUse.items.firstIndex(where: { $0.id == update.id }) else { return }
        switch update.kind {
        case .removed:
            doc.libraryUse.items[i].isRemoved = true
        case .changed, .added:
            guard let snapshot else { return }
            let wasDependency = doc.libraryUse.items[i].isDependency
            let oldMains = doc.libraryUse.items[i].mains
            doc.libraryUse.items[i].isRemoved = false
            if cache(update.id, from: snapshot, isDependency: wasDependency, in: &doc) {
                let mains = Set(oldMains + (doc.libraryUse.item(update.id)?.mains ?? []))
                Components.sync(&doc, mains: mains)
            }
        }
    }

    /// After the last pending change of a library was taken, it counts as being at its current version.
    static func settle(_ library: UUID, manifest: LibraryManifest, in doc: inout DesignDocument) {
        guard let i = doc.libraryUse.libraries.firstIndex(where: { $0.id == library }),
              doc.pendingLibraryUpdates(manifests: [library: manifest]).isEmpty else { return }
        doc.libraryUse.libraries[i].version = manifest.version
        doc.libraryUse.libraries[i].name = manifest.name
    }
}
