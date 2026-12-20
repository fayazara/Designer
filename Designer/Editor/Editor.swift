import AppKit
import Observation
import SwiftUI

enum Tool: String, CaseIterable, Identifiable {
    case move, hand, frame, rectangle, ellipse, polygon, star, line, arrow, pen, pencil, text

    var id: String { rawValue }

    var title: String {
        switch self {
        case .move: "Move"
        case .hand: "Hand"
        case .frame: "Frame"
        case .rectangle: "Rectangle"
        case .ellipse: "Ellipse"
        case .polygon: "Polygon"
        case .star: "Star"
        case .line: "Line"
        case .arrow: "Arrow"
        case .pen: "Pen"
        case .pencil: "Pencil"
        case .text: "Text"
        }
    }

    var symbol: String {
        switch self {
        case .move: "cursorarrow"
        case .hand: "hand.raised"
        case .frame: "number"
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .polygon: "triangle"
        case .star: "star"
        case .line: "line.diagonal"
        case .arrow: "arrow.up.right"
        case .pen: "pencil.tip"
        case .pencil: "scribble"
        case .text: "textformat"
        }
    }

    var shortcut: String? {
        switch self {
        case .move: "V"
        case .hand: "H"
        case .frame: "F"
        case .rectangle: "R"
        case .ellipse: "O"
        case .line: "L"
        case .arrow: "A"
        case .pen: "P"
        case .pencil: "⇧P"
        case .text: "T"
        default: nil
        }
    }

    var nodeKind: NodeKind? {
        switch self {
        case .frame: .frame
        case .rectangle: .rectangle
        case .ellipse: .ellipse
        case .polygon: .polygon
        case .star: .star
        case .line: .line
        case .arrow: .arrow
        case .text: .text
        default: nil
        }
    }

    static let shapeTools: [Tool] = [.rectangle, .ellipse, .polygon, .star, .line, .arrow]
    var isShape: Bool { Tool.shapeTools.contains(self) }
}

struct Camera: Equatable {
    /// Page point shown at the view's top-left corner.
    var origin: CGPoint = .zero
    var zoom: CGFloat = 1

    func toPage(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x / zoom + origin.x, y: p.y / zoom + origin.y) }
    func toScreen(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - origin.x) * zoom, y: (p.y - origin.y) * zoom) }
    func toScreen(_ r: CGRect) -> CGRect {
        CGRect(x: (r.minX - origin.x) * zoom, y: (r.minY - origin.y) * zoom, width: r.width * zoom, height: r.height * zoom)
    }
    /// Page → screen as an affine transform.
    var transform: CGAffineTransform {
        CGAffineTransform(scaleX: zoom, y: zoom).translatedBy(x: -origin.x, y: -origin.y)
    }

    static let minZoom: CGFloat = 0.02
    static let maxZoom: CGFloat = 256
    static let steps: [CGFloat] = [0.02, 0.05, 0.1, 0.25, 0.5, 1, 2, 4, 8, 16, 32, 64, 128, 256]
}

/// Holds the document, selection, tool and camera for one window. Views observe the cheap
/// version counters instead of the document itself, so dragging a shape doesn't make the layer
/// list re-diff on every frame.
@Observable
final class Editor {
    @ObservationIgnored private(set) var document: DesignDocument

    var currentPageID: UUID
    var selection: Set<UUID> = [] { didSet { if oldValue != selection { selectionChanged() } } }
    /// The gradient fill whose handles are showing on the canvas (see Editor+Gradient).
    var gradientEdit: GradientEditState?
    /// Design or Prototype tab of the inspector; Prototype shows interaction arrows on the canvas.
    var inspectorMode: InspectorMode = .design { didSet { if oldValue != inspectorMode { selectedConnection = nil; invalidateCanvas() } } }
    /// The interaction arrow picked in Prototype mode.
    var selectedConnection: ConnectionRef? { didSet { if oldValue != selectedConnection { invalidateCanvas() } } }
    @ObservationIgnored let prototype = PrototypeRuntime()
    /// A small message over the canvas: what an import left out, a paste hint (see Editor+Import).
    var notice: EditorNotice?
    @ObservationIgnored var noticeTask: Task<Void, Never>?
    var tool: Tool = .move { didSet { if oldValue != tool { toolChanged(from: oldValue) } } }
    var lastShapeTool: Tool = .rectangle
    /// The last ⌘D, so the next one repeats the same offset (see Editor+SmartDuplicate).
    @ObservationIgnored var smartDuplicate: SmartDuplicate?
    /// Checkpoints, named versions and restore (see VersionHistory).
    @ObservationIgnored lazy var versionHistory = VersionHistory(editor: self)
    /// Shared libraries: publishing, enabling, updates (see LibraryController).
    @ObservationIgnored lazy var sharedLibraries = LibraryController(editor: self)
    /// Frames that draw canvas overlays (layout grids, component set outlines), cached per edit.
    @ObservationIgnored var overlayFramesCache: OverlayFrames?

    /// Bumped when the layer tree changes (add, remove, reorder, rename, visibility…).
    private(set) var structureVersion = 0
    /// Bumped on any document change, including geometry while dragging.
    private(set) var contentVersion = 0

    var zoomLevel: CGFloat = 1
    var editingTextID: UUID?
    /// The selection inside the text being edited (UTF-16 units), for range-scoped styling.
    var editingTextRange: NSRange?
    /// An empty final paragraph has no character on which to store a list override.
    var emptyParagraphList: TextListKind?
    /// The vector being edited point by point (double-click a path, or Return).
    var editingPathID: UUID? {
        didSet {
            guard oldValue != editingPathID else { return }
            pathEditTool = .move
            selectedPathPoints = []
            invalidateCanvas()
        }
    }
    enum PenAction { case undo, finish, close }
    var penPointCount = 0
    @ObservationIgnored var onPenAction: ((PenAction) -> Void)?
    /// Anchors selected while editing a path (indices into its points).
    var selectedPathPoints: Set<Int> = []
    /// The selected anchor when exactly one is selected.
    var selectedPathPoint: Int? {
        get { selectedPathPoints.count == 1 ? selectedPathPoints.first : nil }
        set { selectedPathPoints = newValue.map { [$0] } ?? [] }
    }
    /// The active tool of the vector edit bar.
    var pathEditTool: PathEditTool = .move { didSet { invalidateCanvas() } }
    var expandedLayers: Set<UUID> = []
    var renamingLayerID: UUID?
    /// Layer search, find & replace and batch rename state (Editor+Search.swift).
    @ObservationIgnored let search = SearchState()
    var isExportSheetPresented = false
    /// Panel visibility and Hide UI; see ChromeState. The inspector binding reads through it.
    var chrome = ChromeState()
    var isInspectorPresented: Bool {
        get { chrome.showsInspector }
        set { chrome.setInspector(newValue) }
    }
    /// Outline mode and pixel preview (Editor+ViewModes). Per window session, not in the document.
    var viewMode = ViewModeState() { didSet { if oldValue != viewMode { invalidateCanvas() } } }
    @ObservationIgnored let pixelPreviewCache = PixelPreviewCache()
    /// The Scale panel (K): uniform scaling that also scales strokes, radii, effects and text.
    var isScalePanelOpen = false { didSet { if isScalePanelOpen != oldValue { scaleBase = selectionBounds } } }
    /// Where scaling pivots, as a unit point in the selection bounds (0,0 = top left).
    var scaleAnchor = CGPoint(x: 0, y: 0)
    /// Selection bounds when the Scale panel opened (or the selection last changed); the scale
    /// factor is shown relative to this so undo and repeated edits stay consistent.
    var scaleBase: CGRect?
    var snapToPixels = true
    var showPixelGrid = true
    /// ⌃G: frames' layout grids are drawn and snapped to.
    var showLayoutGrids = true { didSet { if oldValue != showLayoutGrids { invalidateCanvas() } } }
    /// Rulers along the canvas edges (⇧R). Remembered across launches.
    var showRulers = UserDefaults.standard.bool(forKey: "canvas.showRulers") {
        didSet {
            guard oldValue != showRulers else { return }
            UserDefaults.standard.set(showRulers, forKey: "canvas.showRulers")
            invalidateCanvas()
        }
    }

    @ObservationIgnored var camera = Camera() {
        didSet { if zoomLevel != camera.zoom { zoomLevel = camera.zoom }; invalidateCanvas() }
    }
    @ObservationIgnored weak var undoManager: UndoManager?
    @ObservationIgnored var hoveredID: UUID? { didSet { if oldValue != hoveredID { invalidateCanvas() } } }
    @ObservationIgnored var viewportSize: CGSize = .zero

    // Canvas hooks.
    @ObservationIgnored private var cachedIndex: SceneIndex?
    @ObservationIgnored let previewPaths = PreviewPaths()
    @ObservationIgnored var onDamage: (([CGRect]?) -> Void)?
    var sceneIndex: SceneIndex {
        if let cachedIndex { return cachedIndex }
        let index = SceneIndex(document, page: pageIndex)
        cachedIndex = index
        return index
    }

    @ObservationIgnored var onInvalidate: (() -> Void)?
    @ObservationIgnored var onAnimateCamera: ((Camera) -> Void)?
    @ObservationIgnored var onBeginTextEditing: ((UUID, Bool) -> Void)?
    @ObservationIgnored var onFocusText: (() -> Void)?
    @ObservationIgnored var onFocusCanvas: (() -> Void)?
    @ObservationIgnored var onToolChange: (() -> Void)?

    @ObservationIgnored private var pendingSnapshot: Snapshot?
    @ObservationIgnored private var coalesce: (key: String, time: Date)?
    @ObservationIgnored private var didInitialFit = false
    /// Set while dragging layers so auto layout doesn't snap them back under the pointer.
    @ObservationIgnored var suspendsAutoLayout = false

    struct Snapshot {
        var document: DesignDocument
        var selection: Set<UUID>
        var pageID: UUID
    }

    init(document: DesignDocument = DesignDocument()) {
        // Bring instances in line with their mains (and detach orphans) once, on open.
        var opened = document
        Components.sync(&opened)
        self.document = opened
        currentPageID = document.pages[0].id
    }

    // MARK: Pages

    var pageIndex: Int { document.pageIndex(of: currentPageID) ?? 0 }
    var currentPage: Page { document.pages[pageIndex] }

    func selectPage(_ id: UUID) {
        guard id != currentPageID else { return }
        commitTextEditing()
        currentPageID = id
        selection = []
        editingPathID = nil
        didInitialFit = false
        fitInitialCamera(force: true)
        changed(structure: true)
    }

    func addPage() {
        let page = Page(name: "Page \(document.pages.count + 1)")
        perform("Add Page") { $0.pages.append(page) }
        selectPage(page.id)
    }

    func renamePage(_ id: UUID, to name: String) {
        guard let i = document.pageIndex(of: id), !name.isEmpty else { return }
        perform("Rename Page") { $0.pages[i].name = name }
    }

    func deletePage(_ id: UUID) {
        guard document.pages.count > 1, let i = document.pageIndex(of: id) else { return }
        let wasCurrent = id == currentPageID
        perform("Delete Page") { doc in
            for root in doc.pages[i].rootIDs {
                for d in doc.descendants(of: root) { doc.nodes[d] = nil }
                doc.nodes[root] = nil
            }
            doc.pages.remove(at: i)
        }
        if wasCurrent { selectPage(document.pages[max(0, i - 1)].id) }
    }

    func duplicatePage(_ id: UUID) {
        guard let i = document.pageIndex(of: id) else { return }
        var page = document.pages[i]
        page.id = UUID()
        page.name += " Copy"
        let roots = page.rootIDs
        page.rootIDs = []
        perform("Duplicate Page") { doc in
            doc.pages.insert(page, at: i + 1)
            var idMap: [UUID: UUID] = [:]
            var cloned: [UUID] = []
            for r in roots {
                guard let clone = doc.cloneSubtree(r) else { continue }
                for n in clone.nodes { doc.nodes[n.id] = n }
                doc.nodes[clone.root]?.parentID = nil
                doc.pages[i + 1].rootIDs.append(clone.root)
                idMap.merge(clone.idMap) { a, _ in a }
                cloned += clone.nodes.map(\.id)
            }
            // Copied instances follow their copied mains, so the new page stands on its own.
            Components.remapLinks(in: &doc, nodes: cloned, map: idMap)
        }
        selectPage(page.id)
    }

    func setPageBackground(_ color: RGBA) {
        let i = pageIndex
        performCoalesced(key: "page-bg-\(currentPageID)", name: "Page Color", structure: false) { $0.pages[i].background = color }
    }

    // MARK: Change tracking

    // Local edits report both footprints. Unknown edits, reordering and undo
    // conservatively discard the index and all tiles.
    private func footprints(_ ids: [UUID]?) -> [CGRect]? {
        ids.map { includingBooleanAncestors($0).map { document.visualBounds($0) } }
    }

    func changed(structure: Bool, affected: [UUID]? = nil, before: [CGRect]? = nil) {
        if let affected = affected.map(includingBooleanAncestors), let before {
            if let cachedIndex {
                for id in affected {
                    cachedIndex.update([id] + document.descendants(of: id), in: document)
                }
            }
            onDamage?(before + affected.map { document.visualBounds($0) })
        } else {
            cachedIndex = nil
            onDamage?(nil)
        }
        contentVersion &+= 1
        if structure { structureVersion &+= 1 }
        invalidateCanvas()
    }

    func invalidateCanvas() { onInvalidate?() }

    private func selectionChanged() {
        // Reveal selected layers in the tree.
        for id in selection {
            for a in document.ancestors(of: id) { expandedLayers.insert(a) }
        }
        if let editing = editingPathID, !selection.contains(editing) { editingPathID = nil }
        selectedPathPoints = []
        if gradientEdit.map({ selection != [$0.nodeID] }) == true { gradientEdit = nil }
        if let c = selectedConnection, !selection.contains(c.node) { selectedConnection = nil }
        if selection.isEmpty { isScalePanelOpen = false }
        scaleBase = selectionBounds
        invalidateCanvas()
    }

    private func toolChanged(from old: Tool) {
        if tool.isShape { lastShapeTool = tool }
        if tool != .move { editingPathID = nil }
        onToolChange?()
        invalidateCanvas()
    }

    // MARK: Undo

    private func snapshot() -> Snapshot { Snapshot(document: document, selection: selection, pageID: currentPageID) }

    /// One undoable step.
    func perform(_ name: String, structure: Bool = true, _ body: (inout DesignDocument) -> Void) {
        let before = snapshot()
        let mirrored = Components.mirroredLayers(nil, in: document)
        body(&document)
        let comp = componentPass(ids: nil, mirrored: mirrored)
        relayout(nil)
        discardUnusedAssets()
        coalesce = nil
        registerUndo(before, name: name)
        changed(structure: structure || comp.structural)
    }

    // Run only at discrete edits, never on each drag or camera frame. The
    // pre-edit snapshot keeps original bytes alive for Undo, not decoded pixels.
    private func discardUnusedAssets() {
        guard !document.assets.isEmpty else { return }
        var unused = Set(document.assets.keys)
        for node in document.nodes.values {
            if let ref = node.imageRef { unused.remove(ref) }
            // A fill switched to solid can still be switched back to its image.
            for fill in node.fills {
                if let ref = fill.imageRef { unused.remove(ref) }
            }
            if unused.isEmpty { return }
        }
        for ref in unused {
            document.assets.removeValue(forKey: ref)
            ImageCache.remove(ref)
        }
    }

    /// After an edit: notes what an instance's layers now override, then rewrites the instances
    /// of every main component the edit touched (all of them when `ids` is nil).
    private func componentPass(ids: [UUID]?, mirrored: [UUID: Node]) -> Components.SyncResult {
        if !mirrored.isEmpty { Components.recordOverrides(in: &document, before: mirrored) }
        var mains: Set<UUID>?
        if let ids {
            var set = Set<UUID>()
            for id in ids { if let m = Components.main(containing: id, in: document) { set.insert(m) } }
            guard !set.isEmpty else { return Components.SyncResult() }
            mains = set
        }
        return Components.sync(&document, mains: mains)
    }

    /// The ids to re-lay out: the edited ones plus every layer of the instances that were rewritten.
    private func layoutIDs(_ ids: [UUID]?, _ comp: Components.SyncResult) -> [UUID]? {
        guard let ids else { return nil }
        return comp.touched.isEmpty ? ids : ids + comp.touched.flatMap { [$0] + document.descendants(of: $0) }
    }

    /// Re-runs auto layout for what `ids` touched (nil: every auto-layout frame). Every edit
    /// path funnels through here, so layout can't fall out of date. Returns the frames solved.
    @discardableResult
    private func relayout(_ ids: [UUID]?) -> [UUID] {
        guard !suspendsAutoLayout else { return [] }
        return AutoLayoutEngine.solve(&document, ids: ids)
    }

    /// `ids` plus the auto-layout frames that reflow around them, for damage tracking.
    private func layoutScope(_ ids: [UUID]?) -> [UUID]? {
        guard let ids else { return nil }
        let frames = AutoLayoutEngine.affectedFrames(for: ids, in: document)
        return frames.isEmpty ? ids : ids + frames.filter { !ids.contains($0) }
    }

    /// Repeated edits with the same key within a second collapse into one undo step —
    /// used by colour wells, sliders and scrubbing.
    func performCoalesced(key: String, name: String, structure: Bool = false, affecting ids: [UUID]? = nil, _ body: (inout DesignDocument) -> Void) {
        let old = footprints(layoutScope(ids))
        let mirrored = Components.mirroredLayers(ids ?? [], in: document)
        let now = Date()
        if let c = coalesce, c.key == key, now.timeIntervalSince(c.time) < 1.0 {
            body(&document)
        } else {
            let before = snapshot()
            body(&document)
            registerUndo(before, name: name)
        }
        let comp = componentPass(ids: ids, mirrored: mirrored)
        relayout(layoutIDs(ids, comp))
        coalesce = (key, now)
        if comp.touched.isEmpty { changed(structure: structure || comp.structural, affected: layoutScope(ids), before: old) }
        else { changed(structure: structure || comp.structural) }
    }

    func beginGesture() {
        pendingSnapshot = snapshot()
        coalesce = nil
    }

    var isInGesture: Bool { pendingSnapshot != nil }

    /// Mutates without registering undo; must be bracketed by begin/endGesture.
    func updateInGesture(structure: Bool = false, affecting ids: [UUID]? = nil, _ body: (inout DesignDocument) -> Void) {
        let old = footprints(layoutScope(ids))
        let mirrored = Components.mirroredLayers(ids ?? [], in: document)
        body(&document)
        let comp = componentPass(ids: ids, mirrored: mirrored)
        relayout(layoutIDs(ids, comp))
        if comp.touched.isEmpty { changed(structure: structure || comp.structural, affected: layoutScope(ids), before: old) }
        else { changed(structure: structure || comp.structural) }
    }

    func endGesture(_ name: String, structure: Bool = true) {
        guard let snap = pendingSnapshot else { return }
        pendingSnapshot = nil
        suspendsAutoLayout = false
        registerUndo(snap, name: name)
        changed(structure: structure, affected: [], before: [])
    }

    func cancelGesture() {
        guard let snap = pendingSnapshot else { return }
        pendingSnapshot = nil
        suspendsAutoLayout = false
        document = snap.document
        selection = snap.selection.filter { document.nodes[$0] != nil }
        changed(structure: true)
    }

    private func registerUndo(_ snap: Snapshot, name: String) {
        guard let um = undoManager else { return }
        um.registerUndo(withTarget: self) { editor in
            MainActor.assumeIsolated { editor.restore(snap, name: name) }
        }
        um.setActionName(name)
    }

    private func restore(_ snap: Snapshot, name: String) {
        commitTextEditing()
        let current = snapshot()
        registerUndo(current, name: name)
        for ref in document.assets.keys where snap.document.assets[ref] == nil { ImageCache.remove(ref) }
        document = snap.document
        if document.pageIndex(of: snap.pageID) != nil { currentPageID = snap.pageID }
        selection = snap.selection.filter { document.nodes[$0] != nil }
        editingPathID = nil
        coalesce = nil
        changed(structure: true)
    }

    // MARK: Agent batches

    /// Several edits by an agent script that undo as one step. Edits inside the batch register no
    /// undo of their own; ending it registers one, or puts the document back as it was.
    struct AgentBatch { fileprivate let before: Snapshot }

    func beginAgentBatch() -> AgentBatch {
        commitTextEditing()
        coalesce = nil
        undoManager?.disableUndoRegistration()
        return AgentBatch(before: snapshot())
    }

    /// Runs an edit that doesn't come from an event (an agent call) in an undo group of its own.
    /// AppKit closes event-grouped undo only after the next user event, so without this the
    /// document isn't marked edited, and isn't autosaved, until the user touches the app.
    func inOwnUndoGroup<T>(_ body: () throws -> T) rethrows -> T {
        guard let um = undoManager, um.groupsByEvent, um.groupingLevel == 0 else { return try body() }
        um.groupsByEvent = false
        um.beginUndoGrouping()
        defer {
            um.endUndoGrouping()
            um.groupsByEvent = true
        }
        return try body()
    }

    func endAgentBatch(_ batch: AgentBatch, name: String, commit: Bool) {
        undoManager?.enableUndoRegistration()
        if commit {
            inOwnUndoGroup { registerUndo(batch.before, name: name) }
        } else {
            document = batch.before.document
            selection = batch.before.selection.filter { document.nodes[$0] != nil }
            changed(structure: true)
        }
    }

    // MARK: Camera

    func fitInitialCamera(force: Bool = false) {
        guard viewportSize.width > 0, !didInitialFit || force else { return }
        didInitialFit = true
        if currentPage.rootIDs.isEmpty {
            camera = Camera(origin: CGPoint(x: -viewportSize.width / 2, y: -viewportSize.height / 2), zoom: 1)
        } else if let target = cameraToFit(contentBounds(), maxZoom: 1) {
            camera = target
        }
    }

    func contentBounds() -> CGRect? {
        CGRect.union(currentPage.rootIDs.filter { document.nodes[$0]?.isVisible == true }.map { document.visualBounds($0) })
    }

    func cameraToFit(_ rect: CGRect?, padding: CGFloat = 64, maxZoom: CGFloat = 4) -> Camera? {
        guard let rect, !rect.isNull, viewportSize.width > 0 else { return nil }
        let w = max(rect.width, 1), h = max(rect.height, 1)
        let zoom = clamp(min((viewportSize.width - padding * 2) / w, (viewportSize.height - padding * 2) / h), Camera.minZoom, maxZoom)
        let origin = CGPoint(x: rect.midX - viewportSize.width / 2 / zoom, y: rect.midY - viewportSize.height / 2 / zoom)
        return Camera(origin: origin, zoom: zoom)
    }

    func zoom(to level: CGFloat, around screenPoint: CGPoint? = nil, animated: Bool = true) {
        let p = screenPoint ?? CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2)
        let z = clamp(level, Camera.minZoom, Camera.maxZoom)
        let page = camera.toPage(p)
        let target = Camera(origin: CGPoint(x: page.x - p.x / z, y: page.y - p.y / z), zoom: z)
        setCamera(target, animated: animated)
    }

    func zoomIn() { zoom(to: Camera.steps.first { $0 > camera.zoom * 1.01 } ?? Camera.maxZoom) }
    func zoomOut() { zoom(to: Camera.steps.last { $0 < camera.zoom / 1.01 } ?? Camera.minZoom) }

    func zoomToFit() {
        if let target = cameraToFit(contentBounds(), maxZoom: 1) { setCamera(target, animated: true) } else { zoom(to: 1) }
    }

    func zoomToSelection() {
        let boxes = selection.map { document.visualBounds($0) }
        if let target = cameraToFit(CGRect.union(boxes), maxZoom: 8) { setCamera(target, animated: true) } else { zoomToFit() }
    }

    func setCamera(_ target: Camera, animated: Bool) {
        if animated, let animate = onAnimateCamera { animate(target) } else { camera = target }
    }

    func panBy(_ screenDelta: CGPoint) {
        camera.origin = camera.origin - screenDelta / camera.zoom
    }

    func zoomBy(_ factor: CGFloat, around screenPoint: CGPoint) {
        let z = clamp(camera.zoom * factor, Camera.minZoom, Camera.maxZoom)
        let page = camera.toPage(screenPoint)
        camera = Camera(origin: CGPoint(x: page.x - screenPoint.x / z, y: page.y - screenPoint.y / z), zoom: z)
    }

    var visiblePageRect: CGRect {
        CGRect(origin: camera.origin, size: CGSize(width: viewportSize.width / camera.zoom, height: viewportSize.height / camera.zoom))
    }

    // MARK: Queries

    func node(_ id: UUID) -> Node? { document.nodes[id] }

    /// Selected nodes, observed by SwiftUI (reads the content version).
    var selectedNodes: [Node] {
        _ = contentVersion
        return document.sortedByZ(Array(selection)).compactMap { document.nodes[$0] }
    }

    /// Selected IDs with any descendant of another selected node removed.
    var topLevelSelection: [UUID] {
        selection.filter { id in !document.ancestors(of: id).contains { selection.contains($0) } }
    }

    var selectionBounds: CGRect? {
        CGRect.union(selection.compactMap { document.nodes[$0]?.aabb })
    }

    func nextName(for kind: NodeKind) -> String {
        let count = document.nodes.values.reduce(0) { $0 + ($1.kind == kind ? 1 : 0) }
        return "\(kind.displayName) \(count + 1)"
    }

    /// Deepest visible, unlocked frame containing the point (excluding `excluding` and its subtree).
    func frame(at p: CGPoint, excluding: Set<UUID> = []) -> UUID? {
        func search(_ ids: [UUID], firstOnTop: Bool = false) -> UUID? {
            for id in firstOnTop ? ids : ids.reversed() {
                guard let n = document.nodes[id], n.isVisible, !excluding.contains(id) else { continue }
                if n.kind == .frame {
                    let local = p.applying(n.transform.inverted())
                    if n.localRect.contains(local) {
                        return search(n.childIDs, firstOnTop: n.paintsFirstOnTop) ?? id
                    }
                } else if n.kind == .group {
                    if let f = search(n.childIDs) { return f }
                }
            }
            return nil
        }
        return search(currentPage.rootIDs)
    }

    // MARK: Text editing bridge

    func beginTextEditing(_ id: UUID, isNew: Bool = false) {
        guard document.nodes[id]?.kind == .text else { return }
        selection = [id]
        onBeginTextEditing?(id, isNew)
    }

    @ObservationIgnored var commitTextEditingHandler: (() -> Void)?
    func commitTextEditing() { commitTextEditingHandler?() }
}

extension FocusedValues {
    @Entry var editor: Editor?
}

/// Tools of the vector edit bar, shown while a path is being edited.
enum PathEditTool: String, CaseIterable, Identifiable {
    case move, bend, cut
    var id: String { rawValue }
    var title: String {
        switch self {
        case .move: "Move"
        case .bend: "Bend"
        case .cut: "Cut"
        }
    }
    var symbol: String {
        switch self {
        case .move: "arrow.up.and.down.and.arrow.left.and.right"
        case .bend: "point.topleft.down.to.point.bottomright.curvepath"
        case .cut: "scissors"
        }
    }
    var shortcut: String {
        switch self {
        case .move: "V"
        case .bend: "B"
        case .cut: "X"
        }
    }
}
