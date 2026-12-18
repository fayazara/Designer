import AppKit
import Testing
@testable import DesignerRendering

@Suite(.serialized)
struct BlurTests {
    /// RGBA pixels of a render on a transparent background.
    private struct Pixels {
        let data: [UInt8]
        let width: Int
        func alpha(_ x: Int, _ y: Int) -> Int { Int(data[(y * width + x) * 4 + 3]) }
        func red(_ x: Int, _ y: Int) -> Int { Int(data[(y * width + x) * 4]) }
        var coverage: Double { stride(from: 3, to: data.count, by: 4).reduce(0) { $0 + Double(data[$1]) } / 255 }
    }

    private func render(_ doc: DesignDocument, _ ids: [UUID], scale: CGFloat, background: RGBA? = nil) throws -> Pixels {
        _ = NSApplication.shared
        let image = try #require(Exporter.image(ids: ids, document: doc, scale: scale, background: background))
        let ctx = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                         bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let bytes = Array(UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: UInt8.self), count: image.width * image.height * 4))
        return Pixels(data: bytes, width: image.width)
    }

    private func square(blur: Blur? = nil) -> (DesignDocument, UUID) {
        var doc = DesignDocument()
        var n = Node(kind: .rectangle, name: "Square", rect: CGRect(x: 60, y: 60, width: 40, height: 40))
        n.fills = [Paint(.black)]
        n.layerBlur = blur
        doc.insert(n, parent: nil, pageIndex: 0)
        return (doc, n.id)
    }

    @Test func layerBlurSpreadsAlphaAndKeepsCoverage() throws {
        let (sharp, sharpID) = square()
        let (soft, softID) = square(blur: Blur(radius: 8))
        // Export bounds grow with the blur, so compare in a shared frame by padding both.
        func padded(_ doc: DesignDocument, _ id: UUID) throws -> Pixels {
            var d = doc
            var frame = Node(kind: .frame, name: "Frame", rect: CGRect(x: 0, y: 0, width: 160, height: 160))
            frame.fills = []
            d.insert(frame, parent: nil, pageIndex: 0)
            d.nodes[frame.id]?.childIDs = []
            var moved = try #require(d.nodes[id])
            d.nodes[id] = nil
            d.pages[0].rootIDs.removeAll { $0 == id }
            moved.parentID = nil
            d.insert(moved, parent: frame.id, pageIndex: 0)
            return try render(d, [frame.id], scale: 1)
        }
        let a = try padded(sharp, sharpID), b = try padded(soft, softID)
        #expect(a.alpha(55, 80) == 0)
        #expect(b.alpha(55, 80) > 30, "Blur reaches past the edge")
        #expect(b.alpha(80, 80) > 235 && b.alpha(80, 80) < 256)
        #expect(abs(b.alpha(60, 80) - 128) < 20, "Edge is half covered")
        #expect(b.alpha(40, 80) == 0, "Beyond the reach stays clear")
        #expect(abs(b.coverage / a.coverage - 1) < 0.03, "Total coverage is conserved")
    }

    @Test func blurRadiusScalesWithExportScale() throws {
        let (doc, id) = square(blur: Blur(radius: 12))
        let one = try render(doc, [id], scale: 1)
        let two = try render(doc, [id], scale: 2)
        #expect(two.width == one.width * 2)
        // Downsample the 2× render and compare along the middle row.
        var worst = 0
        let y1 = one.width / 2
        for x in 0..<one.width {
            let a = one.alpha(x, y1)
            let b = (two.alpha(2 * x, 2 * y1) + two.alpha(2 * x + 1, 2 * y1) + two.alpha(2 * x, 2 * y1 + 1) + two.alpha(2 * x + 1, 2 * y1 + 1)) / 4
            worst = max(worst, abs(a - b))
        }
        #expect(worst < 8, "1× and 2× blur differ by \(worst)")
    }

    @Test func visualOutsetAndBoundsIncludeBlur() {
        var n = Node(kind: .rectangle, name: "R", rect: CGRect(x: 0, y: 0, width: 10, height: 10))
        #expect(n.visualOutset == 0)
        n.layerBlur = Blur(radius: 10)
        #expect(n.visualOutset == 15)
        n.layerBlur?.isEnabled = false
        #expect(n.visualOutset == 0)
        n.layerBlur = nil
        n.backgroundBlur = Blur(radius: 10)
        #expect(n.visualOutset == 0, "A backdrop blur paints only inside the shape")

        var doc = DesignDocument()
        var group = Node(kind: .group, name: "G", rect: CGRect(x: 0, y: 0, width: 10, height: 10))
        group.layerBlur = Blur(radius: 10)
        let child = Node(kind: .rectangle, name: "C", rect: CGRect(x: 0, y: 0, width: 10, height: 10))
        doc.insert(group, parent: nil, pageIndex: 0)
        doc.insert(child, parent: group.id, pageIndex: 0)
        #expect(doc.visualBounds(group.id).insetBy(dx: 14, dy: 14).contains(child.rect))
        #expect(doc.blurReach == 15)
    }

    @Test func oldDocumentsDecode() throws {
        let plain = Node(kind: .rectangle, name: "Plain", rect: CGRect(x: 0, y: 0, width: 4, height: 4))
        let json = try JSONEncoder().encode(plain)
        #expect(!String(decoding: json, as: UTF8.self).contains("lur"))
        let decoded = try JSONDecoder().decode(Node.self, from: json)
        #expect(decoded.layerBlur == nil && decoded.backgroundBlur == nil)

        var blurred = plain
        blurred.layerBlur = Blur(radius: 9)
        blurred.backgroundBlur = Blur(radius: 3, isEnabled: false)
        let again = try JSONDecoder().decode(Node.self, from: try JSONEncoder().encode(blurred))
        #expect(again == blurred)
    }

    @Test func backgroundBlurSoftensStripesOnlyInsideTheShape() throws {
        var doc = DesignDocument()
        var frame = Node(kind: .frame, name: "Frame", rect: CGRect(x: 0, y: 0, width: 200, height: 100))
        frame.fills = [Paint(.white)]
        doc.insert(frame, parent: nil, pageIndex: 0)
        for i in 0..<25 {
            var stripe = Node(kind: .rectangle, name: "Stripe", rect: CGRect(x: i * 8, y: 0, width: 4, height: 100))
            stripe.fills = [Paint(.black)]
            doc.insert(stripe, parent: frame.id, pageIndex: 0)
        }
        var glass = Node(kind: .rectangle, name: "Glass", rect: CGRect(x: 60, y: 20, width: 80, height: 60))
        glass.backgroundBlur = Blur(radius: 16)
        doc.insert(glass, parent: frame.id, pageIndex: 0)
        for scale: CGFloat in [1, 2] {
            let p = try render(doc, [frame.id], scale: scale)
            func r(_ x: Int, _ y: Int) -> Int { p.red(Int(CGFloat(x) * scale), Int(CGFloat(y) * scale)) }
            // Outside: stripes stay crisp (x=2 black, x=6 white).
            #expect(r(18, 50) < 10 && r(22, 50) > 245, "Stripes outside are untouched at \(scale)x")
            #expect(r(162, 50) < 10 && r(166, 50) > 245)
            // Inside: every sample is the same mid grey.
            let samples = (80..<120).map { r($0, 50) }
            #expect(samples.min()! > 100 && samples.max()! < 156, "Stripes inside are flattened at \(scale)x: \(samples.min()!)…\(samples.max()!)")
            // The boundary is sharp: just inside is blurred, just outside is not.
            #expect(r(62, 50) > 60 && r(62, 50) < 200)
            #expect(r(58, 50) < 10 || r(58, 50) > 245)
            // Above and below the glass nothing changes.
            #expect(r(80, 10) < 10 || r(80, 10) > 245)
        }
    }

    @Test func backdropBlurErasesTransparentPNGCorrectly() throws {
        // Over empty space the blur has nothing to show, so nothing may be painted there.
        var doc = DesignDocument()
        var glass = Node(kind: .rectangle, name: "Glass", rect: CGRect(x: 0, y: 0, width: 40, height: 40))
        glass.backgroundBlur = Blur(radius: 10)
        doc.insert(glass, parent: nil, pageIndex: 0)
        let p = try render(doc, [glass.id], scale: 1)
        #expect(p.coverage == 0)
    }

    @Test func largeRadiusStillRenders() throws {
        let (doc, id) = square(blur: Blur(radius: 500))
        let p = try render(doc, [id], scale: 1)
        #expect(p.width > 1000)
        let c = p.width / 2
        #expect(p.alpha(c, c) > 0 && p.alpha(c, c) < 40)
        #expect(abs(p.coverage - 1600) < 1600 * 0.1)
    }

    @Test func exportsDescribeBlurs() throws {
        let doc = Scene.glass.document()
        let ids = doc.pages[0].rootIDs
        let svg = SVGExporter.svg(ids: ids, document: doc)
        #expect(svg.contains("<feGaussianBlur stdDeviation=\"5\"/>"))
        #expect(svg.contains("<feGaussianBlur stdDeviation=\"2.5\"/>"))
        #expect(svg.contains("data:image/png;base64"), "Background blur is rasterised in SVG")
        _ = try XMLDocument(xmlString: svg)
        #expect(Exporter.data(ids: ids, document: doc, format: .pdf, scale: 1)?.isEmpty == false)
    }
}
