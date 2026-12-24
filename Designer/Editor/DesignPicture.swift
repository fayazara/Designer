import AppKit
import CryptoKit
import UniformTypeIdentifiers

/// The pictures Home is made of: a frame, whole and with nothing around it, in its own shape.
nonisolated enum DesignPicture {
    /// How large a picture is needed, by its longer side in pixels. Files hold the large one.
    enum Size: Int { case tile = 560, large = 1400 }

    /// A page much taller than this is shown from its top: whole, it would be a sliver.
    static let tallest: CGFloat = 2.4

    // MARK: Drawing

    /// What stands for a design no one has edited here yet: its first proper frame, or all of the
    /// first page's layers if it has none. Nil if there is nothing in it.
    static func cover(of doc: DesignDocument) -> CGImage? {
        for page in doc.pages {
            let ids = page.rootIDs.filter { doc.nodes.isVisible($0) == true }
            if ids.isEmpty { continue }
            let frames = ids.compactMap { id -> (id: UUID, rect: CGRect)? in
                guard doc.nodes.kind(of: id) == .frame, let rect = doc.nodes[id]?.aabb,
                      min(rect.width, rect.height) >= 200, rect.width / rect.height < 4 else { return nil }
                return (id, rect)
            }
            if !frames.isEmpty {
                // Not a label or a divider that happens to come first.
                let areas = frames.map { $0.rect.width * $0.rect.height }.sorted()
                let proper = frames.filter { $0.rect.width * $0.rect.height >= areas[areas.count / 2] / 2 }
                if let first = FrameOrder.readingOrder(proper).first { return frame(first, on: page, in: doc) }
            }
            if let box = Exporter.bounds(ids, in: doc), box.width > 0 || box.height > 0 {
                let margin = max(box.width, box.height) * 0.08
                return paint(ids, showing: box.insetBy(dx: -margin, dy: -margin), onPage: true, page, in: doc)
            }
        }
        return nil
    }

    static func frame(_ id: UUID, on page: Page, in doc: DesignDocument) -> CGImage? {
        guard let node = doc.nodes[id] else { return nil }
        var rect = node.aabb
        guard rect.width > 0, rect.height > 0 else { return nil }
        rect.size.height = min(rect.height, rect.width * tallest)
        // What has no ground of its own is seen on the page.
        return paint([id], showing: rect, onPage: !node.fills.contains(where: \.isEnabled), page, in: doc)
    }

    private static func paint(_ ids: [UUID], showing area: CGRect, onPage: Bool, _ page: Page, in doc: DesignDocument) -> CGImage? {
        // Small things are drawn larger: they are vectors.
        let scale = min(CGFloat(Size.large.rawValue) / max(area.width, area.height), 40)
        let width = max(1, Int((area.width * scale).rounded())), height = max(1, Int((area.height * scale).rounded()))
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        if onPage {
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.setFillColor(page.background.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        ctx.interpolationQuality = .high
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: CGFloat(width) / area.width, y: -CGFloat(height) / area.height)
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

    /// Decodes no more than the size asked for.
    static func read(_ url: URL, _ size: Size) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: size.rawValue,
        ] as CFDictionary)
    }

    /// HEIC: a tenth of a PNG, and it keeps round corners clear.
    static func write(_ image: CGImage, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, UTType.heic.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        if CGImageDestinationFinalize(target) { try? (data as Data).write(to: url, options: .atomic) }
    }
}

/// Pictures in memory, only about as many as fit on a few screens.
final class PictureMemory {
    private final class Entry {
        let version: AnyHashable
        let image: CGImage?
        init(_ version: AnyHashable, _ image: CGImage?) { self.version = version; self.image = image }
    }
    private let cache = NSCache<NSString, Entry>()

    init(limit: Int = 64 << 20) { cache.totalCostLimit = limit }

    private func key(_ id: String, _ size: DesignPicture.Size) -> NSString { "\(size.rawValue)|\(id)" as NSString }

    /// Outer nil: not known. Inner nil: known to have no picture.
    func get(_ id: String, _ size: DesignPicture.Size, version: AnyHashable) -> CGImage?? {
        guard let entry = cache.object(forKey: key(id, size)), entry.version == version else { return nil }
        return .some(entry.image)
    }

    /// Whatever was there last, perhaps from before the latest change.
    func last(_ id: String, _ size: DesignPicture.Size) -> CGImage? { cache.object(forKey: key(id, size))?.image }

    func set(_ image: CGImage?, _ id: String, _ size: DesignPicture.Size, version: AnyHashable) {
        cache.setObject(Entry(version, image), forKey: key(id, size), cost: image.map { $0.bytesPerRow * $0.height } ?? 1)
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
            let hash = Insecure.SHA1.hash(data: Data("3|\(path)|\(modified.timeIntervalSince1970)".utf8))
            return hash.map { String(format: "%02x", $0) }.joined() + ".heic"
        }
    }

    private let folder: URL
    private let memory: PictureMemory
    private let turns = Turns()

    init(folder: URL = URL.cachesDirectory.appending(path: "Previews", directoryHint: .isDirectory), memoryLimit: Int = 64 << 20) {
        self.folder = folder
        memory = PictureMemory(limit: memoryLimit)
    }

    /// The last cover seen of a design, perhaps from before its latest change.
    func recent(_ path: String, _ size: DesignPicture.Size) -> CGImage? { memory.last(path, size) }

    /// `document` hands over a design that is open, which saves reading it again.
    func cover(_ key: Key, _ size: DesignPicture.Size, document: () -> DesignDocument?) async -> CGImage? {
        if let hit = memory.get(key.path, size, version: key) { return hit }
        let file = folder.appending(path: key.fileName)
        var image = await Task.detached(priority: .userInitiated) { DesignPicture.read(file, size) }.value
        if image == nil {
            // One at a time: a large design takes hundreds of megabytes to open.
            await turns.next()
            defer { turns.done() }
            // It scrolled away while waiting, or another card had it drawn.
            if Task.isCancelled { return nil }
            if let hit = memory.get(key.path, size, version: key) { return hit }
            let open = document()
            image = await Task.detached(priority: .utility) { () -> CGImage? in
                if let made = DesignPicture.read(file, size) { return made }
                guard let doc = open ?? (try? DesignPackage.read(at: URL(fileURLWithPath: key.path))),
                      let image = DesignPicture.cover(of: doc) else { return nil }
                DesignPicture.write(image, to: file)
                return DesignPicture.read(file, size) ?? image
            }.value
        }
        memory.set(image, key.path, size, version: key)
        return image
    }

    /// Every save gives a design a new cover; without this the old ones pile up on disk.
    /// Only in the app's own container, where nothing else keeps files in this folder.
    func discard(except keys: [Key]) {
        guard folder.path.contains("/Library/Containers/") else { return }
        Task.detached(priority: .background) { [folder] in
            let current = Set(keys.map(\.fileName))
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            where name.wholeMatch(of: #/[0-9a-f]{40}\.(png|heic)/#) != nil && !current.contains(name) {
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
