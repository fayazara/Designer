import AppKit
import Metal
import Testing
@testable import DesignerRendering

@Suite(.serialized)
struct CanvasTests {
    @Test func indexTracksDragAndCancel() throws {
        var doc = DesignDocument()
        for i in 0..<500 {
            let item = Node(kind: .rectangle, name: "Tile", rect: CGRect(x: i * 100, y: 20, width: 30, height: 30))
            doc.insert(item, parent: nil, pageIndex: 0)
        }
        let editor = Editor(document: doc)
        let original = CGPoint(x: 49915, y: 35)
        let target = CGPoint(x: 15, y: 35)
        let id = try #require(editor.hitChain(at: original, tolerance: 1)?.last)
        let candidates = editor.sceneIndex.candidates(editor.currentPage.rootIDs, parent: nil, in: CGRect(origin: original, size: .zero))
        #expect(candidates.count < 5)
        var damage: [CGRect] = []
        editor.onDamage = { damage = $0 ?? [] }
        editor.beginGesture()
        editor.updateInGesture(affecting: [id]) { $0.translate(id, dx: -49900, dy: 0) }
        #expect(damage.contains { $0.contains(original) })
        #expect(damage.contains { $0.contains(target) })
        #expect(editor.hitChain(at: original, tolerance: 1) == nil)
        #expect(editor.hitChain(at: target, tolerance: 1)?.last == id)
        editor.cancelGesture()
        #expect(editor.hitChain(at: original, tolerance: 1)?.last == id)
        #expect(editor.hitChain(at: target, tolerance: 1)?.last == doc.pages[0].rootIDs.first)
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func canvasInteraction() async throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 720, height: 500),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let editor = Editor(document: Scene.rosette.document())
        let canvas = CanvasView(editor: editor)
        window.contentView = canvas
        defer { window.contentView = nil }
        editor.camera = Camera(origin: .zero, zoom: 1)
        func display() {
            canvas.updateLayer()
            CATransaction.flush()
        }
        // Only compare cache statistics after visible worker jobs have been presented.
        func displayCompleteFrame() async throws {
            display()
            let deadline = ContinuousClock.now + .seconds(5)
            while canvas.surface.hasMissingTiles && .now < deadline {
                try await Task.sleep(for: .milliseconds(5))
                display()
            }
            try #require(!canvas.surface.hasMissingTiles)
        }
        try await displayCompleteFrame()
        try #require(canvas.surface.presenting)
        let initial = try #require(canvas.surface.statistics)
        let id = try #require(editor.document.nodes.values.first { $0.kind == .star }?.id)
        editor.hoveredID = id
        editor.selection = [id]
        display()
        #expect(canvas.surface.statistics?.submissions == initial.submissions)
        editor.panBy(CGPoint(x: -1, y: -1))
        display()
        let pan = try #require(canvas.surface.statistics)
        #expect(pan.hits > initial.hits)
        #expect(pan.submissions == initial.submissions + 1)
        editor.setPosition(x: 40, y: 40)
        try await displayCompleteFrame()
        let edit = try #require(canvas.surface.statistics)
        #expect(edit.native + edit.rasterized > pan.native + pan.rasterized)
        #expect(edit.hits > pan.hits)
        editor.zoomBy(1.2, around: CGPoint(x: 100, y: 100))
        display()
        let zoom = try #require(canvas.surface.statistics)
        let deadline = ContinuousClock.now + .seconds(5)
        while canvas.surface.statistics?.submissions == zoom.submissions && .now < deadline {
            try await Task.sleep(for: .milliseconds(25))
            display()
        }
        #expect(canvas.surface.statistics!.submissions > zoom.submissions)
        #expect(canvas.surface.presenting)
    }
}

extension CanvasTests {
    @Test func imageFilePlacement() async throws {
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 80, pixelsHigh: 40,
            bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 24))
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let editor = Editor(document: DesignDocument())
        let center = CGPoint(x: 100, y: 200)
        let batch = editor.placeImageFiles([url, url], at: center, spacing: 24)
        await batch.value
        let nodes = editor.currentPage.rootIDs.compactMap { editor.document.nodes[$0] }
        #expect(nodes.map(\.center) == [center, CGPoint(x: 124, y: 224)])
        #expect(editor.document.assets.values.allSatisfy { $0 == data })
        let pending = editor.placeImageFiles([url], at: center, spacing: 0)
        editor.addPage()
        await pending.value
        #expect(editor.currentPage.rootIDs.isEmpty)
        #expect(editor.document.nodes.count == 2)
    }
}

extension CanvasTests {
    @Test func inlineTextKeepsCanvasGlyphPositions() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 720, height: 500),
                              styleMask: .borderless, backing: .buffered, defer: false)
        for alignment in [TextAlign.left, .center, .right] {
            var doc = DesignDocument()
            var node = Node(kind: .text, name: "Hello", rect: CGRect(x: 80.25, y: 60.5, width: 50, height: 20))
            node.text = "Hello"
            node.textStyle = TextStyle(align: alignment)
            TextLayout.fit(&node)
            doc.insert(node, parent: nil, pageIndex: 0)
            let editor = Editor(document: doc)
            let canvas = CanvasView(editor: editor)
            window.contentView = canvas
            defer { window.contentView = nil }
            editor.camera = Camera(origin: .zero, zoom: 2.875)
            editor.selection = [node.id]
            let location = canvas.convert(editor.camera.toScreen(node.center), to: nil)
            let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: location,
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 2, pressure: 1))
            canvas.mouseDown(with: click)
            let view = try #require(canvas.textView)
            let manager = try #require(view.layoutManager)
            let reference = TextLayout.layout(node)
            for zoom in [2.875, 0.75, 1.5] {
                if editor.camera.zoom != zoom { editor.camera.zoom = zoom }
                #expect(view.selectedRange() == NSRange(location: 0, length: 5))
                for i in 0..<5 {
                    func position(_ layout: NSLayoutManager) -> CGPoint {
                        layout.lineFragmentRect(forGlyphAt: i, effectiveRange: nil).origin + layout.location(forGlyphAt: i)
                    }
                    let actual = view.convert(view.textContainerOrigin + position(manager), to: canvas)
                    let expected = editor.camera.toScreen(CGPoint(x: node.x, y: node.y) + position(reference.manager))
                    #expect(abs(actual.x - expected.x) < 0.01)
                    #expect(abs(actual.y - expected.y) < 0.01)
                }
            }
            canvas.endTextEditing()
            #expect(editor.document.nodes[node.id] == node)
        }
    }
}

extension CanvasTests {
    @Test func listMarkerAppearsBeforeTyping() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 720, height: 500),
                              styleMask: .borderless, backing: .buffered, defer: false)
        var doc = DesignDocument()
        var node = Node(kind: .text, name: "List", rect: CGRect(x: 50, y: 50, width: 10, height: 20))
        node.text = ""
        node.textStyle = TextStyle()
        TextLayout.fit(&node)
        doc.insert(node, parent: nil, pageIndex: 0)
        let editor = Editor(document: doc)
        let canvas = CanvasView(editor: editor)
        window.contentView = canvas
        defer { window.contentView = nil }
        editor.beginTextEditing(node.id, isNew: true)
        let view = try #require(canvas.textView)
        editor.toggleList(.bullet)
        #expect(view.listMarkers.map(\.text) == ["•"])
        #expect(view.string.isEmpty)
        view.insertText("First", replacementRange: view.selectedRange())
        view.insertNewline(nil)
        #expect(view.listMarkers.map(\.text) == ["•", "•"])
        let blank = try #require(view.listMarkers.last)
        #expect(blank.baseline > view.listMarkers[0].baseline)
        editor.toggleList(.number)
        #expect(editor.listKinds(for: editor.selectedNodes) == [.number])
        #expect(view.listMarkers.map(\.text) == ["•", "1."])
        view.insertText("Second", replacementRange: view.selectedRange())
        #expect(view.listMarkers.last?.baseline == blank.baseline)
        view.insertNewline(nil)
        #expect(view.listMarkers.map(\.text) == ["•", "1.", "2."])
        editor.toggleList(.number)
        #expect(view.listMarkers.map(\.text) == ["•", "1."])
        view.insertText("Plain", replacementRange: view.selectedRange())
        #expect(view.listMarkers.map(\.text) == ["•", "1."])
        #expect(view.string == "First\nSecond\nPlain")
        canvas.endTextEditing()
        #expect(TextLayout.layout(try #require(editor.document.nodes[node.id])).markers.map(\.text) == ["•", "1."])
    }
}
