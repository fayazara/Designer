import AppKit

extension NSPasteboard.PasteboardType {
    static let designerNodes = NSPasteboard.PasteboardType("com.fayazahmed.designer.nodes")
    static let svg = NSPasteboard.PasteboardType("public.svg-image")
}

nonisolated struct ClipboardPayload: Codable {
    var nodes: [Node]
    var roots: [UUID]
    var assets: [String: Data]
    /// The shared styles the nodes use, so they survive a paste into another document.
    /// Optional so payloads from older versions still decode.
    var styles: StyleLibrary?
}

extension Editor {
    /// The selection as a clipboard payload (nodes, image assets and the styles they use).
    func clipboardPayload() -> ClipboardPayload? {
        let ids = document.sortedByZ(topLevelSelection)
        guard !ids.isEmpty else { return nil }
        var nodes: [Node] = []
        var assets: [String: Data] = [:]
        for id in ids {
            for nid in [id] + document.descendants(of: id) {
                guard let n = document.nodes[nid] else { continue }
                nodes.append(n)
                for ref in n.assetRefs { if let data = document.assets[ref] { assets[ref.uuidString] = data } }
            }
        }
        let used = document.stylesUsed(by: nodes)
        return ClipboardPayload(nodes: nodes, roots: ids, assets: assets, styles: used.isEmpty ? nil : used)
    }

    func copySelection() {
        let ids = document.sortedByZ(topLevelSelection)
        guard let payload = clipboardPayload() else { return }
        let board = NSPasteboard.general
        board.clearContents()
        if let data = try? JSONEncoder().encode(payload) { board.setData(data, forType: .designerNodes) }
        // Other apps get a picture and SVG markup.
        if let png = Exporter.data(ids: ids, document: document, format: .png, scale: 2) { board.setData(png, forType: .png) }
        board.setString(SVGExporter.svg(ids: ids, document: document), forType: .svg)
    }

    func copyAsPNG() {
        let ids = document.sortedByZ(topLevelSelection)
        guard !ids.isEmpty, let png = Exporter.data(ids: ids, document: document, format: .png, scale: 2) else { return }
        let board = NSPasteboard.general
        board.clearContents()
        board.setData(png, forType: .png)
    }

    func copyAsSVG() {
        let ids = document.sortedByZ(topLevelSelection)
        guard !ids.isEmpty else { return }
        let board = NSPasteboard.general
        board.clearContents()
        let svg = SVGExporter.svg(ids: ids, document: document)
        board.setString(svg, forType: .string)
        board.setString(svg, forType: .svg)
    }

    func paste(mode: PasteMode = .normal) {
        let board = NSPasteboard.general
        if let data = board.data(forType: .designerNodes), let payload = try? JSONDecoder().decode(ClipboardPayload.self, from: data) {
            pastePayload(payload, mode: mode)
            return
        }
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            let center = camera.toPage(CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2))
            placeImageFiles(urls, at: center, spacing: 0)
            return
        }
        // SVG markup (from code, a browser, Figma's "Copy as SVG"…) becomes editable layers.
        if let svg = board.string(forType: .svg) ?? board.string(forType: .string).flatMap({ SVGImporter.looksLikeSVG($0) ? $0 : nil }) {
            if insertSVG(svg) { return }
            if let data = svg.data(using: .utf8), NSImage(data: data) != nil {
                insertImage(data: data, name: "SVG")
                return
            }
        }
        if let png = board.data(forType: .png) {
            insertImage(data: png)
            return
        }
        if let image = NSImage(pasteboard: board), let png = image.pngData {
            insertImage(data: png)
            return
        }
        if let string = board.string(forType: .string), !string.isEmpty {
            pasteText(string)
        }
    }

    private func pasteText(_ string: String) {
        let c = camera.toPage(CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2))
        var n = makeNode(.text, rect: CGRect(origin: c.rounded, size: .zero))
        n.text = string
        n.name = String(string.split(separator: "\n").first ?? "Text").prefix(40).description
        TextLayout.fit(&n)
        n.setCenter(c)
        let pi = pageIndex
        let parent = frame(at: c)
        perform("Paste") { doc in doc.insert(n, parent: parent, pageIndex: pi) }
        selection = [n.id]
    }
}
