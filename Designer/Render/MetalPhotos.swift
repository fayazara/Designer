import AppKit
import ImageIO
import Metal

/// Interactive canvases supply a redraw callback. Offscreen renders need complete
/// pixels on the first frame and use the synchronous path instead.
final class MetalPhotos {
    struct Photo {
        let texture: MTLTexture
        let size: CGSize
        let resolution: Int
        var lastUse: Int
    }

    private struct Request {
        let data: Data
        let limit: Int
        var region: CGRect
        var generation: Int
    }

    private let queue: MTLCommandQueue
    private var photos: [UUID: Photo] = [:]
    private var bytes = 0
    nonisolated private static let budget = 512 * 1024 * 1024
    private var pending: [UUID: Request] = [:]
    private var failed = Set<UUID>()
    private var workers: [UUID: Task<Void, Never>] = [:]
    private(set) var uploads = 0
    var onReady: ((CGRect) -> Void)?

    init(queue: MTLCommandQueue) { self.queue = queue }

    func purge() {
        for worker in workers.values { worker.cancel() }
        workers.removeAll()
        pending.removeAll()
        failed.removeAll()
        photos.removeAll()
        bytes = 0
    }

    func discardMissing(in document: DesignDocument) {
        for id in photos.keys where document.assets[id] == nil {
            if let photo = photos.removeValue(forKey: id) { bytes -= photo.texture.allocatedSize }
        }
        for id in pending.keys where document.assets[id] == nil {
            workers.removeValue(forKey: id)?.cancel()
            pending.removeValue(forKey: id)
        }
        failed = failed.filter { document.assets[$0] != nil }
        startNext()
    }

    enum Lookup {
        case ready(Photo), loading, fallback
    }

    func lookup(_ id: UUID, document: DesignDocument, node: Node, scale: CGFloat,
                generation: Int, command: MTLCommandBuffer) -> Lookup {
        guard let data = document.assets[id] else { return .fallback }
        photos[id]?.lastUse = generation
        if onReady == nil {
            if let hit = photos[id] { return .ready(hit) }
            guard let picture = ImageCache.picture(id, in: document),
                  let photo = Self.upload(picture.image, size: picture.size, resolution: .max,
                                          generation: generation, command: command),
                  store(photo, for: id) else { return .fallback }
            return .ready(photo)
        }

        let hit = photos[id]
        if !failed.contains(id) {
            // Include the cropped part of a cover fill when choosing a mip chain.
            var limit = 512
            if let hit, case let .single(rect) = ImageFillLayout.layout(mode: .fill, imageSize: hit.size, in: node.localRect) {
                let pixels = max(rect.width, rect.height) * scale
                while CGFloat(limit) < pixels && limit < 8192 { limit *= 2 }
            }
            if (hit?.resolution ?? 0) < limit {
                if var request = pending[id] {
                    request.region = request.region.union(node.previewBounds)
                    request.generation = generation
                    pending[id] = request
                } else {
                    pending[id] = Request(data: data, limit: limit, region: node.previewBounds, generation: generation)
                    startNext()
                }
            }
        }
        if let hit { return .ready(hit) }
        return pending[id] == nil ? .fallback : .loading
    }

    // Decode a few thumbnails concurrently, but serialize large upgrades to
    // bound temporary bitmap memory. Lowest resolution requests go first.
    private func startNext() {
        guard workers.count < 3 else { return }
        let waiting = pending.lazy.filter { self.workers[$0.key] == nil }
        guard let (id, request) = waiting.min(by: {
            if $0.value.limit != $1.value.limit { return $0.value.limit < $1.value.limit }
            return $0.value.generation > $1.value.generation
        }), request.limit <= 1024 || workers.isEmpty else { return }
        workers[id] = Task { [weak self, queue] in
            let job = Task.detached(priority: .userInitiated) {
                autoreleasepool { Self.decode(request.data, limit: request.limit, queue: queue) }
            }
            let result = await withTaskCancellationHandler {
                await job.value
            } onCancel: { job.cancel() }
            guard !Task.isCancelled, let self, let current = self.pending.removeValue(forKey: id) else { return }
            self.workers[id] = nil
            if var result {
                result.lastUse = current.generation
                if !self.store(result, for: id) { self.failed.insert(id) }
            } else {
                self.failed.insert(id)
            }
            self.onReady?(current.region)
            self.startNext()
        }
    }

    private func store(_ photo: Photo, for id: UUID) -> Bool {
        let cost = photo.texture.allocatedSize
        let previous = photos[id]?.texture.allocatedSize ?? 0
        guard cost <= Self.budget else { return false }
        while bytes - previous + cost > Self.budget {
            guard let oldest = photos.filter({ $0.key != id && $0.value.lastUse < photo.lastUse })
                .min(by: { $0.value.lastUse < $1.value.lastUse }) else { return false }
            bytes -= oldest.value.texture.allocatedSize
            photos.removeValue(forKey: oldest.key)
        }
        photos[id] = photo
        bytes += cost - previous
        uploads += 1
        return true
    }

    nonisolated private static func decode(_ data: Data, limit: Int, queue: MTLCommandQueue) -> Photo? {
        guard !Task.isCancelled,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let rotated = (properties[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
        let size = rotated ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(limit, max(width, height)),
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              !Task.isCancelled, let command = queue.makeCommandBuffer(),
              let result = upload(image, size: size, resolution: max(width, height) <= limit ? .max : limit,
                                  generation: 0, command: command) else { return nil }
        command.commit()
        command.waitUntilCompleted()
        return command.status == .completed ? result : nil
    }

    nonisolated private static func upload(_ image: CGImage, size: CGSize, resolution: Int,
                                           generation: Int, command: MTLCommandBuffer) -> Photo? {
        let w = image.width, h = image.height
        guard max(w, h) <= 16384, w * h * 4 <= budget else { return nil }
        let device = command.device
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: true)
        desc.usage = .shaderRead
        guard device.heapTextureSizeAndAlign(descriptor: desc).size <= budget,
              let texture = device.makeTexture(descriptor: desc),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
              let pixels = ctx.data else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        texture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: pixels, bytesPerRow: ctx.bytesPerRow)
        if texture.mipmapLevelCount > 1 {
            guard let blit = command.makeBlitCommandEncoder() else { return nil }
            blit.generateMipmaps(for: texture)
            blit.endEncoding()
        }
        return Photo(texture: texture, size: size, resolution: resolution, lastUse: generation)
    }
}
