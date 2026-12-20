import AppKit
import QuartzCore
import Metal

/// A transparent AppKit plane for handles, snap lines and other transient UI.
/// It never receives mouse events. Inline text editors sit above it.
final class CanvasOverlay: NSView {
    weak var canvas: CanvasView?
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let canvas else { return }
        ctx.clear(dirtyRect)
        if !canvas.surface.presenting { canvas.drawQuartz(dirtyRect, in: ctx) }
        canvas.drawInteraction(in: ctx)
    }
}

final class CanvasSurface {
    private struct State: Equatable {
        var camera: Camera
        var size: CGSize
        var backing: CGFloat
        var background: RGBA
        var hidden: UUID?
        var lifted: Set<UUID>
        var liftedArea: CGRect?
        var page: UUID
    }
    private let metal = CAMetalLayer()
    private var preview: MetalPreview?
    private var last: State?
    // The overlay and the background have to switch ownership of the dragged
    // pixels in the same transaction, including the first frame after mouse-up.
    private(set) var displayedDrag: DragPreview?
    private(set) var displayedOffset: CGPoint = .zero
    private var idle: Task<Void, Never>?
    private var pressure: DispatchSourceMemoryPressure?
    private var dirty = true
    private var refine = false
    /// Tiles are still being filled in after the last frame; come back quickly.
    private var filling = false
    /// Seconds a frame may spend drawing new tiles while the camera moves, and at rest. A
    /// moving frame stretches what is cached instead (see `MetalPreview.encode`).
    private static let movingBudget = 0.006
    private static let restingBudget = 0.008
    private(set) var presenting = false
    var hasMissingTiles: Bool { preview?.incomplete == true }
    var statistics: MetalPreview.Stats? { preview?.stats }
    private let overlay = CanvasOverlay()

    func install(in canvas: CanvasView) {
        overlay.canvas = canvas
        overlay.frame = canvas.bounds
        overlay.autoresizingMask = [.width, .height]
        overlay.wantsLayer = true
        canvas.addSubview(overlay)
        guard ProcessInfo.processInfo.environment["DESIGNER_QUARTZ"] != "1",
              let renderer = MetalPreview() else { return }
        preview = renderer
        renderer.onTileReady = { [weak self, weak canvas] in
            self?.dirty = true
            canvas?.needsDisplay = true
        }
        renderer.onPhotoReady = { [weak self, weak canvas] region in
            self?.invalidate([region])
            canvas?.needsDisplay = true
        }
        metal.device = renderer.device
        metal.pixelFormat = .bgra8Unorm
        metal.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metal.isOpaque = true
        metal.presentsWithTransaction = true
        metal.isHidden = true
        canvas.layer?.insertSublayer(metal, at: 0)
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in self?.purge() }
        source.resume()
        pressure = source
    }

    func purge() {
        displayedDrag = nil
        idle?.cancel()
        if let editor = overlay.canvas?.editor {
            editor.previewPaths.purge()
            for ref in editor.document.assets.keys { ImageCache.remove(ref) }
        }
        preview?.purge()
        dirty = true
    }

    func invalidate(_ regions: [CGRect]?) {
        guard regions?.isEmpty != true else { return }
        var regions = regions
        if regions != nil, let reach = overlay.canvas?.editor.sceneIndex.blurReach, reach > 0 {
            regions = regions?.map { $0.insetBy(dx: -reach, dy: -reach) }
        }
        preview?.invalidate(regions)
        dirty = true
        idle?.cancel()
    }

    private func frame(_ canvas: CanvasView, _ state: State) -> PreviewFrame {
        let e = canvas.editor
        return PreviewFrame(document: e.document, page: e.pageIndex, index: e.sceneIndex, paths: e.previewPaths,
                            hidden: state.hidden, background: state.background, origin: state.camera.origin,
                            pixelsPerPoint: state.camera.zoom * state.backing, viewport: state.size, lifted: state.lifted)
    }

    func display(_ canvas: CanvasView) {
        overlay.needsDisplay = true
        guard let preview, let window = canvas.window, !canvas.bounds.isEmpty else { return }
        let backing = window.backingScaleFactor
        // Outline mode and pixel preview are drawn by Quartz on the overlay; the tiles sit out.
        if canvas.editor.viewMode.bypassesMetal(zoom: canvas.editor.camera.zoom, backing: backing) {
            idle?.cancel()
            metal.isHidden = true
            presenting = false
            dirty = true
            return
        }
        let size = CGSize(width: ceil(canvas.bounds.width * backing), height: ceil(canvas.bounds.height * backing))
        let bg = RGBA(nsColor: NSColor(cgColor: canvas.canvasBackground) ?? .white)
        let previewDrag = canvas.dragPreview.flatMap { $0.image == nil ? nil : $0 }
        if let previewDrag, displayedDrag === previewDrag { displayedOffset = canvas.dragOffset }
        let state = State(camera: canvas.editor.camera, size: size, backing: backing, background: bg,
                          hidden: canvas.textEditingID, lifted: previewDrag?.ids ?? [],
                          liftedArea: previewDrag?.area, page: canvas.editor.currentPageID)
        if last?.lifted != state.lifted {
            let affected = [last?.liftedArea, state.liftedArea].compactMap { $0 }
            if !affected.isEmpty { invalidate(affected) }
        }
        guard dirty || refine || state != last else { return }
        idle?.cancel()
        let settle = refine || last == nil || last?.backing != backing || last?.page != state.page
        let moving = !settle && last?.camera != state.camera
        refine = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        metal.frame = canvas.bounds
        metal.contentsScale = backing
        if metal.drawableSize != size { metal.drawableSize = size }
        metal.isHidden = false
        guard let drawable = metal.nextDrawable(), let command = preview.queue.makeCommandBuffer(),
              preview.encode(frame(canvas, state), into: drawable.texture, command: command, settled: settle,
                             budget: moving ? Self.movingBudget : Self.restingBudget) else {
            metal.isHidden = true
            presenting = false
            dirty = true
            return
        }
        command.addCompletedHandler { [weak self] buffer in
            guard buffer.status == .error else { return }
            DispatchQueue.main.async {
                self?.preview = nil
                self?.metal.isHidden = true
                self?.presenting = false
                self?.overlay.needsDisplay = true
            }
        }
        // Present in the same transaction as the overlay, without waiting for GPU completion.
        command.commit()
        command.waitUntilScheduled()
        drawable.present()
        if !preview.holdingPreviousFrame {
            displayedDrag = previewDrag
            displayedOffset = canvas.dragOffset
        }
        presenting = true
        dirty = false
        last = state
        let quick = filling && !moving
        idle = Task { [weak self, weak canvas] in
            // Wait for the camera to rest; keep filling straight away once it has.
            try? await Task.sleep(for: .milliseconds(quick ? 1 : 110))
            guard !Task.isCancelled, let self, let canvas, canvas.window != nil else { return }
            if !preview.isAtScale(state.camera.zoom * backing) {
                // Switch to the exact resolution now: what isn't drawn yet is stood in for by
                // the level on screen, and sharpens tile by tile below.
                self.refine = true
                self.filling = true
                canvas.needsDisplay = true
                return
            }
            self.filling = false
            // Worker completion requests display. Never poll or draw Quartz tiles here.
            if preview.fillMissing(self.frame(canvas, state)) || preview.incomplete { return }
            while !Task.isCancelled && !self.dirty && self.last == state &&
                  canvas.window?.occlusionState.contains(.visible) == true &&
                  preview.prefetch(self.frame(canvas, state)) {
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
    }
}
