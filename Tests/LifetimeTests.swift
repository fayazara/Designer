import AppKit
import Testing
@testable import DesignerRendering

/// Closing a window has to let go of its document, whatever was going on at the time.
@Suite(.serialized) struct LifetimeTests {
    private final class Weak<T: AnyObject> { weak var value: T?; init(_ v: T) { value = v } }

    private func document() -> (DesignDocument, UUID) {
        var doc = DesignDocument()
        var text = Node(kind: .text, name: "Text", rect: CGRect(x: 0, y: 0, width: 80, height: 20))
        text.text = "Hello"
        text.fills = [Paint(.black)]
        text.layerBlur = Blur(radius: 4)
        doc.insert(text, parent: nil, pageIndex: 0)
        return (doc, text.id)
    }

    @Test(arguments: ["idle", "animating", "typing", "tiles in flight", "history"]) func closingReleasesEverything(_ state: String) async throws {
        _ = NSApplication.shared
        var editors: Weak<Editor>!, canvases: Weak<CanvasView>!, surfaces: Weak<CanvasSurface>!
        try autoreleasepool {
            let (doc, id) = document()
            let undo = UndoManager()
            let editor = Editor(document: doc)
            editor.undoManager = undo
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 480), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let canvas = CanvasView(editor: editor)
            window.contentView = canvas
            canvas.updateLayer()
            editor.perform("Edit") { $0.nodes[id]?.x = 5 }
            switch state {
            case "animating": editor.zoom(to: 3); try #require(canvas.displayLink != nil)
            case "typing": editor.beginTextEditing(id)
            case "tiles in flight": editor.camera.zoom = 2; canvas.updateLayer()
            case "history": editor.versionHistory.root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString); editor.versionHistory.start(); editor.versionHistory.stop()
            default: break
            }
            editors = Weak(editor); canvases = Weak(canvas); surfaces = Weak(canvas.surface)
            window.contentView = NSView()
            window.close()
        }
        for _ in 0..<150 where editors.value != nil || canvases.value != nil || surfaces.value != nil {
            try await Task.sleep(for: .milliseconds(20))
            autoreleasepool { CATransaction.flush() }
        }
        #expect(canvases.value == nil, "canvas leaked while \(state)")
        #expect(surfaces.value == nil, "surface leaked while \(state)")
        #expect(editors.value == nil, "editor leaked while \(state)")
    }

    @Test func boundedCacheKeepsWhatIsUsed() {
        let cache = BoundedCache<Int, Int>(limit: 100)
        for i in 0..<10_000 {
            cache[i] = i
            #expect(cache[0] == 0 || i == 0 && cache[0] == 0)
            if i > 0 { #expect(cache[i] == i) }
        }
        #expect(cache.count <= 100)
        cache[0] = nil
        #expect(cache[0] == nil)
        cache.removeAll()
        #expect(cache.count == 0)
    }
}

/// The layer tree keeps its rows between clicks; they must still follow every kind of change.
struct LayerRowTests {
    @Test func rowsFollowTheDocument() throws {
        var doc = DesignDocument()
        let frame = Node(kind: .frame, name: "Frame", rect: CGRect(x: 0, y: 0, width: 100, height: 100))
        doc.insert(frame, parent: nil, pageIndex: 0)
        let children = ["bottom", "mask", "clipped", "top"].map { Node(kind: .rectangle, name: $0, rect: CGRect(x: 0, y: 0, width: 10, height: 10)) }
        for child in children { doc.insert(child, parent: frame.id, pageIndex: 0) }
        let undo = UndoManager()
        let editor = Editor(document: doc)
        editor.undoManager = undo
        #expect(editor.layerRows.map(\.name) == ["Frame"])
        editor.selection = [children[2].id]   // opens the frame
        #expect(editor.layerRows.map(\.name) == ["Frame", "top", "clipped", "mask", "bottom"])
        #expect(editor.isInsideSelection(children[0].id) == false)
        editor.selection = [frame.id]
        #expect(editor.isInsideSelection(children[0].id))
        #expect(!editor.isInsideSelection(frame.id))

        editor.perform("Mask") { $0.nodes[children[1].id]?.isMask = true }
        #expect(editor.layerRows.filter(\.isMasked).map(\.name) == ["top", "clipped"])
        #expect(editor.layerRows.filter(\.isMask).map(\.name) == ["mask"])
        editor.perform("Rename") { $0.nodes[children[0].id]?.name = "renamed" }
        #expect(editor.layerRows.last?.name == "renamed")
        editor.toggleVisibility([frame.id])
        #expect(editor.layerRows.allSatisfy { !$0.isVisible })
        undo.undo()
        #expect(editor.layerRows.allSatisfy { $0.isVisible })
        editor.expandedLayers = []
        #expect(editor.layerRows.count == 1)
    }
}

@Suite(.serialized) struct ExportAndCopyTests {
    private func editor() -> (Editor, UUID) {
        var doc = DesignDocument()
        var n = Node(kind: .rectangle, name: "Icon", rect: CGRect(x: 0, y: 0, width: 20, height: 10))
        n.fills = [Paint(RGBA(1, 0, 0))]
        doc.insert(n, parent: nil, pageIndex: 0)
        let e = Editor(document: doc)
        e.selection = [n.id]
        return (e, n.id)
    }

    /// Other apps still get the copied layers as they were when copied, whatever happened since.
    @Test func copiedPicturesAreDrawnOnDemand() throws {
        let (editor, id) = editor()
        editor.copySelection()
        editor.perform("Edit") { $0.nodes[id]?.width = 100 }
        let board = NSPasteboard.general
        #expect(board.data(forType: .designerNodes) != nil)
        let png = try #require(board.data(forType: .png).flatMap { NSBitmapImageRep(data: $0) })
        #expect(png.pixelsWide == 40 && png.pixelsHigh == 20)
        #expect(try #require(board.string(forType: .svg)).contains("width=\"20\""))
    }

    @Test func exportNamesNeverCollide() {
        let (_, id) = editor()
        func job(_ name: String) -> Exporter.Job {
            Exporter.Job(ids: [id], node: Node(kind: .rectangle, name: name, rect: .zero), setting: ExportSetting(scale: 1, format: .png))
        }
        #expect(Exporter.fileNames(for: ["Icon", "Icon 2", "icon", "Icon"].map(job)) == ["Icon.png", "Icon 2.png", "icon 3.png", "Icon 4.png"])
    }

    /// One bad file is reported, and doesn't stop the rest.
    @Test func failedExportsAreReported() throws {
        let (editor, id) = editor()
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let setting = ExportSetting(scale: 1, format: .png)
        let good = Exporter.Job(ids: [id], node: nil, setting: setting), empty = Exporter.Job(ids: [], node: nil, setting: setting)
        let target = folder.appending(path: "good.png")
        #expect(throws: (any Error).self) {
            try Exporter.write([(empty, folder.appending(path: "empty.png")), (good, folder.appending(path: "missing/bad.png")), (good, target)], document: editor.document)
        }
        #expect(NSImage(contentsOf: target) != nil)
        try Exporter.write([(good, target)], document: editor.document)
    }

    /// Editors, connections and the closures between them go when the client does.
    @Test func closedAgentConnectionsAreReleased() async throws {
        var fds: [Int32] = [0, 0]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        weak var released: AgentConnection?
        var received: [JSONValue] = []
        do {
            let connection = AgentConnection(fd: fds[0])
            let session = AgentSession(connection: connection)
            connection.onMessage = { message in Task { @MainActor in received.append(message); session.handle(message) } }
            connection.start()
            released = connection
        }
        // One long line in pieces, then two in one go.
        let long = String(repeating: "x", count: 300_000)
        let bytes = Data("{\"method\":\"a\",\"p\":\"\(long)\"}\n{\"method\":\"b\"}\n{\"method\":\"c\"}\n".utf8)
        let peer = fds[1]
        await Task.detached { _ = AgentSocket.writeAll(bytes, to: peer) }.value
        for _ in 0..<200 where received.count < 3 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(received.compactMap { $0["method"]?.stringValue } == ["a", "b", "c"])
        #expect(received.first?["p"]?.stringValue?.count == long.count)
        close(peer)
        for _ in 0..<200 where released != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(released == nil)
    }
}

struct ScrollTargetTests {
    @Test func onlyScrollingFramesOfferScrollTargets() {
        var doc = DesignDocument()
        var ids: [OverflowScrolling: UUID] = [:]
        for overflow in [OverflowScrolling.none, .vertical] {
            var frame = Node(kind: .frame, name: overflow.title, rect: CGRect(x: 0, y: 0, width: 100, height: 100))
            frame.overflowScroll = overflow
            doc.insert(frame, parent: nil, pageIndex: 0)
            let child = Node(kind: .rectangle, name: "Child", rect: CGRect(x: 0, y: 0, width: 10, height: 10))
            doc.insert(child, parent: frame.id, pageIndex: 0)
            ids[overflow] = child.id
        }
        #expect(Prototype.scrollTargets(in: doc, pageIndex: 0) == [ids[.vertical]!])
    }

    /// An export says that it is going on, if it takes a while, and where the files are at the end.
    @MainActor @Test func exportsTellHowTheyGo() async throws {
        var doc = DesignDocument()
        var n = Node(kind: .rectangle, name: "Card", rect: CGRect(x: 0, y: 0, width: 600, height: 600))
        n.fills = [Paint(.black)]
        doc.insert(n, parent: nil, pageIndex: 0)
        let editor = Editor(document: doc)
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let job = Exporter.Job(ids: [n.id], node: n, setting: ExportSetting(scale: 4, format: .png))
        let files = (1...4).map { (job: job, url: folder.appending(path: "Card \($0).png")) }

        let export = Task { try await Exporter.export(files, document: editor.document, editor: editor, noticeAfter: 0) }
        for _ in 0..<2000 where editor.notice == nil { try await Task.sleep(for: .milliseconds(1)) }
        let going = try #require(editor.notice)
        #expect(going.isProgress && going.message == "Exporting 4 files…")
        try await export.value
        let done = try #require(editor.notice)
        #expect(!done.isProgress && done.message == "Exported 4 files" && done.files == files.map(\.url) && done.id == going.id)

        editor.dismissNotice()
        try await Exporter.export([files[0]], document: editor.document, editor: editor, noticeAfter: 60)
        #expect(editor.notice?.message == "Exported Card 1.png" && editor.notice?.detail != nil)

        let empty = Exporter.Job(ids: [], node: nil, setting: job.setting)
        editor.dismissNotice()
        await #expect(throws: (any Error).self) {
            try await Exporter.export([(empty, folder.appending(path: "Empty.png"))], document: editor.document, editor: editor, noticeAfter: 0)
        }
        #expect(editor.notice == nil, "the alert says what went wrong")
    }
}
