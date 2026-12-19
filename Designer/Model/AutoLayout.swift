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
    }

    var horizontalPadding: Double? { paddingLeft == paddingRight ? paddingLeft : nil }
    var verticalPadding: Double? { paddingTop == paddingBottom ? paddingTop : nil }

    func scaled(by k: Double) -> AutoLayout {
        var a = self
        a.gap *= k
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

    init(horizontal: LayoutSizeMode = .fixed, vertical: LayoutSizeMode = .fixed, absolute: Bool = false) {
        self.horizontal = horizontal; self.vertical = vertical; self.absolute = absolute
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        horizontal = try c.decodeIfPresent(LayoutSizeMode.self, forKey: .horizontal) ?? .fixed
        vertical = try c.decodeIfPresent(LayoutSizeMode.self, forKey: .vertical) ?? .fixed
        absolute = try c.decodeIfPresent(Bool.self, forKey: .absolute) ?? false
    }

    subscript(axis: Axis) -> LayoutSizeMode {
        get { axis == .horizontal ? horizontal : vertical }
        set { if axis == .horizontal { horizontal = newValue } else { vertical = newValue } }
    }
}

extension Node {
    nonisolated var isAutoLayoutFrame: Bool { kind == .frame && autoLayout != nil }

    nonisolated func ownSize(_ axis: Axis) -> Double { axis == .horizontal ? width : height }

    /// Switches the axes a user just resized by hand to Fixed, as Figma does.
    nonisolated mutating func pinSize(horizontal: Bool, vertical: Bool) {
        guard var s = layoutSizing else { return }
        if horizontal { s.horizontal = .fixed }
        if vertical { s.vertical = .fixed }
        layoutSizing = s
    }
}

/// The layout engine: a pure function from the document's settings to child frames.
///
/// Nodes keep absolute page coordinates, so a solve works in each frame's local space and maps
/// the result through the frame's transform. Widths are resolved before heights because wrapped
/// text height depends on its width; on each axis, hug sizes are measured bottom-up and
/// fill sizes and positions are assigned top-down.
enum AutoLayoutEngine {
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
            return n.textStyle?.sizing.wraps == true ? .fixed : .hug
        }
        switch stored ?? .fixed {
        case .fill: return inFlow ? .fill : .fixed
        case .hug: return n.isAutoLayoutFrame ? .hug : .fixed
        case .fixed: return .fixed
        }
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

        func own(_ id: UUID, _ axis: Axis) -> Double? { axis == .horizontal ? width[id] : height[id] }
    }

    private final class Solver {
        let doc: DesignDocument
        var plan = Plan()
        var natural: [Axis: [UUID: Double]] = [.horizontal: [:], .vertical: [:]]
        init(_ doc: DesignDocument) { self.doc = doc }

        func slotSize(_ n: Node, _ axis: Axis, parent: Node?) -> Double {
            guard AutoLayoutEngine.isRotated(n, in: parent), let parent else { return n.ownSize(axis) }
            let a = radians(n.rotation - parent.rotation)
            let c = abs(cos(a)), s = abs(sin(a))
            return axis == .horizontal ? n.width * c + n.height * s : n.width * s + n.height * c
        }

        func modeOf(_ n: Node, _ axis: Axis, parent: Node?) -> LayoutSizeMode {
            AutoLayoutEngine.mode(of: n, axis, inFlow: parent != nil, rotated: AutoLayoutEngine.isRotated(n, in: parent))
        }

        /// The size a node asks for along an axis: its content for Hug, its stored size when Fixed,
        /// and its minimum (content) size when Fill.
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
            v = max(v, 0)
            natural[axis]?[id] = v
            return v
        }

        func textNatural(_ n: Node, _ axis: Axis, mode: LayoutSizeMode, parent: Node?) -> Double {
            let style = n.textStyle ?? TextStyle()
            let text = n.text ?? ""
            if axis == .horizontal {
                return mode == .fixed ? n.width : TextLayout.measure(text, style: style, runs: n.textRuns, width: nil).width
            }
            if style.sizing == .fixedSize { return n.height }
            // Height follows the width the text ends up with.
            let hugsWidth = modeOf(n, .horizontal, parent: parent) == .hug && style.sizing == .autoWidth
            if hugsWidth { return TextLayout.measure(text, style: style, runs: n.textRuns, width: nil).height }
            let w = plan.width[n.id] ?? n.width
            return TextLayout.measure(text, style: style, runs: n.textRuns, width: CGFloat(max(w, 1))).height
        }

        /// What a frame's in-flow children need along `axis`, padding included. An empty frame
        /// keeps its size.
        func content(_ f: Node, _ axis: Axis) -> Double {
            guard let layout = f.autoLayout else { return f.ownSize(axis) }
            let kids = AutoLayoutEngine.flowChildren(of: f, in: doc)
            guard !kids.isEmpty else { return f.ownSize(axis) }
            let sizes = kids.map { natural($0, axis, parent: f) }
            let pads = layout.paddingStart(axis) + layout.paddingEnd(axis)
            if layout.isPrimary(axis) { return sizes.reduce(0, +) + layout.gap * Double(kids.count - 1) + pads }
            return (sizes.max() ?? 0) + pads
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
            let naturals = kids.map { natural($0, axis, parent: f) }
            var slots = [Double](repeating: 0, count: kids.count)
            var offsets = [Double](repeating: 0, count: kids.count)

            if layout.isPrimary(axis) {
                // A hugging frame already sized itself to its content, so Fill children keep theirs.
                let fills = modes.indices.filter { modes[$0] == .fill && !hugs }
                let fixed = modes.indices.filter { !fills.contains($0) }.reduce(0) { $0 + naturals[$1] }
                let gaps = layout.gap * Double(kids.count - 1)
                let share = fills.isEmpty ? 0 : max((avail - fixed - gaps) / Double(fills.count), 0)
                for i in kids.indices { slots[i] = fills.contains(i) ? share : naturals[i] }
                let used = slots.reduce(0, +)
                var spacing = layout.gap
                var cursor = 0.0
                if layout.spaceBetween && kids.count > 1 && fills.isEmpty && !hugs {
                    spacing = max((avail - used) / Double(kids.count - 1), 0)
                } else {
                    let free = avail - used - spacing * Double(kids.count - 1)
                    let align = layout.spaceBetween ? LayoutAlign.start : layout.primary
                    cursor = align == .start ? 0 : align == .center ? free / 2 : free
                }
                for i in kids.indices {
                    offsets[i] = start + cursor
                    cursor += slots[i] + spacing
                }
            } else {
                for i in kids.indices {
                    slots[i] = modes[i] == .fill ? avail : naturals[i]
                    let free = avail - slots[i]
                    offsets[i] = start + (layout.counter == .start ? 0 : layout.counter == .center ? free / 2 : free)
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
    }

    private static func makePlan(root: UUID, doc: DesignDocument) -> Plan {
        let solver = Solver(doc)
        guard let r = doc.nodes[root] else { return Plan() }
        for axis in [Axis.horizontal, .vertical] {
            let mode = AutoLayoutEngine.mode(of: r, axis, inFlow: false)
            let size = mode == .hug ? solver.natural(root, axis, parent: nil) : r.ownSize(axis)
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
            let plain = f.rotation == 0 && !f.flipX && !f.flipY
            let target = plain ? CGPoint(x: f.x + x + sw / 2, y: f.y + y + sh / 2)
                               : CGPoint(x: x + sw / 2, y: y + sh / 2).applying(t)
            let exact = CGPoint(x: target.x - w / 2, y: target.y - h / 2)
            var changed = abs(w - n.width) > epsilon || abs(h - n.height) > epsilon
                || abs(exact.x - n.x) > epsilon || abs(exact.y - n.y) > epsilon
            if n.kind == .text, !rotated {
                // Text follows its mode: Hug is auto-width, Fixed and Fill wrap at the assigned width.
                let current = n.textStyle?.sizing
                let sizing: TextSizing = mode(of: n, .horizontal, inFlow: true) == .hug ? .autoWidth : (current == .fixedSize ? .fixedSize : .fixedWidth)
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
        var m = CGAffineTransform.identity
        if n.rotation != 0 { m = m.rotated(by: radians(n.rotation)) }
        if n.flipX || n.flipY { m = m.scaledBy(x: n.flipX ? -1 : 1, y: n.flipY ? -1 : 1) }
        let offset = CGPoint(x: -w / 2, y: -h / 2).applying(m)
        n.setCenter(CGPoint(x: corner.x - offset.x, y: corner.y - offset.y))
    }
}
