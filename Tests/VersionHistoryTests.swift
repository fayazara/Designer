import Foundation
import Testing
@testable import DesignerRendering

/// Version history: checkpoints, cap, named versions, asset dedupe, restore, ids and storage.
/// Everything writes into per-test temporary directories.
@Suite(.serialized)
struct VersionHistoryTests {
    func tempDir() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("DesignerVersionTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func rect(_ name: String, x: Double = 0) -> Node {
        var n = Node(kind: .rectangle, name: name, rect: CGRect(x: x, y: 0, width: 40, height: 40))
        n.fills = [Paint(RGBA(1, 0, 0))]
        return n
    }

    func document(_ names: [String]) -> DesignDocument {
        var doc = DesignDocument()
        for (i, n) in names.enumerated() { doc.insert(rect(n, x: Double(i) * 50), parent: nil, pageIndex: 0) }
        return doc
    }

    func withImage(_ doc: DesignDocument, id: UUID, bytes: Int = 4096) -> DesignDocument {
        var d = doc
        var n = Node(kind: .image, name: "Photo", rect: CGRect(x: 0, y: 100, width: 50, height: 50))
        n.imageRef = id
        d.insert(n, parent: nil, pageIndex: 0)
        d.assets[id] = Data(repeating: 7, count: bytes)
        return d
    }

    func count(_ dir: URL, _ sub: String) -> Int {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent(sub).path)) ?? []).count
    }

    // MARK: Checkpoints

    @Test func checkpointsAreStoredAndIdenticalOnesSkipped() async throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = VersionStore(directory: dir)
        let doc = document(["A"])
        let first = try await store.checkpoint(doc, kind: .automatic)
        #expect(first != nil)
        #expect(try await store.checkpoint(doc, kind: .automatic) == nil)
        #expect(try await store.checkpoint(document(["A", "B"]), kind: .save) != nil)
        #expect(await store.list().count == 2)
        // A fresh store over the same folder sees the same history.
        #expect(await VersionStore(directory: dir).list().count == 2)
    }

    @Test func namingIdenticalContentNamesTheExistingVersion() async throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = VersionStore(directory: dir)
        let doc = document(["A"])
        try await store.checkpoint(doc, kind: .automatic)
        let named = try #require(try await store.checkpoint(doc, kind: .named, name: "Milestone"))
        #expect(named.name == "Milestone" && named.isNamed)
        #expect(await store.list().count == 1)
    }

    @Test func capKeepsNewestAutomaticAndAllNamed() async throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = VersionStore(directory: dir, automaticLimit: 3)
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        var names: [String] = []
        for i in 0..<10 {
            names.append("L\(i)")
            let named = i == 1 || i == 2
            try await store.checkpoint(document(names), kind: named ? .named : .automatic,
                                       name: named ? "Keep \(i)" : nil, date: t0.addingTimeInterval(Double(i) * 60))
        }
        let list = await store.list()
        #expect(list.filter(\.isNamed).count == 2)
        #expect(list.filter { !$0.isNamed }.count == 3)
        // The survivors are the newest unnamed ones.
        let unnamed = list.filter { !$0.isNamed }.map(\.date)
        #expect(Set(unnamed) == Set([7, 8, 9].map { t0.addingTimeInterval(Double($0) * 60) }))
        // Pruned versions leave no files behind.
        #expect(count(dir, "versions") == list.count)
        for entry in list { _ = try await store.load(entry.id) }
    }

    // MARK: Assets

    @Test func imageAssetsAreStoredOncePerIdAcrossVersions() async throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = VersionStore(directory: dir)
        let image = UUID()
        var doc = withImage(document(["A"]), id: image, bytes: 100_000)
        for i in 0..<5 {
            doc.insert(rect("extra\(i)", x: Double(i) * 70), parent: nil, pageIndex: 0)
            try await store.checkpoint(doc, kind: .automatic)
        }
        #expect(await store.list().count == 5)
        #expect(count(dir, "assets") == 1)
        // Version files exclude image bytes, so they stay small however large the image is.
        for e in await store.list() { #expect(e.bytes < 20_000) }
        // Every version restores with its image.
        for e in await store.list() {
            let loaded = try await store.load(e.id)
            #expect(loaded.assets[image]?.count == 100_000)
        }
    }

    @Test func unusedAssetsAreCollectedWhenTheLastVersionUsingThemGoes() async throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = VersionStore(directory: dir)
        let image = UUID()
        let entry = try #require(try await store.checkpoint(withImage(document(["A"]), id: image), kind: .automatic))
        let plain = try #require(try await store.checkpoint(document(["B"]), kind: .automatic))
        #expect(count(dir, "assets") == 1)
        try await store.delete(entry.id)
        #expect(count(dir, "assets") == 0)
        _ = try await store.load(plain.id)
    }

    // MARK: Restore

    @Test func loadReturnsTheStoredDocument() async throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = VersionStore(directory: dir)
        let image = UUID()
        let doc = withImage(document(["A", "B", "C"]), id: image)
        let entry = try #require(try await store.checkpoint(doc, kind: .named, name: "v1"))
        let loaded = try await store.load(entry.id)
        #expect(try VersionHistory.encode(loaded) == VersionHistory.encode(doc))
        #expect(loaded.documentID == doc.documentID)
        #expect(loaded.assets[image] == doc.assets[image])
    }

    @Test func renameAndDelete() async throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = VersionStore(directory: dir)
        let a = try #require(try await store.checkpoint(document(["A"]), kind: .automatic))
        try await store.rename(a.id, to: "  First  ")
        var list = await store.list()
        #expect(list[0].name == "First" && list[0].isNamed)
        try await store.rename(a.id, to: "")
        list = await store.list()
        #expect(list[0].name == nil && !list[0].isNamed)
        try await store.delete(a.id)
        #expect(await store.list().isEmpty)
        #expect(count(dir, "versions") == 0)
    }

    @Test func restoreIsOneUndoableStepAndKeepsTheDocumentID() async throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let undo = UndoManager()
        undo.groupsByEvent = false
        let editor = Editor(document: document(["A", "B"]))
        editor.undoManager = undo
        let history = VersionHistory(editor: editor, root: dir)
        let id = editor.document.documentID

        let old = try #require(await history.checkpoint(.named, name: "Old"))
        undo.beginUndoGrouping()
        editor.perform("Add") { $0.insert(self.rect("C", x: 200), parent: nil, pageIndex: 0) }
        undo.endUndoGrouping()
        #expect(editor.document.nodes.count == 3)

        undo.beginUndoGrouping()
        #expect(await history.restore(old.id))
        undo.endUndoGrouping()
        #expect(editor.document.nodes.count == 2)
        #expect(editor.document.documentID == id)
        // Restoring checkpointed the state it replaced.
        #expect(history.entries.count == 2)

        undo.undo()
        #expect(editor.document.nodes.count == 3)
        undo.redo()
        #expect(editor.document.nodes.count == 2)
    }

    // MARK: IDs and locations

    @Test func documentIDSurvivesSaveAndOpen() throws {
        let doc = document(["A"])
        let decoded = try JSONDecoder().decode(DesignDocument.self, from: VersionHistory.encode(doc))
        #expect(decoded.documentID == doc.documentID)
        #expect(try VersionHistory.encode(decoded) == VersionHistory.encode(doc))
        #expect(DesignDocument().documentID != DesignDocument().documentID)
    }

    @Test func filesWithoutAnIDStillOpen() throws {
        let json = try #require(String(data: VersionHistory.encode(document(["A"])), encoding: .utf8))
        // Strip the id the way a file saved by an older build lacks it.
        let legacy = try JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
        var object = legacy
        object["id"] = nil
        let data = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(DesignDocument.self, from: data)
        #expect(decoded.nodes.count == 1)
        #expect(decoded.documentID != legacy["id"].flatMap { ($0 as? String).flatMap(UUID.init) })
    }

    @Test func flatDocumentsStoreVersionsUnderApplicationSupportKeyedByID() {
        // The document is a single flat JSON file, so history lives beside the app's data, not in the file.
        let id = UUID()
        let url = VersionStore.directory(forDocumentID: id)
        #expect(url.lastPathComponent == id.uuidString)
        #expect(url.deletingLastPathComponent().lastPathComponent == "Versions")
        #expect(url.path.contains("Application Support") || url.path.contains(FileManager.default.temporaryDirectory.path))
        let custom = tempDir(); defer { try? FileManager.default.removeItem(at: custom) }
        #expect(VersionStore.directory(forDocumentID: id, root: custom).deletingLastPathComponent() == custom)
    }

    // MARK: Concurrency

    @Test func encodingHappensOffTheMainThreadFromAnImmutableSnapshot() async throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let editor = Editor(document: document(["A"]))
        let history = VersionHistory(editor: editor, root: dir)
        let store = try #require(history.store)
        let entry = try #require(await history.checkpoint(.automatic))
        #expect(await store.lastEncodeWasOffMain)
        // Editing after the snapshot doesn't change what was stored.
        editor.perform("Add") { $0.insert(self.rect("B", x: 100), parent: nil, pageIndex: 0) }
        let stored = try await store.load(entry.id)
        #expect(stored.nodes.count == 1)
        #expect(editor.document.nodes.count == 2)
    }

    @Test func periodicCheckpointWaitsForChangesAndTheInterval() async throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let editor = Editor(document: document(["A"]))
        let history = VersionHistory(editor: editor, root: dir)
        history.interval = 600
        let now = Date()
        history.tick(now: now.addingTimeInterval(700))
        try await Task.sleep(for: .milliseconds(100))
        await history.refresh()
        #expect(history.entries.isEmpty)     // nothing changed yet

        editor.perform("Add") { $0.insert(self.rect("B", x: 100), parent: nil, pageIndex: 0) }
        history.tick(now: Date().addingTimeInterval(1))
        try await Task.sleep(for: .milliseconds(100))
        await history.refresh()
        #expect(history.entries.isEmpty)     // changed, but too soon

        history.tick(now: Date().addingTimeInterval(700))
        for _ in 0..<50 where history.entries.isEmpty {
            try await Task.sleep(for: .milliseconds(50))
            await history.refresh()
        }
        #expect(history.entries.count == 1)
    }

    @Test func entriesGroupByDayNewestFirst() async throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let editor = Editor(document: document(["A"]))
        let history = VersionHistory(editor: editor, root: dir)
        let store = try #require(history.store)
        let day = Date(timeIntervalSince1970: 1_700_000_000)
        try await store.checkpoint(document(["A"]), kind: .automatic, date: day)
        try await store.checkpoint(document(["A", "B"]), kind: .automatic, date: day.addingTimeInterval(60))
        try await store.checkpoint(document(["A", "B", "C"]), kind: .automatic, date: day.addingTimeInterval(3 * 86_400))
        await history.refresh()
        #expect(history.groups.count == 2)
        #expect(history.groups[0].day > history.groups[1].day)
        #expect(history.groups[1].entries.count == 2)
        #expect(history.groups[1].entries[0].date > history.groups[1].entries[1].date)
    }
}
