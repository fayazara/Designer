import AppKit
import QuartzCore
import Metal

/// A transparent plane for handles, snap lines and other transient UI.
/// It never receives mouse events. Inline text editors sit above it.
final class CanvasOverlay: NSView {
    weak var canvas: CanvasView? { didSet { drawing.overlay = self } }
    private let drawing = Drawing()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        // The overlay is drawn again for every frame of a pan. AppKit would keep it in 16-bit
        // floats on a wide-gamut display, and swap buffers whenever only greys are showing; a
        // layer of its own stays in plain 8-bit colour.
        drawing.contentsFormat = .RGBA8Uint
        drawing.isOpaque = false
        drawing.needsDisplayOnBoundsChange = true
        drawing.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "contentsScale": NSNull()]
        layer?.addSublayer(drawing)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Draws everything again with the next frame.
    func redraw() {
        drawing.frame = bounds
        drawing.contentsScale = window?.backingScaleFactor ?? 2
        drawing.setNeedsDisplay()
    }

    /// Draws into a context whose y axis points down.
    func draw(in ctx: CGContext) {
        guard let canvas else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if !canvas.surface.presenting { canvas.drawQuartz(bounds, in: ctx) }
            canvas.drawInteraction(in: ctx)
        }
    }

    private final class Drawing: CALayer {
        weak var overlay: CanvasOverlay?
        override func draw(in ctx: CGContext) {
            ctx.saveGState()
            if ctx.ctm.d > 0 {
                ctx.translateBy(x: 0, y: bounds.height)
                ctx.scaleBy(x: 1, y: -1)
            }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            overlay?.draw(in: ctx)
            NSGraphicsContext.restoreGraphicsState()
            ctx.restoreGState()
        }
    }
}

/// Shows the page through `MetalPreview`, and decides when to draw: at once for anything the user
/// does, again as workers deliver tiles, and at the exact resolution once the camera rests.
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
        var dragged: [UUID]
        var edit: LiveScene.Edit
        var dragOffset: CGPoint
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
    /// Draw the next frame at the camera's exact resolution.
    private var refine = false
    private var lastMove: CFTimeInterval = 0
    private var gpuFailures = 0
    /// Without an end-of-gesture event (a mouse wheel), how long the camera must hold still
    /// before its exact resolution is worth drawing.
    private static let restDelay = 0.08
    /// Tiles nobody is waiting for are drawn only once everything has been quiet for a while.
    private static let prefetchDelay = 0.15
    /// Seconds a frame may spend preparing tiles on the main thread, while the camera moves and
    /// at rest. Workers draw the rest.
    private static let movingBudget = 0.004
    private static let restingBudget = 0.006
    private(set) var presenting = false
    var hasMissingTiles: Bool { preview?.incomplete == true }
    var statistics: MetalPreview.Stats? { preview?.stats }
    /// The tiles on screen match the camera's exact resolution.
    var isSharp: Bool {
        guard let last else { return false }
        return preview?.isAtScale(last.camera.zoom * last.backing) == true
    }
    /// What is edited is being stacked by the GPU rather than drawn into tiles.
    var showsLiveEdit: Bool { preview?.showsLive == true }
    /// Counts the times edited content reached the screen.
    var pictures: Int { preview?.pictures ?? 0 }
    private let overlay = CanvasOverlay()

    isolated deinit {
        idle?.cancel()
        pressure?.cancel()
    }

    func install(in canvas: CanvasView) {
        overlay.canvas = canvas
        overlay.frame = canvas.bounds
        overlay.autoresizingMask = [.width, .height]
        canvas.addSubview(overlay)
        guard ProcessInfo.processInfo.environment["DESIGNER_QUARTZ"] != "1", startPreview(canvas) else { return }
        metal.pixelFormat = .bgra8Unorm
        metal.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metal.isOpaque = true
        metal.presentsWithTransaction = true
        metal.isHidden = true
        canvas.layer?.insertSublayer(metal, at: 0)
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in self?.releaseMemory() }
        source.resume()
        pressure = source
    }

    private func startPreview(_ canvas: CanvasView) -> Bool {
        guard let renderer = MetalPreview() else { return false }
        renderer.onTileReady = { [weak self, weak canvas] in
            self?.dirty = true
            canvas?.needsDisplay = true
        }
        renderer.onPhotoReady = { [weak self, weak canvas] region in
            self?.invalidate([region])
            canvas?.needsDisplay = true
        }
        metal.device = renderer.device
        preview = renderer
        last = nil
        dirty = true
        return true
    }

    /// The canvas left its window: keep nothing.
    func purge() {
        displayedDrag = nil
        idle?.cancel()
        releaseDecodedContent()
        preview?.purge()
        dirty = true
    }

    /// The system is short of memory: give back what isn't on screen.
    private func releaseMemory() {
        idle?.cancel()
        releaseDecodedContent()
        preview?.releaseMemory()
    }

    private func releaseDecodedContent() {
        guard let editor = overlay.canvas?.editor else { return }
        editor.previewPaths.purge()
        for ref in editor.document.assets.keys { ImageCache.remove(ref) }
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

    /// The fingers lifted or an animation arrived: no need to wait before sharpening.
    func cameraDidRest() {
        guard let last, let canvas = overlay.canvas,
              preview?.isAtScale(canvas.editor.camera.zoom * last.backing) == false else { return }
        refine = true
        canvas.needsDisplay = true
    }

    private func frame(_ canvas: CanvasView, _ state: State) -> PreviewFrame {
        let e = canvas.editor
        return PreviewFrame(document: e.document, page: e.pageIndex, index: e.sceneIndex, paths: e.previewPaths,
                            hidden: state.hidden, background: state.background, origin: state.camera.origin,
                            pixelsPerPoint: state.camera.zoom * state.backing, viewport: state.size, lifted: state.lifted,
                            drag: state.lifted.isEmpty ? nil : Self.lifting(canvas), dragged: state.dragged, edit: state.edit, dragOffset: state.dragOffset)
    }

    /// The drag whose layers the overlay can already show.
    private static func lifting(_ canvas: CanvasView) -> DragPreview? {
        canvas.dragPreview.flatMap { $0.image == nil ? nil : $0 }
    }

    func display(_ canvas: CanvasView) {
        overlay.redraw()
        guard let preview, let window = canvas.window, !canvas.bounds.isEmpty else { return }
        let backing = window.backingScaleFactor
        // Outline mode and pixel preview are drawn by Quartz on the overlay; the tiles sit out.
        if canvas.editor.viewMode.bypassesMetal(zoom: canvas.editor.camera.zoom, backing: backing) {
            yieldToQuartz()
            return
        }
        let size = CGSize(width: ceil(canvas.bounds.width * backing), height: ceil(canvas.bounds.height * backing))
        let bg = RGBA(nsColor: NSColor(cgColor: canvas.canvasBackground) ?? .white)
        var state = State(camera: canvas.editor.camera, size: size, backing: backing, background: bg,
                          hidden: canvas.textEditingID, lifted: [], liftedArea: nil, page: canvas.editor.currentPageID,
                          dragged: canvas.editedLayers.ids, edit: canvas.editedLayers.edit, dragOffset: canvas.dragOffset)
        // The GPU stacks what is dragged between its neighbours. Where it can't, the overlay
        // shows the layers of a large document, on top of everything.
        if state.dragged.isEmpty {
            if last?.dragged.isEmpty == false { preview.endDrag() }
        } else {
            preview.prepareDrag(frame(canvas, state))
        }
        let drag = !state.dragged.isEmpty && preview.handlesDrag(frame(canvas, state)) ? nil : Self.lifting(canvas)
        if let drag, displayedDrag === drag { displayedOffset = canvas.dragOffset }
        state.lifted = drag?.ids ?? []
        state.liftedArea = drag?.area
        if last?.lifted != state.lifted {
            let affected = [last?.liftedArea, state.liftedArea].compactMap { $0 }
            if !affected.isEmpty { invalidate(affected) }
        }
        guard dirty || refine || state != last else { return }
        idle?.cancel()
        let moved = last != nil && last?.camera != state.camera
        let settle = refine || last == nil || last?.backing != backing || last?.page != state.page
        if moved { lastMove = CACurrentMediaTime() }
        refine = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        metal.frame = canvas.bounds
        metal.contentsScale = backing
        if metal.drawableSize != size { metal.drawableSize = size }
        guard let drawable = metal.nextDrawable(), let command = preview.queue.makeCommandBuffer() else {
            // The GPU is behind or the display is changing. What is on screen is still right for
            // the previous frame, and redrawing a big page with Quartz would only add to it.
            dirty = true
            refine = refine || settle
            retry(canvas)
            return
        }
        guard preview.encode(frame(canvas, state), into: drawable.texture, command: command, settled: settle,
                             budget: moved && !settle ? Self.movingBudget : Self.restingBudget) else {
            yieldToQuartz()
            return
        }
        command.addCompletedHandler { [weak self, weak canvas] buffer in
            guard buffer.status == .error else { return }
            DispatchQueue.main.async {
                guard let self, let canvas else { return }
                self.recover(canvas)
            }
        }
        metal.isHidden = false
        // Present in the same transaction as the overlay, without waiting for GPU completion.
        command.commit()
        command.waitUntilScheduled()
        drawable.present()
        displayedDrag = preview.shownDrag as? DragPreview
        if displayedDrag != nil, displayedDrag === drag { displayedOffset = canvas.dragOffset }
        presenting = true
        dirty = false
        last = state
        scheduleIdleWork(canvas, state)
    }

    private func yieldToQuartz() {
        idle?.cancel()
        metal.isHidden = true
        presenting = false
        displayedDrag = nil
        dirty = true
    }

    private func retry(_ canvas: CanvasView) {
        idle = Task { [weak canvas] in
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled else { return }
            canvas?.needsDisplay = true
        }
    }

    /// The GPU reported an error, for example after a reset: start over with fresh textures, and
    /// leave the canvas to Quartz only if that keeps happening.
    private func recover(_ canvas: CanvasView) {
        gpuFailures += 1
        idle?.cancel()
        displayedDrag = nil
        if gpuFailures > 3 || !startPreview(canvas) {
            preview = nil
            metal.isHidden = true
            presenting = false
            overlay.redraw()
        }
        canvas.needsDisplay = true
    }

    /// Sharpens once the camera rests, then draws ahead. Finished tiles ask for display on their
    /// own, so nothing here polls for them.
    private func scheduleIdleWork(_ canvas: CanvasView, _ state: State) {
        guard let preview else { return }
        idle = Task { [weak self, weak canvas] in
            if !preview.isAtScale(state.camera.zoom * state.backing) {
                let rest = (self?.lastMove ?? 0) + Self.restDelay - CACurrentMediaTime()
                try? await Task.sleep(for: .seconds(max(rest, 0)))
                guard !Task.isCancelled else { return }
                self?.refine = true
                canvas?.needsDisplay = true
                return
            }
            if preview.incomplete { return }
            try? await Task.sleep(for: .seconds(Self.prefetchDelay))
            while !Task.isCancelled, let self, let canvas, !self.dirty, self.last == state,
                  canvas.window?.occlusionState.contains(.visible) == true,
                  preview.prefetch(self.frame(canvas, state)) {
                try? await Task.sleep(for: .milliseconds(12))
            }
        }
    }
}
