import AppKit
import Testing
@testable import DesignerRendering

/// Text whose line height is smaller than its font, as Figma files often have it.
@Suite struct TightTextTests {
    private static func text(_ string: String, lineHeight: Double, _ change: (inout Node) -> Void = { _ in }) -> Node {
        var n = Node(kind: .text, name: "Key", rect: CGRect(x: 60, y: 60, width: 25, height: 20))
        n.text = string
        n.textStyle = TextStyle(fontSize: 33, weight: 500, lineHeight: lineHeight)
        change(&n)
        TextLayout.fit(&n)
        return n
    }

    private static func edit(_ n: Node, _ body: (Editor, CanvasView, CanvasTextView) throws -> Void) throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 400), styleMask: .borderless, backing: .buffered, defer: false)
        var doc = DesignDocument()
        doc.insert(n, parent: nil, pageIndex: 0)
        let editor = Editor(document: doc), canvas = CanvasView(editor: editor)
        window.contentView = canvas
        defer { window.contentView = nil }
        editor.camera = Camera(origin: .zero, zoom: 3)
        editor.selection = [n.id]
        editor.beginTextEditing(n.id)
        try body(editor, canvas, #require(canvas.textView))
        canvas.endTextEditing()
    }

    @Test(arguments: [0.4, 0.59, 0.8, 1, 1.2, 2]) func linesAreCentredOnTheirFont(lineHeight: Double) {
        let n = Self.text("G\nG", lineHeight: lineHeight), layout = TextLayout.layout(n), font = TextLayout.font(n.textStyle!)
        let height = lineHeight * 33, first = (height - (font.ascender - font.descender + font.leading)) / 2 + font.ascender
        let baselines = layout.baselines().map(\.baseline)
        #expect(baselines.count == 2)
        for (i, y) in baselines.enumerated() { #expect(abs(y - first - Double(i) * height) < 0.6) }
        #expect(abs(layout.height - 2 * height) < 0.01)
    }

    @Test func editingLeavesTheTextToTheCanvas() throws {
        let n = Self.text("G", lineHeight: 0.59), font = TextLayout.font(n.textStyle!)
        try Self.edit(n) { editor, canvas, view in
            #expect(canvas.hiddenTextID == nil && !view.drawsGlyphs)
            let natural = font.ascender - font.descender + font.leading
            func onPage(_ r: CGRect) -> CGRect {
                let screen = view.convert(r.offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y), to: canvas)
                return CGRect(points: [editor.camera.toPage(screen.origin), editor.camera.toPage(CGPoint(x: screen.maxX, y: screen.maxY))])
            }
            let highlight = try #require(view.highlightRects.first)
            #expect(view.highlightRects.count == 1)
            #expect(abs(onPage(highlight).height - natural) < 0.1)
            #expect(abs(onPage(highlight).midY - (n.y + 0.59 * 33 / 2)) < 0.1)
            #expect(view.bounds.contains(highlight.offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)))
            // The caret stands as tall as the highlight, at either end of it.
            #expect(view.caretRect == nil)
            for (location, x) in [(0, highlight.minX), (1, highlight.maxX)] {
                view.setSelectedRange(NSRange(location: location, length: 0))
                let caret = try #require(view.caretRect)
                #expect(abs(caret.minX - x) < 0.5 && abs(caret.height - natural) < 0.1 && caret.minY == highlight.minY)
            }
            view.insertNewline(nil)
            #expect(try #require(view.caretRect).minY > highlight.minY)
        }
    }

    /// A missing font's saved outlines are wider or narrower than the substitute's.
    @Test func highlightFitsSavedGlyphs() throws {
        var n = Self.text("GGG", lineHeight: 0.59)
        var saved = ImportedGlyphs(text: "GGG", style: n.textStyle!, size: n.rect.size)
        saved.glyphs = [0, 21, 46].map { .init(index: 0, origin: CGPoint(x: $0, y: 22), size: 33) }
        n.importedGlyphs = saved
        try Self.edit(n) { _, canvas, view in
            for (location, x) in [(0, 0.0), (1, 21), (2, 46)] {
                view.setSelectedRange(NSRange(location: location, length: 0))
                let caret = try #require(view.caretRect)
                #expect(abs(caret.minX - x) < 0.1)
                // The caret stays two points wide however far the canvas is zoomed in.
                #expect(view.caret.superview === canvas && view.caret.frame.width == 2)
            }
            view.insertText("G", replacementRange: NSRange(location: 3, length: 0))
            view.setSelectedRange(NSRange(location: 1, length: 0))
            let retyped = try #require(view.caretRect)
            #expect(retyped.minX > 22)
            canvas.endTextEditing()
            #expect(view.caret.superview == nil)
        }
    }

    @Test func viewDrawsWhatTheCanvasCannot() throws {
        for change in [{ $0.textStyle?.truncate = true }, { $0.flipX = true }] as [(inout Node) -> Void] {
            let n = Self.text("Hello", lineHeight: 0, change)
            try Self.edit(n) { _, canvas, view in #expect(canvas.hiddenTextID == n.id && view.drawsGlyphs) }
        }
    }

    /// The canvas repaints the text on every keystroke, so its damage must hold all the ink.
    @Test func typingDamagesAllItsInk() throws {
        let boxed: (inout Node) -> Void = { $0.textStyle?.sizing = .fixedSize; $0.textStyle?.verticalAlign = .top }
        for (lineHeight, change) in [(0.4, { _ in }), (0.59, { _ in }), (1, boxed), (0, boxed)] as [(Double, (inout Node) -> Void)] {
            try Self.edit(Self.text("Gg", lineHeight: lineHeight, change)) { editor, _, view in
                for typed in ["Åj", "\nQg", "\nÅy"] {
                    var damage: [CGRect] = []
                    let forward = editor.onDamage
                    editor.onDamage = { damage += $0 ?? [.infinite]; forward?($0) }
                    let before = Self.pixels(editor.document)
                    view.insertText(typed, replacementRange: NSRange(location: view.string.utf16.count, length: 0))
                    let after = Self.pixels(editor.document)
                    editor.onDamage = forward
                    #expect(before != after)
                    let missed = after.indices.filter { i in
                        before[i] != after[i] && !damage.contains { $0.insetBy(dx: -1, dy: -1).contains(CGPoint(x: Double(i % 300) + 0.5, y: Double(i / 300) + 0.5)) }
                    }
                    #expect(missed.isEmpty, "\(lineHeight) \(typed.debugDescription): \(missed.count) pixels")
                }
            }
        }
    }

    /// Effects that draw the text into a picture of its own first keep all of its ink.
    @Test(arguments: ["group", "blur", "texture", "mask", "shadow"]) func effectsKeepAllTheInk(_ effect: String) {
        func rows(_ effect: String?) -> ClosedRange<Int> {
            var doc = DesignDocument()
            let rect = CGRect(x: 60, y: 100, width: 120, height: 26)
            var group = Node(kind: .group, name: "Group", rect: rect), n = Self.text("Gg", lineHeight: 0.4)
            n.x = 60; n.y = 100
            n.textStyle?.fontSize = 64
            TextLayout.fit(&n)
            switch effect {
            case "group": group.opacity = 0.9
            case "blur": n.layerBlur = Blur(radius: 0.5)
            case "texture": n.surfaceEffects.edit { $0.texture = TextureEffect(size: 1, radius: 0.2) }
            case "mask": n.isMask = true; n.maskType = .alpha; group.opacity = 0.9
            case "shadow": group.shadows = [Shadow(color: RGBA(0, 0, 0), x: 0, y: 0, blur: 0)]
            default: break
            }
            doc.insert(group, parent: nil, pageIndex: 0)
            doc.insert(n, parent: group.id, pageIndex: 0)
            if effect == "mask" {
                var fill = Node(kind: .rectangle, name: "Fill", rect: CGRect(x: 0, y: 0, width: 300, height: 300))
                fill.fills = [Paint(RGBA(0, 0, 0))]
                doc.insert(fill, parent: group.id, pageIndex: 0)
            }
            let inked = Self.pixels(doc).enumerated().filter { $0.element & 0xFF > 0x80 || $0.element >> 24 > 0x80 }.map { $0.offset / 300 }
            return (inked.min() ?? 0)...(inked.max() ?? 0)
        }
        let plain = rows(nil), drawn = rows(effect)
        #expect(plain.count > 45)
        #expect(abs(plain.lowerBound - drawn.lowerBound) <= 1 && abs(plain.upperBound - drawn.upperBound) <= 1, "\(plain) became \(drawn)")
    }

    private static func pixels(_ doc: DesignDocument) -> [UInt32] {
        var out = [UInt32](repeating: 0, count: 300 * 300)
        out.withUnsafeMutableBytes { bytes in
            let ctx = CGContext(data: bytes.baseAddress, width: 300, height: 300, bitsPerComponent: 8, bytesPerRow: 1200,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)!
            ctx.translateBy(x: 0, y: 300)
            ctx.scaleBy(x: 1, y: -1)
            Renderer(document: doc, shadowScale: 1).drawPage(0, in: ctx)
        }
        return out
    }
}
