import Foundation
import Testing
@testable import DesignerRendering

struct DesignPackageTests {
    let asset = UUID()
    let data = Data([0, 1, 2, 3, 4])

    private func fixture() -> DesignDocument {
        var doc = DesignDocument()
        var node = Node(kind: .rectangle, name: "Photo", rect: CGRect(x: 1, y: 2, width: 3, height: 4))
        node.imageRef = asset
        doc.assets[asset] = data
        doc.nodes[node.id] = node
        doc.pages[0].rootIDs = [node.id]
        return doc
    }

    @Test func existingDocumentRoundTrip() throws {
        guard let path = ProcessInfo.processInfo.environment["DESIGNER_STORAGE_SAMPLE"] else { return }
        let original = try DesignPackage.read(at: URL(fileURLWithPath: path))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).design")
        defer { try? FileManager.default.removeItem(at: url) }
        let start = Date()
        let full = try DesignPackage(original)
        let encoded = Date()
        try full.writeNew(to: url)
        print("Full encode", encoded.timeIntervalSince(start), "with write", Date().timeIntervalSince(start), "bytes", full.byteCount)
        let cache = DesignPackage.Cache()
        let first = try FileWrapper(url: url, options: [])
        var copy = try DesignPackage.read(first, cache: cache)
        #expect(copy.documentID == original.documentID)
        #expect(copy.pages == original.pages)
        #expect(copy.nodes.keys == original.nodes.keys)
        #expect(copy.assets == original.assets)
        print("Reopened", copy.pages.count, "pages,", copy.nodes.count, "nodes,", copy.assets.count, "assets")
        guard let id = copy.pages.flatMap(\.rootIDs).first else { return }
        copy.nodes[id]?.name += " (edited)"
        let edit = Date()
        let package = try DesignPackage(copy, cache: cache)
        let encodeTime = Date().timeIntervalSince(edit)
        let next = package.wrapper(reusing: first)
        let before = try #require(first.fileWrappers?["nodes"]?.fileWrappers)
        let after = try #require(next.fileWrappers?["nodes"]?.fileWrappers)
        let changed = after.filter { before[$0.key] !== $0.value }
        #expect(package.encodedChunkCount == 1)
        #expect(changed.count == 1)
        let payload = changed.values.reduce(0) { $0 + ($1.regularFileContents?.count ?? 0) }
        let unchanged = before.keys.filter { changed[$0] == nil }
        func fileNumbers() throws -> [NSNumber] {
            try unchanged.map { name in
                let path = url.appendingPathComponent("nodes").appendingPathComponent(name).path
                return try #require(FileManager.default.attributesOfItem(atPath: path)[.systemFileNumber] as? NSNumber)
            }
        }
        let numbers = try fileNumbers()
        let write = Date()
        try next.write(to: url, options: [.atomic, .withNameUpdating], originalContentsURL: url)
        print("Single edit encode", encodeTime, "write", Date().timeIntervalSince(write),
              "total", Date().timeIntervalSince(edit), "chunks", changed.count, "of", after.count, "layer bytes", payload)
        #expect(try fileNumbers() == numbers)
        let saved = try DesignPackage.read(at: url)
        #expect(saved.nodes[id]?.name == copy.nodes[id]?.name)
        #expect(saved.nodes.keys == copy.nodes.keys)
        #expect(saved.assets == copy.assets)
    }

    @Test func packageAndLegacyPreserveTheSameData() throws {
        var doc = fixture()
        var orphan = Node(kind: .rectangle, name: "Deleted", rect: .zero)
        let unused = UUID()
        orphan.imageRef = unused
        doc.nodes[orphan.id] = orphan
        doc.assets[unused] = Data([9])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).design")
        defer { try? FileManager.default.removeItem(at: url) }
        let package = try DesignPackage(doc)
        try package.writeNew(to: url)
        let file = try FileWrapper(url: url, options: [])
        #expect(package.matches(file))
        let images = try #require(file.fileWrappers?["assets"]?.fileWrappers)
        #expect(images.count == 1)
        #expect(images[asset.uuidString]?.regularFileContents == data)
        let compressed = try #require(file.fileWrappers?["document.json.lz4"]?.regularFileContents)
        let scene = try (compressed as NSData).decompressed(using: .lz4) as Data
        #expect(try JSONDecoder().decode(DesignDocument.self, from: scene).assets.isEmpty)
        let legacy = FileWrapper(regularFileWithContents: try JSONEncoder().encode(doc))
        for opened in [try DesignPackage.read(legacy), try DesignPackage.read(at: url)] {
            #expect(opened.documentID == doc.documentID)
            #expect(opened.pages == doc.pages)
            #expect(opened.nodes.count == 1)
            #expect(opened.assets == [asset: data])
        }
        _ = try LibraryStore.loadSnapshot(at: url)
    }

    @Test func resaveReusesOnlyUnchangedFiles() throws {
        var doc = fixture()
        let original = try DesignPackage(doc).wrapper()
        let folder = try #require(original.fileWrappers?["assets"])
        doc.pages[0].name = "Renamed"
        let changed = try DesignPackage(doc).wrapper(reusing: original)
        #expect(changed.fileWrappers?["assets"] === folder)
        #expect(try DesignPackage.read(changed).pages == doc.pages)
        doc.assets[asset] = Data([4, 3, 2, 1, 0])
        let replacement = try DesignPackage(doc)
        #expect(!replacement.matches(changed))
        let updated = replacement.wrapper(reusing: changed)
        #expect(try DesignPackage.read(updated).assets == doc.assets)
        doc.pages[0].rootIDs = []
        let empty = try DesignPackage(doc).wrapper(reusing: updated)
        #expect(empty.fileWrappers?["assets"]?.fileWrappers?.isEmpty == true)
    }

    @Test func singleEditAndMetadataSave() throws {
        var doc = fixture()
        for i in 0..<1024 {
            let node = Node(kind: .rectangle, name: "Layer \(i)", rect: .zero)
            doc.nodes[node.id] = node
            doc.pages[0].rootIDs.append(node.id)
        }
        let first = try DesignPackage(doc).wrapper()
        let cache = DesignPackage.Cache()
        var edited = try DesignPackage.read(first, cache: cache)
        let id = edited.pages[0].rootIDs[0]
        edited.nodes[id]?.name = "Edited"
        let saved = try DesignPackage(edited, cache: cache)
        #expect(saved.encodedChunkCount == 1)
        let second = saved.wrapper(reusing: first)
        let before = try #require(first.fileWrappers?["nodes"]?.fileWrappers)
        let after = try #require(second.fileWrappers?["nodes"]?.fileWrappers)
        #expect(before.count > 1)
        #expect(after.filter { before[$0.key] !== $0.value }.count == 1)
        #expect(try DesignPackage.read(second).nodes[id]?.name == "Edited")
        edited.pages[0].rootIDs.reverse()
        edited.pages[0].name = "Moved"
        let reordered = try DesignPackage(edited, cache: cache)
        #expect(reordered.encodedChunkCount == 0)
        let third = reordered.wrapper(reusing: second)
        #expect(third.fileWrappers?["nodes"] === second.fileWrappers?["nodes"])
        #expect(try DesignPackage.read(third).pages == edited.pages)
    }

    @Test func failedWriteRetryDeletionAndUndo() throws {
        let original = fixture()
        let cache = DesignPackage.Cache()
        let first = try DesignPackage(original, cache: cache).wrapper()
        let id = original.pages[0].rootIDs[0]
        var edited = original
        edited.nodes[id]?.name = "Retry"
        _ = try DesignPackage(edited, cache: cache) // Cancel before writing.
        let retry = try DesignPackage(edited, cache: cache)
        #expect(retry.encodedChunkCount == 0)
        let second = retry.wrapper(reusing: first)
        #expect(try DesignPackage.read(second).nodes[id]?.name == "Retry")
        edited.pages[0].rootIDs = []
        let deleted = try DesignPackage(edited, cache: cache).wrapper(reusing: second)
        let empty = try DesignPackage.read(deleted)
        #expect(empty.nodes.isEmpty && empty.assets.isEmpty)
        let restored = try DesignPackage(original, cache: cache).wrapper(reusing: deleted)
        #expect(try DesignPackage.read(restored).nodes == original.nodes)
        #expect(try DesignPackage.read(restored).assets == original.assets)
    }

    @Test func opensVersionOneAndUpgradesOnSave() throws {
        var doc = fixture()
        doc.assets = [:]
        let json = try JSONEncoder().encode(doc)
        let index = Data(#"{"formatVersion":1,"sceneBytes":\#(json.count),"assets":{"\#(asset.uuidString)":\#(data.count)}}"#.utf8)
        let old = FileWrapper(directoryWithFileWrappers: [
            "manifest.json": FileWrapper(regularFileWithContents: index),
            "document.json.lz4": FileWrapper(regularFileWithContents: try (json as NSData).compressed(using: .lz4) as Data),
            "assets": FileWrapper(directoryWithFileWrappers: [asset.uuidString: FileWrapper(regularFileWithContents: data)])
        ])
        let opened = try DesignPackage.read(old)
        #expect(opened.assets[asset] == data)
        let upgraded = try DesignPackage(opened).wrapper(reusing: old)
        #expect(upgraded.fileWrappers?["nodes"]?.isDirectory == true)
        #expect(try DesignPackage.read(upgraded).nodes == doc.nodes)
    }

    @Test func rejectsIncompleteAndFuturePackages() throws {
        let package = try DesignPackage(fixture())
        var files = try #require(package.wrapper().fileWrappers)
        for key in files.keys {
            var damaged = files
            damaged[key] = nil
            #expect(throws: DesignPackage.ReadError.self) {
                try DesignPackage.read(FileWrapper(directoryWithFileWrappers: damaged))
            }
        }
        let layers = files["nodes"]
        files["nodes"] = FileWrapper(directoryWithFileWrappers: [:])
        #expect(throws: DesignPackage.ReadError.self) {
            try DesignPackage.read(FileWrapper(directoryWithFileWrappers: files))
        }
        // A damaged index must not silently drop existing layers on the next save.
        let originalIndex = try #require(files["manifest.json"])
        let bytes = try #require(originalIndex.regularFileContents)
        var index = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        index["chunks"] = [String: Int]()
        files["nodes"] = layers
        files["manifest.json"] = FileWrapper(regularFileWithContents: try JSONSerialization.data(withJSONObject: index))
        #expect(throws: DesignPackage.ReadError.self) {
            try DesignPackage.read(FileWrapper(directoryWithFileWrappers: files))
        }
        files["manifest.json"] = originalIndex
        files["assets"] = FileWrapper(directoryWithFileWrappers: [
            asset.uuidString: FileWrapper(regularFileWithContents: Data([1]))
        ])
        #expect(throws: DesignPackage.ReadError.self) {
            try DesignPackage.read(FileWrapper(directoryWithFileWrappers: files))
        }
        files["manifest.json"] = FileWrapper(regularFileWithContents: Data(#"{"formatVersion":3}"#.utf8))
        #expect(throws: DesignPackage.ReadError.self) {
            try DesignPackage.read(FileWrapper(directoryWithFileWrappers: files))
        }
    }
}
