import AppKit
import Metal
import Testing
@testable import DesignerRendering

@Suite(.serialized, .enabled(if: MTLCreateSystemDefaultDevice() != nil))
struct MetalPreviewTests {
    private func render(_ preview: MetalPreview, _ doc: DesignDocument, origin: CGPoint = .zero,
                        scale: CGFloat = 1, side: Int = 256, hidden: UUID? = nil, lifted: Set<UUID> = [], settled: Bool = true) throws -> [UInt8] {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: side, height: side, mipmapped: false)
        desc.usage = .renderTarget
        desc.storageMode = .shared
        let texture = try #require(preview.device.makeTexture(descriptor: desc))
        let command = try #require(preview.queue.makeCommandBuffer())
        let frame = PreviewFrame(document: doc, page: 0, index: SceneIndex(doc, page: 0), paths: PreviewPaths(),
                                 hidden: hidden, background: .white, origin: origin, pixelsPerPoint: scale,
                                 viewport: CGSize(width: side, height: side), lifted: lifted)
        try #require(preview.encode(frame, into: texture, command: command, settled: settled))
        command.commit()
        command.waitUntilCompleted()
        try #require(command.status == .completed)
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        texture.getBytes(&pixels, bytesPerRow: side * 4, from: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0)
        return pixels
    }

    @Test(arguments: Scene.allCases)
    func matchesReference(_ scene: Scene) throws {
        _ = NSApplication.shared
        let doc = scene.document()
        let preview = try #require(MetalPreview())
        let actual = try render(preview, doc, scale: 3, side: 768)
        if scene == .mosaic || scene == .typography || scene == .rosette {
            #expect(preview.stats.native == 4)
        }
        let reference = try #require(Exporter.image(ids: doc.pages[0].rootIDs, document: doc, scale: 3, background: .white))
        try compare(actual, reference)
    }

    private func compare(_ actual: [UInt8], _ reference: CGImage) throws {
        let data = try #require(reference.dataProvider?.data)
        let bytes = try #require(CFDataGetBytePtr(data))
        var error = 0, large = 0
        for y in 0..<reference.height {
            for x in 0..<reference.width {
                let i = y * reference.bytesPerRow + x * 4
                let j = (y * reference.width + x) * 4
                for c in 0..<3 {
                    let delta = abs(Int(bytes[i+c]) - Int(actual[j+2-c]))
                    error += delta
                    if delta > 48 { large += 1 }
                }
            }
        }
        let count = Double(reference.width * reference.height * 3)
        #expect(Double(error) / count < 2)
        #expect(Double(large) / count < 0.01)
    }

    @Test func listMarkersSurviveLeavingInlineEditing() throws {
        _ = NSApplication.shared
        var doc = DesignDocument()
        var node = Node(kind: .text, name: "List", rect: .zero)
        node.fills = [Paint(.black)]
        node.text = "First\nSecond"
        node.textStyle = TextStyle(list: .bullet)
        node.setTextProp(.list(.number), range: NSRange(location: 6, length: 6))
        TextLayout.fit(&node)
        doc.insert(node, parent: nil, pageIndex: 0)
        let preview = try #require(MetalPreview())
        _ = try render(preview, doc, scale: 2, hidden: node.id)
        let pixels = try render(preview, doc, scale: 2)
        let markers = TextLayout.layout(node).markers
        #expect(markers.count == 2)
        for marker in markers {
            let baseline = Int(marker.baseline * 2)
            var ink = 0
            for y in (baseline - 24)..<baseline {
                for x in 0..<44 where pixels[(y * 256 + x) * 4] < 128 { ink += 1 }
            }
            #expect(ink > 10, "Missing marker \(marker.text)")
        }
    }

    @Test func nativeEffectsAndTransforms() throws {
        let doc = Scene.rosette.document()
        var star = try #require(doc.nodes.values.first { $0.kind == .star })
        star.parentID = nil
        var page = DesignDocument()
        page.insert(star, parent: nil, pageIndex: 0)
        let preview = try #require(MetalPreview())
        let actual = try render(preview, page, scale: 3, side: 768)
        #expect(preview.stats.native == 4)
        let reference = try #require(Exporter.image(ids: doc.pages[0].rootIDs, document: doc, scale: 3, background: .white))
        try compare(actual, reference)
    }

    @Test func fractionalFrameClip() throws {
        let preview = try #require(MetalPreview())
        var doc = DesignDocument()
        let frame = Node(kind: .frame, name: "Clip", rect: CGRect(x: 30, y: 30, width: 60, height: 60))
        var fill = Node(kind: .rectangle, name: "Fill", rect: CGRect(x: 0, y: 0, width: 120, height: 120))
        fill.fills = [Paint(.black)]
        doc.insert(frame, parent: nil, pageIndex: 0)
        doc.insert(fill, parent: frame.id, pageIndex: 0)
        let pixels = try render(preview, doc, scale: 1.25)
        #expect(preview.stats.native == 1)
        #expect(pixels[(60 * 256 + 36) * 4] == 255)
        #expect(abs(Int(pixels[(60 * 256 + 37) * 4]) - 128) <= 1)
        #expect(pixels[(60 * 256 + 38) * 4] == 0)
    }

    @Test func frostedPanelTracksBackdropEditsAcrossTiles() throws {
        let preview = try #require(MetalPreview())
        var doc = DesignDocument()
        let bounds = CGRect(x: 0, y: 0, width: 160, height: 160)
        var stripe = Node(kind: .rectangle, name: "Stripe", rect: CGRect(x: 0, y: 0, width: 128, height: 160))
        stripe.fills = [Paint(.black)]
        doc.insert(stripe, parent: nil, pageIndex: 0)
        var glass = Node(kind: .rectangle, name: "Glass", rect: bounds)
        glass.fills = []
        glass.backgroundBlur = Blur(radius: 20)
        doc.insert(glass, parent: nil, pageIndex: 0)

        // The stripe ends at the tile boundary. Both tiles must see the same soft edge.
        let pixels = try render(preview, doc, scale: 4, side: 640)
        let edge = (320 * 640 + 512) * 4
        #expect((110...145).contains(Int(pixels[edge])))
        #expect(abs(Int(pixels[edge]) - Int(pixels[edge - 4])) < 5)
        doc.nodes[stripe.id]?.fills = [Paint(.white)]
        preview.invalidate([bounds])
        let edited = try render(preview, doc, scale: 4, side: 640)
        #expect(edited[edge] > 250)
    }

    @Test func reversingPinchReusesTilesAndSettlesAtExactScale() throws {
        let preview = try #require(MetalPreview())
        var doc = DesignDocument()
        let rect = Node(kind: .rectangle, name: "Panel", rect: CGRect(x: 0, y: 0, width: 256, height: 256))
        doc.insert(rect, parent: nil, pageIndex: 0)
        _ = try render(preview, doc)
        _ = try render(preview, doc, scale: 3.1, settled: false)
        #expect(preview.isAtScale(2))
        let hits = preview.stats.hits
        _ = try render(preview, doc, scale: 1.2, settled: false)
        #expect(preview.stats.hits > hits)
        _ = try render(preview, doc, scale: 1.2)
        #expect(preview.isAtScale(1.2))
    }

    @Test func navigationAndDamage() throws {
        let preview = try #require(MetalPreview())
        var doc = DesignDocument()
        var rect = Node(kind: .rectangle, name: "Red", rect: CGRect(x: -100, y: -100, width: 1200, height: 1200))
        rect.fills = [Paint(RGBA(1, 0, 0))]
        doc.insert(rect, parent: nil, pageIndex: 0)
        let first = try render(preview, doc, side: 640)
        #expect(preview.stats.native == 4)
        let pan = try render(preview, doc, origin: CGPoint(x: 3.25, y: 17.5), scale: 1.13, side: 640, settled: false)
        #expect(preview.stats.hits == 4)
        #expect(first == pan)
        #expect(!preview.isAtScale(1.13))
        _ = try render(preview, doc, scale: 1.13, side: 640)
        #expect(preview.isAtScale(1.13))
        var dot = Node(kind: .ellipse, name: "Dot", rect: CGRect(x: 10, y: 10, width: 40, height: 40))
        dot.fills = [Paint(.black)]
        doc.insert(dot, parent: nil, pageIndex: 0)
        preview.invalidate([dot.previewBounds])
        let before = preview.stats
        let changed = try render(preview, doc, side: 640)
        #expect(preview.stats.hits == before.hits + 3)
        #expect(changed[(30 * 640 + 30) * 4 + 2] == 0)
        preview.invalidate([dot.previewBounds])
        let lifted = try render(preview, doc, side: 640, lifted: [dot.id])
        #expect(lifted == first)
        preview.invalidate([dot.previewBounds])
        let restored = try render(preview, doc, side: 640)
        #expect(restored == changed)
        let hidden = try render(preview, doc, side: 640, hidden: dot.id)
        #expect(hidden == first)
        preview.purge()
        #expect(preview.byteCount == 0)
    }

    @Test func evictionAndNegativeCoordinates() throws {
        let preview = try #require(MetalPreview(budget: 3 * 1024 * 1024))
        var doc = DesignDocument()
        var rect = Node(kind: .rectangle, name: "White", rect: CGRect(x: -512, y: -512, width: 1536, height: 1536))
        rect.fills = [Paint(.white)]
        doc.insert(rect, parent: nil, pageIndex: 0)
        let pixels = try render(preview, doc, origin: CGPoint(x: -240.5, y: -25), side: 640)
        #expect(pixels.allSatisfy { $0 == 255 })
        #expect(preview.stats.evictions > 0)
        #expect(preview.byteCount <= preview.budget)
    }
}

extension MetalPreviewTests {
    @Test func photoMipmapsAcrossTilesAndZoom() throws {
        _ = NSApplication.shared
        let ctx = try #require(CGContext(data: nil, width: 1024, height: 512, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 0.5))
        ctx.fill(CGRect(x: 0, y: 256, width: 1024, height: 256))
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 384, y: 0, width: 384, height: 256))
        let bitmap = NSBitmapImageRep(cgImage: try #require(ctx.makeImage()))
        var doc = DesignDocument()
        let ref = doc.addAsset(try #require(bitmap.representation(using: .png, properties: [:])))
        var node = Node(kind: .image, name: "Picture", rect: CGRect(x: 0, y: 0, width: 256, height: 256))
        node.imageRef = ref
        doc.insert(node, parent: nil, pageIndex: 0)
        let preview = try #require(MetalPreview())
        for scale: CGFloat in [3, 0.5, 1.25] {
            let actual = try render(preview, doc, scale: scale, side: Int(256 * scale))
            let reference = try #require(Exporter.image(ids: [node.id], document: doc, scale: scale, background: .white))
            try compare(actual, reference)
        }
        #expect(preview.stats.rasterized == 0)
        #expect(preview.photoUploads == 1)
        preview.purge()
        node.kind = .rectangle
        node.imageRef = nil
        node.fills = [.image(ref)]
        doc.nodes[node.id] = node
        let fill = try render(preview, doc)
        let reference = try #require(Exporter.image(ids: [node.id], document: doc, scale: 1, background: .white))
        try compare(fill, reference)
        #expect(preview.photoUploads == 2)
        #expect(preview.stats.rasterized == 0)
        node.fills = [.image(ref, mode: .fit)]
        doc.nodes[node.id] = node
        preview.invalidate()
        _ = try render(preview, doc)
        #expect(preview.stats.rasterized == 1)

        doc.delete(node.id)
        doc.assets.removeAll()
        preview.invalidate()
        let blank = try render(preview, doc, side: 640)
        #expect(blank.allSatisfy { $0 == 255 })
        #expect(preview.byteCount == 0)
        let frame = PreviewFrame(document: doc, page: 0, index: SceneIndex(doc, page: 0), paths: PreviewPaths(),
                                 hidden: nil, background: .white, origin: .zero, pixelsPerPoint: 1,
                                 viewport: CGSize(width: 640, height: 640))
        #expect(!preview.prefetch(frame))
    }
}

extension MetalPreviewTests {
    @Test func progressivePhotoLoading() async throws {
        let ctx = try #require(CGContext(data: nil, width: 1600, height: 800, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 400, width: 1600, height: 400))
        let bitmap = NSBitmapImageRep(cgImage: try #require(ctx.makeImage()))
        var doc = DesignDocument()
        let ref = doc.addAsset(try #require(bitmap.representation(using: .png, properties: [:])))
        var node = Node(kind: .image, name: "Picture", rect: CGRect(x: 0, y: 0, width: 800, height: 800))
        node.imageRef = ref
        doc.insert(node, parent: nil, pageIndex: 0)
        let preview = try #require(MetalPreview())
        var updates = 0
        preview.onPhotoReady = { [weak preview] region in
            #expect(region.contains(node.aabb))
            preview?.invalidate([region])
            updates += 1
        }
        func waitForUpdate(_ count: Int) async throws {
            for _ in 0..<500 where updates < count { try await Task.sleep(for: .milliseconds(10)) }
            try #require(updates == count)
        }
        let first = try render(preview, doc, side: 800)
        #expect(preview.photoUploads == 0)
        #expect(first[0] == first[2])
        try await waitForUpdate(1)
        let small = try render(preview, doc, side: 800)
        #expect(small[0] == 0 && small[2] == 255)
        #expect(small[(600 * 800 + 80) * 4] == 255)
        try await waitForUpdate(2)
        let full = try render(preview, doc, side: 800)
        let reference = try #require(Exporter.image(ids: [node.id], document: doc, scale: 1, background: .white))
        try compare(full, reference)
        #expect(preview.photoUploads == 2)
        #expect(preview.stats.rasterized == 0)
        preview.purge()
        _ = try render(preview, doc, scale: 0.25, side: 200)
        preview.purge()
        _ = try render(preview, doc, scale: 0.25, side: 200)
        try await waitForUpdate(3)
        _ = try render(preview, doc, scale: 0.25, side: 200)
        #expect(preview.photoUploads == 3)
    }
}

extension MetalPreviewTests {
    /// A blurred card, which only workers can draw, over two tiles across and two down.
    private func slowScene() -> (DesignDocument, UUID) {
        var doc = DesignDocument()
        var node = Node(kind: .rectangle, name: "Blurred card", rect: CGRect(x: 8, y: 8, width: 600, height: 600))
        node.layerBlur = Blur(radius: 12)
        node.fills = [Paint(.black)]
        doc.insert(node, parent: nil, pageIndex: 0)
        return (doc, node.id)
    }

    /// Renders until nothing is missing or out of date.
    private func settle(_ preview: MetalPreview, _ doc: DesignDocument, scale: CGFloat = 1, side: Int = 640) async throws -> [UInt8] {
        for _ in 0..<1000 {
            let pixels = try render(preview, doc, scale: scale, side: side)
            if !preview.incomplete { return pixels }
            try await Task.sleep(for: .milliseconds(2))
        }
        try #require(Bool(false), "tiles did not settle")
        return []
    }

    @Test func tilesOvertakenByAnEditAreNotTakenForFinished() async throws {
        let preview = try #require(MetalPreview())
        var (doc, id) = slowScene()
        var updates = 0
        preview.onTileReady = { updates += 1 }
        _ = try render(preview, doc, side: 640)
        #expect(preview.incomplete && preview.stats.rasterized == 0)
        doc.nodes[id]?.fills = [Paint(RGBA(1, 0, 0))]
        preview.invalidate([doc.visualBounds(id)])
        for _ in 0..<500 where updates < 4 { try await Task.sleep(for: .milliseconds(5)) }
        // The old tiles landed. They may be shown, but not as the edited scene.
        _ = try render(preview, doc, side: 640)
        #expect(preview.holdingPreviousFrame && preview.incomplete)
        let actual = try await settle(preview, doc)
        #expect(!preview.holdingPreviousFrame)
        #expect(actual[(80 * 640 + 80) * 4] == 0 && actual[(80 * 640 + 80) * 4 + 2] == 255)
    }

    /// Edits arriving faster than tiles can be drawn must not keep the canvas from updating.
    @Test func continuousEditsKeepReachingTheScreen() async throws {
        let preview = try #require(MetalPreview())
        var (doc, id) = slowScene()
        preview.onTileReady = {}
        _ = try await settle(preview, doc)
        let before = preview.pictures
        var seen = Set<UInt8>()
        for i in 1...60 {
            doc.nodes[id]?.fills = [Paint(RGBA(Double(i) / 60, 0, 0))]
            preview.invalidate([doc.visualBounds(id)])
            let pixels = try render(preview, doc, side: 640)
            // Whatever is shown comes from one moment: all four tiles agree.
            let corners: [Int] = [51_280, 51_760, 358_480, 358_960]
            let samples: [UInt8] = corners.map { pixels[$0 * 4 + 2] }
            #expect(Set(samples).count == 1, "tiles of different edits side by side")
            seen.insert(samples[0])
            try await Task.sleep(for: .milliseconds(8))
        }
        #expect(preview.pictures > before + 3)
        #expect(seen.count > 3, "the picture changed only \(seen.count) times")
        let final = try await settle(preview, doc)
        #expect(final[(80 * 640 + 80) * 4 + 2] == 255)
    }

    @Test func zoomKeepsAPictureUpAndSharpens() async throws {
        let preview = try #require(MetalPreview())
        let (doc, _) = slowScene()
        preview.onTileReady = {}
        _ = try await settle(preview, doc)
        for scale: CGFloat in [1.3, 1.9, 2.4, 1.5, 0.9, 0.55, 0.3] {
            let pixels = try render(preview, doc, scale: scale, side: 128, settled: false)
            #expect(pixels[(64 * 128 + 64) * 4] < 200, "blank at \(scale)")
        }
        let final = try await settle(preview, doc, scale: 0.3, side: 200)
        #expect(preview.isAtScale(0.3))
        let reference = MetalPreview()!
        let expected = try render(reference, doc, scale: 0.3, side: 200)
        let worst = zip(final, expected).map { abs(Int($0) - Int($1)) }.max() ?? 0
        #expect(worst <= 2)
    }

    @Test func releasingMemoryKeepsTheScreen() async throws {
        let preview = try #require(MetalPreview())
        let (doc, _) = slowScene()
        preview.onTileReady = {}
        let before = try await settle(preview, doc)
        let index = SceneIndex(doc, page: 0)
        let frame = PreviewFrame(document: doc, page: 0, index: index, paths: PreviewPaths(), hidden: nil, background: .white,
                                 origin: .zero, pixelsPerPoint: 1, viewport: CGSize(width: 640, height: 640))
        for _ in 0..<400 where preview.prefetch(frame) { try await Task.sleep(for: .milliseconds(2)) }
        #expect(!preview.prefetch(frame), "drawing ahead comes to an end")
        let full = preview.byteCount
        preview.releaseMemory()
        #expect(preview.byteCount < full)
        let after = try render(preview, doc, side: 640)
        #expect(!preview.incomplete && after == before)
    }

    @Test func alphaMaskAppliesOnceToOverlappingSiblings() throws {
        var doc = DesignDocument()
        let rect = CGRect(x: 0, y: 0, width: 128, height: 128)
        var mask = Node(kind: .rectangle, name: "Half", rect: rect)
        mask.fills = [Paint(RGBA(0, 0, 0, 0.5))]
        mask.isMask = true
        mask.maskType = .alpha
        doc.insert(mask, parent: nil, pageIndex: 0)
        for _ in 0..<2 {
            var card = Node(kind: .rectangle, name: "Black", rect: rect)
            card.fills = [Paint(.black)]
            doc.insert(card, parent: nil, pageIndex: 0)
        }
        let pixels = try render(try #require(MetalPreview()), doc)
        #expect((126...129).contains(pixels[(64 * 256 + 64) * 4]))
    }
}

extension MetalPreviewTests {
    @Test func shadowSpreadDoesNotPaintTheOpaqueCaster() throws {
        var doc = DesignDocument()
        var card = Node(kind: .rectangle, name: "Paper", rect: CGRect(x: 40, y: 40, width: 80, height: 80))
        card.fills = [Paint(.white)]
        card.shadows = [Shadow(color: RGBA(0, 0, 0, 0.25), y: 0, blur: 0, spread: 8)]
        doc.insert(card, parent: nil, pageIndex: 0)
        let pixels = try render(try #require(MetalPreview()), doc)
        #expect((189...193).contains(pixels[(80 * 256 + 36) * 4]))
    }
}

extension MetalPreviewTests {
    @Test func dragAndInlineEditingKeepNeighbourTilesVisible() async throws {
        let preview = try #require(MetalPreview())
        var doc = DesignDocument()
        // Four tiles with a seam through the dragged layer. The blur forces
        // background rasterization, and at most three jobs can finish in a batch.
        for x in [0, 320] {
            var card = Node(kind: .rectangle, name: "Artboard", rect: CGRect(x: x, y: 0, width: 310, height: 640))
            card.fills = [Paint(RGBA(0.3, 0.5, 0.7))]
            card.layerBlur = Blur(radius: 2)
            doc.insert(card, parent: nil, pageIndex: 0)
        }
        var item = Node(kind: .rectangle, name: "Drag", rect: CGRect(x: 460, y: 460, width: 100, height: 100))
        item.fills = [Paint(.black)]
        doc.insert(item, parent: nil, pageIndex: 0)
        var updates = 0
        preview.onTileReady = { updates += 1 }

        func settle(_ lifted: Set<UUID>, hidden: UUID? = nil, holding previous: [UInt8]? = nil) async throws -> [UInt8] {
            for _ in 0..<12 {
                let count = updates
                let pixels = try render(preview, doc, side: 640, hidden: hidden, lifted: lifted)
                if !preview.incomplete {
                    #expect(!preview.holdingPreviousFrame)
                    return pixels
                }
                if let previous {
                    #expect(preview.holdingPreviousFrame)
                    #expect(pixels.elementsEqual(previous))
                }
                for _ in 0..<500 where updates == count { try await Task.sleep(for: .milliseconds(2)) }
                try #require(updates > count)
            }
            enum RenderFailure: Error { case tilesDidNotSettle }
            throw RenderFailure.tilesDidNotSettle
        }

        let original = try await settle([])
        let source = (500 * 640 + 500) * 4
        let destination = (500 * 640 + 100) * 4
        #expect(original[source] == 0 && original[destination] > 100)
        preview.invalidate([item.rect])
        let lifted = try await settle([item.id], holding: original)
        #expect(lifted[source] > 100 && lifted[destination] == original[destination])
        doc.translate(item.id, dx: -400, dy: 0)
        preview.invalidate()
        let dropped = try await settle([], holding: lifted)
        #expect(dropped[destination] == 0 && dropped[source] == lifted[source])

        // The inline editor takes over drawing one node, then returns it.
        // Changing hidden alone must preserve the last complete canvas both ways.
        let editing = try await settle([], hidden: item.id, holding: dropped)
        #expect(editing[destination] > 100)
        let committed = try await settle([], holding: editing)
        #expect(committed == dropped)

        // Never carry a previous page into a cold page or resurrect a purged texture.
        doc.pages[0].id = UUID()
        let cold = try render(preview, doc, side: 640)
        #expect(!preview.holdingPreviousFrame && cold[destination] == 255)
        preview.purge()
        #expect(!preview.holdingPreviousFrame && preview.byteCount == 0)
    }
}

extension MetalPreviewTests {
    @Test func importedGridFollowsBothAxesOfTheScreen() throws {
        // A single grid intersection. Sample along each line away from the
        // centre, where a fill fitted to the page bounds would miss the line.
        let ctx = try #require(CGContext(data: nil, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 400,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fill(CGRect(x: 47, y: 0, width: 6, height: 100))
        ctx.fill(CGRect(x: 0, y: 47, width: 100, height: 6))
        let bitmap = NSBitmapImageRep(cgImage: try #require(ctx.makeImage()))
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        typealias Fig = FigmaImportTests
        let paint = Fig.obj(["type": .enumCase("IMAGE"), "imageScaleMode": .enumCase("FILL"),
                             "image": Fig.obj(["hash": .bytes(Data([1]))])])
        for (rotation, tilt) in [(0.0, -13.74), (25.5, 25.97), (-30, 30), (30, -30), (15.05, 0), (-12.24, 0)] {
            let x = radians(rotation), y = radians(rotation - tilt)
            let world = CGAffineTransform(a: cos(x), b: sin(x), c: -sin(y), d: cos(y), tx: 80, ty: 80)
            let result = try Fig.build([
                Fig.node(2, "GROUP", parent: 1, transform: world),
                Fig.node(3, "ROUNDED_RECTANGLE", parent: 2, size: CGSize(width: 100, height: 100),
                         ["fillPaints": .array([paint])]),
            ], images: ["01": png])
            let pixels = try render(try #require(MetalPreview()), result.document)
            for (u, v) in [(15, 50), (85, 50), (50, 15), (50, 85), (15, 15)] {
                let p = CGPoint(x: u, y: v).applying(world)
                let value = pixels[(Int(p.y) * 256 + Int(p.x)) * 4]
                #expect(u == 50 || v == 50 ? value < 30 : value > 225)
            }
        }
    }
}
