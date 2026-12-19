import AppKit
import CoreGraphics

/// Outline mode (⌘Y): every visible layer as a hairline of its geometry. No fills, strokes,
/// effects, masks or clipping; hidden layers and their children are skipped.
///
/// - Shapes use the same cached local paths as the preview (`PreviewPaths`).
/// - Groups draw nothing of their own (their children do); booleans draw their combined outline.
/// - Images, and any layer with an image fill, are a box with a diagonal cross.
/// - Text is its layout box, not glyph outlines: thousands of text layers stay as cheap as shapes.
/// - Layers are culled through the scene index and the visible rect. Anything under
///   `minimumScreenSize` points across is skipped.
///
/// Everything visible lands in a few batched strokes, so cost is path building, not state changes.
struct OutlineRenderer {
    let doc: DesignDocument
    var index: SceneIndex?
    var paths: PreviewPaths?
    /// Page-space rect; layers entirely outside are skipped.
    var cull: CGRect?
    var hidden: Set<UUID> = []
    /// Page points → screen points, to skip layers too small to see.
    var zoom: CGFloat = 1
    var minimumScreenSize: CGFloat = 0.4

    /// Nodes added to one path before it is stroked, bounding peak memory.
    static let batch = 4096

    // MARK: Geometry

    /// The outline of one layer in its own coordinates, or nil when the layer draws none itself
    /// (a plain group).
    static func localPath(_ n: Node, in doc: DesignDocument, paths: PreviewPaths? = nil) -> CGPath? {
        if n.kind == .group && !n.isBoolean { return nil }
        let base: CGPath = n.isBoolean ? BooleanGeometry.localPath(for: n, in: doc) : (paths?.path(n) ?? ShapeGeometry.path(for: n))
        guard hasPicture(n) else { return base }
        let r = n.localRect
        let cross = CGMutablePath()
        cross.addPath(base)
        cross.move(to: CGPoint(x: r.minX, y: r.minY)); cross.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        cross.move(to: CGPoint(x: r.maxX, y: r.minY)); cross.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        return cross
    }

    static func hasPicture(_ n: Node) -> Bool {
        n.kind == .image || n.fills.contains { $0.isEnabled && $0.kind == .image }
    }

    /// All outlines of the page in page space, in batches. `onBatch` receives each.
    func collect(page: Int, _ onBatch: (CGPath) -> Void) {
        var state = State()
        walk(doc.pages[page].rootIDs, parent: nil, uniform: true, &state, onBatch)
        state.flush(onBatch)
    }

    struct State {
        var path = CGMutablePath()
        var count = 0
        /// Layers drawn, for tests and statistics.
        var drawn = 0
        mutating func flush(_ emit: (CGPath) -> Void) {
            guard count > 0 else { return }
            emit(path)
            path = CGMutablePath()
            count = 0
        }
    }

    private func walk(_ ids: [UUID], parent: UUID?, uniform: Bool, _ state: inout State, _ emit: (CGPath) -> Void) {
        var list = ids
        if uniform, let cull, let index { list = index.candidates(ids, parent: parent, in: cull) }
        for id in list {
            guard let n = doc.nodes[id], n.isVisible, !hidden.contains(id) else { continue }
            let box = n.aabb
            if let cull {
                // Containers that don't clip can have children outside their own box.
                let open = (n.kind == .group && !n.isBoolean) || (n.kind == .frame && !n.clipsContent)
                if !open, !box.insetBy(dx: -1, dy: -1).intersects(cull) { continue }
            }
            if max(box.width, box.height) * zoom >= minimumScreenSize,
               let local = Self.localPath(n, in: doc, paths: paths) {
                state.path.addPath(local, transform: n.transform)
                state.count += 1
                state.drawn += 1
                if state.count >= Self.batch { state.flush(emit) }
            }
            if !n.childIDs.isEmpty && !n.isBoolean { walk(n.childIDs, parent: id, uniform: true, &state, emit) }
        }
    }

    // MARK: Drawing

    /// Draws into a context whose user space is page space (y down), already carrying the camera.
    func draw(page: Int, color: CGColor, lineWidth: CGFloat, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setStrokeColor(color)
        ctx.setLineWidth(lineWidth)
        ctx.setLineJoin(.miter)
        ctx.setLineCap(.butt)
        collect(page: page) { path in
            ctx.addPath(path)
            ctx.strokePath()
        }
    }

    /// Number of layers an outline pass would draw, mainly for tests.
    func drawnCount(page: Int) -> Int {
        var state = State()
        walk(doc.pages[page].rootIDs, parent: nil, uniform: true, &state) { _ in }
        return state.drawn
    }
}
