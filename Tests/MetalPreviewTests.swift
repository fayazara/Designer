import AppKit
import Metal
import Testing
@testable import DesignerRendering

@Suite(.serialized, .enabled(if: MTLCreateSystemDefaultDevice() != nil))
struct MetalPreviewTests {
    private func render(_ preview: MetalPreview, _ doc: DesignDocument, origin: CGPoint = .zero,
                        scale: CGFloat = 1, side: Int = 256, hidden: UUID? = nil, settled: Bool = true) throws -> [UInt8] {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: side, height: side, mipmapped: false)
        desc.usage = .renderTarget
        desc.storageMode = .shared
        let texture = try #require(preview.device.makeTexture(descriptor: desc))
        let command = try #require(preview.queue.makeCommandBuffer())
        let frame = PreviewFrame(document: doc, page: 0, index: SceneIndex(doc, page: 0), paths: PreviewPaths(),
                                 hidden: hidden, background: .white, origin: origin, pixelsPerPoint: scale,
                                 viewport: CGSize(width: side, height: side))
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
        let hidden = try render(preview, doc, side: 640, hidden: dot.id)
        #expect(hidden == first)
        preview.purge()
        #expect(preview.byteCount == 0)
    }

    @Test func evictionAndNegativeCoordinates() throws {
        let preview = try #require(MetalPreview(budget: 3 * 1024 * 1024))
        let pixels = try render(preview, DesignDocument(), origin: CGPoint(x: -240.5, y: -25), side: 640)
        #expect(pixels.allSatisfy { $0 == 255 })
        #expect(preview.stats.evictions > 0)
        #expect(preview.byteCount <= preview.budget)
    }
}
