import Foundation

/// A .design package separates the editable scene from already-compressed image bytes.
/// Only immutable data travels between the import worker and the document opener.
nonisolated struct DesignPackage: Sendable {
    private struct Manifest: Codable {
        let formatVersion: Int
        let sceneBytes: Int
        let assets: [String: Int]
        let chunks: [String: Int]?
    }

    enum ReadError: LocalizedError {
        case unsupported(Int), corrupt, missingAsset(String)

        var errorDescription: String? {
            switch self {
            case .unsupported(let version): "Designer cannot read package version \(version)."
            case .corrupt: "The design package is incomplete or damaged."
            case .missingAsset(let name): "Image asset \(name) is missing or damaged."
            }
        }
    }

    private let manifest: Data
    private let scene: Data
    private let assets: [String: Data]
    private let chunks: [String: Chunk]
    let encodedChunkCount: Int
    var byteCount: Int {
        let sceneSize = chunks.values.reduce(manifest.count + scene.count) { $0 + $1.compressed.count }
        return assets.values.reduce(sceneSize) { $0 + $1.count }
    }

    init(_ document: DesignDocument, cache: Cache? = nil) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let model = DesignDocument.Scene(document, inlineContent: false)
        assets = Dictionary(uniqueKeysWithValues: model.assets.map { ($0.key.uuidString, $0.value) })
        let json = try encoder.encode(model)
        scene = try (json as NSData).compressed(using: .lz4) as Data
        (chunks, encodedChunkCount) = try Chunk.encode(model.ordered, nodes: document.nodes,
                                                       previous: cache?.load(), encoder: encoder)
        manifest = try encoder.encode(Manifest(formatVersion: 2, sceneBytes: json.count,
                                               assets: assets.mapValues(\.count), chunks: chunks.mapValues(\.length)))
        cache?.store(document, chunks: chunks)
    }

    func seed(_ cache: Cache, document: DesignDocument) {
        cache.store(document, chunks: chunks)
    }

    /// Reuse only byte-identical files from the actual save destination. The comparison
    /// cache may be newer than that destination after a cancelled or failed save.
    func wrapper(reusing previous: FileWrapper? = nil) -> FileWrapper {
        let old = previous?.children ?? [:]
        func file(_ data: Data, _ existing: FileWrapper?) -> FileWrapper {
            if let existing, existing.bytes == data { return existing }
            return FileWrapper(regularFileWithContents: data)
        }
        func directory(_ name: String, _ data: [String: Data]) -> FileWrapper {
            let files = old[name]?.children ?? [:]
            var result: [String: FileWrapper] = [:]
            var unchanged = files.count == data.count
            for (key, bytes) in data {
                let child = file(bytes, files[key])
                if child !== files[key] { unchanged = false }
                result[key] = child
            }
            if unchanged, let folder = old[name], folder.isDirectory { return folder }
            let folder = FileWrapper(directoryWithFileWrappers: result)
            // Foundation needs the previous directory name to hard-link unchanged
            // children during atomic saves. New regular files must keep a nil filename.
            if old[name]?.isDirectory == true { folder.filename = old[name]?.filename }
            return folder
        }
        return FileWrapper(directoryWithFileWrappers: [
            "manifest.json": file(manifest, old["manifest.json"]),
            "document.json.lz4": file(scene, old["document.json.lz4"]),
            "nodes": directory("nodes", chunks.mapValues(\.compressed)),
            "assets": directory("assets", assets)
        ])
    }

    func matches(_ wrapper: FileWrapper) -> Bool {
        guard let files = wrapper.children, files.count == 4,
              files["manifest.json"]?.bytes == manifest, files["document.json.lz4"]?.bytes == scene,
              let layers = files["nodes"]?.children, layers.count == chunks.count,
              let images = files["assets"]?.children, images.count == assets.count else { return false }
        return chunks.allSatisfy { layers[$0.key]?.bytes == $0.value.compressed }
            && assets.allSatisfy { images[$0.key]?.bytes == $0.value }
    }

    /// Publish a complete import only if its reserved name is still free.
    func writeNew(to target: URL) throws {
        // A sandbox save-panel grant can cover just the destination. Ask the system
        // for writable staging space on that volume instead of creating a sibling.
        let staging = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                  appropriateFor: target, create: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        let temporary = staging.appendingPathComponent("document")
        try wrapper().write(to: temporary, options: [], originalContentsURL: nil)
        try FileManager.default.moveItem(at: temporary, to: target)
    }

    /// Just the id, without reading the layers of a package.
    static func documentID(at url: URL) -> UUID? {
        struct Head: Decodable { let id: UUID }
        let scene = url.appending(path: "document.json.lz4")
        if let compressed = try? Data(contentsOf: scene) {
            guard let json = try? (compressed as NSData).decompressed(using: .lz4) as Data else { return nil }
            return try? JSONDecoder().decode(Head.self, from: json).id
        }
        return (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Head.self, from: $0).id }
    }

    static func read(at url: URL) throws -> DesignDocument {
        try read(contents(of: url))
    }

    /// The file as it is now. A `URL` remembers what it pointed at until the run loop turns, so
    /// one used before a save replaced the file can lead to the old, deleted package.
    static func contents(of url: URL) throws -> FileWrapper {
        try FileWrapper(url: URL(fileURLWithPath: url.path), options: .immediate)
    }

    static func read(_ wrapper: FileWrapper, cache: Cache? = nil) throws -> DesignDocument {
        let decoder = JSONDecoder()
        if let legacy = wrapper.bytes { return try decoder.decode(DesignDocument.self, from: legacy) }
        guard let files = wrapper.children, let metadata = files["manifest.json"]?.bytes else { throw ReadError.corrupt }
        struct Header: Decodable { let formatVersion: Int }
        let version = try decoder.decode(Header.self, from: metadata).formatVersion
        guard version == 1 || version == 2 else { throw ReadError.unsupported(version) }
        let index = try decoder.decode(Manifest.self, from: metadata)
        guard let compressed = files["document.json.lz4"]?.bytes,
              let images = files["assets"]?.children,
              let json = try? (compressed as NSData).decompressed(using: .lz4) as Data,
              json.count == index.sceneBytes else { throw ReadError.corrupt }
        var document = try decoder.decode(DesignDocument.self, from: json)
        guard document.assets.isEmpty else { throw ReadError.corrupt }
        var chunks: [String: Chunk] = [:]
        if version == 2 {
            guard document.nodes.isEmpty, let lengths = index.chunks,
                  let layers = files["nodes"]?.children,
                  Set(layers.keys.filter { $0.hasSuffix(".json.lz4") }) == Set(lengths.keys)
            else { throw ReadError.corrupt }
            for (name, length) in lengths {
                guard let bytes = layers[name]?.bytes,
                      let data = try? (bytes as NSData).decompressed(using: .lz4) as Data,
                      data.count == length else { throw ReadError.corrupt }
                let nodes = try decoder.decode([Node].self, from: data)
                for node in nodes {
                    guard document.nodes.updateValue(node, forKey: node.id) == nil else { throw ReadError.corrupt }
                }
                if cache != nil {
                    chunks[name] = Chunk(ids: Set(nodes.map(\.id)), compressed: bytes, length: length)
                }
            }
        }
        for (name, length) in index.assets {
            guard let id = UUID(uuidString: name), id.uuidString == name,
                  let bytes = images[name]?.bytes, bytes.count == length else { throw ReadError.missingAsset(name) }
            document.assets[id] = bytes
        }
        if version == 2 { cache?.store(document, chunks: chunks) }
        Components.upgradeOverrides(&document)
        return document
    }
}

// Accessing the wrong FileWrapper variant raises an Objective-C exception.
private extension FileWrapper {
    nonisolated var children: [String: FileWrapper]? { isDirectory ? fileWrappers : nil }
    nonisolated var bytes: Data? { isRegularFile ? regularFileContents : nil }
}
