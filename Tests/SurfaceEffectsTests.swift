import AppKit
import Foundation
import Testing
@testable import DesignerRendering

/// Noise, texture and progressive blur.
@MainActor
@Suite(.serialized)
struct SurfaceEffectsTests {
    private struct Pixels {
        let data: [UInt8]
        let width: Int
        let height: Int
        func alpha(_ x: Int, _ y: Int) -> Int { Int(data[(y * width + x) * 4 + 3]) }
        func red(_ x: Int, _ y: Int) -> Int { Int(data[(y * width + x) * 4]) }
    }

    private func render(_ doc: DesignDocument, _ ids: [UUID], scale: CGFloat = 1) throws -> Pixels {
        _ = NSApplication.shared
        let image = try #require(Exporter.image(ids: ids, document: doc, scale: scale, background: nil))
        let ctx = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                         bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = Array(UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: UInt8.self), count: image.width * image.height * 4))
        return Pixels(data: bytes, width: image.width, height: image.height)
    }

    private func single(_ n: Node) -> (DesignDocument, UUID) {
        var doc = DesignDocument()
        doc.insert(n, parent: nil, pageIndex: 0)
        return (doc, n.id)
    }

    private func ellipse(_ noise: NoiseEffect?) -> Node {
        var n = Node(kind: .ellipse, name: "Dot", rect: CGRect(x: 0, y: 0, width: 80, height: 80))
        n.fills = [Paint(.white)]
        if let noise { n.surfaceEffects = SurfaceEffects(noise: noise) }
        return n
    }

    // MARK: Noise tile

    @Test func noiseTileIsDeterministicAndSeeded() {
        let e = NoiseEffect(kind: .multicolor, density: 0.7, seed: 42)
        let a = NoiseTexture.pixels(for: NoiseTexture.key(for: e)), b = NoiseTexture.pixels(for: NoiseTexture.key(for: e))
        #expect(a == b, "Same seed, same pixels")
        var other = e
        other.seed = 43
        #expect(NoiseTexture.pixels(for: NoiseTexture.key(for: other)) != a)
        #expect(a.count == NoiseTexture.side * NoiseTexture.side * 4)
    }

    @Test func noiseTileIsCached() throws {
        let e = NoiseEffect(kind: .duo, density: 0.31, seed: 9_001)
        let first = try #require(NoiseTexture.tile(for: e))
        let before = NoiseTexture.generatedCount
        var resized = e
        resized.size = 6        // size and opacity are drawing parameters, not part of the tile
        resized.opacity = 0.9
        let second = try #require(NoiseTexture.tile(for: resized))
        #expect(first === second)
        #expect(NoiseTexture.generatedCount == before, "No regeneration")
        var recolored = e
        recolored.color = RGBA(1, 0, 0)
        _ = NoiseTexture.tile(for: recolored)
        #expect(NoiseTexture.generatedCount == before + 1)
    }

    @Test func noiseKindsAndDensity() {
        func tile(_ e: NoiseEffect) -> [UInt8] { NoiseTexture.pixels(for: NoiseTexture.key(for: e)) }
        func painted(_ px: [UInt8]) -> Int { stride(from: 3, to: px.count, by: 4).filter { px[$0] > 0 }.count }
        let cells = Double(NoiseTexture.side * NoiseTexture.side)

        var mono = NoiseEffect(kind: .mono, density: 0.5, color: RGBA(1, 0, 0))
        let m = tile(mono)
        #expect(abs(Double(painted(m)) / cells - 0.5) < 0.05)
        #expect(stride(from: 0, to: m.count, by: 4).allSatisfy { m[$0 + 3] == 0 || (m[$0 + 1] == 0 && m[$0 + 2] == 0) }, "Mono has one hue")

        let duo = tile(NoiseEffect(kind: .duo, density: 1, color: RGBA(1, 0, 0), secondColor: RGBA(0, 0, 1)))
        let reds = stride(from: 0, to: duo.count, by: 4).filter { duo[$0] > 0 && duo[$0 + 2] == 0 }.count
        let blues = stride(from: 0, to: duo.count, by: 4).filter { duo[$0 + 2] > 0 && duo[$0] == 0 }.count
        #expect(reds > 0 && blues > 0 && reds + blues == painted(duo), "Duo uses exactly its two colours")

        let multi = tile(NoiseEffect(kind: .multicolor, density: 1))
        let hues = Set(stride(from: 0, to: multi.count, by: 4).prefix(200).map { "\(multi[$0] / 40)\(multi[$0 + 1] / 40)\(multi[$0 + 2] / 40)" })
        #expect(hues.count > 10, "Multicolor varies")

        mono.density = 0
        #expect(painted(tile(mono)) == 0)
        mono.density = 0.2
        let sparse = tile(mono)
        mono.density = 0.8
        let dense = tile(mono)
        #expect(painted(sparse) < painted(dense))
    }

    // MARK: Noise rendering

    @Test func noiseIsPaintedOnlyInsideTheShape() throws {
        let noise = NoiseEffect(kind: .mono, size: 1, density: 1, opacity: 1, color: .black)
        let (doc, id) = single(ellipse(noise))
        let px = try render(doc, [id])
        // The corners of an ellipse's box lie outside its shape: nothing, noise included, is there.
        for (x, y) in [(1, 1), (78, 1), (1, 78), (78, 78)] { #expect(px.alpha(x, y) == 0) }
        // Inside, black grains darken the white fill.
        var dark = 0
        for y in 30..<50 { for x in 30..<50 where px.red(x, y) < 200 { dark += 1 } }
        #expect(dark > 50)
        // Without noise the same pixels are plain white.
        let (plainDoc, plainID) = single(ellipse(nil))
        let plain = try render(plainDoc, [plainID])
        #expect((30..<50).allSatisfy { y in (30..<50).allSatisfy { x in plain.red(x, y) == 255 } })
    }

    @Test func noiseRenderIsDeterministic() throws {
        let noise = NoiseEffect(kind: .multicolor, size: 2, density: 0.6, opacity: 0.5, seed: 5)
        let (doc, id) = single(ellipse(noise))
        let a = try render(doc, [id]), b = try render(doc, [id])
        #expect(a.data == b.data)
        var changed = noise
        changed.seed = 6
        let (doc2, id2) = single(ellipse(changed))
        #expect(try render(doc2, [id2]).data != a.data)
    }

    @Test func hiddenOrZeroNoiseDrawsNothing() throws {
        var noise = NoiseEffect(density: 1, opacity: 1)
        let (plainDoc, plainID) = single(ellipse(nil))
        let plain = try render(plainDoc, [plainID])
        noise.isEnabled = false
        let (a, aid) = single(ellipse(noise))
        #expect(try render(a, [aid]).data == plain.data)
        noise.isEnabled = true
        noise.opacity = 0
        let (b, bid) = single(ellipse(noise))
        #expect(try render(b, [bid]).data == plain.data)
    }

    @Test func groupsAndTextTakeNoNoise() {
        var group = Node(kind: .group, name: "G", rect: .zero)
        group.surfaceEffects = SurfaceEffects(noise: NoiseEffect())
        #expect(group.activeNoise == nil && !group.supportsNoise)
        var text = Node(kind: .text, name: "T", rect: CGRect(x: 0, y: 0, width: 10, height: 10))
        text.surfaceEffects = SurfaceEffects(noise: NoiseEffect())
        #expect(text.activeNoise == nil)
        #expect(ellipse(NoiseEffect()).activeNoise != nil)
    }

    // MARK: Texture

    private func tallRect(_ texture: TextureEffect?) -> Node {
        var n = Node(kind: .rectangle, name: "R", rect: CGRect(x: 20, y: 20, width: 60, height: 60))
        n.fills = [Paint(.black)]
        if let texture { n.surfaceEffects = SurfaceEffects(texture: texture) }
        return n
    }

    @Test func textureRoughensEdgesAndClips() throws {
        var t = TextureEffect(size: 2, radius: 6, clipToShape: false)
        let (rough, roughID) = single(tallRect(t))
        let (plain, plainID) = single(tallRect(nil))
        let r = try render(rough, [roughID]), p = try render(plain, [plainID])
        // The layer grows by the radius: the unclipped result paints past the geometric edge.
        let outset = Int(rough.nodes[roughID]!.visualOutset.rounded(.up))
        #expect(outset >= 6 && r.width == 60 + 2 * outset && p.width == 60)
        var beyond = 0
        for y in 0..<r.height { for x in 0..<r.width where (x < outset - 1 || x >= r.width - outset + 1 || y < outset - 1 || y >= r.height - outset + 1) && r.alpha(x, y) > 128 { beyond += 1 } }
        #expect(beyond > 20, "Unclipped texture spills past the edge")
        // Edges are ragged: along the top edge the first opaque row varies from column to column.
        var firstRows = Set<Int>()
        for x in outset + 4..<(r.width - outset - 4) {
            if let y = (0..<r.height).first(where: { r.alpha(x, $0) > 128 }) { firstRows.insert(y) }
        }
        #expect(firstRows.count > 2)
        // Deterministic.
        #expect(try render(rough, [roughID]).data == r.data)

        t.clipToShape = true
        let (clipped, clippedID) = single(tallRect(t))
        let c = try render(clipped, [clippedID])
        #expect(c.width == 60 && c.height == 60, "A clipped texture adds no outset")
        // Nothing paints outside the box, and the interior is mostly kept.
        let covered = (0..<c.height).reduce(0) { acc, y in acc + (0..<c.width).filter { c.alpha($0, y) > 128 }.count }
        #expect(covered > 60 * 60 * 6 / 10 && covered < 60 * 60)
    }

    @Test func displacementFieldIsCached() {
        _ = DisplacementMap.field(seed: 777)
        let before = DisplacementMap.generatedCount
        let a = DisplacementMap.field(seed: 777), b = DisplacementMap.field(seed: 777)
        #expect(a == b && DisplacementMap.generatedCount == before)
        #expect(DisplacementMap.field(seed: 778) != a)
    }

    // MARK: Progressive blur

    /// Spread of one row of vertical stripes: a sharp stripe reaches full alpha, a blurred one doesn't.
    @Test func progressiveBlurRampsAlongTheDirection() throws {
        let renderer = Renderer(document: DesignDocument(), shadowScale: 1)
        let area = CGRect(x: 0, y: 0, width: 160, height: 300)
        let bitmap = try #require(renderer.effectBitmap(covering: area, in: nil, scale: 1))
        bitmap.ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        for x in stride(from: 8, to: 160, by: 20) { bitmap.ctx.fill(CGRect(x: x, y: 0, width: 4, height: 300)) }
        Renderer.progressiveBlur(bitmap, from: 0, to: 24, startPoint: CGPoint(x: 80, y: 0), endPoint: CGPoint(x: 80, y: 300))

        let data = bitmap.ctx.data!.assumingMemoryBound(to: UInt8.self)
        let rowBytes = bitmap.ctx.bytesPerRow
        func peak(_ y: Int) -> Int { (0..<160).map { Int(data[y * rowBytes + $0 * 4 + 3]) }.max() ?? 0 }
        func trough(_ y: Int) -> Int { (20..<140).map { Int(data[y * rowBytes + $0 * 4 + 3]) }.min() ?? 0 }
        let samples = [2, 75, 150, 225, 297]
        let contrast = samples.map { peak($0) - trough($0) }
        #expect(contrast[0] > 240, "The start is sharp: \(contrast)")
        for i in 1..<contrast.count { #expect(contrast[i] < contrast[i - 1], "Blur grows along the ramp: \(contrast)") }
        #expect(contrast.last! < 90, "The end is soft: \(contrast)")
    }

    @Test func progressiveBlurDirectionAndEndsClamp() throws {
        let renderer = Renderer(document: DesignDocument(), shadowScale: 1)
        let area = CGRect(x: 0, y: 0, width: 300, height: 40)
        let bitmap = try #require(renderer.effectBitmap(covering: area, in: nil, scale: 1))
        bitmap.ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        for y in stride(from: 6, to: 40, by: 12) { bitmap.ctx.fill(CGRect(x: 0, y: y, width: 300, height: 4)) }
        // Right to left: soft at the left (the end), sharp at the right (the start).
        Renderer.progressiveBlur(bitmap, from: 0, to: 20, startPoint: CGPoint(x: 280, y: 0), endPoint: CGPoint(x: 20, y: 0))
        let data = bitmap.ctx.data!.assumingMemoryBound(to: UInt8.self)
        let rowBytes = bitmap.ctx.bytesPerRow
        func spread(_ x: Int) -> Int {
            let column = (0..<40).map { Int(data[$0 * rowBytes + x * 4 + 3]) }
            return column.max()! - column.min()!
        }
        #expect(spread(295) > 240, "Beyond the start the blur stays at the start radius")
        #expect(spread(5) < 120, "Beyond the end it stays at the end radius")
        #expect(spread(150) < spread(295) && spread(150) > spread(5))
    }

    @Test func progressiveLayerBlurRendersThroughTheRenderer() throws {
        var n = Node(kind: .rectangle, name: "R", rect: CGRect(x: 40, y: 40, width: 100, height: 100))
        n.fills = [Paint(.black)]
        n.layerBlur = Blur(radius: 0, ramp: BlurRamp(endRadius: 20, start: CGPoint(x: 0.5, y: 0), end: CGPoint(x: 0.5, y: 1)))
        let (doc, id) = single(n)
        let px = try render(doc, [id])
        let o = Int(doc.nodes[id]!.visualOutset.rounded(.up))
        #expect(o == 30)
        let x = px.width / 2
        // Top edge (start, radius 0) is crisp; the bottom edge (end, radius 20) is a soft slope.
        #expect(px.alpha(x, o - 2) < 20 && px.alpha(x, o + 2) > 235, "top edge: \(px.alpha(x, o - 2)) \(px.alpha(x, o + 2))")
        let bottom = o + 100
        #expect(px.alpha(x, bottom - 6) < 225 && px.alpha(x, bottom + 6) > 25, "bottom edge: \(px.alpha(x, bottom - 6)) \(px.alpha(x, bottom + 6))")
    }

    @Test func progressiveBackdropBlurRamps() throws {
        var doc = DesignDocument()
        var frame = Node(kind: .frame, name: "F", rect: CGRect(x: 0, y: 0, width: 160, height: 200))
        frame.fills = [Paint(.white)]
        doc.insert(frame, parent: nil, pageIndex: 0)
        for x in stride(from: 6, to: 160, by: 20) {
            var bar = Node(kind: .rectangle, name: "Bar", rect: CGRect(x: x, y: 0, width: 4, height: 200))
            bar.fills = [Paint(.black)]
            doc.insert(bar, parent: frame.id, pageIndex: 0)
        }
        var glass = Node(kind: .rectangle, name: "Glass", rect: CGRect(x: 0, y: 0, width: 160, height: 200))
        glass.backgroundBlur = Blur(radius: 0, ramp: BlurRamp(endRadius: 24, start: CGPoint(x: 0.5, y: 0), end: CGPoint(x: 0.5, y: 1)))
        doc.insert(glass, parent: frame.id, pageIndex: 0)
        let px = try render(doc, [frame.id])
        func contrast(_ y: Int) -> Int {
            let values = (20..<140).map { px.red($0, y) }
            return values.max()! - values.min()!
        }
        #expect(contrast(3) > 200 && contrast(195) < contrast(100) && contrast(100) < contrast(3), "\(contrast(3)) \(contrast(100)) \(contrast(195))")
    }

    @Test func blurLevelCountIsBounded() {
        #expect(Renderer.blurLevelCount(from: 0, to: 2) == 2)
        #expect(Renderer.blurLevelCount(from: 0, to: 16) == 5)
        #expect(Renderer.blurLevelCount(from: 0, to: 500) == Renderer.maxBlurLevels)
        #expect(Renderer.blurLevelCount(from: 500, to: 0) == Renderer.maxBlurLevels)
    }

    // MARK: Bounds

    @Test func visualBoundsCoverTheEffects() {
        var n = Node(kind: .rectangle, name: "R", rect: CGRect(x: 0, y: 0, width: 10, height: 10))
        #expect(n.visualOutset == 0)
        n.surfaceEffects = SurfaceEffects(noise: NoiseEffect())
        #expect(n.visualOutset == 0, "Noise stays inside the shape")
        n.surfaceEffects = SurfaceEffects(texture: TextureEffect(radius: 5, clipToShape: true))
        #expect(n.visualOutset == 0)
        n.surfaceEffects = SurfaceEffects(texture: TextureEffect(radius: 5, clipToShape: false))
        #expect(n.visualOutset == 6)
        n.surfaceEffects?.texture?.isEnabled = false
        #expect(n.visualOutset == 0)
        n.layerBlur = Blur(radius: 2, ramp: BlurRamp(endRadius: 20))
        #expect(n.visualOutset == 30, "A progressive blur reaches as far as its larger radius")
        n.layerBlur = Blur(radius: 20, ramp: BlurRamp(endRadius: 0))
        #expect(n.visualOutset == 30)

        var doc = DesignDocument()
        var t = n
        t.layerBlur = nil
        t.surfaceEffects = SurfaceEffects(texture: TextureEffect(radius: 5, clipToShape: false))
        doc.insert(t, parent: nil, pageIndex: 0)
        #expect(doc.blurReach == 6)
    }

    // MARK: Model plumbing

    private func sample() -> Node {
        var n = Node(kind: .rectangle, name: "R", rect: CGRect(x: 0, y: 0, width: 50, height: 50))
        n.surfaceEffects = SurfaceEffects(noise: NoiseEffect(kind: .duo, size: 2, density: 0.4, opacity: 0.3, seed: 7),
                                          texture: TextureEffect(size: 3, radius: 4, clipToShape: false, seed: 2))
        n.layerBlur = Blur(radius: 4, ramp: BlurRamp(endRadius: 12, start: CGPoint(x: 0.1, y: 0.2), end: CGPoint(x: 0.9, y: 0.8)))
        return n
    }

    @Test func effectStylesCarryTheNewEffects() {
        let source = sample()
        let style = EffectStyle(name: "Grainy", from: source)
        #expect(style.surface == source.surfaceEffects && style.layerBlur?.ramp != nil)
        var target = Node(kind: .rectangle, name: "T", rect: CGRect(x: 0, y: 0, width: 5, height: 5))
        #expect(!style.matches(target))
        style.apply(to: &target)
        #expect(target.surfaceEffects == source.surfaceEffects && target.layerBlur == source.layerBlur)
        #expect(style.matches(target))
        target.surfaceEffects?.noise?.density = 0.9
        #expect(!style.matches(target))
        // A style saved before these effects existed decodes with none.
        let old = Data(#"{"id":"\#(UUID().uuidString)","name":"Old","shadows":[]}"#.utf8)
        #expect((try? JSONDecoder().decode(EffectStyle.self, from: old))?.surface == nil)
    }

    @Test func instancesOverrideSurfaceEffects() {
        let f = ComponentTests.Fixture()
        let i = f.instance()
        f.editor.update([i.rect], key: "", name: "Noise") { $0.surfaceEffects = SurfaceEffects(noise: NoiseEffect()) }
        #expect(f.doc.nodes[i.rect]!.overrides == [.effects])
        f.editor.update([f.rect], key: "", name: "Main") { $0.surfaceEffects = SurfaceEffects(texture: TextureEffect()) }
        #expect(f.doc.nodes[i.rect]!.surfaceEffects?.noise != nil && f.doc.nodes[i.rect]!.surfaceEffects?.texture == nil, "The override survives main edits")
        // Without an override the instance follows the main.
        let other = f.instance()
        #expect(f.doc.nodes[other.rect]!.surfaceEffects?.texture != nil)
    }

    @Test func copyAndPastePropertiesCarryTheNewEffects() throws {
        let f = ClipboardSelectionTests.Fixture()
        f.editor.update([f.inner], key: "", name: "Effects") { $0.surfaceEffects = sample().surfaceEffects; $0.layerBlur = sample().layerBlur }
        f.editor.selection = [f.inner]
        let payload = try #require(f.editor.propertiesPayload())
        let decoded = try JSONDecoder().decode(PropertiesPayload.self, from: JSONEncoder().encode(payload))
        f.editor.selection = [f.other]
        f.editor.applyProperties(decoded)
        #expect(f.doc.nodes[f.other]!.surfaceEffects == sample().surfaceEffects)
        #expect(f.doc.nodes[f.other]!.layerBlur == sample().layerBlur)
    }

    @Test func uniformScaleScalesLengths() {
        var n = sample()
        n.backgroundBlur = Blur(radius: 6, ramp: BlurRamp(endRadius: 18))
        let (docIn, id) = single(n)
        var doc = docIn
        Editor.scaleUniform([id], by: 2, about: .zero, in: &doc)
        let s = doc.nodes[id]!
        #expect(s.surfaceEffects?.noise?.size == 4 && s.surfaceEffects?.texture?.size == 6 && s.surfaceEffects?.texture?.radius == 8)
        #expect(s.layerBlur?.radius == 8 && s.layerBlur?.ramp?.endRadius == 24)
        #expect(s.backgroundBlur?.radius == 12 && s.backgroundBlur?.ramp?.endRadius == 36)
        // Fractions and noise density are not lengths.
        #expect(s.layerBlur?.ramp?.start == CGPoint(x: 0.1, y: 0.2) && s.surfaceEffects?.noise?.density == 0.4)
    }

    @Test func oldDocumentsDecode() throws {
        let node = Node(kind: .rectangle, name: "R", rect: CGRect(x: 0, y: 0, width: 5, height: 5))
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(node)) as? [String: Any])
        json.removeValue(forKey: "surfaceEffects")
        let decoded = try JSONDecoder().decode(Node.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded.surfaceEffects == nil)
        let blur = try JSONDecoder().decode(Blur.self, from: Data(#"{"radius":6,"isEnabled":true}"#.utf8))
        #expect(blur.radius == 6 && blur.ramp == nil && !blur.isProgressive)

        // A full round trip keeps every field.
        let n = sample()
        let back = try JSONDecoder().decode(Node.self, from: JSONEncoder().encode(n))
        #expect(back.surfaceEffects == n.surfaceEffects && back.layerBlur == n.layerBlur)
    }

    @Test func settingNothingClearsTheContainer() {
        var s: SurfaceEffects? = SurfaceEffects(noise: NoiseEffect())
        s.edit { $0.noise = nil }
        #expect(s == nil)
        s.edit { $0.texture = TextureEffect() }
        #expect(s?.texture != nil)
    }

    // MARK: Export

    @Test func svgUsesFiltersForNoiseAndTexture() {
        let noise = NoiseEffect(kind: .duo, density: 0.5)
        let (doc, id) = single(ellipse(noise))
        let svg = SVGExporter.svg(ids: [id], document: doc)
        #expect(svg.contains("feTurbulence") && svg.contains("feColorMatrix") && svg.contains("operator=\"in\""))
        #expect(svg.contains("feFuncG"), "Duo picks between two colours")

        var n = tallRect(TextureEffect(size: 4, radius: 5, clipToShape: true))
        n.surfaceEffects?.noise = NoiseEffect(kind: .mono)
        let (d2, id2) = single(n)
        let svg2 = SVGExporter.svg(ids: [id2], document: d2)
        #expect(svg2.contains("feDisplacementMap") && svg2.contains("feTurbulence"))
        #expect(svg2.contains("clip-path"), "A clipped texture is clipped to the shape")
        let (d3, id3) = single(ellipse(nil))
        #expect(!SVGExporter.svg(ids: [id3], document: d3).contains("feTurbulence"))
    }

    @Test func svgEmbedsAProgressiveBlurAsABitmap() {
        var n = Node(kind: .rectangle, name: "R", rect: CGRect(x: 0, y: 0, width: 60, height: 60))
        n.fills = [Paint(.black)]
        n.layerBlur = Blur(radius: 0, ramp: BlurRamp(endRadius: 12))
        let (doc, id) = single(n)
        let svg = SVGExporter.svg(ids: [id], document: doc)
        #expect(svg.contains("<image") && svg.contains("data:image/png;base64,"))
        var uniform = n
        uniform.layerBlur = Blur(radius: 6)
        let (d2, id2) = single(uniform)
        #expect(SVGExporter.svg(ids: [id2], document: d2).contains("feGaussianBlur"))
    }

    @Test func metalLeavesTheNewEffectsToQuartz() {
        var n = Node(kind: .rectangle, name: "R", rect: CGRect(x: 0, y: 0, width: 5, height: 5))
        #expect(!n.hasSurfaceEffects)
        n.surfaceEffects = SurfaceEffects(noise: NoiseEffect())
        #expect(n.hasSurfaceEffects)
        n.surfaceEffects = SurfaceEffects(texture: TextureEffect())
        #expect(n.hasSurfaceEffects)
        n.layerBlur = Blur(radius: 0, ramp: BlurRamp())
        #expect(n.hasBlur, "A progressive blur is a blur")
    }

    @Test func pdfExportRenders() throws {
        _ = NSApplication.shared
        var n = sample()
        n.fills = [Paint(.white)]
        let (doc, id) = single(n)
        let data = try #require(Exporter.pdf(ids: [id], document: doc))
        #expect(data.count > 200 && data.prefix(4) == Data("%PDF".utf8))
    }
}
