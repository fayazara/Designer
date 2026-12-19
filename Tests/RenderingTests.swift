import AppKit
import Testing
@testable import DesignerRendering

@Suite(.serialized)
struct RenderingTests {
    // Normalize readers to the same white backdrop and sRGB pixel layout.
    private func render(_ doc: DesignDocument, _ scene: Scene, _ format: ExportFormat, scale: Int) async throws -> [UInt8] {
        let side = 256 * scale
        let ids = doc.pages[0].rootIDs
        let bytes = try #require(Exporter.data(ids: ids, document: doc, format: format, scale: CGFloat(scale)))
        let rect = CGRect(x: 0, y: 0, width: 256, height: 256)
        let ctx = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
            bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        ctx.setFillColor(RGBA.white.cgColor)
        ctx.fill(rect)
        switch format {
        case .pdf:
            let pdf = try #require(CGPDFDocument(CGDataProvider(data: bytes as CFData)!))
            let page = try #require(pdf.page(at: 1))
            #expect(page.getBoxRect(.mediaBox) == rect)
            ctx.drawPDFPage(page)
        case .svg:
            let reader = SVGReader()
            ctx.draw(try await reader.render(bytes, size: rect.size), in: rect)
        default:
            let source = try #require(CGImageSourceCreateWithData(bytes as CFData, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(image.width == side && image.height == side)
            ctx.draw(image, in: rect)
        }
        if let path = ProcessInfo.processInfo.environment["DESIGNER_TEST_OUTPUT"] {
            let url = URL(fileURLWithPath: path).appendingPathComponent("\(scene.rawValue)-\(format.rawValue)@\(scale)x.png")
            try NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!.write(to: url)
        }
        return Array(UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: UInt8.self), count: side * side * 4))
    }

    @Test(arguments: Scene.allCases, [1, 2])
    func exportParity(_ scene: Scene, scale: Int) async throws {
        _ = NSApplication.shared
        let doc = scene.document()
        let reference = try await render(doc, scene, .png, scale: scale)
        #expect(reference.filter { $0 < 180 }.count > 2500, "Missing artwork")
        for format in [ExportFormat.pdf, .svg] {
            let actual = try await render(doc, scene, format, scale: scale)
            var error = 0, different = 0
            for i in stride(from: 0, to: actual.count, by: 4) {
                var peak = 0
                for c in 0..<3 {
                    let delta = abs(Int(reference[i+c]) - Int(actual[i+c]))
                    error += delta
                    peak = max(peak, delta)
                }
                if peak > 48 { different += 1 }
            }
            let count = actual.count / 4
            let mean = Double(error) / Double(count * 3)
            // Glyph antialiasing varies by reader. Check line placement separately.
            if scene == .typography {
                try compareLines(reference, actual, scale: scale)
            }
            #expect(mean < 3, "\(scene) \(format) mean channel difference")
            let limit = scene == .typography ? 0.03 : 0.02
            #expect(Double(different) / Double(count) < limit, "\(scene) \(format) pixels differing by more than 48")
        }
    }

    // Undo the fixture's rotation and compare the vertical ink centroid of each line.
    private func compareLines(_ reference: [UInt8], _ actual: [UInt8], scale: Int) throws {
        func centers(_ pixels: [UInt8]) throws -> [Double] {
            var sums = [Double](repeating: 0, count: 3)
            var counts = [Int](repeating: 0, count: 3)
            let undo = CGAffineTransform(rotationAngle: 9 * .pi / 180)
            for i in stride(from: 0, to: pixels.count, by: 4) where pixels[i] < 130 {
                let x = Double(i / 4 % (256 * scale)) / Double(scale)
                let y = Double(i / 4 / (256 * scale)) / Double(scale)
                let row = CGPoint(x: x - 128, y: y - 128).applying(undo).y + 128
                let line = Int((row - 68) / 29.7)
                guard counts.indices.contains(line) else { continue }
                sums[line] += row
                counts[line] += 1
            }
            try #require(counts.allSatisfy { $0 > 200 })
            return zip(sums, counts).map { $0 / Double($1) }
        }
        for (a, b) in zip(try centers(reference), try centers(actual)) {
            #expect(abs(a - b) < 1, "Line drifted by at least one point")
        }
    }

    @Test func repeatedLayerNames() throws {
        let doc = Scene.mosaic.document()
        let svg = SVGExporter.svg(ids: doc.pages[0].rootIDs, document: doc)
        let xml = try XMLDocument(xmlString: svg)
        let ids = try xml.nodes(forXPath: "//@id").compactMap(\.stringValue)
        #expect(ids.count == Set(ids).count)
        #expect(ids.count == doc.nodes.values.filter(\.isVisible).count + 1) // Frame clip
    }

    @Test(arguments: Scene.allCases)
    func saveAndReopen(_ scene: Scene) throws {
        _ = NSApplication.shared
        let doc = scene.document()
        let saved = try JSONEncoder().encode(doc)
        let reopened = try JSONDecoder().decode(DesignDocument.self, from: saved)
        #expect(reopened.nodes == doc.nodes)
        #expect(reopened.assets == doc.assets)
        #expect(reopened.pages == doc.pages)
    }

    @Test func customLineHeight() throws {
        let doc = Scene.typography.document()
        let node = try #require(doc.nodes.values.first { $0.kind == .text })
        let lines = TextLayout.lines(node)
        #expect(lines.map(\.text) == ["Design & type", "<Layers> 0123", "Café • Ångström"])
        for (a, b) in zip(lines, lines.dropFirst()) {
            #expect(abs(b.baseline - a.baseline - 29.7) < 0.01)
        }
        let size = TextLayout.measure(try #require(node.text), style: try #require(node.textStyle), width: node.width)
        #expect(size.height == 90)
    }
}

extension RenderingTests {
    @Test(arguments: [ExportFormat.png, .jpg, .heic, .tiff])
    func largeRasterDataSurvivesTemporaryFileRemoval(_ format: ExportFormat) throws {
        var doc = DesignDocument()
        var rect = Node(kind: .rectangle, name: "Large", rect: CGRect(x: 0, y: 0, width: 640, height: 512))
        rect.fills = [Paint(RGBA(1, 0, 0, 0.5))]
        doc.insert(rect, parent: nil, pageIndex: 0)
        let data = try #require(Exporter.data(ids: [rect.id], document: doc, format: format, scale: 2))
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 1280 && image.height == 1024)
        if format == .png {
            let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
            let dpi = try #require(props[kCGImagePropertyDPIWidth] as? Double)
            #expect(abs(dpi - 144) < 0.1)
            let bitmap = NSBitmapImageRep(cgImage: image)
            let pixel = try #require(bitmap.colorAt(x: 640, y: 512))
            #expect(abs(pixel.alphaComponent - 0.5) < 0.01)
        }
    }
}
