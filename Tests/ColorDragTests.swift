import AppKit
import Testing
@testable import DesignerRendering

@Suite struct ColorDragTests {
    /// Dragging a colour hides the selection outline, which would cover the stroke, then restores it.
    @Test func selectionOutlineHidesWhileDraggingColor() throws {
        let frame = Node(kind: .frame, name: "Frame", rect: CGRect(x: 0, y: 0, width: 100, height: 100))
        let editor = Editor()
        editor.perform("Add") { $0.insert(frame, parent: nil, pageIndex: 0) }
        editor.showRulers = false
        editor.selection = [frame.id]
        let canvas = CanvasView(editor: editor)
        canvas.frame = CGRect(x: 0, y: 0, width: 200, height: 200)
        editor.camera = Camera(origin: CGPoint(x: -50, y: -50), zoom: 1)

        func edgeAlpha() throws -> UInt8 {
            let ctx = try #require(CGContext(data: nil, width: 200, height: 200, bitsPerComponent: 8, bytesPerRow: 800,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            canvas.drawInteraction(in: ctx)
            let data = try #require(ctx.data).assumingMemoryBound(to: UInt8.self)
            return data[100 * 800 + 50 * 4 + 3] // middle of the frame's left edge
        }
        var redraws = 0
        editor.onInvalidate = { redraws += 1 }

        #expect(try edgeAlpha() > 0)
        editor.isDraggingColor = true
        #expect(try edgeAlpha() == 0)
        editor.isDraggingColor = false
        #expect(try edgeAlpha() > 0)
        #expect(redraws == 2)
        #expect(editor.selection == [frame.id])
    }
}
