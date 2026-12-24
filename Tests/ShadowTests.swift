import AppKit
import Testing
@testable import DesignerRendering

struct ShadowTests {
    static func checkVectors(_ doc: DesignDocument, id: UUID, dark: CGPoint, light: CGPoint) async throws {
        let bounds = Exporter.bounds([id], in: doc)!
        let rect = CGRect(origin: .zero, size: bounds.size)
        for format in [ExportFormat.pdf, .svg] {
            let bytes = Exporter.data(ids: [id], document: doc, format: format, scale: 1)!
            let ctx = CGContext(data: nil, width: Int(rect.width), height: Int(rect.height),
                                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(RGBA.white.cgColor)
            ctx.fill(rect)
            if format == .pdf {
                let pdf = CGPDFDocument(CGDataProvider(data: bytes as CFData)!)!
                ctx.drawPDFPage(pdf.page(at: 1)!)
            } else {
                let reader = SVGReader()
                ctx.draw(try await reader.render(bytes, size: rect.size), in: rect)
            }
            func red(_ point: CGPoint) -> UInt8 {
                ctx.data!.load(fromByteOffset: Int(point.y) * ctx.bytesPerRow + Int(point.x) * 4, as: UInt8.self)
            }
            #expect(red(dark) < 35 && red(light) > 220, "\(format) shadow mismatch at \(dark)")
        }
    }

    /// Two ellipses in a group on a white frame.
    static func grouped(_ shadow: Shadow) -> (doc: DesignDocument, frame: UUID, group: UUID, child: UUID) {
        let frame = Node(kind: .frame, name: "Frame", rect: CGRect(x: 0, y: 0, width: 128, height: 128))
        var group = Node(kind: .group, name: "Group", rect: CGRect(x: 24, y: 24, width: 48, height: 48))
        group.shadows = [shadow]
        var a = Node(kind: .ellipse, name: "A", rect: CGRect(x: 24, y: 24, width: 32, height: 32))
        a.fills = [Paint(.white)]
        var b = a
        b.id = UUID(); b.x = 40; b.y = 40
        var doc = DesignDocument()
        doc.insert(frame, parent: nil, pageIndex: 0)
        doc.insert(group, parent: frame.id, pageIndex: 0)
        doc.insert(a, parent: group.id, pageIndex: 0)
        doc.insert(b, parent: group.id, pageIndex: 0)
        return (doc, frame.id, group.id, b.id)
    }

    @Test func groupsCastTheirContentsShadow() async throws {
        _ = NSApplication.shared
        // The light spot is in the group's empty corner, moved: its box casts nothing.
        let drop = Self.grouped(Shadow(color: .black, x: 40, y: 40, blur: 0))
        try await Self.checkVectors(drop.doc, id: drop.frame, dark: CGPoint(x: 100, y: 100), light: CGPoint(x: 108, y: 68))
        let inner = Self.grouped(Shadow(color: .black, x: 16, y: 0, blur: 0, isInner: true))
        try await Self.checkVectors(inner.doc, id: inner.frame, dark: CGPoint(x: 28, y: 40), light: CGPoint(x: 50, y: 50))
    }

    /// A tile that holds only the shadow must still draw it, exactly as the whole picture has it.
    @Test func groupShadowsMatchAcrossTiles() throws {
        let scene = Self.grouped(Shadow(color: .black, x: 40, y: 40, blur: 12))
        func render(_ area: CGRect) -> [UInt8] {
            let w = Int(area.width), h = Int(area.height)
            let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.translateBy(x: 0, y: area.height)
            ctx.scaleBy(x: 1, y: -1)
            ctx.translateBy(x: -area.minX, y: -area.minY)
            var r = Renderer(document: scene.doc, shadowScale: 1)
            r.cull = area
            r.draw(scene.frame, in: ctx)
            return Array(UnsafeRawBufferPointer(start: ctx.data!, count: w * h * 4))
        }
        let whole = render(CGRect(x: 0, y: 0, width: 128, height: 128))
        let tile = render(CGRect(x: 80, y: 80, width: 48, height: 48))
        var worst = 0, darkest = 255
        for y in 0..<48 { for x in 0..<48 {
            let a = Int(tile[(y * 48 + x) * 4]), b = Int(whole[((y + 80) * 128 + x + 80) * 4])
            worst = max(worst, abs(a - b)); darkest = min(darkest, a)
        } }
        #expect(worst <= 1, "tile differs by \(worst)")
        #expect(darkest < 60)
        // Moving a child redraws where its shadow lands.
        let group = scene.doc.nodes[scene.group]!
        #expect(group.blurReach >= 40 + 12)
    }

    @Test func shadowDirectionAndBounds() async throws {
        _ = NSApplication.shared
        let frame = Node(kind: .frame, name: "Frame", rect: CGRect(x: 0, y: 0, width: 128, height: 128))
        var card = Node(kind: .rectangle, name: "Card", rect: CGRect(x: 40, y: 40, width: 48, height: 48))
        card.fills = [Paint(.white)]
        func check(_ dx: Double, _ dy: Double, at x: CGFloat, _ y: CGFloat) async throws {
            card.shadows = [Shadow(color: .black, x: dx, y: dy, blur: 4)]
            var doc = DesignDocument()
            doc.insert(frame, parent: nil, pageIndex: 0)
            doc.insert(card, parent: frame.id, pageIndex: 0)
            try await Self.checkVectors(doc, id: frame.id, dark: CGPoint(x: x, y: y), light: CGPoint(x: 128 - x, y: 128 - y))
            for scale: CGFloat in [0.5, 1, 2, 4] {
                let image = Exporter.image(ids: [frame.id], document: doc, scale: scale)!
                let data = image.dataProvider!.data!
                func alpha(_ x: CGFloat, _ y: CGFloat) -> UInt8 {
                    CFDataGetBytePtr(data)[Int(y * scale) * image.bytesPerRow + Int(x * scale) * 4 + 3]
                }
                #expect(alpha(x, y) > 220 && alpha(128 - x, 128 - y) < 10,
                             "Wrong shadow at \(x), \(y) at \(scale)x")
            }
        }
        try await check(0, 16, at: 64, 96)
        try await check(0, -16, at: 64, 32)
        card.flipY = true
        try await check(0, 16, at: 64, 32)
        card.flipX = true
        try await check(16, 0, at: 32, 64)
        card.flipX = false
        card.flipY = false
        try await check(0, 32, at: 64, 116)
        card.rotation = 90
        try await check(0, 16, at: 32, 64)
        card.rotation = 0
        card.shadows = [Shadow(color: .black, y: 12, blur: 4, isInner: true)]
        var doc = DesignDocument()
        doc.insert(card, parent: nil, pageIndex: 0)
        let image = Exporter.image(ids: [card.id], document: doc, scale: 1)!
        let data = image.dataProvider!.data!
        let pixels = CFDataGetBytePtr(data)!
        #expect(pixels[6 * image.bytesPerRow + 24 * 4] < 20)
        #expect(pixels[42 * image.bytesPerRow + 24 * 4] > 235)

        try await Self.checkVectors(doc, id: card.id, dark: CGPoint(x: 24, y: 6), light: CGPoint(x: 24, y: 42))

        card.rotation = 45
        card.shadows = [Shadow(x: 16, y: 16, blur: 0)]
        #expect(card.visualOutset >= 22.62)
    }
}
