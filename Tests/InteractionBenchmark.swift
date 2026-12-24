import AppKit
import Metal
import Testing
@testable import DesignerRendering

/// Opt-in: drives the real canvas (events, overlay, tiles) and editor over a synthetic large
/// document, and reports how long the main thread is held and how fresh the picture stays.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["DESIGNER_BENCHMARK"] == "1"))
struct InteractionBenchmark {
    /// Phone-sized screens with cards, text, vectors, shadows and auto layout, about 100 layers each.
    static func document(screens: Int, pages: Int = 1) -> DesignDocument {
        var doc = DesignDocument()
        for p in 0..<pages {
            if p > 0 { doc.pages.append(Page(name: "Page \(p + 1)")) }
            let columns = Int(Double(screens).squareRoot().rounded(.up))
            for s in 0..<screens {
                let ox = Double(s % columns) * 460, oy = Double(s / columns) * 900
                var screen = Node(kind: .frame, name: "Screen \(s)", rect: CGRect(x: ox, y: oy, width: 390, height: 844))
                screen.fills = [Paint(.white)]
                doc.insert(screen, parent: nil, pageIndex: p)
                for c in 0..<16 {
                    var card = Node(kind: .frame, name: "Card \(c)", rect: CGRect(x: ox + 16 + Double(c % 2) * 183, y: oy + 60 + Double(c / 2) * 96, width: 175, height: 88))
                    card.cornerRadius = 12
                    card.fills = [Paint(RGBA(0.95, 0.96, 0.98))]
                    card.shadows = [Shadow(color: RGBA(0, 0, 0, 0.12), x: 0, y: 2, blur: 8)]
                    if c % 4 == 0 {
                        var layout = AutoLayout()
                        layout.direction = .vertical
                        layout.paddingLeft = 10; layout.paddingTop = 10; layout.gap = 6
                        card.autoLayout = layout
                    }
                    doc.insert(card, parent: screen.id, pageIndex: p)
                    for t in 0..<2 {
                        var text = Node(kind: .text, name: "Label", rect: CGRect(x: card.x + 10, y: card.y + 10 + Double(t) * 22, width: 100, height: 18))
                        text.text = t == 0 ? "Card title \(c)" : "Secondary text"
                        text.textStyle = TextStyle(fontSize: t == 0 ? 14 : 11, weight: t == 0 ? 600 : 400)
                        text.fills = [Paint(.black)]
                        TextLayout.fit(&text)
                        doc.insert(text, parent: card.id, pageIndex: p)
                    }
                    for v in 0..<3 {
                        var path = Node(kind: .path, name: "Icon", rect: CGRect(x: card.x + 90 + Double(v) * 26, y: card.y + 56, width: 20, height: 20))
                        path.path = VectorPath(points: [PathPoint(CGPoint(x: 0, y: 10), outC: CGPoint(x: 0, y: 0)), PathPoint(CGPoint(x: 20, y: 0), inC: CGPoint(x: 10, y: -4)),
                                                       PathPoint(CGPoint(x: 20, y: 20)), PathPoint(CGPoint(x: 4, y: 18), inC: CGPoint(x: 10, y: 24))], closed: true)
                        path.fills = [Paint(RGBA(0.2, 0.4, 0.9))]
                        path.strokes = [Stroke(color: .black, width: 1, align: .center)]
                        doc.insert(path, parent: card.id, pageIndex: p)
                    }
                }
            }
        }
        return doc
    }

    @discardableResult
    private func time(_ label: String, runs: Int = 9, _ body: () throws -> Void) rethrows -> Double {
        var times: [Double] = []
        for _ in 0..<runs {
            let t = CACurrentMediaTime()
            try autoreleasepool { try body() }
            times.append((CACurrentMediaTime() - t) * 1000)
        }
        times.sort()
        print(String(format: "BENCH %@: median %.2f ms, worst %.2f ms", label, times[runs / 2], times[runs - 1]))
        return times[runs / 2]
    }

    @Test func editorOperations() throws {
        _ = NSApplication.shared
        print("BENCH Node stride \(MemoryLayout<Node>.stride) bytes")
        let editor = Editor(document: Self.document(screens: 100, pages: 2))
        let undo = UndoManager()
        undo.groupsByEvent = false
        editor.undoManager = undo
        print("BENCH layers \(editor.document.nodes.count)")
        let screen = editor.currentPage.rootIDs[50]
        let card = try #require(editor.document.nodes[screen]?.childIDs[1])
        let leaf = try #require(editor.document.nodes[card]?.childIDs[0])
        func grouped(_ body: () -> Void) { undo.beginUndoGrouping(); body(); undo.endUndoGrouping() }
        time("scene index build") { _ = SceneIndex(editor.document, page: 0) }
        time("snapshot, then change one layer") {
            var copy = editor.document
            copy.nodes[leaf]?.x += 1
        }
        time("rename (perform)") { grouped { editor.perform("Rename") { $0.nodes[leaf]?.name += "." } } }
        time("duplicate one card") { grouped { editor.selection = [card]; editor.duplicateSelection() } }
        time("undo") { undo.undo() }
        editor.selection = [leaf]
        time("inspector: selectedNodes") { _ = editor.selectedNodes }
        editor.beginGesture()
        time("drag step, leaf") { editor.updateInGesture { $0.translate(leaf, dx: 1, dy: 0) } }
        time("drag step, screen") { editor.updateInGesture { $0.translate(screen, dx: 1, dy: 0) } }
        editor.cancelGesture()
        editor.selection = []
        let p = editor.document.nodes[leaf]!.center
        _ = editor.hitChain(at: p, tolerance: 1)
        time("hover hit test") { _ = editor.selectableHit(at: p, deep: false) }
        time("snap engine") { _ = SnapEngine(editor: editor, excluding: [leaf]) }
    }

    private struct Rig {
        let window: NSWindow
        let editor: Editor
        let canvas: CanvasView
        init(_ doc: DesignDocument, size: CGSize = CGSize(width: 1600, height: 1000)) {
            _ = NSApplication.shared
            window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
            editor = Editor(document: doc)
            canvas = CanvasView(editor: editor)
            window.contentView = canvas
        }
        func display() -> Double {
            let t = CACurrentMediaTime()
            canvas.updateLayer()
            CATransaction.flush()
            return (CACurrentMediaTime() - t) * 1000
        }
        func settle() async throws -> Double {
            let t = CACurrentMediaTime()
            _ = display()
            while canvas.surface.hasMissingTiles || !canvas.surface.isSharp {
                try await Task.sleep(for: .milliseconds(2))
                if canvas.needsDisplay { _ = display() }
                if CACurrentMediaTime() - t > 20 { print("BENCH never settled"); break }
            }
            return (CACurrentMediaTime() - t) * 1000
        }
    }

    private func report(_ label: String, _ times: [Double], _ extra: String = "") {
        let s = times.sorted()
        print(String(format: "BENCH %@: main thread median %.2f, p95 %.2f, worst %.2f ms %@", label, s[s.count / 2], s[s.count * 95 / 100], s[s.count - 1], extra))
    }

    @Test(arguments: [4, 200]) func canvas(screens: Int) async throws {
        let rig = Rig(Self.document(screens: screens))
        defer { rig.window.contentView = nil }
        let editor = rig.editor
        let count = editor.document.nodes.count
        editor.camera = Camera(origin: CGPoint(x: -40, y: -40), zoom: 1)
        print(String(format: "BENCH %d layers, first full frame %.1f ms", count, try await rig.settle()))

        // Pinch from 1× to 0.12× and back to 1.6×, one event per 8 ms.
        var times: [Double] = []
        for i in 0..<120 {
            let factor = i < 60 ? 0.965 : 1.045
            let t = CACurrentMediaTime()
            editor.zoomBy(factor, around: CGPoint(x: 800, y: 500))
            _ = rig.display()
            times.append((CACurrentMediaTime() - t) * 1000)
            try await Task.sleep(for: .milliseconds(6))
        }
        let sharp = try await rig.settle()
        report("\(count) pinch", times, String(format: "| sharp %.0f ms after release", sharp))

        times = []
        for _ in 0..<120 {
            let t = CACurrentMediaTime()
            editor.panBy(CGPoint(x: -24, y: -10))
            _ = rig.display()
            times.append((CACurrentMediaTime() - t) * 1000)
            try await Task.sleep(for: .milliseconds(6))
        }
        report("\(count) pan", times, String(format: "| settled after %.0f ms", try await rig.settle()))

        // Resize a card continuously. The picture should keep up instead of waiting for the end.
        let screen = editor.currentPage.rootIDs[0]
        let card = editor.document.nodes[screen]!.childIDs[1]
        for (label, id) in [("card", card), ("screen", screen)] {
            editor.camera = Camera(origin: CGPoint(x: -40, y: -40), zoom: 1)
            _ = try await rig.settle()
            times = []
            var fresh = 0, shown = 0, gap = 0, worstGap = 0
            editor.beginGesture()
            for i in 0..<120 {
                let t = CACurrentMediaTime()
                editor.updateInGesture { $0.nodes[id]!.width += i < 60 ? 1 : -1 }
                _ = rig.display()
                times.append((CACurrentMediaTime() - t) * 1000)
                try await Task.sleep(for: .milliseconds(6))
                if rig.canvas.needsDisplay { _ = rig.display() }
                let landed = rig.canvas.surface.pictures
                if landed != shown { fresh += 1; shown = landed; gap = 0 } else { gap += 1; worstGap = max(worstGap, gap) }
            }
            report("\(count) live resize \(label)", times, "| picture updated \(fresh)/120 events, longest freeze \(worstGap) events, settled \(Int(try await rig.settle())) ms")
            editor.endGesture("Resize")
        }
        report("\(count) discrete edit", try await {
            var t: [Double] = []
            for _ in 0..<12 {
                editor.perform("Fill") { $0.nodes[card]?.fills = [Paint(RGBA(.random(in: 0...1), 0.5, 0.5))] }
                t.append(try await rig.settle())
            }
            return t
        }(), "(edit to finished picture)")
    }
}
