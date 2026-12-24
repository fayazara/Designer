import CoreGraphics
import Foundation
import ImageIO

/// `<image>`: pictures embedded as `data:` URIs or referenced by a relative file path.
nonisolated extension SVGBuilder {
    /// The biggest linked picture file read from disk.
    private static let maxFileBytes = 100_000_000

    /// Decodes and stores an `<image>`'s picture; nil when it can't be read.
    func loadImage(_ e: Element) -> (asset: UUID, size: CGSize)? {
        guard let href = (e.attributes["href"] ?? e.attributes["xlink:href"])?.trimmingCharacters(in: .whitespacesAndNewlines),
              !href.isEmpty, let data = imageData(href),
              let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Double, let h = props[kCGImagePropertyPixelHeight] as? Double,
              w > 0, h > 0 else { return nil }
        let id: UUID
        if let known = assetIDs[data] { id = known } else {
            id = UUID()
            assetIDs[data] = id
            assets[id] = data
        }
        return (id, CGSize(width: w, height: h))
    }

    private func imageData(_ href: String) -> Data? {
        if href.lowercased().hasPrefix("data:") {
            guard let comma = href.firstIndex(of: ",") else { return nil }
            let header = href[href.index(href.startIndex, offsetBy: 5)..<comma].lowercased()
            let payload = String(href[href.index(after: comma)...])
            if header.hasSuffix(";base64") {
                let clean = (payload.removingPercentEncoding ?? payload).filter { !$0.isWhitespace }
                return Data(base64Encoded: clean, options: .ignoreUnknownCharacters)
            }
            return payload.removingPercentEncoding.flatMap { $0.data(using: .utf8) }
        }
        // Only files next to (or below) the SVG: no absolute paths, no other schemes.
        if href.contains("://") || href.hasPrefix("/") || href.hasPrefix("~") {
            if href.lowercased().hasPrefix("http") { note("Linked pictures on the web are not downloaded") }
            return nil
        }
        guard let base = options.baseURL else { note("Linked pictures need the SVG to be imported from a file"); return nil }
        let path = href.removingPercentEncoding ?? href
        let url = URL(fileURLWithPath: path, relativeTo: base.deletingLastPathComponent()).standardizedFileURL
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > 0, size <= Self.maxFileBytes else {
            note("Some linked pictures could not be read")
            return nil
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { note("Some linked pictures could not be read"); return nil }
        return data
    }

    func visitImage(_ e: Element, _ ctx: Ctx, props: [String: String], m: CGAffineTransform, opacity: Double, fx: Effects) -> [UUID] {
        if ctx.style.hidden { return [] }
        guard let img = loadImage(e) else { skipped["image", default: 0] += 1; return [] }
        let a = properties(e)
        let vp = ctx.viewport, fs = ctx.style.fontSize
        let x = SVGValues.length(a["x"], reference: vp.width, fontSize: fs) ?? 0
        let y = SVGValues.length(a["y"], reference: vp.height, fontSize: fs) ?? 0
        var w = SVGValues.length(a["width"], reference: vp.width, fontSize: fs)
        var h = SVGValues.length(a["height"], reference: vp.height, fontSize: fs)
        let ratio = img.size.width / img.size.height
        if w == nil && h == nil { w = img.size.width; h = img.size.height }
        else if w == nil { w = h! * ratio }
        else if h == nil { h = w! / ratio }
        guard let w, let h, w > 0, h > 0 else { return [] }
        var rect = CGRect(x: x, y: y, width: w, height: h)

        // preserveAspectRatio: "meet" (the default) fits the whole picture inside the box;
        // "slice" covers it, which is what a picture layer does; "none" stretches (approximated as cover).
        let par = (a["preserveAspectRatio"] ?? "xMidYMid meet").split(separator: " ").map(String.init)
        if par.first != "none", !par.contains("slice") {
            let s = min(w / img.size.width, h / img.size.height)
            let fw = img.size.width * s, fh = img.size.height * s
            let align = par.first ?? "xMidYMid"
            let fx: CGFloat = align.contains("xMin") ? 0 : align.contains("xMax") ? 1 : 0.5
            let fy: CGFloat = align.contains("YMin") ? 0 : align.contains("YMax") ? 1 : 0.5
            rect = CGRect(x: x + (w - fw) * fx, y: y + (h - fh) * fy, width: fw, height: fh)
        } else if par.first == "none" {
            note("Stretched pictures keep their proportions")
        }

        let d = SVGDecomposed(m)
        var n: Node
        if d.isOrthogonal {
            n = native(.image, name: layerName(e, fallback: "Image"), rect: rect, d: d, m: m)
        } else {
            note("Skewed pictures are straightened")
            n = Node(kind: .image, name: layerName(e, fallback: "Image"), rect: CGRect(points: rect.corners.map { $0.applying(m) }))
        }
        if e.attributes["id"] == nil, e.attributes["data-name"] == nil, let name = ctx.name { n.name = name }
        n.imageRef = img.asset
        n.lockAspect = true
        n.opacity = opacity
        n.blendMode = fx.blend
        if let f = fx.filter ?? ctx.filter { apply(f, to: &n, ctm: m) }
        return emit(n, ctm: m, ctx: ctx, fx: fx, bbox: rect)
    }
}
