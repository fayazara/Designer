import Accelerate
import AppKit
import Metal
import Testing
@testable import DesignerRendering

/// Redrawing tiles during an edit from pictures of the layers that stay put.
@Suite(.serialized, .enabled(if: MTLCreateSystemDefaultDevice() != nil))
struct StaticLayersTests {
    /// A glow between layers that blend, mask, frost, cast content shadows and turn.
    private func scene() -> (DesignDocument, glow: UUID, group: UUID, top: UUID) {
        var doc = DesignDocument()
        func add(_ kind: NodeKind, _ r: CGRect, _ parent: UUID?, _ color: RGBA, _ edit: (inout Node) -> Void = { _ in }) -> UUID {
            var n = Node(kind: kind, name: "\(kind)", rect: r)
            n.fills = kind == .group ? [] : [Paint(color)]
            edit(&n)
            doc.insert(n, parent: parent, pageIndex: 0)
            return n.id
        }
        let frame = add(.frame, CGRect(x: 40, y: 40, width: 400, height: 400), nil, .white) {
            $0.fills = []
            $0.clipsContent = false
            $0.shadows = [Shadow(color: RGBA(0, 0, 0, 0.5), x: 0, y: 12, blur: 40)]
        }
        let base = add(.group, CGRect(x: 40, y: 40, width: 400, height: 400), frame, .white)
        _ = add(.rectangle, CGRect(x: 40, y: 40, width: 400, height: 400), base, RGBA(0.3, 0.32, 0.4)) { $0.cornerRadius = 60 }
        _ = add(.rectangle, CGRect(x: 90, y: 90, width: 300, height: 300), base, RGBA(0.5, 0.45, 0.4)) {
            $0.rotation = 8
            $0.cornerRadius = 40
            var dark = Shadow(color: RGBA(0, 0, 0, 0.6), x: 3, y: 9, blur: 30); dark.blendMode = .darken
            var light = Shadow(color: RGBA(1, 0.8, 0.6, 0.5), x: 0, y: -4, blur: 24, isInner: true); light.blendMode = .screen
            $0.shadows = [dark, light]
            $0.opacity = 0.8
        }
        let masked = add(.group, CGRect(x: 60, y: 60, width: 200, height: 200), base, .white)
        _ = add(.ellipse, CGRect(x: 60, y: 60, width: 200, height: 200), masked, RGBA(0, 0, 0, 0.7)) { $0.isMask = true; $0.maskType = .alpha }
        _ = add(.rectangle, CGRect(x: 60, y: 60, width: 200, height: 200), masked, RGBA(0.2, 0.7, 0.4)) { $0.blendMode = .screen; $0.layerBlur = Blur(radius: 10) }
        let group = add(.group, CGRect(x: 100, y: 260, width: 300, height: 120), frame, .white) { $0.opacity = 0.8 }
        _ = add(.ellipse, CGRect(x: 100, y: 200, width: 60, height: 180), group, RGBA(1, 0.3, 0.3)) { $0.layerBlur = Blur(radius: 40) }
        let glow = add(.ellipse, CGRect(x: 140, y: 300, width: 240, height: 80), group, RGBA(1, 0.3, 0.3)) { $0.layerBlur = Blur(radius: 50) }
        let top = add(.rectangle, CGRect(x: 180, y: 120, width: 160, height: 200), frame, RGBA(0.1, 0.1, 0.12)) {
            $0.cornerRadius = 30
            $0.shadows = [Shadow(color: RGBA(0, 0, 0, 0.5), x: 0, y: 6, blur: 20), Shadow(color: RGBA(1, 1, 1, 0.3), x: 0, y: 2, blur: 6, isInner: true)]
        }
        _ = add(.rectangle, CGRect(x: 120, y: 340, width: 120, height: 80), nil, RGBA(1, 1, 1, 0.2)) { $0.backgroundBlur = Blur(radius: 20) }
        return (doc, glow, group, top)
    }

    private func pixels(_ doc: DesignDocument, _ key: PreviewTile, _ statics: StaticLayers?) throws -> [UInt8] {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let side = PreviewTile.pixels
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: side, height: side, mipmapped: false)
        desc.storageMode = .shared
        let texture = try #require(device.makeTexture(descriptor: desc))
        let frame = PreviewFrame(document: doc, page: 0, index: SceneIndex(doc, page: 0), paths: PreviewPaths(), hidden: nil,
                                 background: .white, origin: .zero, pixelsPerPoint: key.scale, viewport: CGSize(width: 600, height: 600))
        try #require(TileRaster(frame, key, statics: statics).draw(into: texture, paths: PreviewPaths(), backdrops: PreviewBackdrops()))
        var out = [UInt8](repeating: 0, count: side * side * 4)
        texture.getBytes(&out, bytesPerRow: side * 4, from: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0)
        return out
    }

    /// The largest difference between any two bytes.
    private func difference(_ a: [UInt8], _ b: [UInt8]) -> Int {
        let n = vDSP_Length(a.count)
        var x = [Float](repeating: 0, count: a.count), y = x, worst: Float = 0
        vDSP_vfltu8(a, 1, &x, 1, n)
        vDSP_vfltu8(b, 1, &y, 1, n)
        vDSP_vsub(x, 1, y, 1, &x, 1, n)
        vDSP_maxmgv(x, 1, &worst, n)
        return Int(worst)
    }

    @Test(arguments: [1, 1.37] as [CGFloat])
    func picturesMatchDrawingInPlace(scale: CGFloat) throws {
        _ = NSApplication.shared
        var (doc, glow, group, _) = scene()
        let statics = StaticLayers(changed: [glow, group], hidden: [], in: doc)
        // The first pass takes the pictures, the others use them.
        for _ in 0..<3 {
            for key in PreviewTile.covering(CGRect(x: 0, y: 0, width: 500, height: 500), scale: scale) {
                let plain = try pixels(doc, key, nil), quick = try pixels(doc, key, statics)
                let worst = difference(plain, quick)
                #expect(worst <= 3, "tile \(key.x),\(key.y) differs by \(worst)")
            }
            doc.nodes[glow]?.x += 37
            doc.nodes[glow]?.y -= 21
        }
        #expect(statics.pictures > 0)
    }

    @Test func layersThatNeedWhatIsBeneathStayInPlace() {
        let (doc, glow, group, top) = scene()
        let statics = StaticLayers(changed: [glow], hidden: [], in: doc)
        let frame = doc.pages[0].rootIDs[0], frosted = doc.pages[0].rootIDs[1]
        #expect(!statics.holds(glow, in: doc) && !statics.holds(group, in: doc) && !statics.holds(frame, in: doc))
        #expect(!statics.holds(frosted, in: doc))
        #expect(statics.holds(top, in: doc))
        // Screens within its soft mask, not with what is under the group.
        let base = doc.nodes[doc.nodes[frame]!.childIDs[0]]!
        #expect(!statics.holds(base.id, in: doc) && statics.holds(base.childIDs[2], in: doc))
    }

    @Test func picturesLastWhileTheSameLayersChange() async throws {
        let preview = try #require(MetalPreview())
        preview.onTileReady = {}
        var (doc, glow, _, top) = scene()
        func draw() async throws {
            for _ in 0..<2000 {
                let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 500, height: 500, mipmapped: false)
                desc.usage = .renderTarget
                let target = try #require(preview.device.makeTexture(descriptor: desc))
                let command = try #require(preview.queue.makeCommandBuffer())
                let frame = PreviewFrame(document: doc, page: 0, index: SceneIndex(doc, page: 0), paths: PreviewPaths(), hidden: nil,
                                         background: .white, origin: .zero, pixelsPerPoint: 1, viewport: CGSize(width: 500, height: 500))
                try #require(preview.encode(frame, into: target, command: command, settled: true))
                command.commit()
                if !preview.incomplete { return }
                try await Task.sleep(for: .milliseconds(3))
            }
            Issue.record("tiles did not settle")
        }
        func move(_ id: UUID) async throws {
            doc.nodes[id]?.x += 5
            preview.invalidate()
            try await draw()
        }
        try await draw()
        #expect(preview.statics == nil)
        try await move(glow)
        let first = try #require(preview.statics)
        try await move(glow)
        #expect(preview.statics === first)
        // Another layer moves: its old picture must not be used.
        try await move(top)
        #expect(preview.statics !== first)
        preview.purge()
        #expect(preview.statics == nil)
    }
}
