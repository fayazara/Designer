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

/// Pictures of copied layers. Drawing a large selection takes a while and most copies are only
/// pasted back into Designer, so each kind is made the first time an app reads it, from the
/// document as it was when copied.
final class ClipboardPictures: NSObject, NSPasteboardItemDataProvider {
    /// The one on the clipboard; the pasteboard doesn't promise to keep its provider alive.
    private static var current: ClipboardPictures?

    private let ids: [UUID]
    private let document: DesignDocument

    private init(_ ids: [UUID], _ document: DesignDocument) {
        self.ids = ids
        self.document = document
    }

    static func write(_ ids: [UUID], in document: DesignDocument, as types: [NSPasteboard.PasteboardType], nodes: Data? = nil) {
        let pictures = ClipboardPictures(ids, document)
        let item = NSPasteboardItem()
        if let nodes { item.setData(nodes, forType: .designerNodes) }
        item.setDataProvider(pictures, forTypes: types)
        let board = NSPasteboard.general
        board.clearContents()
        board.writeObjects([item])
        current = pictures
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        switch type {
        case .png: if let png = Exporter.data(ids: ids, document: document, format: .png, scale: 2) { item.setData(png, forType: type) }
        case .svg: item.setString(SVGExporter.svg(ids: ids, document: document), forType: type)
        default: break
        }
    }

    func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) {
        if Self.current === self { Self.current = nil }
    }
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
        // Other apps get a picture and SVG markup, drawn when one asks for them.
        ClipboardPictures.write(ids, in: document, as: [.png, .svg], nodes: try? JSONEncoder().encode(payload))
    }

    func copyAsPNG() {
        let ids = document.sortedByZ(topLevelSelection)
        guard !ids.isEmpty else { return }
        ClipboardPictures.write(ids, in: document, as: [.png])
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
