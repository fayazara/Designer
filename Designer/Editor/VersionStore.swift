import CryptoKit
import Foundation

/// One saved state of a document.
nonisolated struct VersionEntry: Codable, Identifiable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        /// Taken by the periodic timer, on resigning active or just before a restore.
        case automatic
        /// Taken when the user saved the document (⌘S).
        case save
        /// Named by the user ("Save to Version History…"). Never pruned.
        case named
    }

    var id: UUID
    var date: Date
    var kind: Kind
    var name: String?
    /// SHA-256 of the encoded document, to skip checkpoints that changed nothing.
    var hash: String
    /// Image assets this version needs; the bytes live once in the store's shared asset folder.
    var assetIDs: [UUID]
    var nodeCount: Int
    /// Compressed size on disk, excluding shared assets.
    var bytes: Int

    var isNamed: Bool { kind == .named }
}

nonisolated enum VersionStoreError: Error { case missingVersion, corrupt }

/// A document's version history on disk:
///
///     <directory>/index.json            the entry list
///     <directory>/versions/<id>.lzfse   one compressed JSON document per version, without image bytes
///     <directory>/assets/<asset id>     every image, once, however many versions use it
///
/// Everything runs on the actor's own executor. Callers hand over an immutable `DesignDocument`
/// value, so encoding, hashing and compressing never touch the main thread.
actor VersionStore {
    let directory: URL
    /// How many unnamed versions to keep. Named versions are never pruned.
    let automaticLimit: Int
    private var entries: [VersionEntry]?
    /// Whether the last checkpoint was encoded away from the main thread (asserted by tests).
    private(set) var lastEncodeWasOffMain = false

    init(directory: URL, automaticLimit: Int = 50) {
        self.directory = directory
        self.automaticLimit = automaticLimit
    }

    // MARK: Locations

    /// `~/Library/Application Support/Designer/Versions` (inside the container when sandboxed).
    static var defaultRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Designer", isDirectory: true).appendingPathComponent("Versions", isDirectory: true)
    }

    static func directory(forDocumentID id: UUID, root: URL = defaultRoot) -> URL {
        root.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private var indexURL: URL { directory.appendingPathComponent("index.json") }
    private var versionsURL: URL { directory.appendingPathComponent("versions", isDirectory: true) }
    private var assetsURL: URL { directory.appendingPathComponent("assets", isDirectory: true) }
    private func versionURL(_ id: UUID) -> URL { versionsURL.appendingPathComponent(id.uuidString + ".lzfse") }
    private func assetURL(_ id: UUID) -> URL { assetsURL.appendingPathComponent(id.uuidString) }

    // MARK: Reading

    /// Newest first.
    func list() -> [VersionEntry] {
        loadIndex().sorted { $0.date > $1.date }
    }

    func load(_ id: UUID) throws -> DesignDocument {
        guard let entry = loadIndex().first(where: { $0.id == id }) else { throw VersionStoreError.missingVersion }
        guard let compressed = try? Data(contentsOf: versionURL(id)),
              let json = try? (compressed as NSData).decompressed(using: .lzfse) as Data,
              var doc = try? JSONDecoder().decode(DesignDocument.self, from: json) else { throw VersionStoreError.corrupt }
        for asset in entry.assetIDs {
            if let data = try? Data(contentsOf: assetURL(asset)) { doc.assets[asset] = data }
        }
        return doc
    }

    // MARK: Writing

    /// Stores `document` as a new version and returns it. Returns nil when it is identical to the
    /// newest version (unless it is being named, which names that version instead).
    @discardableResult
    func checkpoint(_ document: DesignDocument, kind: VersionEntry.Kind, name: String? = nil, date: Date = Date()) throws -> VersionEntry? {
        var stripped = document
        let used = Set(document.nodes.values.flatMap { $0.assetRefs })
        let assetIDs = document.assets.keys.filter { used.contains($0) }.sorted { $0.uuidString < $1.uuidString }
        stripped.assets = [:]
        lastEncodeWasOffMain = !Thread.isMainThread

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let json = try encoder.encode(stripped)
        // Image identity belongs to the hash too: swapping an image changes assetRefs inside the JSON already.
        let hash = SHA256.hash(data: json).map { String(format: "%02x", $0) }.joined()

        var list = loadIndex()
        if let latest = list.max(by: { $0.date < $1.date }), latest.hash == hash {
            guard kind == .named, !latest.isNamed else { return nil }
            // Same content as the newest unnamed version: name that one rather than storing a copy.
            guard let i = list.firstIndex(where: { $0.id == latest.id }) else { return nil }
            list[i].kind = .named
            list[i].name = name
            try saveIndex(list)
            return list[i]
        }

        let fm = FileManager.default
        try fm.createDirectory(at: versionsURL, withIntermediateDirectories: true)
        try fm.createDirectory(at: assetsURL, withIntermediateDirectories: true)
        for id in assetIDs where !fm.fileExists(atPath: assetURL(id).path) {
            guard let data = document.assets[id] else { continue }
            try data.write(to: assetURL(id), options: .atomic)
        }
        let compressed = try (json as NSData).compressed(using: .lzfse) as Data
        let id = UUID()
        try compressed.write(to: versionURL(id), options: .atomic)

        let entry = VersionEntry(id: id, date: date, kind: kind, name: name, hash: hash, assetIDs: assetIDs,
                                 nodeCount: document.nodes.count, bytes: compressed.count)
        list.append(entry)
        list = prune(list)
        try saveIndex(list)
        collectGarbage(list)
        return entry
    }

    func rename(_ id: UUID, to name: String) throws {
        var list = loadIndex()
        guard let i = list.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        list[i].name = trimmed.isEmpty ? nil : trimmed
        // Naming an automatic version keeps it; clearing the name of a named one demotes it.
        if list[i].name != nil { list[i].kind = .named } else if list[i].kind == .named { list[i].kind = .save }
        try saveIndex(list)
    }

    func delete(_ id: UUID) throws {
        var list = loadIndex()
        list.removeAll { $0.id == id }
        try saveIndex(list)
        collectGarbage(list)
    }

    // MARK: Internals

    /// Drops the oldest unnamed versions beyond the limit.
    private func prune(_ list: [VersionEntry]) -> [VersionEntry] {
        let unnamed = list.filter { !$0.isNamed }.sorted { $0.date > $1.date }
        guard unnamed.count > automaticLimit else { return list }
        let drop = Set(unnamed.dropFirst(automaticLimit).map(\.id))
        return list.filter { !drop.contains($0.id) }
    }

    /// Removes version files with no entry and assets no version refers to.
    private func collectGarbage(_ list: [VersionEntry]) {
        let fm = FileManager.default
        let keepVersions = Set(list.map { $0.id.uuidString + ".lzfse" })
        for file in (try? fm.contentsOfDirectory(atPath: versionsURL.path)) ?? [] where !keepVersions.contains(file) {
            try? fm.removeItem(at: versionsURL.appendingPathComponent(file))
        }
        let keepAssets = Set(list.flatMap(\.assetIDs).map(\.uuidString))
        for file in (try? fm.contentsOfDirectory(atPath: assetsURL.path)) ?? [] where !keepAssets.contains(file) {
            try? fm.removeItem(at: assetsURL.appendingPathComponent(file))
        }
    }

    private func loadIndex() -> [VersionEntry] {
        if let entries { return entries }
        var list: [VersionEntry] = []
        if let data = try? Data(contentsOf: indexURL) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            list = (try? decoder.decode([VersionEntry].self, from: data)) ?? []
        }
        // Forget entries whose file has gone missing.
        list = list.filter { FileManager.default.fileExists(atPath: versionURL($0.id).path) }
        entries = list
        return list
    }

    private func saveIndex(_ list: [VersionEntry]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(list).write(to: indexURL, options: .atomic)
        entries = list
    }
}

/// One shared store per document id, so two windows can't write the same folder concurrently.
@MainActor
enum VersionStores {
    private static var stores: [URL: VersionStore] = [:]

    static func store(for documentID: UUID, root: URL = VersionStore.defaultRoot) -> VersionStore {
        let dir = VersionStore.directory(forDocumentID: documentID, root: root)
        if let s = stores[dir] { return s }
        let s = VersionStore(directory: dir)
        stores[dir] = s
        return s
    }

    static func drop(_ directory: URL) { stores[directory] = nil }
}
