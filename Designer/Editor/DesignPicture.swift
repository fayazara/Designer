import AppKit
import CryptoKit

/// The pictures Home is made of. All share one shape, so frames of any size line up.
nonisolated enum DesignPicture {
    static let aspect: CGFloat = 16 / 10
    /// A design's card at 2×.
    static let coverSize = CGSize(width: 720, height: 450)
    /// A frame large enough for the top of Home at 2×.
    static let frameSize = CGSize(width: 1120, height: 700)

    // MARK: Drawing

    /// What stands for a whole design: the first page that has something on it. A few layers are
    /// shown together. Where that would make specks of them, the first proper frame stands in.
    static func cover(of doc: DesignDocument, size: CGSize = coverSize) -> CGImage? {
        func shown(_ page: Page) -> [UUID] { page.rootIDs.filter { doc.nodes.isVisible($0) == true } }
        guard let page = doc.pages.first(where: { !shown($0).isEmpty }) ?? doc.pages.first else { return nil }
        let ids = shown(page)
        let frames = ids.compactMap { id -> (id: UUID, rect: CGRect)? in
            guard doc.nodes.kind(of: id) == .frame, let n = doc.nodes[id], isScreen(n.aabb) else { return nil }
            return (id, n.aabb)
        }
        if ids.count == 1, let only = frames.first { return frame(only.id, on: page, in: doc, size: size) }
        let box = Exporter.bounds(ids, in: doc)
        if let box, !frames.isEmpty {
            let scale = fit(box, in: size)
            let widest = frames.map { max($0.rect.width, $0.rect.height) * scale }.max() ?? 0
            if widest < size.width * 0.2 {
                let areas = frames.map { $0.rect.width * $0.rect.height }.sorted()
                let usual = areas[areas.count / 2]
                let proper = frames.filter { $0.rect.width * $0.rect.height >= usual / 2 }
                if let first = FrameOrder.readingOrder(proper).first { return frame(first, on: page, in: doc, size: size) }
            }
        }
        return paint(ids, showing: box, scale: box.map { fit($0, in: size) } ?? 1, fromTop: false, on: page, in: doc, size: size)
    }

    /// One frame. A screen fills the picture, from its top; anything small or very long is shown
    /// whole on the page's colour.
    static func frame(_ id: UUID, on page: Page, in doc: DesignDocument, size: CGSize = frameSize) -> CGImage? {
        guard let rect = doc.nodes[id]?.aabb, rect.width > 0, rect.height > 0 else { return nil }
        if isScreen(rect) {
            let scale = max(size.width / rect.width, size.height / rect.height)
            // The tile has corners of its own.
            var doc = doc
            doc.nodes[id]?.cornerRadius = 0
            doc.nodes[id]?.cornerRadii = nil
            return paint([id], showing: rect, scale: scale, fromTop: true, on: page, in: doc, size: size)
        }
        return paint([id], showing: rect, scale: min(fit(rect, in: size), 12), fromTop: false, on: page, in: doc, size: size)
    }

    private static func isScreen(_ r: CGRect) -> Bool { min(r.width, r.height) >= 200 && r.width / r.height < 2.7 }

    private static func fit(_ r: CGRect, in size: CGSize) -> CGFloat {
        guard r.width > 0, r.height > 0 else { return 1 }
        return min(size.width * 0.8 / r.width, size.height * 0.8 / r.height)
    }

    private static func paint(_ ids: [UUID], showing rect: CGRect?, scale: CGFloat, fromTop: Bool, on page: Page,
                              in doc: DesignDocument, size: CGSize) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: size))
        ctx.setFillColor(page.background.cgColor)
        ctx.fill(CGRect(origin: .zero, size: size))
        guard let rect, scale > 0 else { return ctx.makeImage() }
        let width = size.width / scale, height = size.height / scale
        let area = CGRect(x: rect.midX - width / 2, y: fromTop ? rect.minY : rect.midY - height / 2, width: width, height: height)
        ctx.interpolationQuality = .high
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: scale, y: -scale)
        ctx.translateBy(x: -area.minX, y: -area.minY)
        RenderStack.run {
            autoreleasepool {
                var renderer = Renderer(document: doc, shadowScale: scale)
                renderer.blur.base = page.background
                // A long page is drawn only as far as it shows.
                renderer.cull = area
                renderer.drawNodes(doc.sortedByZ(ids), in: ctx)
            }
        }
        return ctx.makeImage()
    }

    // MARK: Files

    static func read(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    static func write(_ image: CGImage, to url: URL) {
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? png.write(to: url, options: .atomic)
    }
}

/// Covers of designs, made when a card first asks for one and kept on disk until the design
/// changes. Memory holds only about as many as fit on a few screens: with hundreds of designs
/// the rest are read again when they scroll into view.
final class DesignCovers {
    nonisolated struct Key: Hashable, Sendable {
        var path: String
        var modified: Date

        var fileName: String {
            // The number changes when covers are drawn differently.
            let hash = Insecure.SHA1.hash(data: Data("2|\(path)|\(modified.timeIntervalSince1970)".utf8))
            return hash.map { String(format: "%02x", $0) }.joined() + ".png"
        }
    }

    private final class Entry {
        let key: Key
        let image: CGImage?
        init(_ key: Key, _ image: CGImage?) { self.key = key; self.image = image }
    }

    private let folder: URL
    private let memory = NSCache<NSString, Entry>()
    private let turns = Turns()

    init(folder: URL = URL.cachesDirectory.appending(path: "Previews", directoryHint: .isDirectory), memoryLimit: Int = 96 << 20) {
        self.folder = folder
        memory.totalCostLimit = memoryLimit
    }

    /// The last cover seen of a design, perhaps from before its latest change.
    func recent(_ path: String) -> CGImage? { memory.object(forKey: path as NSString)?.image }

    /// `document` hands over a design that is open, which saves reading it again.
    func cover(_ key: Key, document: () -> DesignDocument?) async -> CGImage? {
        func hit() -> Entry? { memory.object(forKey: key.path as NSString).flatMap { $0.key == key ? $0 : nil } }
        if let hit = hit() { return hit.image }
        let file = folder.appending(path: key.fileName)
        var image = await Task.detached(priority: .userInitiated) { DesignPicture.read(file) }.value
        if image == nil {
            // One at a time: a large design takes hundreds of megabytes to open.
            await turns.next()
            defer { turns.done() }
            // It scrolled away while waiting, or another card had it drawn.
            if Task.isCancelled { return nil }
            if let hit = hit() { return hit.image }
            let open = document()
            image = await Task.detached(priority: .utility) { () -> CGImage? in
                guard let doc = open ?? (try? DesignPackage.read(at: URL(fileURLWithPath: key.path))),
                      let image = DesignPicture.cover(of: doc) else { return nil }
                DesignPicture.write(image, to: file)
                return image
            }.value
        }
        memory.setObject(Entry(key, image), forKey: key.path as NSString, cost: image.map { $0.bytesPerRow * $0.height } ?? 1)
        return image
    }

    /// Every save gives a design a new cover; without this the old ones pile up on disk.
    /// Only in the app's own container, where nothing else keeps files in this folder.
    func discard(except keys: [Key]) {
        guard folder.path.contains("/Library/Containers/") else { return }
        Task.detached(priority: .background) { [folder] in
            let current = Set(keys.map(\.fileName))
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            where name.wholeMatch(of: #/[0-9a-f]{40}\.png/#) != nil && !current.contains(name) {
                try? FileManager.default.removeItem(at: folder.appending(path: name))
            }
        }
    }
}

/// Lets callers through one after another.
final class Turns {
    private var isTaken = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func next() async {
        guard isTaken else { isTaken = true; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func done() {
        if waiting.isEmpty { isTaken = false } else { waiting.removeFirst().resume() }
    }
}
