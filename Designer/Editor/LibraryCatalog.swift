import Foundation
import Observation

/// A library the catalog can see: its manifest and the file it was read from.
nonisolated struct LibraryInfo: Identifiable, Equatable, Sendable {
    var manifest: LibraryManifest
    /// The snapshot (or document) the library's data comes from.
    var url: URL
    /// Added from a file elsewhere instead of published into the shared folder.
    var isExternal: Bool

    var id: UUID { manifest.id }
    var name: String { manifest.name }
}

nonisolated enum LibraryStoreError: Error, LocalizedError {
    case unreadable
    var errorDescription: String? { "That file isn't a Designer library or document." }
}

/// Reads and writes library files:
///
///     <root>/<library id>/manifest.json    the small part, read on refresh
///     <root>/<library id>/snapshot.json    manifest, component subtrees and images (the shareable file)
///     <root>/sources.json                  paths of libraries added from elsewhere
nonisolated enum LibraryStore {
    /// `~/Library/Application Support/Designer/Libraries`.
    static var defaultRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Designer", isDirectory: true).appendingPathComponent("Libraries", isDirectory: true)
    }

    static func directory(for id: UUID, root: URL) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return e
    }

    /// Writes the snapshot and its manifest. Returns the snapshot file.
    @discardableResult
    static func write(_ snapshot: LibrarySnapshot, root: URL) throws -> URL {
        let dir = directory(for: snapshot.manifest.id, root: root)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("snapshot.json")
        try encoder.encode(snapshot).write(to: file, options: .atomic)
        try encoder.encode(snapshot.manifest).write(to: dir.appendingPathComponent("manifest.json"), options: .atomic)
        return file
    }

    /// A snapshot file, or a design document (its components and styles as they are now).
    static func loadSnapshot(at url: URL) throws -> LibrarySnapshot {
        let file = try FileWrapper(url: url, options: [])
        if file.isRegularFile, let data = file.regularFileContents,
           let s = try? JSONDecoder().decode(LibrarySnapshot.self, from: data) { return s }
        guard let doc = try? DesignPackage.read(file) else { throw LibraryStoreError.unreadable }
        let name = doc.libraryPublish?.name ?? url.deletingPathExtension().lastPathComponent
        return LibrarySnapshot.build(from: doc, name: name, previous: nil, version: doc.libraryPublish?.version ?? 1,
                                     date: doc.libraryPublish?.publishedAt ?? Date())
    }

    static func sources(root: URL) -> [String] {
        guard let data = try? Data(contentsOf: root.appendingPathComponent("sources.json")),
              let list = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return list
    }

    static func saveSources(_ list: [String], root: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try encoder.encode(list).write(to: root.appendingPathComponent("sources.json"), options: .atomic)
    }

    /// Everything available: published libraries in the folder plus the added files that still exist.
    /// Where one library shows up twice, the newer version wins.
    static func scan(root: URL) -> [LibraryInfo] {
        var byID: [UUID: LibraryInfo] = [:]
        func offer(_ info: LibraryInfo) {
            if let have = byID[info.id], have.manifest.version >= info.manifest.version { return }
            byID[info.id] = info
        }
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        for dir in dirs where dir.hasDirectoryPath {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("manifest.json")),
                  let m = try? JSONDecoder().decode(LibraryManifest.self, from: data) else { continue }
            offer(LibraryInfo(manifest: m, url: dir.appendingPathComponent("snapshot.json"), isExternal: false))
        }
        for path in sources(root: root) {
            let url = URL(fileURLWithPath: path)
            guard let s = try? loadSnapshot(at: url) else { continue }
            offer(LibraryInfo(manifest: s.manifest, url: url, isExternal: true))
        }
        return byID.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

/// The libraries available on this Mac. Views read the manifests held here; snapshots (the
/// heavy part) load once on demand and are kept in memory, so editing never touches the disk.
@MainActor @Observable
final class LibraryCatalog {
    static let shared = LibraryCatalog()

    let root: URL
    private(set) var libraries: [LibraryInfo] = []
    private(set) var isRefreshing = false
    @ObservationIgnored private var snapshots: [UUID: LibrarySnapshot] = [:]

    init(root: URL = LibraryStore.defaultRoot) {
        self.root = root
    }

    func info(_ id: UUID) -> LibraryInfo? { libraries.first { $0.id == id } }
    func manifest(_ id: UUID) -> LibraryManifest? { info(id)?.manifest }
    var manifests: [UUID: LibraryManifest] { Dictionary(libraries.map { ($0.id, $0.manifest) }, uniquingKeysWith: { a, _ in a }) }

    // MARK: Refreshing

    /// Rescans the folder and added files off the main thread.
    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        let root = root
        let found = await Task.detached(priority: .utility) { LibraryStore.scan(root: root) }.value
        isRefreshing = false
        accept(found)
    }

    /// The same, synchronously (tests, and right after a write).
    func refreshNow() { accept(LibraryStore.scan(root: root)) }

    private func accept(_ found: [LibraryInfo]) {
        // A newer version replaces the held snapshot.
        for (id, s) in snapshots where found.first(where: { $0.id == id })?.manifest.version != s.manifest.version { snapshots[id] = nil }
        if found != libraries { libraries = found }
    }

    // MARK: Snapshots

    /// The library's data, loaded on first use. Nil when the library is gone or unreadable.
    func snapshot(for id: UUID) -> LibrarySnapshot? {
        if let s = snapshots[id] { return s }
        guard let info = info(id), let s = try? LibraryStore.loadSnapshot(at: info.url), s.manifest.id == id else { return nil }
        snapshots[id] = s
        return s
    }

    /// Loads snapshots in the background so the first insert doesn't read a file.
    func preload(_ ids: [UUID]) async {
        for id in ids where snapshots[id] == nil {
            guard let url = info(id)?.url else { continue }
            let loaded = await Task.detached(priority: .utility) { try? LibraryStore.loadSnapshot(at: url) }.value
            if let loaded, loaded.manifest.id == id, snapshots[id] == nil { snapshots[id] = loaded }
        }
    }

    // MARK: Publishing and adding

    func publishNow(_ snapshot: LibrarySnapshot) throws {
        try LibraryStore.write(snapshot, root: root)
        snapshots[snapshot.manifest.id] = snapshot
        refreshNow()
    }

    /// Writes off the main thread.
    func publish(_ snapshot: LibrarySnapshot) async throws {
        let root = root
        try await Task.detached(priority: .userInitiated) { _ = try LibraryStore.write(snapshot, root: root) }.value
        snapshots[snapshot.manifest.id] = snapshot
        await refresh()
    }

    /// Points the catalog at a snapshot or document file anywhere (a shared Dropbox folder, say).
    @discardableResult
    func addFile(_ url: URL) throws -> LibraryInfo {
        let snapshot = try LibraryStore.loadSnapshot(at: url)
        var list = LibraryStore.sources(root: root)
        if !list.contains(url.path) { list.append(url.path); try LibraryStore.saveSources(list, root: root) }
        snapshots[snapshot.manifest.id] = nil
        refreshNow()
        return info(snapshot.manifest.id) ?? LibraryInfo(manifest: snapshot.manifest, url: url, isExternal: true)
    }
}
