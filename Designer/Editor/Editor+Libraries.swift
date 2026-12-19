import AppKit
import Observation

/// Per-window state for shared libraries: which sheets are open and where libraries are read from.
/// The operations on the document are `Editor` methods below.
@MainActor @Observable
final class LibraryController {
    @ObservationIgnored weak var editor: Editor?
    /// Where libraries are published to and read from; tests point this at a temporary folder.
    @ObservationIgnored var catalog: LibraryCatalog = .shared

    var isPublishPresented = false
    var isLibrariesPresented = false
    var isReviewPresented = false
    var lastError: String?
    /// What the publish sheet is about to write.
    private(set) var preview: LibrarySnapshot?
    private(set) var isPublishing = false

    init(editor: Editor) { self.editor = editor }

    /// Scans for libraries and warms the snapshots of the enabled ones.
    func start() async {
        await catalog.refresh()
        let ids = editor?.document.libraryUse.enabled.map(\.id) ?? []
        await catalog.preload(ids)
    }

    // MARK: Publishing

    /// The library this document would publish now, numbered after the last published version.
    func makeSnapshot(name: String) -> LibrarySnapshot? {
        guard let doc = editor?.document else { return nil }
        let previous = catalog.manifest(doc.documentID)
        let last = max(previous?.version ?? 0, doc.libraryPublish?.version ?? 0)
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return LibrarySnapshot.build(from: doc, name: trimmed.isEmpty ? "Untitled Library" : trimmed, previous: previous, version: last + 1)
    }

    var defaultName: String {
        editor?.document.libraryPublish?.name ?? editor?.versionHistory.window?.title ?? "Untitled Library"
    }

    func beginPublish() {
        lastError = nil
        Task {
            await catalog.refresh()
            refreshPreview(name: defaultName)
            isPublishPresented = true
        }
    }

    func refreshPreview(name: String) { preview = makeSnapshot(name: name) }

    /// Is there anything to publish that the last version doesn't have?
    var canPublish: Bool {
        guard let p = preview, let doc = editor?.document, !(p.manifest.components.isEmpty && p.manifest.styles.isEmpty) else { return false }
        return catalog.manifest(doc.documentID) == nil || !p.manifest.changes.isEmpty
    }

    /// Writes the snapshot and records on the document that it is a library.
    @discardableResult
    func publish(name: String) async -> Bool {
        guard let editor, let snapshot = makeSnapshot(name: name) else { return false }
        isPublishing = true
        defer { isPublishing = false }
        do {
            try await catalog.publish(snapshot)
        } catch {
            lastError = error.localizedDescription
            return false
        }
        editor.recordPublish(snapshot.manifest)
        preview = nil
        return true
    }

    /// Synchronous publish, for tests.
    @discardableResult
    func publishNow(name: String) -> Bool {
        guard let editor, let snapshot = makeSnapshot(name: name) else { return false }
        do { try catalog.publishNow(snapshot) } catch { lastError = error.localizedDescription; return false }
        editor.recordPublish(snapshot.manifest)
        return true
    }

    func addLibraryFile(_ url: URL) {
        do { try catalog.addFile(url); lastError = nil } catch { lastError = error.localizedDescription }
    }

    func chooseLibraryFile() {
        let panel = NSOpenPanel()
        panel.title = "Add Library"
        panel.message = "Choose a library snapshot or a Designer document that has components and styles."
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        addLibraryFile(url)
    }
}

// MARK: - Editor

/// One component (or set) offered by an enabled library.
struct LibraryComponentRow: Identifiable, Equatable {
    var id: UUID
    var name: String
    var isSet: Bool
}

struct LibrarySection: Identifiable, Equatable {
    var id: UUID
    var name: String
    var isAvailable: Bool
    var components: [LibraryComponentRow]
}

enum LibraryItemStatus: Equatable {
    case available
    /// The library file can't be found; copies keep rendering from the document.
    case unavailable
    /// The library no longer offers it.
    case removed
}

extension Editor {
    var libraryCatalog: LibraryCatalog { sharedLibraries.catalog }

    // MARK: Queries

    /// Enabled libraries and what they offer, for the Components list.
    var librarySections: [LibrarySection] {
        _ = structureVersion
        let doc = document
        return doc.libraryUse.enabled.map { sub in
            if let m = libraryCatalog.manifest(sub.id) {
                return LibrarySection(id: sub.id, name: m.name, isAvailable: true,
                                      components: m.listedComponents.map { LibraryComponentRow(id: $0.id, name: $0.name, isSet: $0.isSet) })
            }
            let cached = doc.libraryUse.items.filter { $0.libraryID == sub.id && !$0.isDependency && !$0.isRemoved }
            return LibrarySection(id: sub.id, name: sub.name, isAvailable: false,
                                  components: cached.map { LibraryComponentRow(id: $0.id, name: $0.name, isSet: doc.nodes[$0.id]?.isVariantSet == true) })
        }
    }

    var pendingLibraryUpdates: [LibraryUpdate] {
        _ = structureVersion
        guard !document.libraryUse.enabled.isEmpty else { return [] }
        return document.pendingLibraryUpdates(manifests: libraryCatalog.manifests)
    }

    func libraryName(_ id: UUID) -> String {
        libraryCatalog.manifest(id)?.name ?? document.libraryUse.subscription(id)?.name ?? "Library"
    }

    /// Where an instance of `main` comes from, if it is a library component.
    func libraryOrigin(ofMain main: UUID) -> (library: String, status: LibraryItemStatus)? {
        guard let item = document.libraryUse.item(forMain: main) else { return nil }
        return (libraryName(item.libraryID), libraryStatus(of: item))
    }

    func libraryStatus(of item: CachedLibraryItem) -> LibraryItemStatus {
        if item.isRemoved { return .removed }
        guard let m = libraryCatalog.manifest(item.libraryID) else { return .unavailable }
        return m.component(item.id) == nil ? .removed : .available
    }

    /// Whether a cached style is still offered; nil for the document's own styles.
    func libraryStyleStatus(_ id: UUID) -> LibraryItemStatus? {
        guard let lib = document.styles.libraryID(ofStyle: id) else { return nil }
        if document.libraryUse.removedStyles.contains(id) { return .removed }
        guard let m = libraryCatalog.manifest(lib) else { return .unavailable }
        return m.styles.hasStyle(id) ? .available : .removed
    }

    // MARK: Enabling

    func setLibrary(_ id: UUID, enabled: Bool) {
        if enabled {
            guard let info = libraryCatalog.info(id) else { return }
            let m = info.manifest
            let path = info.isExternal ? info.url.path : nil
            guard id != document.documentID else { return }
            perform("Enable Library", structure: false) { doc in
                LibraryCache.enable(m, path: path, in: &doc)
                doc.syncStyles()
            }
            Task { await libraryCatalog.preload([id]) }
        } else {
            guard document.libraryUse.subscription(id) != nil else { return }
            perform("Disable Library", structure: false) { LibraryCache.disable(id, in: &$0) }
        }
    }

    /// Forgets a library that is disabled (or gone).
    func forgetLibrary(_ id: UUID) {
        guard let sub = document.libraryUse.subscription(id), !sub.isEnabled else { return }
        perform("Remove Library", structure: false) { doc in
            LibraryCache.disable(id, in: &doc)
            doc.libraryUse.libraries.removeAll { $0.id == id }
        }
    }

    func recordPublish(_ m: LibraryManifest) {
        perform("Publish Library", structure: false) { $0.libraryPublish = LibraryPublishInfo(name: m.name, version: m.version, publishedAt: m.publishedAt) }
    }

    // MARK: Using library components

    /// Adds an instance of a library component (its first variant for a set) at the middle of
    /// the view, caching the component in the document in the same undo step.
    @discardableResult
    func insertLibraryComponent(library: UUID, component: UUID) -> UUID? {
        let alreadyCached = document.libraryUse.item(component)?.libraryID == library
        let snapshot = alreadyCached ? nil : libraryCatalog.snapshot(for: library)
        guard alreadyCached || snapshot != nil else { return nil }
        var parent: UUID?
        if selection.count == 1, let s = selection.first, let sn = document.nodes[s], sn.kind == .frame, !sn.isInstanceLayer { parent = s }
        let target = parent.flatMap { document.nodes[$0]?.center }
            ?? camera.toPage(CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2))
        let pi = pageIndex
        var inserted: UUID?
        perform("Insert Instance") { doc in
            if let snapshot { guard LibraryCache.cache(component, from: snapshot, in: &doc) else { return } }
            guard let mainID = doc.libraryUse.item(component)?.mains.first,
                  let main = doc.nodes[mainID],
                  let (root, nodes) = Components.makeInstance(of: mainID, in: doc).map({ ($0.root, $0.nodes) }) else { return }
            let d = (target - main.center).rounded
            for n in nodes { doc.nodes[n.id] = n }
            doc.insert(doc.nodes[root]!, parent: parent, pageIndex: pi)
            doc.translate(root, dx: d.x, dy: d.y)
            doc.refreshAncestorGroups(of: root)
            inserted = root
        }
        if let inserted { selection = [inserted] }
        return inserted
    }

    // MARK: Updates

    /// Takes the given changes in one undo step: cached copies are replaced, instances re-sync
    /// (keeping their overrides) and styles are rewritten.
    func acceptLibraryUpdates(_ updates: [LibraryUpdate], name: String = "Update Library") {
        guard !updates.isEmpty else { return }
        let catalog = libraryCatalog
        let manifests = catalog.manifests
        var snapshots: [UUID: LibrarySnapshot] = [:]
        for u in updates where !u.isStyle && u.kind != .removed {
            if snapshots[u.libraryID] == nil, let s = catalog.snapshot(for: u.libraryID) { snapshots[u.libraryID] = s }
        }
        perform(name, structure: true) { doc in
            for u in updates {
                guard let m = manifests[u.libraryID] else { continue }
                LibraryCache.apply(u, manifest: m, snapshot: snapshots[u.libraryID], in: &doc)
            }
            for lib in Set(updates.map(\.libraryID)) { if let m = manifests[lib] { LibraryCache.settle(lib, manifest: m, in: &doc) } }
            doc.syncStyles()
        }
    }

    func updateAllLibraries() { acceptLibraryUpdates(pendingLibraryUpdates, name: "Update Libraries") }
}

extension Editor {
    /// Picker entries: the document's own styles, then the styles of every enabled library.
    func styleEntries<S: Identifiable>(_ all: [S], library: KeyPath<S, UUID?>, make: (S) -> StyleEntry) -> [StyleEntry] where S.ID == UUID {
        let enabled = document.libraryUse.enabled
        var out: [StyleEntry] = []
        for s in all where s[keyPath: library] == nil { out.append(make(s)) }
        for sub in enabled {
            let name = libraryName(sub.id)
            for s in all where s[keyPath: library] == sub.id {
                var e = make(s)
                e.section = name
                e.isMissing = libraryStyleStatus(s.id) != .available
                out.append(e)
            }
        }
        return out
    }
}
