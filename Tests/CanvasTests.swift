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
        display()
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
        display()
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
