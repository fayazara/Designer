import AppKit
import Testing
@testable import DesignerRendering

/// Masks and image fills: pixels in every export format, placement maths, hit-testing,
/// editing and old documents.
@Suite(.serialized)
struct MaskAndImageFillTests {
    let red = RGBA(1, 0, 0, 1), blue = RGBA(0, 0, 1, 1), green = RGBA(0, 1, 0, 1)

    struct Shot {
        let pixels: [UInt8]
        let side: Int
        func rgb(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
            let i = (y * side + x) * 4
            return (Int(pixels[i]), Int(pixels[i + 1]), Int(pixels[i + 2]))
        }
        func isWhite(_ x: Int, _ y: Int) -> Bool { let c = rgb(x, y); return c.r > 235 && c.g > 235 && c.b > 235 }
        func isBlue(_ x: Int, _ y: Int) -> Bool { let c = rgb(x, y); return c.b > 200 && c.r < 60 && c.g < 60 }
        func isRed(_ x: Int, _ y: Int) -> Bool { let c = rgb(x, y); return c.r > 200 && c.g < 60 && c.b < 60 }
        func isGreen(_ x: Int, _ y: Int) -> Bool { let c = rgb(x, y); return c.g > 200 && c.r < 60 && c.b < 60 }
    }

    /// Renders the 100 × 100 artboard in a format over white.
    func shoot(_ doc: DesignDocument, _ format: ExportFormat) async throws -> Shot {
        _ = NSApplication.shared
        let side = 100
        let rect = CGRect(x: 0, y: 0, width: side, height: side)
        let bytes = try #require(Exporter.data(ids: doc.pages[0].rootIDs, document: doc, format: format, scale: 1))
        let ctx = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(RGBA.white.cgColor)
        ctx.fill(rect)
        switch format {
        case .pdf:
            ctx.drawPDFPage(try #require(CGPDFDocument(CGDataProvider(data: bytes as CFData)!)?.page(at: 1)))
        case .svg:
            ctx.draw(try await SVGReader().render(bytes, size: rect.size), in: rect)
        default:
            let source = try #require(CGImageSourceCreateWithData(bytes as CFData, nil))
            ctx.draw(try #require(CGImageSourceCreateImageAtIndex(source, 0, nil)), in: rect)
        }
        return Shot(pixels: Array(UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: UInt8.self), count: side * side * 4)), side: side)
    }

    static let formats: [ExportFormat] = [.png, .pdf, .svg]

    func node(_ kind: NodeKind, _ x: Double, _ y: Double, _ w: Double, _ h: Double, _ color: RGBA?) -> Node {
        var n = Node(kind: kind, name: kind.displayName, rect: CGRect(x: x, y: y, width: w, height: h))
        if let color { n.fills = [Paint(color)] }
        return n
    }

    /// A transparent 100 × 100 frame holding `children` bottom → top.
    func artboard(_ children: [Node]) -> (DesignDocument, Node) {
        var doc = DesignDocument()
        var frame = node(.frame, 0, 0, 100, 100, nil)
        frame.fills = []
        doc.insert(frame, parent: nil, pageIndex: 0)
        for c in children { doc.insert(c, parent: frame.id, pageIndex: 0) }
        return (doc, frame)
    }

    // MARK: Masks

    @Test(arguments: formats)
    func maskClipsSiblingsAbove(_ format: ExportFormat) async throws {
        var mask = node(.ellipse, 20, 20, 60, 60, green)
        mask.isMask = true
        let below = node(.rectangle, 0, 0, 100, 10, red)
        let content = node(.rectangle, 0, 0, 100, 100, blue)
        let (doc, _) = artboard([below, mask, content])
        let shot = try await shoot(doc, format)
        #expect(shot.isBlue(50, 50), "\(format): inside the mask")
        #expect(shot.isWhite(5, 50), "\(format): outside the mask")
        #expect(shot.isWhite(90, 90), "\(format): outside the mask, corner")
        #expect(shot.isRed(50, 4), "\(format): layers below the mask are not clipped")
    }

    @Test(arguments: formats)
    func maskItselfIsNotPainted(_ format: ExportFormat) async throws {
        var mask = node(.ellipse, 20, 20, 60, 60, green)
        mask.strokes = [Stroke(color: red, width: 8, align: .center)]
        mask.shadows = [Shadow(color: .black, x: 0, y: 4, blur: 4)]
        mask.isMask = true
        let (doc, _) = artboard([mask])
        let shot = try await shoot(doc, format)
        #expect(shot.isWhite(50, 50) && shot.isWhite(21, 50) && shot.isWhite(50, 85), "\(format): mask fill, stroke and shadow stay hidden")
    }

    /// A Subtract used as a mask leaves its hole open, on its own or inside a mask group.
    @Test(arguments: formats, [false, true])
    func booleanMasksKeepTheirHoles(_ format: ExportFormat, grouped: Bool) async throws {
        var (doc, frame) = artboard([node(.rectangle, 0, 0, 100, 100, red)])
        var parent = frame.id
        if grouped {
            var group = node(.group, 10, 10, 80, 80, nil)
            group.isMask = true
            doc.insert(group, parent: parent, pageIndex: 0)
            parent = group.id
        }
        var hole = node(.group, 10, 10, 80, 80, nil)
        hole.booleanOp = .subtract
        hole.isMask = true
        doc.insert(hole, parent: parent, pageIndex: 0)
        doc.insert(node(.rectangle, 10, 10, 80, 80, green), parent: hole.id, pageIndex: 0)
        doc.insert(node(.ellipse, 35, 35, 30, 30, green), parent: hole.id, pageIndex: 0)
        if grouped { doc.insert(node(.rectangle, 0, 0, 100, 100, green), parent: parent, pageIndex: 0) }
        doc.insert(node(.rectangle, 0, 0, 100, 100, blue), parent: frame.id, pageIndex: 0)
        if grouped { doc.nodes[parent]?.maskType = .alpha }
        let shot = try await shoot(doc, format)
        #expect(shot.isBlue(20, 50), "\(format): the solid part shows the content")
        #expect(shot.isRed(50, 50), "\(format): the hole shows what is behind")
    }

    @Test(arguments: formats)
    func hiddenMaskClipsNothing(_ format: ExportFormat) async throws {
        var mask = node(.ellipse, 20, 20, 60, 60, green)
        mask.isMask = true
        mask.isVisible = false
        let (doc, _) = artboard([mask, node(.rectangle, 0, 0, 100, 100, blue)])
        let shot = try await shoot(doc, format)
        #expect(shot.isBlue(5, 5) && shot.isBlue(50, 50), "\(format)")
    }

    @Test(arguments: formats)
    func masksNestInGroupsAndNarrow(_ format: ExportFormat) async throws {
        // An outer mask keeps the left 60 points; inside a group an ellipse mask clips its content.
        var outer = node(.rectangle, 0, 0, 60, 100, green)
        outer.isMask = true
        var inner = node(.ellipse, 10, 10, 80, 80, green)
        inner.isMask = true
        var group = node(.group, 0, 0, 100, 100, nil)
        let content = node(.rectangle, 0, 0, 100, 100, blue)
        var (doc, frame) = artboard([outer])
        group.parentID = frame.id
        doc.insert(group, parent: frame.id, pageIndex: 0)
        doc.insert(inner, parent: group.id, pageIndex: 0)
        doc.insert(content, parent: group.id, pageIndex: 0)
        doc.fitGroup(group.id)
        frame = try #require(doc.nodes[frame.id])
        let shot = try await shoot(doc, format)
        #expect(shot.isBlue(40, 50), "\(format): inside both")
        #expect(shot.isWhite(80, 50), "\(format): ellipse covers it but the outer mask does not")
        #expect(shot.isWhite(12, 12), "\(format): inside the outer mask, outside the ellipse")
    }

    @Test(arguments: formats)
    func groupMaskIsTheUnionOfItsChildren(_ format: ExportFormat) async throws {
        var group = node(.group, 0, 0, 100, 100, nil)
        group.isMask = true
        let (base, frame) = artboard([])
        var doc = base
        doc.insert(group, parent: frame.id, pageIndex: 0)
        doc.insert(node(.rectangle, 0, 0, 30, 30, green), parent: group.id, pageIndex: 0)
        doc.insert(node(.rectangle, 60, 60, 30, 30, green), parent: group.id, pageIndex: 0)
        doc.fitGroup(group.id)
        doc.insert(node(.rectangle, 0, 0, 100, 100, blue), parent: frame.id, pageIndex: 0)
        let shot = try await shoot(doc, format)
        #expect(shot.isBlue(10, 10) && shot.isBlue(70, 70), "\(format)")
        #expect(shot.isWhite(70, 10) && shot.isWhite(45, 45), "\(format)")
    }

    @Test(arguments: formats)
    func rotatedMaskFollowsItsTransform(_ format: ExportFormat) async throws {
        var mask = node(.rectangle, 35, 10, 30, 80, green)
        mask.rotation = 90   // now a wide, short bar across the middle
        mask.isMask = true
        let (doc, _) = artboard([mask, node(.rectangle, 0, 0, 100, 100, blue)])
        let shot = try await shoot(doc, format)
        #expect(shot.isBlue(15, 50) && shot.isBlue(85, 50), "\(format)")
        #expect(shot.isWhite(50, 15) && shot.isWhite(50, 85), "\(format)")
    }

    @Test func maskedExportBoundsAndGroupFit() throws {
        var mask = node(.rectangle, 10, 10, 40, 40, green)
        mask.isMask = true
        var (doc, frame) = artboard([])
        frame.clipsContent = false
        doc.nodes[frame.id] = frame
        let group = node(.group, 0, 0, 1, 1, nil)
        doc.insert(group, parent: frame.id, pageIndex: 0)
        doc.insert(mask, parent: group.id, pageIndex: 0)
        doc.insert(node(.rectangle, -100, -100, 400, 400, blue), parent: group.id, pageIndex: 0)
        doc.fitGroup(group.id)
        #expect(doc.nodes[group.id]?.rect == CGRect(x: 10, y: 10, width: 40, height: 40))
        #expect(doc.visualBounds(group.id) == CGRect(x: 10, y: 10, width: 40, height: 40))
    }

    @Test func textMaskUsesGlyphOutlines() {
        var text = node(.text, 0, 0, 100, 40, .black)
        text.text = "I"
        text.textStyle = TextStyle(fontSize: 32, weight: 700)
        TextLayout.fit(&text)
        let path = Masks.localPath(for: text)
        let box = path.boundingBoxOfPath
        #expect(!box.isNull && box.width < text.width, "Glyph outline, not the layer rectangle")
        #expect(path.contains(CGPoint(x: box.midX, y: box.midY)))
    }

    @Test func svgMasksBecomeClipPaths() throws {
        var mask = node(.ellipse, 20, 20, 60, 60, green)
        mask.isMask = true
        let (doc, _) = artboard([mask, node(.rectangle, 0, 0, 100, 100, blue)])
        let svg = SVGExporter.svg(ids: doc.pages[0].rootIDs, document: doc)
        let xml = try XMLDocument(xmlString: svg)
        #expect(try xml.nodes(forXPath: "//*[local-name()='clipPath']").count >= 2) // frame + mask
        #expect(svg.contains("clip-path=\"url(#mask"))
        #expect(!svg.contains("fill=\"#00FF00\"") && !svg.contains("fill=\"#0F0\""), "Mask fill must not be painted")
    }

    // MARK: Editing

    @Test func useAsMaskTogglesAndWraps() throws {
        let a = node(.rectangle, 0, 0, 40, 40, red), b = node(.ellipse, 10, 10, 40, 40, blue), c = node(.rectangle, 5, 5, 20, 20, green)
        let (doc, frame) = artboard([a, b, c])
        let editor = Editor(document: doc)
        // One layer: becomes a mask in place.
        editor.selection = [b.id]
        editor.toggleMask()
        #expect(editor.document.nodes[b.id]?.isMask == true)
        #expect(editor.document.nodes[frame.id]?.childIDs == [a.id, b.id, c.id])
        editor.toggleMask()
        #expect(editor.document.nodes[b.id]?.isMask == nil)
        // Several layers: grouped, bottom-most is the mask.
        editor.selection = [a.id, b.id]
        editor.toggleMask()
        let group = try #require(editor.document.nodes.values.first { $0.kind == .group })
        #expect(group.childIDs == [a.id, b.id])
        #expect(editor.document.nodes[a.id]?.isMask == true && editor.document.nodes[b.id]?.isMask != true)
        #expect(editor.selection == [group.id])
        #expect(editor.document.nodes[frame.id]?.childIDs.contains(group.id) == true)
    }

    @Test func clicksOutsideTheMaskPassThroughMaskedContent() throws {
        var mask = node(.ellipse, 20, 20, 40, 40, green)
        mask.isMask = true
        let behind = node(.rectangle, 70, 70, 20, 20, red)
        let content = node(.rectangle, 0, 0, 100, 100, blue)
        let (doc, frame) = artboard([behind, mask, content])
        let editor = Editor(document: doc)
        editor.currentPageID = doc.pages[0].id
        #expect(editor.hitChain(at: CGPoint(x: 40, y: 40), tolerance: 1) == [frame.id, content.id])
        // Outside the ellipse the big masked rectangle must not catch the click.
        #expect(editor.hitChain(at: CGPoint(x: 80, y: 80), tolerance: 1) == [frame.id, behind.id])
        #expect(editor.hitChain(at: CGPoint(x: 5, y: 5), tolerance: 1) == nil || editor.hitChain(at: CGPoint(x: 5, y: 5), tolerance: 1) == [frame.id])
    }

    @Test func sceneIndexFlagsMasks() throws {
        var mask = node(.ellipse, 20, 20, 40, 40, green)
        mask.isMask = true
        var (doc, _) = artboard([mask])
        #expect(SceneIndex(doc, page: 0).hasMasks)
        doc.nodes[mask.id]?.isVisible = false
        #expect(!SceneIndex(doc, page: 0).hasMasks)
    }

    // MARK: Image fills

    @Test func layoutFillFitCropTile() {
        let box = CGRect(x: 0, y: 0, width: 200, height: 100)
        let wide = CGSize(width: 400, height: 100), tall = CGSize(width: 50, height: 100)
        // Fill covers: the wide image is scaled by the height ratio... 200/400 vs 100/100 -> 1.
        #expect(ImageFillLayout.layout(mode: .fill, imageSize: wide, in: box) == .single(CGRect(x: -100, y: 0, width: 400, height: 100)))
        #expect(ImageFillLayout.layout(mode: .fill, imageSize: tall, in: box) == .single(CGRect(x: 0, y: -150, width: 200, height: 400)))
        // Fit contains.
        #expect(ImageFillLayout.layout(mode: .fit, imageSize: wide, in: box) == .single(CGRect(x: 0, y: 25, width: 200, height: 50)))
        #expect(ImageFillLayout.layout(mode: .fit, imageSize: tall, in: box) == .single(CGRect(x: 75, y: 0, width: 50, height: 100)))
        // Crop keeps natural size (times scale), centred.
        #expect(ImageFillLayout.layout(mode: .crop, imageSize: tall, in: box) == .single(CGRect(x: 75, y: 0, width: 50, height: 100)))
        #expect(ImageFillLayout.layout(mode: .crop, imageSize: tall, in: box, scale: 2) == .single(CGRect(x: 50, y: -50, width: 100, height: 200)))
        // Tile starts at the top left with cells of natural size times scale.
        let offset = CGRect(x: 10, y: 20, width: 200, height: 100)
        #expect(ImageFillLayout.layout(mode: .tile, imageSize: tall, in: offset, scale: 0.5) == .tiled(size: CGSize(width: 25, height: 50), origin: CGPoint(x: 10, y: 20)))
        // Degenerate input falls back to the bounds.
        #expect(ImageFillLayout.layout(mode: .fit, imageSize: .zero, in: box) == .single(box))
    }

    @Test func tileOriginsCoverTheArea() {
        let origins = ImageFillLayout.tileOrigins(size: CGSize(width: 25, height: 50), origin: .zero, covering: CGRect(x: 0, y: 0, width: 100, height: 100))
        #expect(origins.count == 8)
        #expect(ImageFillLayout.tileOrigins(size: CGSize(width: 0.001, height: 0.001), origin: .zero, covering: CGRect(x: 0, y: 0, width: 100, height: 100)).isEmpty)
    }

    /// A 20 × 10 picture: left half red, right half blue.
    func picture() throws -> Data {
        let ctx = try #require(CGContext(data: nil, width: 20, height: 10, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(red.cgColor); ctx.fill(CGRect(x: 0, y: 0, width: 10, height: 10))
        ctx.setFillColor(blue.cgColor); ctx.fill(CGRect(x: 10, y: 0, width: 10, height: 10))
        let image = try #require(ctx.makeImage())
        return try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }

    func imageDocument(mode: ImageFillMode, scale: Double? = nil, rotation: Double = 0) throws -> DesignDocument {
        var n = node(.rectangle, 0, 0, 100, 100, nil)
        var (doc, frame) = artboard([])
        let ref = doc.addAsset(try picture())
        var paint = Paint.image(ref, mode: mode)
        paint.imageScale = scale
        n.fills = [paint]
        n.rotation = rotation
        doc.insert(n, parent: frame.id, pageIndex: 0)
        frame.clipsContent = true
        return doc
    }

    @Test(arguments: formats)
    func imageFillModesRender(_ format: ExportFormat) async throws {
        // Fill: 20 × 10 covers 100 × 100 at 10×: red left half, blue right half.
        var shot = try await shoot(try imageDocument(mode: .fill), format)
        #expect(shot.isRed(10, 50) && shot.isBlue(90, 50), "\(format) fill")
        // Fit: the picture shrinks to 100 × 50 in the middle; above and below stay empty.
        shot = try await shoot(try imageDocument(mode: .fit), format)
        #expect(shot.isRed(20, 50) && shot.isBlue(80, 50) && shot.isWhite(50, 10) && shot.isWhite(50, 90), "\(format) fit")
        // Crop: natural 20 × 10 in the centre.
        shot = try await shoot(try imageDocument(mode: .crop), format)
        #expect(shot.isRed(45, 50) && shot.isBlue(55, 50) && shot.isWhite(20, 50) && shot.isWhite(50, 20), "\(format) crop")
        // Tile at 2×: cells of 40 × 20, so x = 5 is red, x = 25 blue, x = 45 red again.
        shot = try await shoot(try imageDocument(mode: .tile, scale: 2), format)
        #expect(shot.isRed(5, 5) && shot.isBlue(25, 5) && shot.isRed(45, 5) && shot.isRed(5, 25), "\(format) tile")
    }

    @Test(arguments: formats)
    func imageFillRotatesWithTheLayer(_ format: ExportFormat) async throws {
        // Rotating the filled layer 90° turns left/right into top/bottom.
        let shot = try await shoot(try imageDocument(mode: .fill, rotation: 90), format)
        #expect(shot.isRed(50, 10) && shot.isBlue(50, 90), "\(format)")
    }

    @Test func svgImageFillUsesPatternAndSharesPicture() throws {
        var doc = try imageDocument(mode: .tile, scale: 2)
        let frame = doc.pages[0].rootIDs[0]
        var second = node(.ellipse, 0, 0, 30, 30, nil)
        second.fills = doc.nodes[doc.nodes[frame]!.childIDs[0]]!.fills
        doc.insert(second, parent: frame, pageIndex: 0)
        let svg = SVGExporter.svg(ids: [frame], document: doc)
        #expect(svg.contains("<pattern"))
        #expect(svg.contains("fill=\"url(#fillimg"))
        #expect(svg.components(separatedBy: "data:image/png;base64").count == 2, "The picture is embedded once")
        _ = try XMLDocument(xmlString: svg)
    }

    @Test func imageFillEditingIsOneUndoStepAndDeduplicates() throws {
        var (doc, _) = artboard([])
        let target = node(.rectangle, 0, 0, 50, 50, red)
        doc.insert(target, parent: doc.pages[0].rootIDs[0], pageIndex: 0)
        let editor = Editor(document: doc)
        let data = try picture()
        editor.setImageFill(data, fillIndex: 0, for: [target.id])
        editor.setImageFill(data, fillIndex: nil, for: [target.id])
        let n = try #require(editor.document.nodes[target.id])
        #expect(n.fills.count == 2 && n.fills.allSatisfy { $0.kind == .image })
        #expect(n.fills[0].imageRef == n.fills[1].imageRef)
        #expect(editor.document.assets.count == 1)
        // Text keeps its colour fill.
        var text = node(.text, 0, 0, 10, 10, .black)
        text.text = "x"
        editor.perform("Add") { $0.insert(text, parent: nil, pageIndex: 0) }
        editor.setImageFill(data, fillIndex: 0, for: [text.id])
        #expect(editor.document.nodes[text.id]?.fills.first?.kind == .solid)
    }

    @Test func imageFillAssetsSurviveSavingAndPasting() throws {
        var (doc, frame) = artboard([])
        let ref = doc.addAsset(try picture())
        var n = node(.rectangle, 0, 0, 50, 50, nil)
        n.fills = [.image(ref)]
        doc.insert(n, parent: frame.id, pageIndex: 0)
        #expect(n.assetRefs == [ref])
        // A picture referenced only by a fill must still be written to the file.
        let reopened = try JSONDecoder().decode(DesignDocument.self, from: JSONEncoder().encode(doc))
        #expect(reopened.assets[ref] != nil)
        #expect(reopened.nodes[n.id]?.fills == n.fills)
        // Unreferenced assets are dropped.
        var stray = doc
        stray.assets[UUID()] = Data([1, 2, 3])
        #expect(try JSONDecoder().decode(DesignDocument.self, from: JSONEncoder().encode(stray)).assets.count == 1)
        // Pasting remaps fill references.
        var copy = n
        let other = UUID()
        copy.remapAssets([ref: other])
        #expect(copy.fills[0].imageRef == other)
    }

    @Test func olderDocumentsStillOpen() throws {
        var doc = DesignDocument()
        var n = node(.rectangle, 0, 0, 10, 10, red)
        n.fills.append({ var p = Paint(.white); p.kind = .linear; return p }())
        doc.insert(n, parent: nil, pageIndex: 0)
        let json = try JSONEncoder().encode(doc)
        let text = try #require(String(data: json, encoding: .utf8))
        // Nothing new is written unless it is used, so files from before still match.
        #expect(!text.contains("isMask") && !text.contains("imageRef") && !text.contains("imageMode") && !text.contains("imageScale"))
        let reopened = try JSONDecoder().decode(DesignDocument.self, from: json)
        let m = try #require(reopened.nodes[n.id])
        #expect(m.isMask == nil && !m.isActiveMask)
        #expect(m.fills[0].imageRef == nil && m.fills[0].fillMode == .fill && m.fills[0].tileScale == 1)
        // And a new document round-trips its masks.
        var masked = n
        masked.isMask = true
        doc.nodes[n.id] = masked
        let again = try JSONDecoder().decode(DesignDocument.self, from: JSONEncoder().encode(doc))
        #expect(again.nodes[n.id]?.isMask == true)
    }
}


extension MaskAndImageFillTests {
    @Test func deletedPhotosKeepUndoButReleaseDecodedImages() throws {
        let data = try picture()
        var doc = DesignDocument()
        let ref = doc.addAsset(data)
        var photo = node(.image, 0, 0, 20, 10, nil)
        photo.imageRef = ref
        doc.insert(photo, parent: nil, pageIndex: 0)
        var shape = node(.rectangle, 0, 0, 20, 10, nil)
        shape.fills = [.image(ref)]
        doc.pages.append(Page(name: "Other"))
        doc.insert(shape, parent: nil, pageIndex: 1)
        let editor = Editor(document: doc)
        let undo = UndoManager()
        undo.groupsByEvent = false
        editor.undoManager = undo
        weak var source: NSImage?
        try autoreleasepool {
            source = try #require(ImageCache.image(ref, in: editor.document))
            _ = try #require(ImageCache.picture(ref, in: editor.document))
        }
        editor.selection = [photo.id]
        undo.beginUndoGrouping()
        editor.deleteSelection()
        undo.endUndoGrouping()
        #expect(editor.document.assets[ref] == data)
        #expect(source != nil)
        undo.beginUndoGrouping()
        editor.deletePage(doc.pages[1].id)
        undo.endUndoGrouping()
        #expect(editor.document.assets.isEmpty)
        #expect(source == nil)
        undo.undo()
        #expect(editor.document.assets[ref] == data)
        #expect(ImageCache.picture(ref, in: editor.document) != nil)
        undo.redo()
        #expect(editor.document.assets.isEmpty)
    }
}
