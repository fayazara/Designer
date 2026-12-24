import AppKit

/// SVG pieces for image fills and masks. Pure string builders, so `SVGExporter.Writer` only
/// has to own the ids and the `<defs>` buffer.
nonisolated extension SVGExporter {
    /// A node's local → page transform as an attribute, empty when it is the identity.
    static func transformAttribute(_ n: Node) -> String {
        let t = n.transform
        if n.rotation == 0 && n.axisTilt == nil && !n.flipX && !n.flipY {
            return n.x == 0 && n.y == 0 ? "" : " transform=\"translate(\(f(n.x)) \(f(n.y)))\""
        }
        return " transform=\"matrix(\(f(t.a)) \(f(t.b)) \(f(t.c)) \(f(t.d)) \(f(t.tx)) \(f(t.ty)))\""
    }

    /// `data:` URI for embedded picture bytes. Formats browsers can't show become PNG.
    static func dataURI(_ bytes: Data) -> String {
        var data = bytes
        var mime = "image/png"
        let head = [UInt8](data.prefix(12))
        if head.starts(with: [0xFF, 0xD8]) { mime = "image/jpeg" }
        else if head.starts(with: [0x89, 0x50, 0x4E, 0x47]) { mime = "image/png" }
        else if head.starts(with: [0x47, 0x49, 0x46]) { mime = "image/gif" }
        else if String(data: data.prefix(256), encoding: .utf8)?.contains("<svg") == true { mime = "image/svg+xml" }
        else if let png = NSImage(data: data)?.pngData { data = png }
        return "data:\(mime);base64,\(data.base64EncodedString())"
    }

    /// The picture itself, defined once per asset so several fills can share its bytes.
    static func imageDefinition(id: String, data: Data, size: CGSize) -> String {
        "    <image id=\"\(id)\" width=\"\(f(size.width))\" height=\"\(f(size.height))\" preserveAspectRatio=\"none\" href=\"\(dataURI(data))\"/>\n"
    }

    /// A pattern that paints an image fill in the node's local space.
    static func imagePattern(id: String, image: String, size: CGSize, layout: ImageFillLayout, bounds: CGRect, opacity: Double = 1) -> String {
        let fade = opacity < 0.999 ? " opacity=\"\(f(opacity))\"" : ""
        switch layout {
        case .single(let r):
            let place = "translate(\(f(r.minX)) \(f(r.minY))) scale(\(f(r.width / max(size.width, 0.001))) \(f(r.height / max(size.height, 0.001))))"
            return "    <pattern id=\"\(id)\" patternUnits=\"userSpaceOnUse\" x=\"\(f(bounds.minX))\" y=\"\(f(bounds.minY))\" width=\"\(f(bounds.width))\" height=\"\(f(bounds.height))\"><use href=\"#\(image)\" transform=\"\(place)\"\(fade)/></pattern>\n"
        case let .tiled(cell, origin):
            let place = "scale(\(f(cell.width / max(size.width, 0.001))) \(f(cell.height / max(size.height, 0.001))))"
            return "    <pattern id=\"\(id)\" patternUnits=\"userSpaceOnUse\" x=\"\(f(origin.x))\" y=\"\(f(origin.y))\" width=\"\(f(cell.width))\" height=\"\(f(cell.height))\"><use href=\"#\(image)\" transform=\"\(place)\"\(fade)/></pattern>\n"
        }
    }

    /// A clip path (in page space) for a mask layer; groups contribute all their descendants.
    static func maskClipPath(id: String, mask: UUID, in doc: DesignDocument) -> String {
        var shapes = ""
        func add(_ nodeID: UUID) {
            guard let n = doc.nodes[nodeID], n.isVisible else { return }
            if n.isBoolean || (n.kind == .group && Masks.containsMask(n.childIDs, in: doc)) {
                // Shapes listed side by side add up, so holes have to be cut beforehand.
                shapes += "<path d=\"\(d(Masks.path(for: nodeID, in: doc)))\"/>"
            } else if n.kind == .group {
                for c in n.childIDs { add(c) }
            } else {
                shapes += "<path d=\"\(d(Masks.localPath(for: n)))\"\(transformAttribute(n))/>"
            }
        }
        add(mask)
        return "    <clipPath id=\"\(id)\">\(shapes)</clipPath>\n"
    }
}
