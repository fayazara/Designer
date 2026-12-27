import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Imported artwork ready to land on the canvas: nodes in page coordinates with their pictures.
nonisolated struct ImportedContent {
    var nodes: [Node]
    var roots: [UUID]
    var assets: [UUID: Data] = [:]
    var name: String
    /// Where the artwork sat in the file's own coordinates (an SVG `viewBox` origin); zero when unknown.
    var origin: CGPoint = .zero
    /// What didn't come through ("3 elements not imported"), for the notice.
    var summary: String?

    /// The artwork's bounds.
    var bounds: CGRect {
        let ids = Set(roots)
        return CGRect.union(nodes.filter { ids.contains($0.id) }.map(\.aabb)) ?? .zero
    }

    var payload: ClipboardPayload { ClipboardPayload(nodes: nodes, roots: roots, assets: Dictionary(uniqueKeysWithValues: assets.map { ($0.key.uuidString, $0.value) }), styles: nil) }

    mutating func translate(dx: CGFloat, dy: CGFloat) {
        guard dx != 0 || dy != 0 else { return }
        for i in nodes.indices { nodes[i].x += dx; nodes[i].y += dy }
    }

    /// An SVG import as artwork: text sized, several top-level layers gathered into one group.
    @MainActor
    init(svg result: SVGImporter.Result, name: String?) {
        var r = result
        SVGImporter.finalizeText(&r)
        var nodes = r.nodes
        var roots = r.roots
        let title = name ?? r.name?.replacingOccurrences(of: "_", with: " ") ?? "SVG"
        if roots.count > 1 {
            var group = Node(kind: .group, name: title, rect: .zero)
            group.childIDs = roots
            for i in nodes.indices where nodes[i].parentID == nil { nodes[i].parentID = group.id }
            nodes.insert(group, at: 0)
            roots = [group.id]
            SVGBuilder.fitGroups(&nodes)
        } else if let name, let i = nodes.firstIndex(where: { $0.id == roots[0] }),
                  ["Vector", "Group", "Rectangle", "Ellipse", "Line", "Polygon"].contains(nodes[i].name) {
            nodes[i].name = name
        }
        self.nodes = nodes
        self.roots = roots
        self.assets = r.assets
        self.name = title
        self.origin = r.origin
        self.summary = r.summary
    }

    init(nodes: [Node], roots: [UUID], assets: [UUID: Data] = [:], name: String) {
        self.nodes = nodes; self.roots = roots; self.assets = assets; self.name = name
    }
}

/// Reads dropped, picked and pasted files into artwork. Everything here is safe off the main
/// thread; text layout waits for the main actor (`ImportedContent(svg:)`).
nonisolated enum ImportKit {
    enum Loaded {
        case svg(SVGImporter.Result, name: String?)
        case content(ImportedContent)
        case failed(String)
    }

    /// The largest side, in points, a placed picture starts at.
    static let maxPictureSide: CGFloat = 1200

    /// File types File ▸ Import and drops accept.
    static var contentTypes: [UTType] {
        [.svg, .png, .jpeg, .gif, .tiff, .bmp, .heic, .webP, .pdf, .image] + [UTType(filenameExtension: "fig")].compactMap { $0 }
    }

    /// True for files Designer can import.
    static func isSupported(_ url: URL) -> Bool {
        if FigmaImporter.isFigmaFile(url) { return true }
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return false }
        return type.conforms(to: .image) || type.conforms(to: .pdf) || type.conforms(to: .svg)
    }

    static func readFile(_ url: URL) -> Data? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try? Data(contentsOf: url)
    }

    /// Loads a file or pasted bytes. `url` (when there is one) names the layer and lets an SVG
    /// find the pictures it links to. `svgWidth` and `svgHeight` size an SVG in place of its own.
    static func load(_ data: Data, url: URL?, fallbackName: String = "Image", svgWidth: CGFloat? = nil, svgHeight: CGFloat? = nil) -> Loaded {
        let name = url?.deletingPathExtension().lastPathComponent ?? fallbackName
        if isPDF(data) {
            return pdfContent(data, name: name).map { .content($0) } ?? .failed("This PDF could not be read.")
        }
        if let head = String(data: data.prefix(8192), encoding: .utf8), SVGImporter.looksLikeSVG(head) || head.contains("<!DOCTYPE svg") {
            if let result = SVGImporter.parse(data, options: .init(baseURL: url, width: svgWidth, height: svgHeight)) { return .svg(result, name: url == nil ? nil : name) }
            return .failed("This SVG has nothing Designer can import.")
        }
        if let content = imageContent(data, name: name) { return .content(content) }
        return .failed("This file isn't a picture Designer can read.")
    }

    static func isPDF(_ data: Data) -> Bool { data.prefix(1024).range(of: Data("%PDF-".utf8)) != nil }

    // MARK: Pictures

    /// The pixel size of a picture (EXIF turns applied) and the size it covers in points.
    static func pictureSize(_ data: Data) -> (pixels: CGSize, points: CGSize)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              var w = (props[kCGImagePropertyPixelWidth] as? Double), var h = (props[kCGImagePropertyPixelHeight] as? Double),
              w > 0, h > 0 else { return nil }
        if let o = props[kCGImagePropertyOrientation] as? Int, (5...8).contains(o) { swap(&w, &h) }
        let pixels = CGSize(width: w, height: h)
        // Retina screenshots say 144 dpi: they cover half as many points as pixels.
        var points = pixels
        if let dpi = props[kCGImagePropertyDPIWidth] as? Double, dpi > 1, abs(dpi - 72) > 0.5 {
            points = CGSize(width: w * 72 / dpi, height: h * 72 / dpi)
        }
        return (pixels, points)
    }

    /// A picture layer for PNG, JPEG, GIF, TIFF, HEIC, WebP… (TIFF becomes PNG: smaller and universal).
    static func imageContent(_ data: Data, name: String) -> ImportedContent? {
        guard let size = pictureSize(data) else { return nil }
        var bytes = data
        if data.starts(with: [0x49, 0x49, 0x2A, 0x00]) || data.starts(with: [0x4D, 0x4D, 0x00, 0x2A]), let png = pngData(data) { bytes = png }
        var s = size.points
        if max(s.width, s.height) > maxPictureSide {
            let k = maxPictureSide / max(s.width, s.height)
            s = CGSize(width: s.width * k, height: s.height * k)
        }
        s = CGSize(width: max(1, s.width.rounded()), height: max(1, s.height.rounded()))
        let asset = UUID()
        var n = Node(kind: .image, name: name, rect: CGRect(origin: .zero, size: s))
        n.imageRef = asset
        n.lockAspect = true
        return ImportedContent(nodes: [n], roots: [n.id], assets: [asset: bytes], name: name)
    }

    static func pngData(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    // MARK: PDF

    /// The first page of a PDF as a picture layer. Vector PDF import is not implemented: the page is
    /// rasterised at 2× (4096 px at most on the long side), with a transparent background.
    static func pdfContent(_ data: Data, name: String) -> ImportedContent? {
        guard let provider = CGDataProvider(data: data as CFData), let doc = CGPDFDocument(provider), doc.numberOfPages >= 1,
              let page = doc.page(at: 1) else { return nil }
        let crop = page.getBoxRect(.cropBox)
        let turned = page.rotationAngle % 180 != 0
        let pageSize = turned ? CGSize(width: crop.height, height: crop.width) : crop.size
        guard pageSize.width > 0, pageSize.height > 0 else { return nil }
        let scale = min(2, 4096 / max(pageSize.width, pageSize.height))
        let px = CGSize(width: max(1, (pageSize.width * scale).rounded()), height: max(1, (pageSize.height * scale).rounded()))
        guard let ctx = CGContext(data: nil, width: Int(px.width), height: Int(px.height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: px), rotate: 0, preserveAspectRatio: true))
        ctx.drawPDFPage(page)
        guard let image = ctx.makeImage() else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        var s = pageSize
        if max(s.width, s.height) > maxPictureSide * 2 {
            let k = maxPictureSide * 2 / max(s.width, s.height)
            s = CGSize(width: s.width * k, height: s.height * k)
        }
        let asset = UUID()
        var n = Node(kind: .image, name: name, rect: CGRect(origin: .zero, size: CGSize(width: s.width.rounded(), height: s.height.rounded())))
        n.imageRef = asset
        n.lockAspect = true
        var content = ImportedContent(nodes: [n], roots: [n.id], assets: [asset: out as Data], name: name)
        if doc.numberOfPages > 1 { content.summary = "Only the first page of the PDF was imported" }
        return content
    }
}
