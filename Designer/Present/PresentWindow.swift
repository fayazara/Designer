import AppKit
import QuartzCore

/// The Present window: one window on a prototype, closed by Esc.
final class PresentController: NSObject, NSWindowDelegate {
    static let defaultBackground = RGBA(0.11, 0.11, 0.12)

    let session: PrototypeSession
    let window: NSWindow
    let view: PresentView
    var onClose: (() -> Void)?
    private var closed = false

    init(session: PrototypeSession, background: RGBA) {
        self.session = session
        view = PresentView(session: session, background: background)
        let size = Self.initialContentSize(for: session)
        window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        super.init()
        window.contentView = view
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenPrimary]
        window.contentMinSize = NSSize(width: 240, height: 200)
        window.delegate = self
        window.center()
        view.onEscape = { [weak self] in self?.close() }
        view.onTitle = { [weak self] in self?.window.title = $0 }
        window.title = session.doc.nodes[session.current]?.name ?? "Present"
    }

    private static func initialContentSize(for session: PrototypeSession) -> NSSize {
        let frame = session.doc.nodes[session.start]?.aabb.size ?? CGSize(width: 800, height: 600)
        let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1440, height: 900)
        let maxW = screen.width * 0.9, maxH = screen.height * 0.9 - 28
        let w = min(max(frame.width + 96, 480), maxW)
        let h = min(max(frame.height + 96, 360), maxH)
        return NSSize(width: w, height: h)
    }

    func show() {
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
    }

    func close() {
        guard !closed else { return }
        window.close()
    }

    func windowWillClose(_ notification: Notification) {
        guard !closed else { return }
        closed = true
        view.shutDown()
        onClose?()
    }

    func windowDidEndLiveResize(_ notification: Notification) { view.sizeChanged() }
    func windowDidChangeBackingProperties(_ notification: Notification) { view.sizeChanged() }
}

// MARK: - Layers of one frame

/// A frame as layers: one image, or, for a scrolling frame, the fixed chrome plus a content
/// layer that moves inside a clip. Geometry is in the stage's space: origin bottom-left, in
/// the frame's design units.
final class ScreenLayer {
    let frame: UUID
    let size: CGSize
    let root = CALayer()
    private(set) var content: CALayer?
    var region: CGRect = .zero
    var origin: CGPoint = .zero

    init(frame: UUID, size: CGSize) {
        self.frame = frame
        self.size = size
        root.anchorPoint = .zero
        root.bounds = CGRect(origin: .zero, size: size)
    }

    func install(_ images: FrameImages, cornerRadius: CGFloat, offset: CGPoint) {
        root.contents = images.base
        root.contentsGravity = .resize
        guard let image = images.content else { return }
        let clip = CALayer()
        clip.anchorPoint = .zero
        clip.bounds = root.bounds
        clip.masksToBounds = true
        clip.cornerRadius = cornerRadius
        let layer = CALayer()
        layer.anchorPoint = .zero
        layer.bounds = CGRect(origin: .zero, size: images.region.size)
        layer.contents = image
        layer.contentsGravity = .resize
        clip.addSublayer(layer)
        root.addSublayer(clip)
        content = layer
        region = images.region
        place(offset: offset)
    }

    /// Positions the scrolling content for `offset` (how far it has moved up and left).
    func place(offset: CGPoint) {
        guard let content else { return }
        let rx = region.minX - origin.x - offset.x
        let ry = region.minY - origin.y - offset.y
        content.position = CGPoint(x: rx, y: size.height - ry - region.height)
    }
}

/// An open overlay: its screen and the dimming layer behind it.
final class OverlayLayer {
    let entry: OverlayEntry
    var screen: ScreenLayer
    let dim = CALayer()
    /// Top-left of the overlay in the base frame's design coordinates.
    let origin: CGPoint

    init(entry: OverlayEntry, screen: ScreenLayer, origin: CGPoint) {
        self.entry = entry
        self.screen = screen
        self.origin = origin
    }

    var rect: CGRect { CGRect(origin: origin, size: screen.size) }
}

struct FrameImages {
    var base: CGImage?
    var content: CGImage?
    var region: CGRect = .zero
}

/// Rendered frames, kept so navigating back and forth never repaints.
final class ImageStore {
    private struct Key: Hashable {
        var frame: UUID
        var revision: Int
        var scale: Int
    }
    private var images: [Key: FrameImages] = [:]
    private var order: [Key] = []
    private let capacity = 24

    static func scaleKey(_ pixelScale: CGFloat) -> Int { Int((pixelScale * 8).rounded(.up)) }

    func has(_ frame: UUID, revision: Int, pixelScale: CGFloat) -> Bool {
        images[Key(frame: frame, revision: revision, scale: Self.scaleKey(pixelScale))] != nil
    }

    func images(for frame: UUID, doc: DesignDocument, revision: Int, pixelScale: CGFloat) -> FrameImages {
        let key = Key(frame: frame, revision: revision, scale: Self.scaleKey(pixelScale))
        if let hit = images[key] {
            order.removeAll { $0 == key }
            order.append(key)
            return hit
        }
        let scale = CGFloat(key.scale) / 8
        var out = FrameImages()
        if ScrollBounds.of(frame, in: doc).isScrollable {
            out.base = PresentRenderer.scrollChrome(doc, frame: frame, scale: scale)
            out.region = PresentRenderer.contentRegion(doc, frame: frame)
            out.content = PresentRenderer.scrollContent(doc, frame: frame, region: out.region, scale: scale)
        } else {
            out.base = PresentRenderer.frameImage(doc, frame: frame, scale: scale)
        }
        images[key] = out
        order.append(key)
        while order.count > capacity { images[order.removeFirst()] = nil }
        return out
    }

    func removeAll() { images = [:]; order = [] }
}

// MARK: - View

final class PresentView: NSView {
    let session: PrototypeSession
    var onEscape: (() -> Void)?
    var onTitle: ((String) -> Void)?

    let stage = CALayer()
    var currentScreen: ScreenLayer?
    var overlays: [OverlayLayer] = []
    var stageSize = CGSize(width: 1, height: 1)
    var fit: CGFloat = 1
    let store = ImageStore()
    var timers: [UUID: [Timer]] = [:]
    var hover: [UUID] = []
    var pressed: [UUID] = []
    /// Finishes an animation that is still running (called before the next change).
    var settle: (() -> Void)?
    private var prefetchQueue: [UUID] = []
    private var isShutDown = false

    init(session: PrototypeSession, background: RGBA) {
        self.session = session
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = background.cgColor
        stage.masksToBounds = true
        layer?.addSublayer(stage)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Layout

    var backing: CGFloat { window?.backingScaleFactor ?? 2 }

    func fitScale(for size: CGSize) -> CGFloat {
        guard bounds.width > 0, bounds.height > 0, size.width > 0, size.height > 0 else { return 1 }
        return clamp(min(bounds.width / size.width, bounds.height / size.height), 0.05, 3)
    }

    func pixelScale(for size: CGSize) -> CGFloat { fitScale(for: size) * backing }

    func noActions(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }

    /// Fits the stage to the frame being shown.
    func layoutStage() {
        guard let f = session.doc.nodes[session.current] else { return }
        stageSize = f.aabb.size
        fit = fitScale(for: stageSize)
        noActions {
            stage.bounds = CGRect(origin: .zero, size: stageSize)
            stage.position = CGPoint(x: bounds.midX, y: bounds.midY)
            stage.setAffineTransform(CGAffineTransform(scaleX: fit, y: fit))
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, currentScreen == nil else { return }
        rebuild()
        scheduleTimers(for: session.current)
        prefetch()
        window?.makeFirstResponder(self)
    }

    override func layout() {
        super.layout()
        layoutStage()
    }

    /// The window changed size or screen: repaint at the new scale.
    func sizeChanged() {
        guard window != nil, !isShutDown else { return }
        rebuild()
        prefetch()
    }

    /// Rebuilds every layer from the session state, without animation.
    func rebuild() {
        finishAnimation()
        layoutStage()
        noActions {
            for l in stage.sublayers ?? [] { l.removeFromSuperlayer() }
            let screen = makeScreen(session.current, pixelScale: pixelScale(for: stageSize))
            screen.root.frame = caRect(CGRect(origin: .zero, size: screen.size))
            stage.addSublayer(screen.root)
            currentScreen = screen
            overlays = []
            for entry in session.overlays { addOverlay(entry, animated: false) }
        }
        onTitle?(session.doc.nodes[session.current]?.name ?? "Present")
    }

    /// A rectangle in the stage's design space (y down) as a layer frame (y up).
    func caRect(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: stageSize.height - r.maxY, width: r.width, height: r.height)
    }

    func makeScreen(_ frame: UUID, pixelScale: CGFloat, doc: DesignDocument? = nil, offset: CGPoint? = nil) -> ScreenLayer {
        let doc = doc ?? session.doc
        guard let f = doc.nodes[frame] else { return ScreenLayer(frame: frame, size: .zero) }
        let screen = ScreenLayer(frame: frame, size: f.aabb.size)
        screen.origin = f.aabb.origin
        let images = store.images(for: frame, doc: doc, revision: session.revision(of: frame), pixelScale: pixelScale)
        screen.install(images, cornerRadius: CGFloat(f.cornerRadius), offset: offset ?? session.offset(of: frame))
        return screen
    }

    @discardableResult
    func addOverlay(_ entry: OverlayEntry, animated: Bool) -> OverlayLayer {
        let screen = makeScreen(entry.frame, pixelScale: pixelScale(for: stageSize))
        let origin = entry.settings.origin(overlay: screen.size, base: stageSize)
        let overlay = OverlayLayer(entry: entry, screen: screen, origin: origin)
        overlay.dim.anchorPoint = .zero
        overlay.dim.frame = CGRect(origin: .zero, size: stageSize)
        overlay.dim.backgroundColor = CGColor(gray: 0, alpha: 1)
        overlay.dim.opacity = Float(clamp(entry.settings.backgroundDim, 0, 1))
        screen.root.frame = caRect(overlay.rect)
        stage.addSublayer(overlay.dim)
        stage.addSublayer(screen.root)
        overlays.append(overlay)
        return overlay
    }

    // MARK: Hit testing

    /// A view point in the stage's design space (y down), or nil outside the stage.
    func designPoint(_ viewPoint: CGPoint) -> CGPoint? {
        let cx = bounds.midX, cy = bounds.midY
        let x = (viewPoint.x - cx) / fit + stageSize.width / 2
        let yUp = (viewPoint.y - cy) / fit + stageSize.height / 2
        let p = CGPoint(x: x, y: stageSize.height - yUp)
        return CGRect(origin: .zero, size: stageSize).contains(p) ? p : nil
    }

    struct Hit {
        var chain: [UUID] = []
        /// The pointer is over an overlay (even where it is empty), which shields what is below.
        var overlay: OverlayLayer?
        /// Overlays are open and the pointer is outside the top one.
        var outsideOverlay = false
        /// The frame whose content the pointer is over, for scrolling.
        var frame: UUID?
    }

    func hit(at design: CGPoint?) -> Hit {
        guard let design else { return Hit(outsideOverlay: !overlays.isEmpty) }
        if let top = overlays.last {
            if top.rect.contains(design), let f = session.doc.nodes[top.entry.frame] {
                let local = CGPoint(x: design.x - top.origin.x + f.x, y: design.y - top.origin.y + f.y)
                let chain = PrototypeHitTest.chain(at: local, frame: top.entry.frame, scroll: session.offset(of: top.entry.frame), in: session.doc)
                return Hit(chain: chain, overlay: top, outsideOverlay: false, frame: top.entry.frame)
            }
            return Hit(outsideOverlay: true)
        }
        guard let f = session.doc.nodes[session.current] else { return Hit() }
        let page = CGPoint(x: design.x + f.x, y: design.y + f.y)
        let chain = PrototypeHitTest.chain(at: page, frame: session.current, scroll: session.offset(of: session.current), in: session.doc)
        return Hit(chain: chain, frame: session.current)
    }

    // MARK: Mouse

    private func point(_ event: NSEvent) -> CGPoint? { designPoint(convert(event.locationInWindow, from: nil)) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) { updateHover(point(event)) }
    override func mouseExited(with event: NSEvent) { updateHover(nil) }
    override func mouseDragged(with event: NSEvent) { updateHover(point(event), pressing: true) }

    func updateHover(_ p: CGPoint?, pressing: Bool = false) {
        var chain = hit(at: p).chain
        // A variant change swaps layers under the pointer, so look again until things settle.
        for _ in 0..<4 where chain != hover {
            let old = hover
            hover = chain
            let effects = session.hoverChanged(from: old, to: chain)
            if effects.isEmpty { break }
            apply(effects)
            chain = hit(at: p).chain
        }
        (session.hasHotspot(chain: hover) ? NSCursor.pointingHand : NSCursor.arrow).set()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = point(event)
        let h = hit(at: p)
        if h.outsideOverlay {
            pressed = []
            apply(session.clickOutsideOverlay())
            return
        }
        pressed = h.chain
        apply(session.pressChanged(chain: h.chain, down: true))
    }

    override func mouseUp(with event: NSEvent) {
        let h = hit(at: point(event))
        let down = pressed
        pressed = []
        apply(session.pressChanged(chain: down, down: false))
        // A click needs the press and the release on the same layer (or one inside the other).
        guard let leaf = h.chain.last, let pressedLeaf = down.last, h.chain.contains(pressedLeaf) || down.contains(leaf) else { return }
        apply(session.fire(.onClick, chain: h.chain))
    }

    override func scrollWheel(with event: NSEvent) {
        guard let p = designPoint(convert(event.locationInWindow, from: nil)), let frame = hit(at: p).frame else { return }
        let k: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
        let delta = CGPoint(x: -event.scrollingDeltaX * k / fit, y: -event.scrollingDeltaY * k / fit)
        guard session.scrollBounds(of: frame).isScrollable else { return }
        let offset = session.scrollBy(delta, frame: frame)
        noActions { screen(for: frame)?.place(offset: offset) }
        updateHover(p)
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.isDisjoint(with: [.command, .control, .option]) else { super.keyDown(with: event); return }
        switch event.keyCode {
        case 53: onEscape?()
        case 123: apply(session.step(forward: false))
        case 124: apply(session.step(forward: true))
        default:
            if event.charactersIgnoringModifiers?.lowercased() == "r" { apply(session.restart()) } else { super.keyDown(with: event) }
        }
    }

    // MARK: Lookup

    func screen(for frame: UUID) -> ScreenLayer? {
        if let o = overlays.first(where: { $0.entry.frame == frame }) { return o.screen }
        return currentScreen?.frame == frame ? currentScreen : nil
    }

    // MARK: Timers and prefetching

    func scheduleTimers(for frame: UUID) {
        cancelTimers(for: frame)
        var list: [Timer] = []
        for (node, interaction) in session.delayed(in: frame) {
            let t = Timer(timeInterval: interaction.delayMilliseconds / 1000, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.isShutDown else { return }
                    guard self.session.current == frame || self.session.overlays.contains(where: { $0.frame == frame }) else { return }
                    self.apply(self.session.perform(interaction, from: node))
                }
            }
            RunLoop.main.add(t, forMode: .common)
            list.append(t)
        }
        timers[frame] = list
    }

    func cancelTimers(for frame: UUID) {
        timers[frame]?.forEach { $0.invalidate() }
        timers[frame] = nil
    }

    func cancelAllTimers() {
        for list in timers.values { list.forEach { $0.invalidate() } }
        timers = [:]
    }

    /// Frames the current one can lead to, rendered ahead of time one per run-loop turn.
    func prefetch() {
        var targets: [UUID] = []
        func collect(_ frame: UUID) {
            func walk(_ id: UUID) {
                for i in Prototype.effectiveInteractions(of: id, in: session.doc) {
                    if let t = i.target, i.action == .navigate || i.action == .openOverlay || i.action == .swapOverlay, session.isFrame(t) { targets.append(t) }
                }
                for c in session.doc.nodes[id]?.childIDs ?? [] { walk(c) }
            }
            walk(frame)
        }
        collect(session.current)
        for o in session.overlays { collect(o.frame) }
        targets += session.history.map(\.frame)
        var seen = Set<UUID>()
        prefetchQueue = targets.filter { seen.insert($0).inserted }
        pumpPrefetch()
    }

    private func pumpPrefetch() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isShutDown, !self.prefetchQueue.isEmpty else { return }
            let frame = self.prefetchQueue.removeFirst()
            if let f = self.session.doc.nodes[frame] {
                let scale = self.overlays.isEmpty && !self.session.overlays.isEmpty ? self.pixelScale(for: self.stageSize) : self.pixelScale(for: f.aabb.size)
                _ = self.store.images(for: frame, doc: self.session.doc, revision: self.session.revision(of: frame), pixelScale: scale)
            }
            self.pumpPrefetch()
        }
    }

    func shutDown() {
        isShutDown = true
        finishAnimation()
        cancelAllTimers()
        prefetchQueue = []
        store.removeAll()
        NSCursor.arrow.set()
    }
}
