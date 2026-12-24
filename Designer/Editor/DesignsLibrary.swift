import AppKit
import CryptoKit
import Observation

/// The designs in ~/Documents/Designer, for Home: kept in step with the folder, newest first,
/// each with a preview of its first page.
@MainActor @Observable
final class DesignsLibrary {
    static let shared = DesignsLibrary()

    nonisolated struct Item: Identifiable, Hashable, Sendable {
        let url: URL
        var name: String
        var modified: Date
        var id: URL { url }
    }

    struct ImportJob: Identifiable {
        enum Phase: String {
            case queued = "Queued"
            case importing = "Importing…"
            case saving = "Saving…"
            case opening = "Opening…"
        }

        let id: URL
        var target: URL?
        var phase: Phase = .queued
        var name: String { (target ?? id).deletingPathExtension().lastPathComponent }
    }

    private(set) var imports: [ImportJob] = []

    func enqueueImport(_ source: URL) -> Bool {
        guard !imports.contains(where: { $0.id == source }) else { return false }
        imports.append(ImportJob(id: source))
        return true
    }

    func updateImport(_ source: URL, phase: ImportJob.Phase, target: URL? = nil) {
        guard let i = imports.firstIndex(where: { $0.id == source }) else { return }
        if let target { imports[i].target = target }
        imports[i].phase = phase
    }

    func finishImport(_ source: URL) {
        imports.removeAll { $0.id == source }
        if didLoad { reload() }
    }

    private(set) var items: [Item] = []
    private(set) var previews: [URL: NSImage] = [:]
    private(set) var didLoad = false

    /// The modification date each preview was made from.
    @ObservationIgnored private var previewDates: [URL: Date] = [:]
    @ObservationIgnored private var watcher: DispatchSourceFileSystemObject?
    @ObservationIgnored private var rendering: Task<Void, Never>?
    @ObservationIgnored private var pendingReload = false
    /// Home is on screen. Previews wait while it isn't: every autosave of an open design touches
    /// the folder, and reading and drawing it again each time would be wasted work.
    @ObservationIgnored private var isShown = false

    /// Home went away.
    func pause() {
        isShown = false
        rendering?.cancel()
    }

    /// Home appeared: starts watching the folder. Safe to call more than once.
    func start() {
        isShown = true
        guard watcher == nil else { reload(); return }
        try? FileManager.default.createDirectory(at: DesignsFolder.url, withIntermediateDirectories: true)
        reload()
        let fd = Darwin.open(DesignsFolder.url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        // Saves replace files in the folder, so a write to the folder covers edits, adds and removals.
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                // The folder itself moved or went away: watch the new one next time Home appears.
                if !source.data.isDisjoint(with: [.rename, .delete]) {
                    source.cancel()
                    self.watcher = nil
                }
                self.scheduleReload()
            }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }

    /// Coalesces a burst of folder events (an atomic save is several) into one reload.
    private func scheduleReload() {
        guard !pendingReload else { return }
        pendingReload = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            pendingReload = false
            reload()
        }
    }

    func reload() {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: DesignsFolder.url, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        // The watcher may see a package before its document window opens.
        let pending = Set(imports.compactMap { $0.target?.standardizedFileURL.path })
        items = urls.filter { $0.pathExtension == "design" && !pending.contains($0.standardizedFileURL.path) }.map { url in
            let date = (try? url.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast
            return Item(url: url.standardizedFileURL, name: url.deletingPathExtension().lastPathComponent, modified: date)
        }.sorted { $0.modified > $1.modified }
        didLoad = true
        let live = Set(items.map(\.url))
        previews = previews.filter { live.contains($0.key) }
        previewDates = previewDates.filter { live.contains($0.key) }
        renderMissingPreviews()
    }

    // MARK: Previews

    /// Draws the previews that are missing or out of date, one at a time off the main thread.
    private func renderMissingPreviews() {
        rendering?.cancel()
        guard isShown else { return }
        let stale = items.filter { previewDates[$0.url] != $0.modified }
        guard !stale.isEmpty else { return }
        rendering = Task { @MainActor in
            for item in stale {
                if Task.isCancelled { return }
                let picture = await Task.detached(priority: .utility) { () -> CGImage? in
                    if let cached = Self.cachedPreview(for: item) { return cached }
                    guard let doc = try? DesignPackage.read(at: item.url) else { return nil }
                    return Self.renderPreview(for: item, document: doc)
                }.value
                if Task.isCancelled { return }
                previewDates[item.url] = item.modified
                previews[item.url] = picture.map { NSImage(cgImage: $0, size: NSSize(width: Self.previewSize.width / 2, height: Self.previewSize.height / 2)) }
            }
            let current = Set(items.map { Self.cacheURL(for: $0).lastPathComponent })
            Task.detached(priority: .background) { Self.discardCachedPreviews(except: current) }
        }
    }

    /// Preview size in pixels: the cards' 16:10 shape at 2×.
    nonisolated static let previewSize = CGSize(width: 640, height: 400)

    nonisolated private static var cacheFolder: URL {
        URL.cachesDirectory.appending(path: "Previews", directoryHint: .isDirectory)
    }

    nonisolated private static func cacheURL(for item: Item) -> URL {
        let key = "\(item.url.path)|\(item.modified.timeIntervalSince1970)"
        let hash = Insecure.SHA1.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return cacheFolder.appending(path: "\(hash).png")
    }

    nonisolated private static func cachedPreview(for item: Item) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(cacheURL(for: item) as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    /// Every save gives a design a new preview; without this the old ones pile up on disk.
    /// Only in the app's own container, where nothing else keeps files in this folder.
    nonisolated private static func discardCachedPreviews(except current: Set<String>) {
        guard cacheFolder.path.contains("/Library/Containers/") else { return }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: cacheFolder.path)) ?? []
        where name.wholeMatch(of: #/[0-9a-f]{40}\.png/#) != nil && !current.contains(name) {
            try? FileManager.default.removeItem(at: cacheFolder.appending(path: name))
        }
    }

    /// The first page on its own background, its layers centred and scaled to fit with a margin.
    /// Nil for an unreadable file; an empty page is just its background.
    nonisolated private static func renderPreview(for item: Item, document doc: DesignDocument) -> CGImage? {
        guard let page = doc.pages.first else { return nil }
        let size = previewSize
        guard let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(page.background.cgColor)
        ctx.fill(CGRect(origin: .zero, size: size))
        let ids = page.rootIDs.filter { doc.nodes[$0]?.isVisible == true }
        if let bounds = Exporter.bounds(ids, in: doc), bounds.width > 0, bounds.height > 0 {
            let margin = 0.1
            let scale = min(size.width * (1 - 2 * margin) / bounds.width, size.height * (1 - 2 * margin) / bounds.height, 2)
            ctx.interpolationQuality = .high
            ctx.translateBy(x: size.width / 2, y: size.height / 2)
            ctx.scaleBy(x: scale, y: -scale)
            ctx.translateBy(x: -bounds.midX, y: -bounds.midY)
            autoreleasepool {
                var renderer = Renderer(document: doc, shadowScale: scale)
                renderer.blur.base = page.background
                renderer.drawNodes(doc.sortedByZ(ids), in: ctx)
            }
        }
        guard let cg = ctx.makeImage() else { return nil }
        let rep = NSBitmapImageRep(cgImage: cg)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? FileManager.default.createDirectory(at: cacheFolder, withIntermediateDirectories: true)
            try? png.write(to: cacheURL(for: item))
        }
        return cg
    }

    // MARK: Actions

    func open(_ item: Item) {
        NSDocumentController.shared.openDocument(withContentsOf: item.url, display: true) { _, _, error in
            if let error { NSApp.presentError(error) }
        }
    }

    func newDesign() {
        NSDocumentController.shared.newDocument(nil)
    }

    func duplicate(_ item: Item) {
        let target = DesignsFolder.freeURL(named: "\(item.name) copy")
        do { try FileManager.default.copyItem(at: item.url, to: target) } catch { NSApp.presentError(error) }
        reload()
    }

    func rename(_ item: Item, to newName: String) {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-")
        guard !name.isEmpty, name != item.name else { return }
        let target = DesignsFolder.freeURL(named: name)
        if let document = openDocument(at: item.url) {
            // An open design moves with its window, so the title and autosave follow the new name.
            document.move(to: target) { error in
                MainActor.assumeIsolated {
                    if let error { NSApp.presentError(error) }
                    self.reload()
                }
            }
        } else {
            do { try FileManager.default.moveItem(at: item.url, to: target) } catch { NSApp.presentError(error) }
            reload()
        }
    }

    func moveToTrash(_ item: Item) {
        openDocument(at: item.url)?.close()
        do { try FileManager.default.trashItem(at: item.url, resultingItemURL: nil) } catch { NSApp.presentError(error) }
        reload()
    }

    func isOpen(_ item: Item) -> Bool { openDocument(at: item.url) != nil }

    private func openDocument(at url: URL) -> NSDocument? {
        NSDocumentController.shared.documents.first { $0.fileURL?.standardizedFileURL == url.standardizedFileURL }
    }
}
