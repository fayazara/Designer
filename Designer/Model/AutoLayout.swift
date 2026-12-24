import CoreGraphics
import Foundation

// Figma-style auto layout. A frame with `autoLayout` stacks its children along one axis; the
// engine below recomputes their absolute page frames (and Hug/Fill sizes) from those settings.

nonisolated enum LayoutDirection: String, Codable, CaseIterable, Sendable {
    case horizontal, vertical
    var title: String { self == .horizontal ? "Horizontal" : "Vertical" }
}

nonisolated enum LayoutAlign: String, Codable, CaseIterable, Sendable { case start, center, end }

/// How a node is sized along one axis: its own size, its contents (frames with auto layout and
/// text only), or the free space of its auto-layout parent.
nonisolated enum LayoutSizeMode: String, Codable, CaseIterable, Sendable {
    case fixed, hug, fill
    var title: String { rawValue.capitalized }
}

nonisolated struct AutoLayout: Codable, Equatable, Sendable {
    var direction: LayoutDirection = .horizontal
    var gap: Double = 10
    /// Figma's "Auto" gap: children are spread to fill the frame along the stacking axis.
    var spaceBetween = false
    var paddingTop: Double = 0
    var paddingRight: Double = 0
    var paddingBottom: Double = 0
    var paddingLeft: Double = 0
    /// Alignment along the stacking axis (only visible when the frame is larger than its content).
    var primary: LayoutAlign = .start
    /// Alignment across the stacking axis.
    var counter: LayoutAlign = .start
    /// Wrap (horizontal layouts only): children flow onto new rows when they don't fit.
    var wrap = false
    /// Gap between wrapped rows; nil follows `gap`.
    var crossGap: Double?
    /// Figma's "Canvas stacking": the first child paints above the others (default is last on top).
    var firstOnTop = false
    /// Children's strokes count toward their size and spacing (by stroke alignment).
    var includeStrokes = false
    /// Horizontal layouts aligned to the top: align the first text baselines of the children.
    var alignBaseline = false

    init() {}

    // Tolerant decoding keeps files readable if fields are added later.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        direction = try c.decodeIfPresent(LayoutDirection.self, forKey: .direction) ?? .horizontal
        gap = try c.decodeIfPresent(Double.self, forKey: .gap) ?? 10
        spaceBetween = try c.decodeIfPresent(Bool.self, forKey: .spaceBetween) ?? false
        paddingTop = try c.decodeIfPresent(Double.self, forKey: .paddingTop) ?? 0
        paddingRight = try c.decodeIfPresent(Double.self, forKey: .paddingRight) ?? 0
        paddingBottom = try c.decodeIfPresent(Double.self, forKey: .paddingBottom) ?? 0
        paddingLeft = try c.decodeIfPresent(Double.self, forKey: .paddingLeft) ?? 0
        primary = try c.decodeIfPresent(LayoutAlign.self, forKey: .primary) ?? .start
        counter = try c.decodeIfPresent(LayoutAlign.self, forKey: .counter) ?? .start
        wrap = try c.decodeIfPresent(Bool.self, forKey: .wrap) ?? false
        crossGap = try c.decodeIfPresent(Double.self, forKey: .crossGap)
        firstOnTop = try c.decodeIfPresent(Bool.self, forKey: .firstOnTop) ?? false
        includeStrokes = try c.decodeIfPresent(Bool.self, forKey: .includeStrokes) ?? false
        alignBaseline = try c.decodeIfPresent(Bool.self, forKey: .alignBaseline) ?? false
    }

    /// Wrapping only applies to horizontal layouts.
    var wraps: Bool { wrap && direction == .horizontal }
    /// The gap between rows of a wrapping layout.
    var rowGap: Double { crossGap ?? gap }
    /// Baseline alignment applies to horizontal layouts aligned to the top.
    var alignsBaselines: Bool { alignBaseline && direction == .horizontal && counter == .start }

    var horizontalPadding: Double? { paddingLeft == paddingRight ? paddingLeft : nil }
    var verticalPadding: Double? { paddingTop == paddingBottom ? paddingTop : nil }

    func scaled(by k: Double) -> AutoLayout {
        var a = self
        a.gap *= k
        a.crossGap = a.crossGap.map { $0 * k }
        a.paddingTop *= k; a.paddingRight *= k; a.paddingBottom *= k; a.paddingLeft *= k
        return a
    }

    func paddingStart(_ axis: Axis) -> Double { axis == .horizontal ? paddingLeft : paddingTop }
    func paddingEnd(_ axis: Axis) -> Double { axis == .horizontal ? paddingRight : paddingBottom }

    /// Is `axis` the stacking axis?
    func isPrimary(_ axis: Axis) -> Bool { (direction == .horizontal) == (axis == .horizontal) }

    /// Alignment grid cell → (primary, counter) given the direction. Row/column are 0…2.
    static func alignment(row: Int, column: Int, direction: LayoutDirection) -> (primary: LayoutAlign, counter: LayoutAlign) {
        let all: [LayoutAlign] = [.start, .center, .end]
        return direction == .horizontal ? (all[column], all[row]) : (all[row], all[column])
    }

    /// The grid cell (row, column) of the current alignment.
    func gridCell() -> (row: Int, column: Int) {
        func i(_ a: LayoutAlign) -> Int { a == .start ? 0 : a == .center ? 1 : 2 }
        return direction == .horizontal ? (i(counter), i(primary)) : (i(primary), i(counter))
    }

    /// Reads direction, gap and alignment off an existing arrangement of boxes, and returns the
    /// indices in stacking order. With a container, padding is the current inset of the content.
    static func inferred(from boxes: [CGRect], container: CGRect? = nil) -> (layout: AutoLayout, order: [Int]) {
        var layout = AutoLayout()
        let indices = Array(boxes.indices)
        guard boxes.count > 1, let union = CGRect.union(boxes) else {
            if let container, let b = boxes.first { layout.setPadding(from: b, in: container) }
            return (layout, indices)
        }
        func sorted(_ axis: Axis) -> [Int] {
            indices.sorted { axis == .horizontal ? boxes[$0].minX < boxes[$1].minX : boxes[$0].minY < boxes[$1].minY }
        }
        func separated(_ order: [Int], _ axis: Axis) -> Int {
            zip(order, order.dropFirst()).filter { a, b in
                axis == .horizontal ? boxes[b].minX >= boxes[a].maxX - 0.5 : boxes[b].minY >= boxes[a].maxY - 0.5
            }.count
        }
        let byX = sorted(.horizontal), byY = sorted(.vertical)
        let row = separated(byX, .horizontal), column = separated(byY, .vertical)
        layout.direction = row != column ? (row > column ? .horizontal : .vertical) : (union.width >= union.height ? .horizontal : .vertical)
        let order = layout.direction == .horizontal ? byX : byY
        let gaps = zip(order, order.dropFirst()).map { a, b in
            layout.direction == .horizontal ? boxes[b].minX - boxes[a].maxX : boxes[b].minY - boxes[a].maxY
        }
        layout.gap = max((gaps.reduce(0, +) / Double(gaps.count)).rounded(), 0)

        // Cross-axis alignment: whichever of start / centre / end the boxes agree on best.
        func spread(_ v: (CGRect) -> Double) -> Double {
            let values = boxes.map(v)
            return (values.max() ?? 0) - (values.min() ?? 0)
        }
        let horizontal = layout.direction == .horizontal
        let candidates: [(LayoutAlign, Double)] = [
            (.start, spread { horizontal ? $0.minY : $0.minX }),
            (.center, spread { horizontal ? $0.midY : $0.midX }),
            (.end, spread { horizontal ? $0.maxY : $0.maxX }),
        ]
        layout.counter = candidates.min { $0.1 < $1.1 }?.0 ?? .start
        if let container { layout.setPadding(from: union, in: container) }
        return (layout, order)
    }

    private mutating func setPadding(from content: CGRect, in container: CGRect) {
        paddingLeft = max(content.minX - container.minX, 0).rounded()
        paddingTop = max(content.minY - container.minY, 0).rounded()
        paddingRight = max(container.maxX - content.maxX, 0).rounded()
        paddingBottom = max(container.maxY - content.maxY, 0).rounded()
    }
}

nonisolated struct LayoutSizing: Codable, Equatable, Sendable {
    var horizontal: LayoutSizeMode = .fixed
    var vertical: LayoutSizeMode = .fixed
    /// Ignores the parent's auto layout: positioned freely, like Figma's "absolute position".
    var absolute = false
    /// Size limits (Figma's min / max width and height); nil is unlimited. They clamp Hug, Fill
    /// and Fixed sizes alike, on layers inside an auto layout and on auto-layout frames.
    var minWidth: Double?
    var maxWidth: Double?
    var minHeight: Double?
    var maxHeight: Double?

    init(horizontal: LayoutSizeMode = .fixed, vertical: LayoutSizeMode = .fixed, absolute: Bool = false) {
        self.horizontal = horizontal; self.vertical = vertical; self.absolute = absolute
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        horizontal = try c.decodeIfPresent(LayoutSizeMode.self, forKey: .horizontal) ?? .fixed
        vertical = try c.decodeIfPresent(LayoutSizeMode.self, forKey: .vertical) ?? .fixed
        absolute = try c.decodeIfPresent(Bool.self, forKey: .absolute) ?? false
        minWidth = try c.decodeIfPresent(Double.self, forKey: .minWidth)
        maxWidth = try c.decodeIfPresent(Double.self, forKey: .maxWidth)
        minHeight = try c.decodeIfPresent(Double.self, forKey: .minHeight)
        maxHeight = try c.decodeIfPresent(Double.self, forKey: .maxHeight)
    }

    func minimum(_ axis: Axis) -> Double? { axis == .horizontal ? minWidth : minHeight }
    func maximum(_ axis: Axis) -> Double? { axis == .horizontal ? maxWidth : maxHeight }

    mutating func setMinimum(_ axis: Axis, _ v: Double?) {
        if axis == .horizontal { minWidth = v } else { minHeight = v }
    }
    mutating func setMaximum(_ axis: Axis, _ v: Double?) {
        if axis == .horizontal { maxWidth = v } else { maxHeight = v }
    }

    /// `v` held between the limits along `axis`; the minimum wins if they cross.
    func clamp(_ v: Double, _ axis: Axis) -> Double {
        var r = v
        if let hi = maximum(axis) { r = min(r, hi) }
        if let lo = minimum(axis) { r = max(r, lo) }
        return r
    }

    func scaled(by k: Double) -> LayoutSizing {
        var s = self
        s.minWidth = minWidth.map { $0 * k }; s.maxWidth = maxWidth.map { $0 * k }
        s.minHeight = minHeight.map { $0 * k }; s.maxHeight = maxHeight.map { $0 * k }
        return s
    }

    var hasLimits: Bool { minWidth != nil || maxWidth != nil || minHeight != nil || maxHeight != nil }

    subscript(axis: Axis) -> LayoutSizeMode {
        get { axis == .horizontal ? horizontal : vertical }
        set { if axis == .horizontal { horizontal = newValue } else { vertical = newValue } }
    }
}

extension Node {
    nonisolated var isAutoLayoutFrame: Bool { kind == .frame && autoLayout != nil }

    /// An auto-layout frame whose first child paints above the rest (Figma's "First on top").
    nonisolated var paintsFirstOnTop: Bool { kind == .frame && autoLayout?.firstOnTop == true }

    nonisolated func ownSize(_ axis: Axis) -> Double { axis == .horizontal ? width : height }

    /// Switches the axes a user just resized by hand to Fixed, as Figma does.
    nonisolated mutating func pinSize(horizontal: Bool, vertical: Bool) {
        guard var s = layoutSizing else { return }
        if horizontal { s.horizontal = .fixed }
        if vertical { s.vertical = .fixed }
        layoutSizing = s
    }
}

extension Node {
    /// How far strokes reach past the box on each side, by alignment (inside strokes reach nowhere).
    /// Only boxes (not paths, text or groups) have a stroke edge a layout can account for.
    nonisolated var strokeInsets: (left: Double, top: Double, right: Double, bottom: Double) {
        var r = (left: 0.0, top: 0.0, right: 0.0, bottom: 0.0)
        guard kind != .group, kind != .text, !isPathBased else { return r }
        let sides = activeStrokeSides
        for s in strokes where s.isEnabled && s.width > 0 {
            let f: Double = s.align == .outside ? 1 : s.align == .center ? 0.5 : 0
            guard f > 0 else { continue }
            let w = sides ?? StrokeSides(s.width)
            r.left = max(r.left, w.left * f); r.top = max(r.top, w.top * f)
            r.right = max(r.right, w.right * f); r.bottom = max(r.bottom, w.bottom * f)
        }
        return r
    }
}

/// The layout engine: a pure function from the document's settings to child frames.
///
/// Nodes keep absolute page coordinates, so a solve works in each frame's local space and maps
/// the result through the frame's transform. Widths are resolved before heights because wrapped
/// text height depends on its width; on each axis, hug sizes are measured bottom-up and
/// fill sizes and positions are assigned top-down.
nonisolated enum AutoLayoutEngine {
    // MARK: Queries

    /// Does the parent's layout position this node? Hidden and absolute children are left alone.
    static func isInFlow(_ id: UUID, in doc: DesignDocument) -> Bool {
        guard let n = doc.nodes[id], n.isVisible, n.layoutSizing?.absolute != true,
              let p = n.parentID, doc.nodes[p]?.isAutoLayoutFrame == true else { return false }
        return true
    }

    static func flowChildren(of frame: Node, in doc: DesignDocument) -> [UUID] {
        frame.childIDs.filter { isInFlow($0, in: doc) }
    }

    /// Rotated relative to the parent frame: such nodes keep their size and are placed by their bounds.
    static func isRotated(_ n: Node, in parent: Node?) -> Bool {
        guard let parent else { return false }
        if n.axisTilt != nil || parent.axisTilt != nil {
            let relative = n.transform.concatenating(parent.transform.inverted())
            return abs(relative.b) > 1e-6 || abs(relative.c) > 1e-6
        }
        let r = abs(normalizeDegrees(n.rotation - parent.rotation))
        return r > 0.001 && r < 359.999
    }

    /// The sizing a node actually gets along `axis`, after dropping modes that don't apply
    /// (Hug on a plain shape, Fill outside a layout, text height…).
    static func mode(of n: Node, _ axis: Axis, inFlow: Bool, rotated: Bool = false) -> LayoutSizeMode {
        if n.kind == .group || n.isPathBased || rotated { return .fixed }
        let stored = n.layoutSizing?[axis]
        if n.kind == .text {
            if axis == .vertical { return n.textStyle?.sizing == .fixedSize ? .fixed : .hug }
            if stored == .fill && inFlow { return .fill }
            // Hugging text with a max width wraps at the limit and still hugs below it.
            if stored == .hug && n.layoutSizing?.maxWidth != nil { return .hug }
            return n.textStyle?.sizing.wraps == true ? .fixed : .hug
        }
        switch stored ?? .fixed {
        case .fill: return inFlow ? .fill : .fixed
        case .hug: return n.isAutoLayoutFrame ? .hug : .fixed
        case .fixed: return .fixed
        }
    }

    /// Can the node carry min / max sizes? Layers an auto layout sizes, and auto-layout frames.
    static func supportsLimits(_ n: Node, inFlow: Bool) -> Bool {
        (inFlow || n.isAutoLayoutFrame) && n.kind != .group && !n.isPathBased
    }

    /// The modes a node may choose from along an axis.
    static func availableModes(for n: Node, _ axis: Axis, inFlow: Bool) -> [LayoutSizeMode] {
        if n.kind == .group || n.isPathBased { return [.fixed] }
        if n.kind == .text { return axis == .vertical ? [.hug] : inFlow ? [.fixed, .hug, .fill] : [.fixed, .hug] }
        var modes: [LayoutSizeMode] = [.fixed]
        if n.isAutoLayoutFrame { modes.append(.hug) }
        if inFlow { modes.append(.fill) }
        return modes
    }

    // MARK: Entry points

    /// The auto-layout frames whose result depends on `ids`: the frame a node sits in, and the
    /// auto-layout frames above it (looking through groups, stopping at plain frames).
    static func affectedFrames(for ids: [UUID]?, in doc: DesignDocument) -> Set<UUID> {
        var out = Set<UUID>()
        guard let ids else {
            for (id, n) in doc.nodes where n.isAutoLayoutFrame { out.insert(id) }
            return out
        }
        for id in ids {
            guard let start = doc.nodes[id] else { continue }
            if start.isAutoLayoutFrame { out.insert(id) }
            var cur = id
            var steps = 0
            while let p = doc.nodes[cur]?.parentID, let parent = doc.nodes[p], steps < 512 {
                steps += 1
                if parent.kind == .group { cur = p; continue }
                guard parent.isAutoLayoutFrame else { break }
                // The node itself may have just been hidden or made absolute; its parent still reflows.
                if cur != id && doc.nodes[cur]?.layoutSizing?.absolute == true { break }
                out.insert(p)
                cur = p
            }
        }
        return out
    }

    /// Frames to solve, deepest first, without those already covered by an ancestor's solve.
    static func roots(of frames: Set<UUID>, in doc: DesignDocument) -> [UUID] {
        func covered(_ id: UUID) -> Bool {
            var cur = id
            var steps = 0
            while isInFlow(cur, in: doc), let p = doc.nodes[cur]?.parentID, steps < 512 {
                steps += 1
                if frames.contains(p) { return true }
                cur = p
            }
            return false
        }
        return frames.filter { !covered($0) }.sorted { doc.depth(of: $0) > doc.depth(of: $1) }
    }

    /// Re-lays out everything `ids` can affect (the whole document for nil). Returns the frames
    /// that were solved, so callers can invalidate their subtrees.
    @discardableResult
    static func solve(_ doc: inout DesignDocument, ids: [UUID]?) -> [UUID] {
        let frames = affectedFrames(for: ids, in: doc)
        guard !frames.isEmpty else { return [] }
        let solved = roots(of: frames, in: doc)
        for root in solved {
            guard doc.nodes[root] != nil else { continue }
            let plan = makePlan(root: root, doc: doc)
            apply(plan, root: root, to: &doc)
            doc.refreshAncestorGroups(of: root)
        }
        return solved
    }

    // MARK: Planning

    private struct Plan {
        var width: [UUID: Double] = [:]
        var height: [UUID: Double] = [:]
        /// Slot rectangle in the parent frame's local space (differs from the node's own size only
        /// for rotated nodes, which are placed by their bounds).
        var slotX: [UUID: Double] = [:]
        var slotY: [UUID: Double] = [:]
        var slotW: [UUID: Double] = [:]
        var slotH: [UUID: Double] = [:]
        /// The rows of each wrapping frame, decided while solving widths and used for heights.
        var rows: [UUID: [[UUID]]] = [:]
        /// Hugging text that hit its max width and so wraps there.
        var wrappedText: Set<UUID> = []

        func own(_ id: UUID, _ axis: Axis) -> Double? { axis == .horizontal ? width[id] : height[id] }
    }

    /// What a child asks for along the axis perpendicular to a row (or along it, when breaking rows).
    private struct Item {
        var size: Double
        var start: Double
        var end: Double
        /// First baseline measured from the top of the box, for baseline alignment.
        var baseline: Double?
        var outer: Double { size + start + end }
    }

    private static let tolerance = 1e-6

    private final class Solver {
        let doc: DesignDocument
        var plan = Plan()
        var natural: [Axis: [UUID: Double]] = [.horizontal: [:], .vertical: [:]]
        init(_ doc: DesignDocument) { self.doc = doc }

        func slotSize(_ n: Node, _ axis: Axis, parent: Node?) -> Double {
            guard AutoLayoutEngine.isRotated(n, in: parent), let parent else { return n.ownSize(axis) }
            if n.axisTilt != nil || parent.axisTilt != nil {
                let bounds = n.localRect.applying(n.transform.concatenating(parent.transform.inverted()))
                return axis == .horizontal ? bounds.width : bounds.height
            }
            let a = radians(n.rotation - parent.rotation)
            let c = abs(cos(a)), s = abs(sin(a))
            return axis == .horizontal ? n.width * c + n.height * s : n.width * s + n.height * c
        }

        func modeOf(_ n: Node, _ axis: Axis, parent: Node?) -> LayoutSizeMode {
            AutoLayoutEngine.mode(of: n, axis, inFlow: parent != nil, rotated: AutoLayoutEngine.isRotated(n, in: parent))
        }

        /// Layers whose size the layout may change (and so may limit).
        func resizable(_ n: Node, parent: Node?) -> Bool {
            n.kind != .group && !n.isPathBased && !AutoLayoutEngine.isRotated(n, in: parent)
        }

        /// The stroke reach on the two ends of `axis` when the layout counts strokes.
        func outsets(_ n: Node, _ axis: Axis, layout: AutoLayout, parent: Node?) -> (Double, Double) {
            guard layout.includeStrokes, !AutoLayoutEngine.isRotated(n, in: parent) else { return (0, 0) }
            let i = n.strokeInsets
            return axis == .horizontal ? (i.left, i.right) : (i.top, i.bottom)
        }

        /// The size a node asks for along an axis: its content for Hug, its stored size when Fixed,
        /// and its minimum (content) size when Fill. Always within the node's min / max.
        func natural(_ id: UUID, _ axis: Axis, parent: Node?) -> Double {
            if let v = natural[axis]?[id] { return v }
            guard let n = doc.nodes[id] else { return 0 }
            let rotated = AutoLayoutEngine.isRotated(n, in: parent)
            let mode = modeOf(n, axis, parent: parent)
            var v: Double
            if rotated {
                v = slotSize(n, axis, parent: parent)
            } else if n.kind == .text {
                v = textNatural(n, axis, mode: mode, parent: parent)
            } else if n.isAutoLayoutFrame && mode != .fixed {
                v = content(n, axis)
            } else {
                v = n.ownSize(axis)
            }
            if resizable(n, parent: parent), let limits = n.layoutSizing {
                if n.kind == .text, axis == .horizontal, mode == .hug, let hi = limits.maxWidth, v > hi { plan.wrappedText.insert(id) }
                v = limits.clamp(v, axis)
            }
            v = max(v, 0)
            natural[axis]?[id] = v
            return v
        }

        func textNatural(_ n: Node, _ axis: Axis, mode: LayoutSizeMode, parent: Node?) -> Double {
            let style = n.textStyle ?? TextStyle()
            let text = n.text ?? ""
            // Imported text keeps the room its own font takes, which may not be installed here.
            if n.importedGlyphs?.matches(n) == true, plan.width[n.id].map({ abs($0 - n.width) < 1e-6 }) ?? true { return n.ownSize(axis) }
            if axis == .horizontal {
                return mode == .fixed ? n.width : TextLayout.measure(text, style: style, runs: n.textRuns, width: nil).width
            }
            if style.sizing == .fixedSize { return n.height }
            // Height follows the width the text ends up with.
            let hugsWidth = modeOf(n, .horizontal, parent: parent) == .hug && style.sizing == .autoWidth && !plan.wrappedText.contains(n.id)
            if hugsWidth { return TextLayout.measure(text, style: style, runs: n.textRuns, width: nil).height }
            let w = plan.width[n.id] ?? n.width
            return TextLayout.measure(text, style: style, runs: n.textRuns, width: CGFloat(max(w, 1))).height
        }

        /// What a Fill child counts for when rows are formed: its minimum, so it never forces a
        /// break by itself and takes whatever its row has left.
        func fillBasis(_ n: Node, _ axis: Axis, parent: Node) -> Double {
            let lo = n.layoutSizing?.minimum(axis) ?? 0
            if n.kind == .text || n.isAutoLayoutFrame { return max(natural(n.id, axis, parent: parent), lo) }
            return lo
        }

        func item(_ id: UUID, _ axis: Axis, in f: Node, layout: AutoLayout, wrapped: Bool) -> Item {
            guard let n = doc.nodes[id] else { return Item(size: 0, start: 0, end: 0) }
            let mode = modeOf(n, axis, parent: f)
            let (s, e) = outsets(n, axis, layout: layout, parent: f)
            let size = wrapped && mode == .fill ? fillBasis(n, axis, parent: f) : natural(id, axis, parent: f)
            var base: Double?
            if axis == .vertical, layout.alignsBaselines, mode != .fill { base = baseline(id, parent: f, layout: layout) }
            return Item(size: size, start: s, end: e, baseline: base)
        }

        /// The first text baseline of a layer, from its top: a text layer's own, or that of the
        /// text at the top-left of a frame whose content starts at its top edge.
        func baseline(_ id: UUID, parent: Node, layout: AutoLayout) -> Double? {
            guard let n = doc.nodes[id], !AutoLayoutEngine.isRotated(n, in: parent) else { return nil }
            if n.kind == .text { return TextLayout.firstBaseline(of: n) }
            guard n.isAutoLayoutFrame, let l = n.autoLayout, let first = AutoLayoutEngine.flowChildren(of: n, in: doc).first,
                  l.direction == .horizontal ? l.counter == .start : l.primary == .start,
                  let child = doc.nodes[first], let b = baseline(first, parent: n, layout: l) else { return nil }
            return l.paddingTop + outsets(child, .vertical, layout: l, parent: n).0 + b
        }

        /// Where each item of a row sits across the stacking axis, and how tall the row is.
        func lineExtent(_ items: [Item]) -> Double {
            let b = items.compactMap { i in i.baseline.map { i.start + $0 } }.max()
            return items.map { i in
                let off = b != nil && i.baseline != nil ? b! - (i.start + i.baseline!) : 0
                return off + i.outer
            }.max() ?? 0
        }

        /// What a frame's in-flow children need along `axis`, padding included. An empty frame
        /// keeps its size. A wrapping frame hugs its width as a single row; its height is the rows.
        func content(_ f: Node, _ axis: Axis) -> Double {
            guard let layout = f.autoLayout else { return f.ownSize(axis) }
            let kids = AutoLayoutEngine.flowChildren(of: f, in: doc)
            guard !kids.isEmpty else { return f.ownSize(axis) }
            let pads = layout.paddingStart(axis) + layout.paddingEnd(axis)
            if layout.isPrimary(axis) {
                let sum = kids.reduce(0.0) { $0 + item($1, axis, in: f, layout: layout, wrapped: false).outer }
                return sum + layout.gap * Double(kids.count - 1) + pads
            }
            let wrapped = layout.wraps && axis == .vertical
            let rows = wrapped ? (plan.rows[f.id] ?? [kids]) : [kids]
            let heights = rows.map { lineExtent($0.map { item($0, axis, in: f, layout: layout, wrapped: wrapped) }) }
            return heights.reduce(0, +) + (wrapped ? layout.rowGap * Double(rows.count - 1) : 0) + pads
        }

        /// Shares `space` between Fill children within their min / max (flexbox style: children
        /// that can't take an equal share are frozen at their limit and the rest re-share).
        func share(_ space: Double, limits: [(lo: Double?, hi: Double?)]) -> [Double] {
            var result = [Double](repeating: 0, count: limits.count)
            var remaining = Array(limits.indices)
            var space = space
            while !remaining.isEmpty {
                let eq = max(space / Double(remaining.count), 0)
                let low = remaining.filter { limits[$0].lo.map { eq < $0 - tolerance } ?? false }
                let high = low.isEmpty ? remaining.filter { limits[$0].hi.map { eq > $0 + tolerance } ?? false } : []
                if low.isEmpty && high.isEmpty {
                    for i in remaining { result[i] = eq }
                    break
                }
                for i in low + high {
                    result[i] = low.isEmpty ? limits[i].hi! : limits[i].lo!
                    space -= result[i]
                }
                remaining.removeAll { low.contains($0) || high.contains($0) }
            }
            return result
        }

        func aligned(_ align: LayoutAlign, _ free: Double) -> Double {
            align == .start ? 0 : align == .center ? free / 2 : free
        }

        /// Gives each in-flow child of `id` its size and slot along `axis`, then recurses.
        func assign(_ id: UUID, _ axis: Axis, size: Double, hugs: Bool) {
            guard let f = doc.nodes[id], let layout = f.autoLayout else { return }
            if axis == .horizontal { plan.width[id] = size } else { plan.height[id] = size }
            let kids = AutoLayoutEngine.flowChildren(of: f, in: doc)
            guard !kids.isEmpty else { return }
            let avail = max(size - layout.paddingStart(axis) - layout.paddingEnd(axis), 0)
            let start = layout.paddingStart(axis)
            let nodes = kids.compactMap { doc.nodes[$0] }
            let modes = nodes.map { modeOf($0, axis, parent: f) }
            let outs = nodes.map { outsets($0, axis, layout: layout, parent: f) }
            var slots = [Double](repeating: 0, count: kids.count)
            var offsets = [Double](repeating: 0, count: kids.count)

            if layout.isPrimary(axis) {
                // A hugging frame that wasn't clamped already sized itself to its content, so Fill
                // children keep theirs.
                let frozen = hugs && abs(size - content(f, axis)) < tolerance
                var rows = [Array(kids.indices)]
                if layout.wraps && !frozen {
                    rows = breakRows(kids, in: f, layout: layout, avail: avail, outs: outs)
                }
                if layout.wraps { plan.rows[id] = rows.map { $0.map { kids[$0] } } }
                for row in rows {
                    let fills = row.filter { modes[$0] == .fill && !frozen }
                    var outer = 0.0
                    for i in row where !fills.contains(i) {
                        slots[i] = natural(kids[i], axis, parent: f)
                        outer += slots[i] + outs[i].0 + outs[i].1
                    }
                    if !fills.isEmpty {
                        let reserved = fills.reduce(0.0) { $0 + outs[$1].0 + outs[$1].1 }
                        let space = avail - outer - layout.gap * Double(row.count - 1) - reserved
                        let limits = fills.map { (nodes[$0].layoutSizing?.minimum(axis), nodes[$0].layoutSizing?.maximum(axis)) }
                        for (k, v) in share(space, limits: limits).enumerated() {
                            slots[fills[k]] = v
                            outer += v + outs[fills[k]].0 + outs[fills[k]].1
                        }
                    }
                    var spacing = layout.gap
                    var cursor = 0.0
                    if layout.spaceBetween && row.count > 1 && fills.isEmpty && !frozen {
                        spacing = max((avail - outer) / Double(row.count - 1), 0)
                    } else {
                        let free = avail - outer - spacing * Double(row.count - 1)
                        cursor = aligned(layout.spaceBetween ? .start : layout.primary, free)
                    }
                    for i in row {
                        offsets[i] = start + cursor + outs[i].0
                        cursor += slots[i] + outs[i].0 + outs[i].1 + spacing
                    }
                }
            } else {
                let wrapped = layout.wraps && axis == .vertical
                var lines = [Array(kids.indices)]
                if wrapped, let rows = plan.rows[id] {
                    lines = rows.map { row in row.compactMap { kids.firstIndex(of: $0) } }
                }
                let items = kids.indices.map { item(kids[$0], axis, in: f, layout: layout, wrapped: wrapped) }
                let extents = wrapped ? lines.map { lineExtent($0.map { items[$0] }) } : [avail]
                var cursor = start
                if wrapped {
                    let total = extents.reduce(0, +) + layout.rowGap * Double(lines.count - 1)
                    cursor += aligned(layout.counter, avail - total)
                }
                for (j, line) in lines.enumerated() {
                    let lineSize = extents[j]
                    let base = line.compactMap { i in items[i].baseline.map { items[i].start + $0 } }.max()
                    for i in line {
                        let it = items[i]
                        if modes[i] == .fill {
                            let limits = nodes[i].layoutSizing
                            slots[i] = limits?.clamp(max(lineSize - it.start - it.end, 0), axis) ?? max(lineSize - it.start - it.end, 0)
                        } else {
                            slots[i] = natural(kids[i], axis, parent: f)
                        }
                        let outer = slots[i] + it.start + it.end
                        if let base, let b = it.baseline {
                            offsets[i] = cursor + (base - (it.start + b)) + it.start
                        } else {
                            offsets[i] = cursor + aligned(layout.counter, lineSize - outer) + it.start
                        }
                    }
                    cursor += lineSize + layout.rowGap
                }
            }

            for (i, kid) in kids.enumerated() {
                let n = nodes[i]
                let rotated = AutoLayoutEngine.isRotated(n, in: f)
                let own = rotated ? n.ownSize(axis) : slots[i]
                if axis == .horizontal {
                    plan.width[kid] = own; plan.slotX[kid] = offsets[i]; plan.slotW[kid] = slots[i]
                } else {
                    plan.height[kid] = own; plan.slotY[kid] = offsets[i]; plan.slotH[kid] = slots[i]
                }
                if n.isAutoLayoutFrame { assign(kid, axis, size: own, hugs: modes[i] == .hug) }
            }
        }

        /// Greedy row breaking: a child goes on the current row if it fits, else starts a new one.
        func breakRows(_ kids: [UUID], in f: Node, layout: AutoLayout, avail: Double, outs: [(Double, Double)]) -> [[Int]] {
            var rows: [[Int]] = [[]]
            var used = 0.0
            for i in kids.indices {
                let w = item(kids[i], .horizontal, in: f, layout: layout, wrapped: true).size + outs[i].0 + outs[i].1
                if rows[rows.count - 1].isEmpty {
                    rows[rows.count - 1].append(i)
                    used = w
                } else if used + layout.gap + w <= avail + tolerance {
                    rows[rows.count - 1].append(i)
                    used += layout.gap + w
                } else {
                    rows.append([i])
                    used = w
                }
            }
            return rows
        }
    }

    private static func makePlan(root: UUID, doc: DesignDocument) -> Plan {
        let solver = Solver(doc)
        guard let r = doc.nodes[root] else { return Plan() }
        for axis in [Axis.horizontal, .vertical] {
            let mode = AutoLayoutEngine.mode(of: r, axis, inFlow: false)
            var size = mode == .hug ? solver.natural(root, axis, parent: nil) : r.ownSize(axis)
            if mode != .hug, let limits = r.layoutSizing { size = limits.clamp(size, axis) }
            solver.assign(root, axis, size: max(size, 0.01), hugs: mode == .hug)
        }
        return solver.plan
    }

    // MARK: Applying

    private static let epsilon = 1e-6

    private static func apply(_ plan: Plan, root: UUID, to doc: inout DesignDocument) {
        guard var r = doc.nodes[root] else { return }
        let w = plan.width[root] ?? r.width, h = plan.height[root] ?? r.height
        if abs(w - r.width) > epsilon || abs(h - r.height) > epsilon {
            let old = r
            setSizeKeepingTopLeft(&r, width: w, height: h)
            doc.nodes[root] = r
            // Absolute children follow their constraints when the layout grows or shrinks the frame.
            ConstraintEngine.reflow(frame: root, from: old, in: &doc)
        }
        place(children: root, plan: plan, in: &doc)
    }

    private static func place(children frameID: UUID, plan: Plan, in doc: inout DesignDocument) {
        guard let f = doc.nodes[frameID], f.isAutoLayoutFrame else { return }
        let t = f.transform
        for kid in flowChildren(of: f, in: doc) {
            guard var n = doc.nodes[kid], let w = plan.width[kid], let h = plan.height[kid],
                  let x = plan.slotX[kid], let y = plan.slotY[kid], let sw = plan.slotW[kid], let sh = plan.slotH[kid] else { continue }
            let rotated = isRotated(n, in: f)
            let oldTL = CGPoint.zero.applying(n.transform)
            let oldSize = CGSize(width: n.width, height: n.height)
            // Plain frames are the common case; computing their positions directly keeps them exact.
            let plain = f.axisTilt == nil && f.rotation == 0 && !f.flipX && !f.flipY
            let target = plain ? CGPoint(x: f.x + x + sw / 2, y: f.y + y + sh / 2)
                               : CGPoint(x: x + sw / 2, y: y + sh / 2).applying(t)
            let exact = CGPoint(x: target.x - w / 2, y: target.y - h / 2)
            var changed = abs(w - n.width) > epsilon || abs(h - n.height) > epsilon
                || abs(exact.x - n.x) > epsilon || abs(exact.y - n.y) > epsilon
            if n.kind == .text, !rotated {
                // Text follows its mode: Hug is auto-width, Fixed and Fill wrap at the assigned width.
                let current = n.textStyle?.sizing
                let hugs = mode(of: n, .horizontal, inFlow: true) == .hug && !plan.wrappedText.contains(kid)
                let sizing: TextSizing = hugs ? .autoWidth : (current == .fixedSize ? .fixedSize : .fixedWidth)
                if current != sizing { n.textStyle?.sizing = sizing; changed = true }
            }
            if changed {
                n.width = max(w, 0.01)
                n.height = max(h, 0.01)
                n.x = exact.x
                n.y = exact.y
                doc.nodes[kid] = n
                // Contents without a layout of their own stay put relative to the node's top-left.
                let d = CGPoint.zero.applying(n.transform) - oldTL
                if abs(d.x) > epsilon || abs(d.y) > epsilon {
                    for c in n.childIDs { doc.translate(c, dx: d.x, dy: d.y) }
                }
                // Resized by the layout (Fill, Hug): children not placed by a layout follow their constraints.
                if n.kind == .frame, abs(n.width - oldSize.width) > epsilon || abs(n.height - oldSize.height) > epsilon {
                    var before = n
                    setSizeKeepingTopLeft(&before, width: oldSize.width, height: oldSize.height)
                    ConstraintEngine.reflow(frame: kid, from: before, in: &doc)
                }
            }
            if n.isAutoLayoutFrame { place(children: kid, plan: plan, in: &doc) }
        }
    }

    /// Resizes a node keeping its (rotated) top-left corner where it is.
    static func setSizeKeepingTopLeft(_ n: inout Node, width w: Double, height h: Double) {
        let corner = CGPoint.zero.applying(n.transform)
        n.width = w
        n.height = h
        let offset = CGSize(width: -w / 2, height: -h / 2).applying(n.transform)
        n.setCenter(CGPoint(x: corner.x - offset.width, y: corner.y - offset.height))
    }
}
