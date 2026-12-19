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
    func copySelection() {
        let ids = document.sortedByZ(topLevelSelection)
        guard !ids.isEmpty else { return }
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
        let payload = ClipboardPayload(nodes: nodes, roots: ids, assets: assets, styles: used.isEmpty ? nil : used)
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

    func paste() {
        let board = NSPasteboard.general
        if let data = board.data(forType: .designerNodes), let payload = try? JSONDecoder().decode(ClipboardPayload.self, from: data) {
            pastePayload(payload)
            return
        }
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            for url in urls {
                if let data = try? Data(contentsOf: url), NSImage(data: data) != nil {
                    insertImage(data: data, name: url.deletingPathExtension().lastPathComponent)
                }
            }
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

    func pastePayload(_ payload: ClipboardPayload) {
        // Fresh IDs for every pasted node.
        var map: [UUID: UUID] = [:]
        for n in payload.nodes { map[n.id] = UUID() }
        var assetMap: [UUID: UUID] = [:]
        var newAssets: [UUID: Data] = [:]
        for (k, v) in payload.assets {
            guard let old = UUID(uuidString: k) else { continue }
            // Reuse an identical asset already in the document.
            if document.assets[old] == v { assetMap[old] = old }
            else if let same = document.assets.first(where: { $0.value.count == v.count && $0.value == v })?.key { assetMap[old] = same }
            else { let new = UUID(); assetMap[old] = new; newAssets[new] = v }
        }
        var nodes: [UUID: Node] = [:]
        for var n in payload.nodes {
            n.id = map[n.id]!
            n.parentID = n.parentID.flatMap { map[$0] }
            n.childIDs = n.childIDs.compactMap { map[$0] }
            n.remapAssets(assetMap)
            nodes[n.id] = n
        }
        // Pasting a main component next to its original makes an instance; links to mains that
        // travel with the paste follow the copies.
        Components.adaptPaste(&nodes, payload: payload, idMap: map, in: document)
        let roots = payload.roots.compactMap { map[$0] }
        let rootBoxes = roots.compactMap { nodes[$0]?.aabb }
        guard let box = CGRect.union(rootBoxes) else { return }

        // Target: into a selected frame, otherwise the page. Keep the original position when it
        // is on screen; otherwise drop the paste in the middle of the viewport.
        var parent: UUID?
        if selection.count == 1, let s = selection.first, let sn = document.nodes[s], sn.kind == .frame,
           // Components don't paste into their own main (that would nest them in themselves).
           !(Components.main(containing: s, in: document) != nil && payload.nodes.contains { $0.isMainComponent || $0.isInstance }) {
            parent = s
        }
        var offset = CGPoint.zero
        let visible = visiblePageRect
        if let parent, let f = document.nodes[parent]?.aabb {
            if !f.intersects(box) { offset = f.center - box.center }
        } else if !visible.intersects(box) {
            offset = visible.center - box.center
        }
        offset = offset.rounded
        let pi = pageIndex
        perform("Paste") { doc in
            for (k, v) in newAssets { doc.assets[k] = v }
            // Styles come along by id; one this document already has keeps its own value.
            if let styles = payload.styles { doc.merge(styles: styles) }
            for (_, n) in nodes { doc.nodes[n.id] = n }
            for r in roots {
                doc.insert(doc.nodes[r]!, parent: parent, pageIndex: pi)
                doc.translate(r, dx: offset.x, dy: offset.y)
                doc.refreshAncestorGroups(of: r)
            }
            doc.syncStyles()
        }
        selection = Set(roots)
    }
}
