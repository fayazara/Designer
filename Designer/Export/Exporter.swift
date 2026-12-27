import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Raster and PDF export through the same renderer the canvas uses.
nonisolated enum Exporter {
    static func bounds(_ ids: [UUID], in doc: DesignDocument) -> CGRect? {
        CGRect.union(ids.compactMap { id -> CGRect? in
            guard let n = doc.nodes[id] else { return nil }
            if n.kind == .frame && n.clipsContent { return n.aabb }
            return doc.visualBounds(id)
        })
    }

    /// `area` draws just that part of the page.
    static func image(ids: [UUID], document doc: DesignDocument, scale: CGFloat, background: RGBA? = nil, area: CGRect? = nil) -> CGImage? {
        RenderStack.run { paint(ids: ids, document: doc, scale: scale, background: background, area: area) }
    }

    private static func paint(ids: [UUID], document doc: DesignDocument, scale: CGFloat, background: RGBA?, area: CGRect?) -> CGImage? {
        guard let b = area ?? bounds(ids, in: doc), b.width > 0, b.height > 0 else { return nil }
        let w = max(1, Int(ceil(b.width * scale))), h = max(1, Int(ceil(b.height * scale)))
        guard w * h < 400_000_000,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        if let background {
            ctx.setFillColor(background.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        }
        ctx.interpolationQuality = .high
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: scale, y: -scale)
        ctx.translateBy(x: -b.minX, y: -b.minY)
        var renderer = Renderer(document: doc, shadowScale: scale)
        renderer.blur.base = background
        renderer.drawNodes(doc.sortedByZ(ids), in: ctx)
        return ctx.makeImage()
    }

    static func data(ids: [UUID], document doc: DesignDocument, format: ExportFormat, scale: CGFloat) -> Data? {
        // Drain temporary AppKit and encoder objects between files in a batch.
        RenderStack.run { autoreleasepool { encode(ids: ids, document: doc, format: format, scale: scale) } }
    }

    private static func encode(ids: [UUID], document doc: DesignDocument, format: ExportFormat, scale: CGFloat) -> Data? {
        switch format {
        case .svg:
            return SVGExporter.svg(ids: ids, document: doc).data(using: .utf8)
        case .pdf:
            return pdf(ids: ids, document: doc)
        case .png, .jpg, .heic, .tiff:
            let bg: RGBA? = (format == .jpg) ? .white : nil
            guard let image = image(ids: ids, document: doc, scale: scale, background: bg) else { return nil }
            let type: UTType = format == .png ? .png : format == .jpg ? .jpeg : format == .heic ? .heic : .tiff
            var props: [CFString: Any] = [:]
            if format == .jpg || format == .heic { props[kCGImageDestinationLossyCompressionQuality] = 0.92 }
            // Record the pixel density so 2× exports open at the right size.
            props[kCGImagePropertyDPIWidth] = 72 * scale
            props[kCGImagePropertyDPIHeight] = 72 * scale
            func write(_ destination: CGImageDestination?) -> Bool {
                guard let destination else { return false }
                CGImageDestinationAddImage(destination, image, props as CFDictionary)
                return CGImageDestinationFinalize(destination)
            }

            // Large in-memory ImageIO destinations can leave substantial allocations
            // behind after each export. Map the finished file and unlink it immediately.
            let identifier = type.identifier as CFString
            if image.width * image.height >= 1_048_576 {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: url) }
                if write(CGImageDestinationCreateWithURL(url as CFURL, identifier, 1, nil)),
                   let result = try? Data(contentsOf: url, options: .mappedIfSafe) { return result }
            }
            // Small images and systems without writable temporary storage.
            let out = NSMutableData()
            guard write(CGImageDestinationCreateWithData(out, identifier, 1, nil)) else { return nil }
            return out as Data
        }
    }

    static func pdf(ids: [UUID], document doc: DesignDocument) -> Data? {
        guard let b = bounds(ids, in: doc) else { return nil }
        let out = NSMutableData()
        var box = CGRect(origin: .zero, size: b.size)
        guard let consumer = CGDataConsumer(data: out), let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        ctx.beginPDFPage(nil)
        ctx.translateBy(x: 0, y: b.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.translateBy(x: -b.minX, y: -b.minY)
        var renderer = Renderer(document: doc, shadowScale: 1)
        // A PDF page cannot erase what is under a frosted layer, so its backdrop is opaque white.
        // Blurred layers become bitmaps; 3 pixels per point keeps sharp content inside them crisp.
        renderer.blur = BlurOptions(base: .white, resolution: 3, vector: true)
        renderer.drawNodes(doc.sortedByZ(ids), in: ctx)
        ctx.endPDFPage()
        ctx.closePDF()
        return out as Data
    }

    static func fileName(for node: Node?, setting: ExportSetting) -> String {
        let base = (node?.name ?? "Export").replacingOccurrences(of: "/", with: "-")
        let scaleSuffix = setting.format.isRaster && setting.scale != 1 ? "@\(formatNumber(setting.scale))x" : ""
        return base + setting.suffix + scaleSuffix + "." + setting.format.fileExtension
    }

    struct Job: Sendable {
        var ids: [UUID]
        /// The layer the file is named after.
        var node: Node?
        var setting: ExportSetting
    }

    private struct Failure: LocalizedError {
        var names: [String]
        var reason: String?
        var errorDescription: String? {
            names.count == 1 ? "“\(names[0])” couldn’t be exported." : "\(names.count) files couldn’t be exported."
        }
        var recoverySuggestion: String? { reason }
    }

    /// Names for files going into one folder, numbered where two would be the same. The disk
    /// usually ignores case, so names that differ only by case are the same too.
    static func fileNames(for jobs: [Job]) -> [String] {
        var used = Set<String>()
        return jobs.map { job in
            let name = fileName(for: job.node, setting: job.setting) as NSString
            var candidate = name as String
            var n = 2
            while !used.insert(candidate.lowercased()).inserted {
                candidate = "\(name.deletingPathExtension) \(n).\(name.pathExtension)"
                n += 1
            }
            return candidate
        }
    }

    /// Draws each job and writes it to its place; throws after trying them all if any failed.
    /// `progress` hears how many are done, on whichever thread draws them.
    static func write(_ jobs: [(job: Job, url: URL)], document doc: DesignDocument, progress: (Int) -> Void = { _ in }) throws {
        var failed: [String] = []
        var reason: String?
        for (i, (job, url)) in jobs.enumerated() {
            defer { progress(i + 1) }
            do {
                guard let data = data(ids: job.ids, document: doc, format: job.setting.format, scale: job.setting.scale) else {
                    failed.append(url.lastPathComponent)
                    reason = reason ?? "It is empty, or too large at this scale."
                    continue
                }
                try data.write(to: url, options: .atomic)
            } catch {
                failed.append(url.lastPathComponent)
                reason = reason ?? error.localizedDescription
            }
        }
        if !failed.isEmpty { throw Failure(names: failed, reason: reason) }
    }

    /// Writes the files in the background. The notice waits a moment: most exports are done
    /// before anyone could read that they are going on.
    @MainActor
    static func export(_ files: [(job: Job, url: URL)], document doc: DesignDocument, editor: Editor, noticeAfter delay: Double = 0.25) async throws {
        let title = files.count == 1 ? files[0].url.lastPathComponent : "\(files.count) files"
        let (steps, step) = AsyncStream.makeStream(of: Int.self)
        let waiting = Task { [weak editor] () -> UUID? in
            try await Task.sleep(for: .seconds(delay))
            let id = editor?.showNotice("Exporting \(title)…", isProgress: true)
            guard files.count > 1, let id else { return id }
            for await done in steps where done < files.count {
                // Something else may have been said since.
                if editor?.notice?.id == id { editor?.notice?.detail = "\(done) of \(files.count) done" }
            }
            return id
        }
        let result = await Task.detached(priority: .userInitiated) {
            Result { try write(files, document: doc) { step.yield($0) } }
        }.value
        step.finish()
        waiting.cancel()
        let shown = try? await waiting.value
        do { try result.get() } catch {
            if let shown, editor.notice?.id == shown { editor.dismissNotice() }
            throw error
        }
        let bytes = files.reduce(0) { $0 + ((try? $1.url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
        editor.showNotice("Exported \(title)", detail: Int64(bytes).formatted(.byteCount(style: .file)), files: files.map(\.url))
    }

    /// Exports each node with each of its settings. One file → save panel; many → folder.
    /// Drawing and writing happen in the background, so the canvas stays usable meanwhile, and
    /// a notice over it tells how it goes.
    @MainActor
    static func run(_ jobs: [Job], document doc: DesignDocument, editor: Editor, window: NSWindow?) {
        guard !jobs.isEmpty else { return }
        func start(_ files: [(job: Job, url: URL)]) {
            Task {
                do {
                    try await export(files, document: doc, editor: editor)
                } catch {
                    if let window, window.isVisible { _ = await NSAlert(error: error).beginSheetModal(for: window) } else { NSApp.presentError(error) }
                }
            }
        }
        if jobs.count == 1, let job = jobs.first {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = fileName(for: job.node, setting: job.setting)
            panel.allowedContentTypes = [UTType(filenameExtension: job.setting.format.fileExtension) ?? .data]
            panel.canCreateDirectories = true
            let handler: (NSApplication.ModalResponse) -> Void = { response in
                if response == .OK, let url = panel.url { start([(job, url)]) }
            }
            if let window { panel.beginSheetModal(for: window, completionHandler: handler) } else { handler(panel.runModal()) }
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export"
        panel.message = "Choose a folder for \(jobs.count) files"
        let handler: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let folder = panel.url else { return }
            start(zip(jobs, fileNames(for: jobs)).map { ($0, folder.appendingPathComponent($1)) })
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: handler) } else { handler(panel.runModal()) }
    }
}

nonisolated extension NSImage {
    var pngData: Data? {
        guard let tiff = tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}
