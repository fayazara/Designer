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
        // Files, SVG markup (code, browsers, Figma's "Copy as SVG", Illustrator), pictures, PDFs and text
        // all import through the same paste modes and targets (see Editor+Import).
        pasteExternal(mode: mode)
    }
}
