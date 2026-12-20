import AppKit
import Metal
import Testing
@testable import DesignerRendering

// Opt-in because timings depend on the machine and system load. Include GPU
// completion, but exclude readback, window presentation and AppKit overlays.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["DESIGNER_BENCHMARK"] == "1"))
struct PreviewBenchmark {
    private func measure(_ label: String, _ body: (Int) throws -> Void) rethrows {
        var times: [Double] = []
        for i in 0..<35 {
            let start = CACurrentMediaTime()
            try autoreleasepool { try body(i) }
            let elapsed = (CACurrentMediaTime() - start) * 1000
            if i >= 5 { times.append(elapsed) }
        }
        times.sort()
        print(String(format: "%@ median %.3f ms, p95 %.3f ms", label, times[15], times[28]))
    }

    @Test func navigation() throws {
        _ = NSApplication.shared
        let preview = try #require(MetalPreview())
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 2048, height: 1536, mipmapped: false)
        desc.usage = .renderTarget
        let target = try #require(preview.device.makeTexture(descriptor: desc))
        let ctx = try #require(CGContext(data: nil, width: 2048, height: 1536, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        let rect = CGRect(x: 0, y: 0, width: 2048, height: 1536)
        for scene in [Scene.mosaic, .rosette, .typography] {
            var doc = scene.document()
            if scene != .mosaic {
                let n = try #require(doc.nodes.values.first { $0.kind != .frame })
                doc = DesignDocument()
                for i in 0..<48 {
                    var copy = n
                    copy.id = UUID()
                    copy.x += Double(i % 8) * 256
                    copy.y += Double(i / 8) * 256
                    doc.insert(copy, parent: nil, pageIndex: 0)
                }
            }
            let index = SceneIndex(doc, page: 0)
            let paths = PreviewPaths()
            func frame(_ i: Int) -> PreviewFrame {
                let scale = (scene == .mosaic ? 5.9 : 0.99) * (1 + CGFloat(i % 10) * 0.002)
                return PreviewFrame(document: doc, page: 0, index: index, paths: paths, hidden: nil,
                    background: .white, origin: CGPoint(x: -CGFloat(i % 8) / scale, y: 0),
                    pixelsPerPoint: scale, viewport: rect.size)
            }
            measure("\(scene) Quartz") { i in
                let f = frame(i)
                ctx.setFillColor(RGBA.white.cgColor)
                ctx.fill(rect)
                ctx.saveGState()
                ctx.translateBy(x: CGFloat(i % 8), y: rect.height)
                ctx.scaleBy(x: f.pixelsPerPoint, y: -f.pixelsPerPoint)
                var renderer = Renderer(document: doc, shadowScale: f.pixelsPerPoint)
                renderer.cull = f.bounds
                renderer.drawPage(0, in: ctx)
                ctx.restoreGState()
                ctx.flush()
            }
            func draw(_ i: Int) throws {
                let command = try #require(preview.queue.makeCommandBuffer())
                try #require(preview.encode(frame(i), into: target, command: command, settled: false))
                command.commit()
                command.waitUntilCompleted()
                try #require(command.status == .completed)
            }
            preview.purge()
            try measure("\(scene) cached navigation", draw)
            try measure("\(scene) uncached tiles") { i in
                preview.invalidate()
                try draw(i)
            }
        }
    }
}

extension PreviewBenchmark {
    @Test func photoZoom() async throws {
        _ = NSApplication.shared
        let preview = try #require(MetalPreview())
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 2048, height: 1536, mipmapped: false)
        desc.usage = .renderTarget
        let target = try #require(preview.device.makeTexture(descriptor: desc))
        var doc = DesignDocument()
        for i in 0..<3 {
            try autoreleasepool {
                let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4800, pixelsHigh: 3200,
                    bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 24))
                arc4random_buf(try #require(rep.bitmapData), rep.bytesPerRow * rep.pixelsHigh)
                let data = try #require(rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9]))
                print("Photo \(i): \(data.count) bytes")
                var node = Node(kind: .image, name: "Photo", rect: CGRect(x: i * 1200, y: 0, width: 1200, height: 800))
                node.fills = []
                node.imageRef = doc.addAsset(data)
                doc.insert(node, parent: nil, pageIndex: 0)
            }
        }
        let index = SceneIndex(doc, page: 0), paths = PreviewPaths()
        func draw(_ scale: CGFloat, using preview: MetalPreview) throws {
            let frame = PreviewFrame(document: doc, page: 0, index: index, paths: paths, hidden: nil,
                background: .white, origin: CGPoint(x: 1800 - 1024 / scale, y: 400 - 768 / scale),
                pixelsPerPoint: scale, viewport: CGSize(width: 2048, height: 1536))
            let command = try #require(preview.queue.makeCommandBuffer())
            try #require(preview.encode(frame, into: target, command: command, settled: false))
            command.commit()
            command.waitUntilCompleted()
            try #require(command.status == .completed)
        }
        // At 0.8x each photo occupies 960 px and needs one upgrade after its preview.
        preview.onPhotoReady = { [weak preview] region in preview?.invalidate([region]) }
        let start = CACurrentMediaTime()
        try draw(0.8, using: preview)
        print(String(format: "Placeholder frame %.2f ms", (CACurrentMediaTime() - start) * 1000))
        var shown = 0
        while shown < 6 {
            try await Task.sleep(for: .milliseconds(1))
            try #require(CACurrentMediaTime() - start < 15)
            guard preview.photoUploads > shown else { continue }
            shown = preview.photoUploads
            try draw(0.8, using: preview)
            print(String(format: "Progressive upload %d shown at %.2f ms", shown, (CACurrentMediaTime() - start) * 1000))
        }
        #expect(preview.stats.rasterized == 0)

        // Keep the original full-resolution navigation benchmark comparable.
        let zoomPreview = try #require(MetalPreview())
        let cold = CACurrentMediaTime()
        try draw(0.8, using: zoomPreview)
        print(String(format: "Synchronous full-resolution frame %.2f ms", (CACurrentMediaTime() - cold) * 1000))
        zoomPreview.purge()
        try measure("Photo zoom") { i in
            try draw(CGFloat(0.4 * pow(2.0, Double(abs(i % 14 - 7)) / 3)), using: zoomPreview)
        }
        print(zoomPreview.stats)
    }
}

extension PreviewBenchmark {
    /// Run in isolation. Process footprint includes allocator and framework caches,
    /// so report measurements instead of asserting a machine-specific threshold.
    @Test func exportMemory() async throws {
        _ = NSApplication.shared
        let editor = Editor()
        let undo = UndoManager()
        undo.groupsByEvent = false
        editor.undoManager = undo
        let preview = try #require(MetalPreview())
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 2048, height: 1536, mipmapped: false)
        desc.usage = .renderTarget
        let target = try #require(preview.device.makeTexture(descriptor: desc))
        preview.onPhotoReady = { [weak preview] region in preview?.invalidate([region]) }
        editor.onDamage = { [weak preview] in preview?.invalidate($0) }
        func draw() throws {
            let frame = PreviewFrame(document: editor.document, page: 0, index: editor.sceneIndex, paths: editor.previewPaths,
                hidden: nil, background: .white, origin: .zero, pixelsPerPoint: 1.5, viewport: CGSize(width: 2048, height: 1536))
            let command = try #require(preview.queue.makeCommandBuffer())
            try #require(preview.encode(frame, into: target, command: command, settled: true))
            command.commit()
            command.waitUntilCompleted()
            try #require(command.status == .completed)
        }
        func report(_ phase: String) {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
            let status = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                }
            }
            if status == KERN_SUCCESS {
                print("\(phase): footprint \(info.phys_footprint / 1_048_576) MiB, tiles \(preview.byteCount / 1_048_576) MiB, assets \(editor.document.assets.count)")
            }
        }
        try autoreleasepool { try draw() }
        report("Empty")
        try autoreleasepool {
            let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4096, pixelsHigh: 3072,
                bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 24))
            arc4random_buf(try #require(rep.bitmapData), rep.bytesPerRow * rep.pixelsHigh)
            let data = try #require(rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9]))
            undo.beginUndoGrouping()
            editor.insertImage(data: data, at: CGPoint(x: 600, y: 450))
            undo.endUndoGrouping()
            try draw()
        }
        for _ in 0..<500 where preview.photoUploads < 2 {
            try await Task.sleep(for: .milliseconds(10))
            try autoreleasepool { try draw() }
        }
        try #require(preview.photoUploads == 2)
        report("Placed")
        try autoreleasepool {
            let output = try #require(Exporter.data(ids: editor.currentPage.rootIDs, document: editor.document, format: .png, scale: 3))
            #expect(!output.isEmpty)
            report("Export encoded")
        }
        try await Task.sleep(for: .milliseconds(200))
        report("After export")
        try autoreleasepool {
            undo.beginUndoGrouping()
            editor.deleteSelection()
            undo.endUndoGrouping()
            try draw()
        }
        try await Task.sleep(for: .milliseconds(500))
        report("Deleted with undo")
        #expect(editor.document.assets.isEmpty)
        #expect(preview.byteCount == 0)
        for cycle in 1...6 {
            undo.undo()
            try #require(editor.document.assets.count == 1 && editor.currentPage.rootIDs.count == 1)
            try autoreleasepool {
                let output = try #require(Exporter.data(ids: editor.currentPage.rootIDs, document: editor.document, format: .png, scale: 3))
                #expect(!output.isEmpty)
                undo.redo()
                try draw()
            }
            try await Task.sleep(for: .milliseconds(200))
            report("Deleted after re-export \(cycle)")
        }
    }
}

extension PreviewBenchmark {
    /// A pinch zoom across a real heavy design (DESIGNER_BENCH_DOC, e.g. an imported Figma file),
    /// frame by frame as the canvas drives it: every frame's main-thread time, with tiles drawn
    /// in the frame (budget ∞) and with the canvas's moving budget (stand-ins while moving).
    @Test func heavyDocumentZoom() throws {
        guard let path = ProcessInfo.processInfo.environment["DESIGNER_BENCH_DOC"] else { return }
        _ = NSApplication.shared
        let doc = try JSONDecoder().decode(DesignDocument.self, from: try Data(contentsOf: URL(fileURLWithPath: path), options: .alwaysMapped))
        let page = Int(ProcessInfo.processInfo.environment["DESIGNER_BENCH_PAGE"] ?? "0") ?? 0
        let index = SceneIndex(doc, page: page), paths = PreviewPaths()
        let area = doc.pages[page].rootIDs.reduce(CGRect.null) { $0.union(doc.visualBounds($1)) }
        let viewport = CGSize(width: 2880, height: 1800)
        let preview = try #require(MetalPreview())
        for budget in [Double.infinity, Double.infinity, 0.006] {
            preview.purge()
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: Int(viewport.width), height: Int(viewport.height), mipmapped: false)
            desc.usage = .renderTarget
            let target = try #require(preview.device.makeTexture(descriptor: desc))
            let fit = min(viewport.width / area.width, viewport.height / area.height)
            func draw(_ ppp: CGFloat, settled: Bool, budget: Double) throws -> Double {
                let center = CGPoint(x: area.midX, y: area.midY)
                let frame = PreviewFrame(document: doc, page: page, index: index, paths: paths, hidden: nil, background: .white,
                    origin: CGPoint(x: center.x - viewport.width / 2 / ppp, y: center.y - viewport.height / 2 / ppp),
                    pixelsPerPoint: ppp, viewport: viewport)
                let command = try #require(preview.queue.makeCommandBuffer())
                let start = CACurrentMediaTime()
                try #require(preview.encode(frame, into: target, command: command, settled: settled, budget: budget))
                let elapsed = CACurrentMediaTime() - start
                command.commit()
                command.waitUntilCompleted()
                return elapsed * 1000
            }
            _ = try draw(fit, settled: true, budget: .infinity)
            // 90 frames: zoom in 16× and back out, like a long pinch.
            var times: [Double] = []
            for i in 0..<90 {
                let t = Double(i < 45 ? i : 90 - i) / 45
                times.append(try draw(fit * CGFloat(pow(16, t)), settled: false, budget: budget))
            }
            let sorted = times.sorted()
            print(String(format: "heavy zoom budget %@: median %.1f ms, p95 %.1f ms, worst %.1f ms, frames over 16 ms: %d",
                         budget.isInfinite ? "∞" : "6 ms", sorted[45], sorted[85], sorted[89], times.filter { $0 > 16 }.count))
        }
    }
}
