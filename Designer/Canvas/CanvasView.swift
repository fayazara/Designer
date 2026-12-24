import AppKit
import QuartzCore

/// Selection frame used for handles: a (possibly rotated) box described in page space.
struct SelectionFrame {
    var center: CGPoint
    var size: CGSize
    var rotation: CGFloat  // radians

    func toPage(_ local: CGPoint) -> CGPoint { local.rotated(by: rotation) + center }
    func toLocal(_ page: CGPoint) -> CGPoint { (page - center).rotated(by: -rotation) }
    var corners: [CGPoint] {
        let w = size.width / 2, h = size.height / 2
        return [CGPoint(x: -w, y: -h), CGPoint(x: w, y: -h), CGPoint(x: w, y: h), CGPoint(x: -w, y: h)].map(toPage)
    }
    var aabb: CGRect { CGRect(points: corners) }
}

enum Handle: Equatable {
    case resize(x: Int, y: Int)  // -1, 0, 1 per axis
    case rotate(x: Int, y: Int)

    func local(in size: CGSize) -> CGPoint {
        switch self {
        case let .resize(x, y), let .rotate(x, y):
            CGPoint(x: CGFloat(x) * size.width / 2, y: CGFloat(y) * size.height / 2)
        }
    }
}



struct PenState {
    var points: [PathPoint] = []
    var closed = false
    var draggingHandle = false
    var originalIncoming: CGPoint?
    var parent: UUID?
}

enum CanvasGesture {
    case idle
    case panning(last: CGPoint)
    case pointing(start: CGPoint, startScreen: CGPoint, hit: UUID?, wasSelected: Bool, shift: Bool, alt: Bool)
    case translating(TranslateState)
    case marquee(start: CGPoint, base: Set<UUID>, context: UUID?)
    case resizing(ResizeState)
    case rotating(RotateState)
    case creating(CreateState)
    case pencil
    case pathPoint(PathDragState)
    case pathBend(PathBendState)
    /// Dragging a selection rectangle over a path's anchors in vector edit mode.
    case pathMarquee(PathMarqueeState)
    case penHandle
    /// Dragging one of an ellipse's arc handles (start, sweep, ratio).
    case arc(ArcDragState)
    /// Dragging a handle or stop of the gradient being edited.
    case gradient(GradientDragState)

    struct TranslateState {
        var start: CGPoint
        var applied: CGPoint = .zero
        var ids: [UUID]
        var startBox: CGRect
        var snap: SnapEngine
        var preview: DragPreview? = nil
    }

    struct ResizeState {
        var handle: Handle
        var frame: SelectionFrame
        var grab: CGPoint
        var ids: [UUID]
        var single: UUID?
        var originals: [UUID: Node]
        var snap: SnapEngine
        var lockAspect: Bool
    }

    struct RotateState {
        var pivot: CGPoint
        var startAngle: CGFloat
        var base: Double
        /// Direction of the grabbed corner in the frame's unrotated space.
        var cornerAngle: CGFloat
        var delta: Double = 0
        var ids: [UUID]
        var originals: [UUID: Node]
    }

    struct CreateState {
        var kind: NodeKind
        var start: CGPoint
        var startScreen: CGPoint
        var nodeID: UUID?
        var parent: UUID?
        var snap: SnapEngine
    }

    struct PathDragState {
        var nodeID: UUID
        var index: Int
        var part: PathPart
        var original: Node
        var undoName = "Edit Path"
        /// Other anchors that move with a dragged anchor (the rest of the point selection).
        var moving: [Int] = []
        /// Snap targets: other layers plus the path's own anchors that stay put.
        var snap: SnapEngine? = nil
        /// Clicking (without dragging) one of several selected anchors selects just it.
        var collapseOnClick = false
    }

    struct PathMarqueeState {
        var start: CGPoint
        var startScreen: CGPoint
        /// Anchors selected before the drag (kept when Shift is held).
        var base: Set<Int>
        /// Whether the press landed inside the path's shape (a plain click there only
        /// deselects points; outside it leaves edit mode).
        var inside: Bool
    }

    /// Dragging a segment with the Bend tool.
    struct PathBendState {
        var nodeID: UUID
        var a: Int
        var b: Int
        var t: CGFloat
        var start: CGPoint
        var original: Node
    }
}

/// The drawing surface: AppKit event handling and Core Graphics painting. All document state
/// lives in the `Editor`; this view keeps only transient gesture state.
final class CanvasView: NSView, NSTextViewDelegate, NSMenuItemValidation {
    let editor: Editor
    let surface = CanvasSurface()

    var gesture: CanvasGesture = .idle
    var spaceHeld = false
    var pen: PenState? {
        didSet {
            let count = pen?.points.count ?? 0
            if editor.penPointCount != count { editor.penPointCount = count }
            if pen == nil { penSnapCache = nil }
        }
    }
    var guides: [SnapGuide] = []
    /// Insertion line while dragging layers over an auto-layout frame.
    var layoutDrop: AutoLayoutDrop?
    var marqueeRect: CGRect?
    var pencilPoints: [CGPoint] = []
    var penPointer: CGPoint?
    /// Snap targets for the pen: layers plus the anchors placed so far. Rebuilt when either changes.
    var penSnapCache: (key: [CGFloat], engine: SnapEngine)?
    var penFlags: NSEvent.ModifierFlags = []
    var pathHover: PathHover?
    var pathControlHover: PathControl?
    var rotationLabel: String?
    var lastMouseEvent: NSEvent?
    var rulers = RulerState()
    var commentPopover: NSPopover?
    var commentPopoverID: UUID?
    let commentPopoverDelegate = CommentPopoverDelegate()
    /// An interaction arrow being dragged in Prototype mode (CanvasView+Prototype).
    var protoDrag: PrototypeDrag?

    // Text editing
    var textView: CanvasTextView?
    var textEditingID: UUID?
    var textEditingIsNew = false
    var textEdit = TextEditState()
    let textUndoManager = UndoManager()

    // Camera animation
    var displayLink: CADisplayLink?
    var cameraAnimation: (from: Camera, to: Camera, start: CFTimeInterval)?

    init(editor: Editor) {
        self.editor = editor
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        surface.install(in: self)
        registerForDraggedTypes([.fileURL, .png, .tiff, .svg, .pdf, .string, .rtf, .html])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Design canvas")
        attach()
    }

    required init?(coder: NSCoder) { fatalError() }

    func attach() {
        editor.onDamage = { [weak self] in self?.surface.invalidate($0) }
        editor.onInvalidate = { [weak self] in
            self?.needsDisplay = true
            self?.layoutTextEditor()
        }
        editor.onAnimateCamera = { [weak self] in self?.animateCamera(to: $0) }
        editor.onBeginTextEditing = { [weak self] id, isNew in self?.beginTextEditing(id, isNew: isNew) }
        editor.commitTextEditingHandler = { [weak self] in self?.endTextEditing() }
        editor.onFocusText = { [weak self] in
            guard let view = self?.textView else { return }
            let selection = view.selectedRange()
            view.window?.makeFirstResponder(view)
            view.setSelectedRange(selection)
        }
        editor.onFocusCanvas = { [weak self] in
            guard let self, self.textView == nil else { return }
            self.window?.makeFirstResponder(self)
        }
        editor.onOpenComment = { [weak self] in self?.syncCommentPopover() }
        editor.onPenAction = { [weak self] action in
            guard let self, self.editor.tool == .pen else { return }
            switch action {
            case .undo: self.removePenPoint()
            case .finish: self.commitPen()
            case .close:
                guard let count = self.pen?.points.count, count >= 3 else { return }
                self.pen?.closed = true
                self.commitPen()
            }
            self.window?.makeFirstResponder(self)
        }
        editor.onToolChange = { [weak self] in self?.toolDidChange() }
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { surface.display(self) }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var isOpaque: Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
        editor.viewportSize = newSize
        editor.fitInitialCamera()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            // The display link would keep a closed window's canvas alive.
            stopCameraAnimation()
            surface.purge()
        }
        needsDisplay = true
        window?.makeFirstResponder(self)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    func toolDidChange() {
        penPointer = nil
        if editor.tool != .pen, pen != nil { commitPen() }
        updateCursor()
        needsDisplay = true
    }

    // MARK: Coordinates

    func screenPoint(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }
    func pagePoint(_ event: NSEvent) -> CGPoint { editor.camera.toPage(screenPoint(event)) }
    var zoom: CGFloat { editor.camera.zoom }

    func screenPath(for n: Node) -> CGPath {
        var t = n.transform.concatenating(editor.camera.transform)
        let base = n.isBoolean ? BooleanGeometry.localPath(for: n, in: editor.document)
            : n.kind == .group ? CGPath(rect: n.localRect, transform: nil) : editor.previewPaths.path(n)
        return base.copy(using: &t) ?? base
    }

    /// The handle box for the current selection.
    func selectionFrame() -> SelectionFrame? {
        let nodes = editor.selection.compactMap { editor.document.nodes[$0] }
        guard !nodes.isEmpty else { return nil }
        if nodes.count == 1, let n = nodes.first, n.kind != .group {
            return SelectionFrame(center: n.center, size: CGSize(width: n.width, height: n.height), rotation: radians(n.rotation))
        }
        guard let box = CGRect.union(nodes.map(\.aabb)) else { return nil }
        return SelectionFrame(center: box.center, size: box.size, rotation: 0)
    }

    /// A lone line or arrow shows endpoint handles instead of a box.
    var singleLine: Node? {
        guard editor.selection.count == 1, let id = editor.selection.first, let n = editor.document.nodes[id],
              n.kind == .line || n.kind == .arrow, n.path?.points.count == 2 else { return nil }
        return n
    }

    // MARK: Camera animation

    func animateCamera(to target: Camera) {
        cameraAnimation = (editor.camera, target, CACurrentMediaTime())
        if displayLink == nil {
            let link = displayLink(target: self, selector: #selector(stepAnimation(_:)))
            let rate = Float(window?.screen?.maximumFramesPerSecond ?? 60)
            if rate > 60 {
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: rate, preferred: rate)
            }
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
    }

    func stopCameraAnimation() {
        cameraAnimation = nil
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func stepAnimation(_ link: CADisplayLink) {
        guard let a = cameraAnimation else { stopCameraAnimation(); return }
        let t = min(1, (CACurrentMediaTime() - a.start) / 0.32)
        let e = t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
        let half = CGPoint(x: bounds.width / 2, y: bounds.height / 2)
        let z = exp(log(a.from.zoom) + (log(a.to.zoom) - log(a.from.zoom)) * e)
        let c0 = a.from.origin + half / a.from.zoom
        let c1 = a.to.origin + half / a.to.zoom
        let c = c0 + (c1 - c0) * e
        editor.camera = Camera(origin: c - half / z, zoom: z)
        if t >= 1 {
            editor.camera = a.to
            stopCameraAnimation()
            surface.cameraDidRest()
        }
    }

    // MARK: Drag & drop

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        editor.canAcceptDrop(sender.draggingPasteboard) ? .copy : []
    }

    /// Files, SVG markup, pictures and text land at the drop point, in the frame under the cursor.
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let p = editor.camera.toPage(convert(sender.draggingLocation, from: nil))
        return editor.handleDrop(sender.draggingPasteboard, at: p)
    }
}

final class CanvasTextView: NSTextView {
    // NSTextView rounds and constrains the inset to the available space. At canvas
    // zoom that can shift the entire line by several screen pixels.
    override var textContainerOrigin: NSPoint {
        NSPoint(x: textContainerInset.width, y: textContainerInset.height)
    }

    var onCommit: (() -> Void)?
    var onToggle: ((TextToggle) -> Void)?

    /// Pastes drop the source's styling; runs only come from the inspector and shortcuts.
    override func paste(_ sender: Any?) { pasteAsPlainText(sender) }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if let key = event.charactersIgnoringModifiers?.lowercased() {
            let toggle: TextToggle? = flags == .command
                ? (key == "b" ? .bold : key == "i" ? .italic : key == "u" ? .underline : nil)
                : (flags == [.command, .shift] && key == "x" ? .strikethrough : nil)
            if let toggle { onToggle?(toggle); return true }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) { onCommit?() }

    var emptyLineAttributes: [NSAttributedString.Key: Any]?

    /// TextKit has no glyph for the empty paragraph after Return. Measure a space
    /// separately so the marker never changes the string, selection or undo history.
    var listMarkers: [ListMarker] {
        guard let manager = layoutManager, let storage = textStorage, let container = textContainer else { return [] }
        manager.ensureLayout(for: container)
        var markers = TextLayout.markers(manager: manager, storage: storage)
        if let attributes = emptyLineAttributes {
            let line = TextLayout.LineLayout(NSAttributedString(string: " ", attributes: attributes), width: 1_000_000)
            if var marker = line.markers.first {
                marker.paragraph = NSRange(location: storage.length, length: 0)
                marker.baseline += manager.extraLineFragmentRect.minY
                if marker.kind == .number, let previous = markers.last, NSMaxRange(previous.paragraph) == storage.length {
                    marker.number = previous.number + 1
                    marker.text = "\(marker.number)."
                }
                markers.append(marker)
            }
        }
        return markers
    }

    /// List markers aren't part of the text, so the overlay paints them over its own glyphs.
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        TextLayout.drawMarkers(listMarkers, origin: textContainerOrigin)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36, event.modifierFlags.contains(.command) { onCommit?(); return }
        super.keyDown(with: event)
    }
}
