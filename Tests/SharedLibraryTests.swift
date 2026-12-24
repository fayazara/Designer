import AppKit
import Foundation
import Testing
@testable import DesignerRendering

/// Shared libraries: publishing, enabling, cached components and styles, updates, missing libraries.
/// Libraries live in per-test temporary folders.
@MainActor
struct SharedLibraryTests {
    func tempRoot() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("DesignerLibraryTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A library document: component "Button" (frame with a rect "Bg" and a text "Label", the
    /// text linked to a text style and the rect to a colour style) plus an image asset.
    struct Library {
        let editor: Editor
        let main: UUID, bg: UUID, label: UUID, image: UUID
        let colorStyle: UUID, textStyle: UUID
        let assetID = UUID()

        init() {
            var doc = DesignDocument()
            let color = ColorStyle(name: "Brand/Primary", color: RGBA(hex: "FF0000")!)
            let type = TypeStyle(name: "Body", from: TextStyle())
            doc.styles.colors = [color]
            doc.styles.texts = [type]
            var f = Node(kind: .frame, name: "Button", rect: CGRect(x: 300, y: 200, width: 120, height: 40))
            f.fills = [Paint(.white)]
            f.isComponent = true
            var bg = Node(kind: .rectangle, name: "Bg", rect: CGRect(x: 310, y: 210, width: 30, height: 20))
            bg.fills = [Paint(RGBA(hex: "FF0000")!)]
            bg.fills[0].styleID = color.id
            var label = Node(kind: .text, name: "Label", rect: CGRect(x: 350, y: 215, width: 60, height: 16))
            label.text = "Go"; label.textStyle = TextStyle(); label.fills = [Paint(.black)]
            var pic = Node(kind: .image, name: "Icon", rect: CGRect(x: 380, y: 205, width: 10, height: 10))
            let asset = assetID
            pic.imageRef = asset
            main = f.id; self.bg = bg.id; self.label = label.id; image = pic.id; colorStyle = color.id; textStyle = type.id
            doc.insert(f, parent: nil, pageIndex: 0)
            doc.insert(bg, parent: f.id, pageIndex: 0)
            doc.insert(label, parent: f.id, pageIndex: 0)
            doc.insert(pic, parent: f.id, pageIndex: 0)
            doc.assets[asset] = Data(repeating: 9, count: 64)
            editor = Editor(document: doc)
        }

        var doc: DesignDocument { editor.document }
    }

    /// A consumer document with a catalog over `root`.
    func consumer(root: URL) -> Editor {
        let e = Editor(document: DesignDocument())
        e.sharedLibraries.catalog = LibraryCatalog(root: root)
        return e
    }

    func publish(_ lib: Library, root: URL, name: String = "Kit") -> LibraryManifest {
        lib.editor.sharedLibraries.catalog = LibraryCatalog(root: root)
        #expect(lib.editor.sharedLibraries.publishNow(name: name))
        return lib.editor.sharedLibraries.catalog.manifest(lib.doc.documentID)!
    }

    // MARK: Publishing

    @Test func snapshotHoldsComponentsAssetsAndStyles() throws {
        let lib = Library()
        let snap = LibrarySnapshot.build(from: lib.doc, name: "Kit", previous: nil)
        #expect(snap.manifest.id == lib.doc.documentID && snap.manifest.version == 1 && snap.manifest.name == "Kit")
        #expect(snap.manifest.components.map(\.id) == [lib.main])
        let nodes = try #require(snap.nodes(of: lib.main))
        #expect(nodes.count == 4)
        // The root sits at the origin, children keep their offsets.
        #expect(nodes[0].x == 0 && nodes[0].y == 0 && nodes[0].parentID == nil)
        #expect(nodes.first { $0.id == lib.bg }?.x == 10)
        #expect(snap.assets[lib.assetID.uuidString] != nil)
        #expect(snap.manifest.styles.colors.count == 1 && snap.manifest.styles.texts.count == 1)
        #expect(snap.manifest.changes.count == 3 && snap.manifest.changes.allSatisfy { $0.kind == .added })
    }

    @Test func publishDiffListsAddedChangedRemoved() throws {
        let root = tempRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let lib = Library()
        let v1 = publish(lib, root: root)
        #expect(v1.version == 1)
        #expect(lib.doc.libraryPublish?.version == 1)
        // Nothing changed: moving the main doesn't count either.
        lib.editor.perform("Move") { $0.translate(lib.main, dx: 100, dy: 50) }
        let same = try #require(lib.editor.sharedLibraries.makeSnapshot(name: "Kit"))
        #expect(same.manifest.version == 2 && same.manifest.changes.isEmpty)

        // Change the component, add a second one, rename a style, drop the text style.
        lib.editor.update([lib.bg], key: "", name: "Fill") { $0.fills = [Paint(RGBA(hex: "00FF00")!)] }
        var extra = Node(kind: .frame, name: "Badge", rect: CGRect(x: 0, y: 400, width: 20, height: 20))
        extra.isComponent = true
        let extraID = extra.id
        lib.editor.perform("Add") { $0.insert(extra, parent: nil, pageIndex: 0) }
        lib.editor.renameStyle(lib.colorStyle, to: "Brand/Accent")
        lib.editor.deleteStyle(lib.textStyle)
        let snap = try #require(lib.editor.sharedLibraries.makeSnapshot(name: "Kit"))
        func change(_ id: UUID) -> LibraryChange.Kind? { snap.manifest.changes.first { $0.id == id }?.kind }
        #expect(change(lib.main) == .changed)
        #expect(change(extraID) == .added)
        #expect(change(lib.colorStyle) == .changed)
        #expect(change(lib.textStyle) == .removed)
        #expect(snap.manifest.version == 2)
    }

    @Test func publishWritesFilesAndCatalogSeesThem() throws {
        let root = tempRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let lib = Library()
        let m = publish(lib, root: root)
        let dir = root.appendingPathComponent(lib.doc.documentID.uuidString)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("snapshot.json").path))
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("manifest.json").path))
        let fresh = LibraryCatalog(root: root)
        fresh.refreshNow()
        #expect(fresh.libraries.map(\.id) == [m.id])
        #expect(fresh.snapshot(for: m.id)?.nodes(of: lib.main)?.count == 4)
    }

    @Test func libraryCanBeAddedFromASnapshotOrDocumentFile() throws {
        let root = tempRoot(), elsewhere = tempRoot()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: elsewhere) }
        let lib = Library()
        let snap = LibrarySnapshot.build(from: lib.doc, name: "Shared", previous: nil)
        let snapFile = elsewhere.appendingPathComponent("shared.json")
        try JSONEncoder().encode(snap).write(to: snapFile)
        let docFile = elsewhere.appendingPathComponent("doc.design")
        try JSONEncoder().encode(Library().doc).write(to: docFile)

        let catalog = LibraryCatalog(root: root)
        let a = try catalog.addFile(snapFile)
        #expect(a.isExternal && a.name == "Shared")
        let b = try catalog.addFile(docFile)
        #expect(b.name == "doc")
        #expect(catalog.libraries.count == 2)
        #expect(throws: Error.self) { try catalog.addFile(elsewhere.appendingPathComponent("missing.json")) }
        // The paths are remembered.
        let again = LibraryCatalog(root: root)
        again.refreshNow()
        #expect(again.libraries.count == 2)
    }

    // MARK: Enabling

    @Test func enableAndDisable() {
        let root = tempRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let lib = Library()
        let m = publish(lib, root: root)
        let e = consumer(root: root)
        e.sharedLibraries.catalog.refreshNow()
        e.setLibrary(m.id, enabled: true)
        #expect(e.document.libraryUse.subscription(m.id)?.isEnabled == true)
        #expect(e.document.libraryUse.subscription(m.id)?.version == 1)
        // Styles are cached with their library.
        #expect(e.document.styles.color(lib.colorStyle)?.libraryID == m.id)
        #expect(e.librarySections.first?.components.map(\.name) == ["Button"])
        #expect(e.colorStyleEntries.first?.section == "Kit")
        e.setLibrary(m.id, enabled: false)
        #expect(e.document.libraryUse.subscription(m.id)?.isEnabled == false)
        #expect(e.document.styles.colors.isEmpty && e.librarySections.isEmpty)
        // A library can't be enabled in its own document.
        lib.editor.sharedLibraries.catalog = e.sharedLibraries.catalog
        lib.editor.setLibrary(m.id, enabled: true)
        #expect(lib.doc.libraryUse.libraries.isEmpty)
    }

    // MARK: Instances from the cache

    func insertButton(_ e: Editor, _ m: LibraryManifest, lib: Library) throws -> UUID {
        e.setLibrary(m.id, enabled: true)
        return try #require(e.insertLibraryComponent(library: m.id, component: lib.main))
    }

    @Test func instanceOfRemoteComponentRendersFromCache() throws {
        let root = tempRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let lib = Library()
        let m = publish(lib, root: root)
        let e = consumer(root: root)
        e.sharedLibraries.catalog.refreshNow()
        let inst = try insertButton(e, m, lib: lib)
        let doc = e.document
        let root0 = try #require(doc.nodes[inst])
        #expect(root0.componentID == lib.main && root0.isComponent == nil)
        #expect(root0.childIDs.count == 3)
        let sources = root0.childIDs.compactMap { doc.nodes[$0]?.sourceID }
        #expect(sources.contains(lib.bg))
        // The cached main is in the document but on no page.
        #expect(doc.nodes[lib.main]?.isMainComponent == true && doc.pageIndex(containing: lib.main) == nil)
        #expect(doc.libraryUse.item(forMain: lib.main)?.libraryID == m.id)
        #expect(doc.assets[lib.assetID] != nil)
        // The Components list shows no main of its own.
        #expect(e.componentItems.isEmpty)
        // The cached copy isn't selectable or reachable through "Go to Main".
        e.selection = [inst]
        e.goToMainComponent()
        #expect(e.selection == [inst])
        #expect(e.libraryOrigin(ofMain: lib.main)?.status == .available)
    }

    @Test func remoteInstanceKeepsRenderingWithoutTheLibrary() throws {
        let root = tempRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let lib = Library()
        let m = publish(lib, root: root)
        let e = consumer(root: root)
        e.sharedLibraries.catalog.refreshNow()
        let inst = try insertButton(e, m, lib: lib)
        let bgLayer = try #require(e.document.nodes[inst]?.childIDs.first { e.document.nodes[$0]?.sourceID == lib.bg })
        let beforeFill = e.document.nodes[bgLayer]?.fills

        // The library file disappears: nothing changes in the document.
        try FileManager.default.removeItem(at: root)
        e.sharedLibraries.catalog.refreshNow()
        #expect(e.sharedLibraries.catalog.libraries.isEmpty)
        #expect(e.libraryOrigin(ofMain: lib.main)?.status == .unavailable)
        #expect(e.librarySections.first?.isAvailable == false)
        #expect(e.librarySections.first?.components.map(\.name) == ["Button"])
        e.update([inst], key: "k", name: "Move") { $0.x += 10 }
        #expect(e.document.nodes[inst]?.componentID == lib.main)
        #expect(e.document.nodes[bgLayer]?.fills == beforeFill)
        #expect(e.pendingLibraryUpdates.isEmpty)
        // Inserting another instance works from the cache too.
        #expect(e.insertLibraryComponent(library: m.id, component: lib.main) != nil)
        // And the instance can still be detached.
        e.selection = [inst]
        e.detachInstance()
        #expect(e.document.nodes[inst]?.componentID == nil)
    }

    // MARK: Updates

    @Test func updatePropagatesAndKeepsOverrides() throws {
        let root = tempRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let lib = Library()
        let m1 = publish(lib, root: root)
        let e = consumer(root: root)
        e.sharedLibraries.catalog.refreshNow()
        let inst = try insertButton(e, m1, lib: lib)
        let labelLayer = try #require(e.document.nodes[inst]?.childIDs.first { e.document.nodes[$0]?.sourceID == lib.label })
        e.update([labelLayer], key: "", name: "Text") { $0.text = "Buy" }
        #expect(e.document.nodes[labelLayer]?.hasOverride(.characters) == true)
        #expect(e.pendingLibraryUpdates.isEmpty)

        // The library edits the background colour, adds a layer and publishes version 2.
        lib.editor.update([lib.bg], key: "", name: "Fill") { $0.fills = [Paint(RGBA(hex: "0000FF")!)] }
        var dot = Node(kind: .ellipse, name: "Dot", rect: CGRect(x: 395, y: 220, width: 8, height: 8))
        dot.fills = [Paint(.black)]
        let dotID = dot.id
        lib.editor.perform("Add dot") { $0.insert(dot, parent: lib.main, pageIndex: 0) }
        lib.editor.update([lib.label], key: "", name: "Text") { $0.text = "Library text" }
        let m2 = publish(lib, root: root)
        #expect(m2.version == 2)
        e.sharedLibraries.catalog.refreshNow()
        let pending = e.pendingLibraryUpdates
        #expect(pending.count == 1 && pending[0].id == lib.main && pending[0].kind == .changed)

        e.updateAllLibraries()
        let doc = e.document
        let kids = doc.nodes[inst]!.childIDs
        // New layer arrived, new fill arrived, the text override survived.
        #expect(kids.count == 4)
        #expect(kids.contains { doc.nodes[$0]?.sourceID == dotID })
        let bgLayer = try #require(kids.first { doc.nodes[$0]?.sourceID == lib.bg })
        #expect(doc.nodes[bgLayer]?.fills.first?.color == RGBA(hex: "0000FF")!)
        #expect(doc.nodes[labelLayer]?.text == "Buy" && doc.nodes[labelLayer]?.hasOverride(.characters) == true)
        #expect(doc.libraryUse.subscription(m1.id)?.version == 2)
        #expect(e.pendingLibraryUpdates.isEmpty)
    }

    @Test func updateAllIsOneUndoStepAndAcceptsPerItem() throws {
        let root = tempRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let lib = Library()
        let m1 = publish(lib, root: root)
        let e = consumer(root: root)
        let um = UndoManager()
        um.groupsByEvent = false
        e.undoManager = um
        e.sharedLibraries.catalog.refreshNow()
        um.beginUndoGrouping()
        let inst = try insertButton(e, m1, lib: lib)
        um.endUndoGrouping()
        lib.editor.update([lib.bg], key: "", name: "Fill") { $0.fills = [Paint(RGBA(hex: "0000FF")!)] }
        lib.editor.updateColorStyle(lib.colorStyle, color: RGBA(hex: "112233")!)
        _ = publish(lib, root: root)
        e.sharedLibraries.catalog.refreshNow()
        #expect(e.pendingLibraryUpdates.count == 2)

        // Accept just the style first.
        let style = try #require(e.pendingLibraryUpdates.first { $0.isStyle })
        um.beginUndoGrouping(); e.acceptLibraryUpdates([style]); um.endUndoGrouping()
        #expect(e.document.styles.color(lib.colorStyle)?.color == RGBA(hex: "112233")!)
        #expect(e.pendingLibraryUpdates.count == 1)
        #expect(e.document.libraryUse.subscription(m1.id)?.version == 1)

        um.beginUndoGrouping(); e.updateAllLibraries(); um.endUndoGrouping()
        #expect(e.pendingLibraryUpdates.isEmpty)
        #expect(e.document.libraryUse.subscription(m1.id)?.version == 2)
        um.undo()
        #expect(e.pendingLibraryUpdates.count == 1)
        let bg = e.document.nodes[inst]!.childIDs.first { e.document.nodes[$0]?.sourceID == lib.bg }!
        #expect(e.document.nodes[bg]?.fills.first?.color != RGBA(hex: "0000FF")!)
    }

    // MARK: Styles

    @Test func libraryStyleLinksAndUpdates() throws {
        let root = tempRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let lib = Library()
        let m1 = publish(lib, root: root)
        let e = consumer(root: root)
        e.sharedLibraries.catalog.refreshNow()
        e.setLibrary(m1.id, enabled: true)
        var r = Node(kind: .rectangle, name: "Box", rect: CGRect(x: 0, y: 0, width: 50, height: 50))
        r.fills = [Paint(.white)]
        let rect = r.id
        e.perform("Add") { $0.insert(r, parent: nil, pageIndex: 0) }
        e.selection = [rect]
        e.applyColorStyle(lib.colorStyle, toFill: 0)
        #expect(e.document.nodes[rect]?.fills[0].styleID == lib.colorStyle)
        #expect(e.document.nodes[rect]?.fills[0].color == RGBA(hex: "FF0000")!)
        #expect(e.colorStyleEntries.map(\.id) == [lib.colorStyle])
        // Library styles are not "local styles".
        #expect(e.styles.local.isEmpty)

        lib.editor.updateColorStyle(lib.colorStyle, color: RGBA(hex: "00AA00")!)
        _ = publish(lib, root: root)
        e.sharedLibraries.catalog.refreshNow()
        #expect(e.pendingLibraryUpdates.contains { $0.isStyle && $0.id == lib.colorStyle && $0.kind == .changed })
        e.updateAllLibraries()
        #expect(e.document.nodes[rect]?.fills[0].color == RGBA(hex: "00AA00")!)
        #expect(e.document.nodes[rect]?.fills[0].styleID == lib.colorStyle)

        // The library drops the style: the layer keeps the link and the value, flagged missing.
        lib.editor.deleteStyle(lib.colorStyle)
        _ = publish(lib, root: root)
        e.sharedLibraries.catalog.refreshNow()
        #expect(e.libraryStyleStatus(lib.colorStyle) == .removed)
        #expect(e.colorStyleEntries.first?.isMissing == true)
        e.updateAllLibraries()
        #expect(e.document.styles.color(lib.colorStyle) != nil)
        #expect(e.document.nodes[rect]?.fills[0].color == RGBA(hex: "00AA00")!)
        #expect(e.pendingLibraryUpdates.isEmpty)
    }

    // MARK: Missing components

    @Test func removedComponentLeavesInstancesRenderingWithMissingStatus() throws {
        let root = tempRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let lib = Library()
        let m1 = publish(lib, root: root)
        let e = consumer(root: root)
        e.sharedLibraries.catalog.refreshNow()
        let inst = try insertButton(e, m1, lib: lib)
        // Unpublish: the main stops being a component.
        lib.editor.perform("Unmake") { $0.nodes[lib.main]?.isComponent = nil }
        _ = publish(lib, root: root)
        e.sharedLibraries.catalog.refreshNow()
        #expect(e.libraryOrigin(ofMain: lib.main)?.status == .removed)
        #expect(e.pendingLibraryUpdates.first?.kind == .removed)
        #expect(e.librarySections.first?.components.isEmpty == true)
        e.updateAllLibraries()
        #expect(e.pendingLibraryUpdates.isEmpty)
        #expect(e.document.nodes[inst]?.componentID == lib.main)
        #expect(e.document.nodes[inst]?.childIDs.count == 3)
        #expect(e.libraryOrigin(ofMain: lib.main)?.status == .removed)
        e.update([inst], key: "k", name: "Move") { $0.x += 5 }
        #expect(e.document.nodes[inst]?.componentID == lib.main)
    }

    // MARK: Saving

    @Test func roundTripKeepsCachedComponentsAndDropsUnusedOnes() throws {
        let root = tempRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let lib = Library()
        let m1 = publish(lib, root: root)
        let e = consumer(root: root)
        e.sharedLibraries.catalog.refreshNow()
        let inst = try insertButton(e, m1, lib: lib)
        let labelLayer = e.document.nodes[inst]!.childIDs.first { e.document.nodes[$0]?.sourceID == lib.label }!
        e.update([labelLayer], key: "", name: "Text") { $0.text = "Saved" }

        let data = try JSONEncoder().encode(e.document)
        let reopened = Editor(document: try JSONDecoder().decode(DesignDocument.self, from: data))
        let doc = reopened.document
        #expect(doc.nodes[inst]?.componentID == lib.main)
        #expect(doc.nodes[lib.main]?.isMainComponent == true)
        #expect(doc.nodes[labelLayer]?.text == "Saved")
        #expect(doc.libraryUse.libraries.map(\.id) == [m1.id] && doc.libraryUse.items.count == 1)
        #expect(doc.styles.color(lib.colorStyle)?.libraryID == m1.id)
        #expect(doc.assets[lib.assetID] != nil)
        #expect(doc.documentID == e.document.documentID)

        // With the instance gone, the cached copy isn't written.
        e.perform("Delete") { $0.delete(inst) }
        let slim = try JSONDecoder().decode(DesignDocument.self, from: JSONEncoder().encode(e.document))
        #expect(slim.libraryUse.items.isEmpty && slim.nodes[lib.main] == nil && slim.libraryUse.libraries.count == 1)
    }

    @Test func publishedDocumentRecordsItIsALibrary() throws {
        let root = tempRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let lib = Library()
        _ = publish(lib, root: root, name: "Kit")
        let back = try JSONDecoder().decode(DesignDocument.self, from: JSONEncoder().encode(lib.doc))
        #expect(back.libraryPublish?.name == "Kit" && back.libraryPublish?.version == 1)
    }

    @Test func oldDocumentsDecodeWithoutLibraries() throws {
        let json = #"{"version":1,"pages":[{"id":"\#(UUID().uuidString)","name":"Page 1","rootIDs":[],"background":{"r":1,"g":1,"b":1,"a":1}}],"nodes":[],"assets":{}}"#
        let doc = try JSONDecoder().decode(DesignDocument.self, from: Data(json.utf8))
        #expect(doc.libraryUse.isEmpty && doc.libraryPublish == nil)
        // A plain document encodes without library keys.
        let out = String(decoding: try JSONEncoder().encode(DesignDocument()), as: UTF8.self)
        #expect(!out.contains("libraryUse") && !out.contains("libraryPublish"))
        // A style saved before libraries existed has no library.
        let style = try JSONDecoder().decode(ColorStyle.self, from: Data(#"{"id":"\#(UUID().uuidString)","name":"A","color":{"r":1,"g":0,"b":0,"a":1}}"#.utf8))
        #expect(style.libraryID == nil)
    }

    // MARK: Nested components and sets

    @Test func nestedInstancesAndSetsTravelWithTheirComponent() throws {
        let root = tempRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let lib = Library()
        // A "Toolbar" component that contains an instance of Button.
        lib.editor.insertInstance(of: lib.main)
        let nested = lib.editor.selection.first!
        var bar = Node(kind: .frame, name: "Toolbar", rect: CGRect(x: 0, y: 600, width: 300, height: 60))
        bar.isComponent = true
        let barID = bar.id
        lib.editor.perform("Bar") { doc in
            doc.insert(bar, parent: nil, pageIndex: 0)
            doc.move(nested, toParent: barID, pageIndex: 0, at: nil)
        }
        // Make Button a set so the dependency is a whole set.
        lib.editor.selection = [lib.main]
        lib.editor.addVariant()
        let snap = LibrarySnapshot.build(from: lib.doc, name: "Kit", previous: nil)
        let listed = snap.manifest.listedComponents.map(\.name)
        #expect(listed.contains("Toolbar"))
        let set = try #require(snap.manifest.components.first { $0.isSet })
        #expect(set.variants.count == 2)

        try LibraryStore.write(snap, root: root)
        let e = consumer(root: root)
        e.sharedLibraries.catalog.refreshNow()
        let m = snap.manifest
        e.setLibrary(m.id, enabled: true)
        let inst = try #require(e.insertLibraryComponent(library: m.id, component: barID))
        // The set came along as a dependency and the nested instance still mirrors it.
        #expect(e.document.libraryUse.items.contains { $0.id == set.id && $0.isDependency })
        // The cached Toolbar still holds a live instance of the Button variant; the inserted
        // Toolbar mirrors its layers.
        let cachedInner = e.document.nodes.values.first { $0.componentID == set.variants[0].id && e.document.cachedLibraryNodeIDs.contains($0.id) }
        #expect(cachedInner?.childIDs.count == 3)
        let mirrored = try #require(e.document.nodes[inst]?.childIDs.first)
        #expect(e.document.nodes[mirrored]?.childIDs.count == 3)
        // Inserting the set itself creates an instance of its first variant, with variant switching intact.
        let setInst = try #require(e.insertLibraryComponent(library: m.id, component: set.id))
        #expect(e.document.nodes[setInst]?.componentID == set.variants[0].id)
        #expect(Components.setContaining(set.variants[0].id, in: e.document) == set.id)
    }

    @Test func editsDoNotMarkCachedComponentsAsOverridden() throws {
        let root = tempRoot(); defer { try? FileManager.default.removeItem(at: root) }
        let lib = Library()
        let m = publish(lib, root: root)
        let e = consumer(root: root)
        e.sharedLibraries.catalog.refreshNow()
        let inst = try insertButton(e, m, lib: lib)
        e.update([inst], key: "k", name: "Move") { $0.x += 3 }
        e.perform("Noop") { _ in }
        let cached = e.document.cachedLibraryNodeIDs
        #expect(cached.count == 4)
        #expect(cached.allSatisfy { e.document.nodes[$0]?.hasOverrides != true })
    }
}
