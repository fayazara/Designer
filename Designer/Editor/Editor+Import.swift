import AppKit
import UniformTypeIdentifiers

/// A small, non-modal message over the canvas: what an import left out, a paste hint, a finished export.
struct EditorNotice: Identifiable, Equatable {
    var id = UUID()
    var message: String
    var detail: String?
    /// Files it is about, to show in the Finder.
    var files: [URL] = []
    /// An import or export still running (shown with a spinner, not dismissed on a timer).
    var isProgress = false
}

/// Where imported artwork lands.
enum ImportPlacement {
    /// ⌘V, ⇧⌘V or ⇧⌘R: follows the paste modes and targets.
    case paste(PasteMode)
    /// Centred on a page point, in the frame under it (a drop, File ▸ Import).
    case at(CGPoint)
}

extension Editor {
    // MARK: Notices

    @discardableResult
    func showNotice(_ message: String, detail: String? = nil, files: [URL] = [], isProgress: Bool = false, duration: TimeInterval = 6) -> UUID {
        noticeTask?.cancel()
        var n = EditorNotice(message: message, detail: detail, files: files, isProgress: isProgress)
        // What was going on is done: the same notice says so.
        if let last = notice, last.isProgress { n.id = last.id }
        notice = n
        guard !isProgress else { return n.id }
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled, let self, self.notice?.id == n.id else { return }
            self.notice = nil
        }
        return n.id
    }

    func dismissNotice() {
        noticeTask?.cancel()
        notice = nil
    }

    // MARK: File ▸ Import…

    func importFromPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ImportKit.contentTypes
        panel.allowsMultipleSelection = true
        panel.message = "Import SVG, PNG, JPEG, PDF or Figma files"
        panel.prompt = "Import"
        guard panel.runModal() == .OK else { return }
        let center = camera.toPage(CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2))
        importFiles(panel.urls, placement: .at(center))
    }

    // MARK: Files and data

    /// Reads each file off the main thread and places it, one at a time and in order. Files beyond
    /// the first are offset so a stack of drops stays readable.
    func importFiles(_ urls: [URL], placement: ImportPlacement) {
        // A Figma file is a whole document: it opens as a design of its own.
        for url in urls where FigmaImporter.isFigmaFile(url) {
            FigmaImport.open(url) { [weak self] message in
                if let message { self?.showNotice(message, isProgress: true) } else { self?.dismissNotice() }
            }
        }
        let urls = urls.filter { !FigmaImporter.isFigmaFile($0) }
        guard !urls.isEmpty else { return }
        let page = currentPageID
        let spacing = 24 / camera.zoom
        Task { [weak self] in
            for (i, url) in urls.enumerated() {
                guard let self, self.currentPageID == page, !Task.isCancelled else { return }
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                if size > 300_000 { self.showNotice("Importing \(url.lastPathComponent)…", isProgress: true) }
                let loaded = await Task.detached(priority: .userInitiated) { () -> ImportKit.Loaded in
                    guard let data = ImportKit.readFile(url) else { return .failed("\(url.lastPathComponent) could not be read.") }
                    return ImportKit.load(data, url: url)
                }.value
                guard self.currentPageID == page else { self.dismissNotice(); return }
                var at = placement
                if case .at(let p) = placement { at = .at(CGPoint(x: p.x + spacing * CGFloat(i), y: p.y + spacing * CGFloat(i))) }
                self.finishImport(loaded, placement: at)
            }
        }
    }

    /// Imports bytes that didn't come from a file: pasted SVG markup, a picture, a PDF.
    func importData(_ data: Data, placement: ImportPlacement, name: String = "Image") {
        let page = currentPageID
        if data.count > 300_000 { showNotice("Importing…", isProgress: true) }
        Task { [weak self] in
            let loaded = await Task.detached(priority: .userInitiated) { ImportKit.load(data, url: nil, fallbackName: name) }.value
            guard let self, self.currentPageID == page else { return }
            self.finishImport(loaded, placement: placement)
        }
    }

    private func finishImport(_ loaded: ImportKit.Loaded, placement: ImportPlacement) {
        dismissNotice()
        switch loaded {
        case .failed(let message):
            showNotice(message)
        case .content(let content):
            place(content, placement: placement)
            if let summary = content.summary { showNotice(summary) }
        case .svg(let result, let name):
            let content = ImportedContent(svg: result, name: name)
            place(content, placement: placement)
            if let summary = result.summary {
                showNotice(summary, detail: result.notes.first)
            } else if !result.notes.isEmpty {
                showNotice("Imported with some approximations", detail: result.notes.prefix(2).joined(separator: " · "))
            }
        }
    }

    // MARK: Placing

    func place(_ content: ImportedContent, placement: ImportPlacement) {
        switch placement {
        case .paste(let mode): placeAsPaste(content, mode: mode)
        case .at(let point):
            var c = content
            let box = c.bounds
            c.translate(dx: (point.x - box.midX).rounded(), dy: (point.y - box.midY).rounded())
            insert(c, parent: frame(at: point), name: "Import")
        }
    }

    /// Pastes imported artwork through the same path as copied layers, so the paste modes and
    /// targets (into the selected frame, beside the selected layer, in place, replacing) all apply.
    private func placeAsPaste(_ content: ImportedContent, mode: PasteMode) {
        var c = content
        let box = c.bounds
        let (parent, _) = pasteTarget(for: c.payload)
        if mode == .inPlace, c.origin != .zero {
            // The artwork returns to the coordinates it was drawn in.
            c.translate(dx: c.origin.x, dy: c.origin.y)
        } else {
            var center = CGPoint(x: visiblePageRect.midX, y: visiblePageRect.midY)
            if let parent, let f = document.nodes[parent], f.kind == .frame, !f.aabb.contains(center) { center = f.aabb.center }
            c.translate(dx: (center.x - box.midX).rounded(), dy: (center.y - box.midY).rounded())
        }
        pastePayload(c.payload, mode: mode)
        tool = .move
    }

    /// Adds artwork under `parent` as one undo step. Ids are fresh, so the same file can be
    /// imported again and again.
    func insert(_ content: ImportedContent, parent: UUID?, name: String) {
        let payload = content.payload
        let (assetMap, newAssets) = importAssets(payload.assets)
        var idMap: [UUID: UUID] = [:]
        idMap.reserveCapacity(payload.nodes.count)
        for n in payload.nodes { idMap[n.id] = UUID() }
        var copies: [Node] = []
        copies.reserveCapacity(payload.nodes.count)
        for var n in payload.nodes {
            n.id = idMap[n.id]!
            n.parentID = n.parentID.flatMap { idMap[$0] }
            n.childIDs = n.childIDs.compactMap { idMap[$0] }
            n.remapAssets(assetMap)
            copies.append(n)
        }
        let roots = payload.roots.compactMap { idMap[$0] }
        let groups = copies.filter { $0.kind == .group }.map(\.id)
        let pi = pageIndex
        perform(name) { doc in
            for (k, v) in newAssets { doc.assets[k] = v }
            for n in copies { doc.nodes[n.id] = n }
            for r in roots { doc.insert(doc.nodes[r]!, parent: parent, pageIndex: pi) }
            // Children are listed after their parents, so refitting in reverse measures children first.
            for g in groups.reversed() { doc.fitGroup(g) }
            for r in roots { doc.refreshAncestorGroups(of: r) }
        }
        selection = Set(roots)
        tool = .move
    }

    // MARK: Paste

    /// ⌘V for everything that isn't Designer's own layers: files, SVG markup, pictures, PDFs,
    /// styled and plain text. A Figma copy uses its SVG or picture when it brought one.
    func pasteExternal(mode: PasteMode) {
        let found = PasteDetection.detect(NSPasteboard.general)
        if found.suggestsCopyAsSVG {
            if found.kind == .none {
                showNotice("Figma's copy can't be read directly",
                           detail: "In Figma, right-click the layer ▸ Copy/Paste as ▸ Copy as SVG, then paste here for editable vectors.", duration: 10)
            } else {
                showFigmaHintOnce()
            }
        }
        switch found.content {
        case .nodes(let payload): pastePayload(payload, mode: mode)
        case .files(let urls): importFiles(urls, placement: .paste(mode))
        case .svg(let markup): importData(Data(markup.utf8), placement: .paste(mode), name: "SVG")
        case .pdf(let data), .image(let data): importData(data, placement: .paste(mode))
        case .richText(let text):
            if let n = makeTextNode(from: text) { place(ImportedContent(nodes: [n], roots: [n.id], name: n.name), placement: .paste(mode)) }
        case .text(let string):
            let n = makePlainTextNode(string)
            place(ImportedContent(nodes: [n], roots: [n.id], name: n.name), placement: .paste(mode))
        case .none: break
        }
    }

    /// The first time a Figma copy arrives as a picture, say how to get editable vectors.
    func showFigmaHintOnce() {
        let key = "figmaPasteHintShown"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        showNotice("Pasted as a picture",
                   detail: "For editable vectors, use Copy as SVG in Figma (right-click ▸ Copy/Paste as).", duration: 9)
    }

    // MARK: Drag & drop

    /// A cheap look at what is being dragged, without reading it.
    func canAcceptDrop(_ board: NSPasteboard) -> Bool {
        let types = Set(board.types ?? [])
        if types.contains(.fileURL),
           let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            return urls.contains(where: ImportKit.isSupported)
        }
        let known: [NSPasteboard.PasteboardType] = [.svg, .svgXML, .png, .tiff, .jpeg, .gif, .heic, .pdf, .string, .rtf, .html]
        return known.contains(where: types.contains)
    }

    /// A drop at page point `p`: lands there, in the frame under the cursor.
    func handleDrop(_ board: NSPasteboard, at p: CGPoint) -> Bool {
        let found = PasteDetection.detect(board)
        switch found.content {
        case .nodes, .none: return false
        case .files(let urls): importFiles(urls, placement: .at(p))
        case .svg(let markup): importData(Data(markup.utf8), placement: .at(p), name: "SVG")
        case .pdf(let data), .image(let data): importData(data, placement: .at(p))
        case .richText(let text):
            guard let n = makeTextNode(from: text) else { return false }
            place(ImportedContent(nodes: [n], roots: [n.id], name: n.name), placement: .at(p))
        case .text(let string):
            let n = makePlainTextNode(string)
            place(ImportedContent(nodes: [n], roots: [n.id], name: n.name), placement: .at(p))
        }
        if found.suggestsCopyAsSVG { showFigmaHintOnce() }
        return true
    }
}
