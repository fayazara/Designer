import CoreGraphics
import Foundation

/// Looks for mistakes that are hard to see in a screenshot: text that is cut off or hard to read,
/// layers a couple of points out of line, colours that nearly match a style.
///
/// Runs by itself on what an agent just changed, and on whole pages through `check_design`. It
/// reads the model rather than pixels, and stays quiet where it can't be sure (text over a photo
/// or gradient), because a warning that is often wrong gets ignored.
nonisolated struct AgentChecks {
    enum Rule: String, CaseIterable {
        case clippedText = "clipped-text"
        case overflow
        case overlap
        case contrast = "low-contrast"
        case misaligned
        case spacing = "odd-spacing"
        case offStyle = "off-style"
        /// Found only by a stress test.
        case emptyState = "no-empty-state"
        case staysLight = "stays-light"
    }

    struct Issue: Hashable {
        var rule: Rule
        var id: UUID
        /// The other layer involved, if any.
        var other: UUID?
        var message: String

        /// The same problem before and after an edit, even if its numbers changed.
        var key: [String] { [rule.rawValue, id.uuidString, other?.uuidString ?? ""] }
    }

    private let doc: DesignDocument
    private let ids: [UUID]
    private var issues: [Issue] = []
    private var pairs = Set<Set<UUID>>()
    private var usesFourPointSpacing: Bool?
    private var known: [(id: UUID, name: String, color: RGBA, isVariable: Bool)]?

    /// Problems with `ids` themselves and how they sit among their siblings.
    static func run(_ ids: [UUID], in doc: DesignDocument) -> [Issue] {
        var checks = AgentChecks(doc: doc, ids: ids)
        for id in ids { checks.check(id) }
        return checks.issues
    }

    private init(doc: DesignDocument, ids: [UUID]) { self.doc = doc; self.ids = ids }

    private mutating func check(_ id: UUID) {
        guard let n = doc.nodes[id], doc.isEffectivelyVisible(id), n.opacity > 0, n.width > 0 || n.height > 0,
              !doc.ancestors(of: id).contains(where: { doc.nodes.isBoolean($0) }) else { return }
        if n.kind == .text, !(n.text ?? "").isEmpty {
            clipping(n)
            contrast(n)
        }
        overflow(n)
        overlaps(n)
        alignment(n)
        spacing(n)
        colors(n)
    }

    private mutating func add(_ rule: Rule, _ id: UUID, other: UUID? = nil, _ message: String) {
        issues.append(Issue(rule: rule, id: id, other: other, message: message))
    }

    private func f(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v) }

    // MARK: Text

    /// Where the words themselves are, which in a fixed box is less than the layer.
    private func inkRect(_ n: Node) -> CGRect {
        guard n.rotation == 0, n.axisTilt == nil, let s = n.textStyle else { return n.aabb }
        var natural = s
        natural.sizing = .autoWidth
        let free = TextLayout.measure(n.text ?? "", style: natural, runs: n.textRuns, width: nil)
        let width = min(free.width, n.width)
        let height = min(s.sizing.wraps ? TextLayout.measure(n.text ?? "", style: s, runs: n.textRuns, width: n.width).height : free.height, n.height)
        let x = s.align == .left ? n.x : s.align == .center ? n.x + (n.width - width) / 2 : n.x + n.width - width
        let y = n.y + (n.height - height) * (s.sizing == .fixedSize ? (s.verticalAlign ?? .top).factor : 0)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private mutating func clipping(_ n: Node) {
        guard n.rotation == 0, let s = n.textStyle, n.importedGlyphs?.matches(n) != true else { return }
        if s.sizing == .fixedSize, !s.truncates {
            let needed = TextLayout.measure(n.text ?? "", style: s, runs: n.textRuns, width: n.width).height
            if needed > n.height + 2 { add(.clippedText, n.id, "needs \(f(needed)) pt of height but its box is \(f(n.height))") }
        }
        let ink = inkRect(n)
        for a in doc.ancestors(of: n.id) {
            guard let frame = doc.nodes[a], frame.kind == .frame else { continue }
            if frame.resolvedOverflow != .none { return }
            guard frame.clipsContent, frame.rotation == 0 else { continue }
            let sideways = max(frame.x - ink.minX, ink.maxX - (frame.x + frame.width))
            let upright = max(frame.y - ink.minY, ink.maxY - (frame.y + frame.height))
            let past = max(sideways, upright)
            // A line box is taller than its letters, so losing a sliver of it cuts nothing.
            if sideways > 1 || upright > s.fontSize * 0.25 {
                add(.clippedText, n.id, other: a, ink.intersects(frame.rect) ? "is cut off by \(f(past)) pt at the edge of \"\(frame.name)\"" : "is outside \"\(frame.name)\", which hides it")
                return
            }
        }
    }

    private mutating func contrast(_ n: Node) {
        guard n.blendMode == .normal, n.rotation == 0, let paint = n.fills.last(where: \.isEnabled), paint.kind == .solid, !n.hasColorRuns,
              n.fills.filter(\.isEnabled).count == 1, let back = backdrop(of: n) else { return }
        let alpha = doc.ancestors(of: n.id).reduce(n.opacity) { $0 * (doc.nodes[$1]?.opacity ?? 1) }
        let ratio = Self.contrast(Self.over(paint.color.withAlpha(paint.color.a * alpha), back), back)
        let s = n.textStyle ?? TextStyle()
        let isLarge = s.fontSize >= 24 || (s.fontSize >= 18.66 && s.weight >= 700)
        let wanted = isLarge ? 3 : 4.5
        if ratio < wanted - 0.05 {
            add(.contrast, n.id, "#\(paint.color.hex)\(paint.color.a * alpha < 0.995 ? " at \(Int((paint.color.a * alpha * 100).rounded()))%" : "") on #\(back.hex) is \(String(format: "%.1f", ratio)):1; \(isLarge ? "large " : "")text needs \(f(wanted)):1")
        }
    }

    /// The flat colour behind a layer, or nil when it can't be told (pictures, gradients, partly covered).
    private func backdrop(of n: Node) -> RGBA? {
        let area = inkRect(n).insetBy(dx: 1, dy: 1)
        var veils: [RGBA] = []
        func settle(_ base: RGBA) -> RGBA { veils.reversed().reduce(base) { Self.over($1, $0) } }

        enum Cover { case none, solid(RGBA), unknown }
        /// What a layer's own fills put behind the area.
        func paint(_ m: Node) -> Cover {
            guard m.hasVisibleFill || m.backgroundBlur != nil else { return .none }
            guard m.rect.contains(area), m.rotation == 0, m.axisTilt == nil, m.blendMode == .normal, m.activeLayerBlur == nil,
                  [.frame, .rectangle, .ellipse].contains(m.kind), m.isMask != true, m.arc == nil else { return .unknown }
            let fills = m.fills.filter(\.isEnabled)
            guard fills.allSatisfy({ $0.kind == .solid && ($0.blendMode ?? .normal) == .normal }) else { return .unknown }
            var c = RGBA.clear
            for p in fills { c = c.a == 0 ? p.color : Self.over(p.color, c) }
            return .solid(c)
        }
        var cur = n.id
        while true {
            let parent = doc.nodes.parent(of: cur)
            let siblings = doc.siblings(of: cur)
            guard let at = siblings.firstIndex(of: cur) else { return nil }
            for s in siblings[..<at].reversed() {
                guard let m = doc.nodes[s], m.isVisible, m.opacity > 0, m.kind != .text, doc.visualBounds(s).intersects(area) else { continue }
                // Something inside or around it covers part of the area.
                if m.kind.isContainer, m.childIDs.contains(where: { doc.nodes.isVisible($0) == true && doc.nodes.kind(of: $0) != .text && doc.visualBounds($0).intersects(area) }) { return nil }
                if m.isBoolean { return nil }
                if m.kind == .group { continue }
                guard m.aabb.intersects(area) else { continue }   // only its shadow reaches here
                switch paint(m) {
                case .none: continue
                case .unknown: return nil
                case .solid(let c):
                    let seen = c.withAlpha(c.a * m.opacity)
                    if seen.a > 0.995 { return settle(seen) }
                    veils.append(seen)
                }
            }
            guard let parent, let p = doc.nodes[parent] else { break }
            if p.kind == .frame {
                switch paint(p) {
                case .none: break
                case .unknown: return nil
                case .solid(let c):
                    if c.a > 0.995 { return settle(c) }
                    veils.append(c)
                }
            }
            cur = parent
        }
        return doc.pageIndex(containing: n.id).map { settle(doc.pages[$0].background) }
    }

    static func over(_ top: RGBA, _ bottom: RGBA) -> RGBA {
        let a = top.a + bottom.a * (1 - top.a)
        guard a > 0 else { return .clear }
        func mix(_ t: Double, _ b: Double) -> Double { (t * top.a + b * bottom.a * (1 - top.a)) / a }
        return RGBA(mix(top.r, bottom.r), mix(top.g, bottom.g), mix(top.b, bottom.b), a)
    }

    /// WCAG contrast ratio.
    static func contrast(_ a: RGBA, _ b: RGBA) -> Double {
        func luminance(_ c: RGBA) -> Double {
            func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b)
        }
        let x = luminance(a), y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    // MARK: Arrangement

    private mutating func overflow(_ n: Node) {
        guard n.autoLayout != nil, n.resolvedOverflow == .none, n.rotation == 0 else { return }
        let inFlow = n.childIDs.compactMap { doc.nodes[$0] }.filter { $0.isVisible && $0.layoutSizing?.absolute != true }
        guard let box = CGRect.union(inFlow.map(\.aabb)) else { return }
        let x = max(n.x - box.minX, box.maxX - n.x - n.width), y = max(n.y - box.minY, box.maxY - n.y - n.height)
        guard max(x, y) > 1 else { return }
        add(.overflow, n.id, "its children run \(f(max(x, y))) pt past its \(x >= y ? "sides" : "top or bottom"); let it hug, wrap or shrink them, or set overflowScroll if it should scroll")
    }

    private mutating func overlaps(_ n: Node) {
        let isTopFrame = n.parentID == nil && n.kind == .frame
        guard n.kind == .text || isTopFrame, n.rotation == 0 else { return }
        if n.kind == .text, let p = n.parentID, doc.nodes[p]?.autoLayout != nil, n.layoutSizing?.absolute != true { return }
        let siblings = doc.siblings(of: n.id)
        guard siblings.count <= 400 else { return }
        let mine = n.kind == .text ? inkRect(n) : n.rect
        for s in siblings where s != n.id {
            guard let m = doc.nodes[s], m.kind == n.kind, m.isVisible, m.opacity > 0, m.rotation == 0, m.aabb.intersects(n.aabb), !pairs.contains([n.id, s]) else { continue }
            let shared = mine.intersection(m.kind == .text ? inkRect(m) : m.rect)
            guard !shared.isNull, shared.width > 2,
                  shared.height > (n.kind == .text ? max(n.textStyle?.fontSize ?? 0, m.textStyle?.fontSize ?? 0) * 0.3 : 2) else { continue }
            pairs.insert([n.id, s])
            add(.overlap, n.id, other: s, "overlaps \"\(m.name)\" by \(f(shared.width))×\(f(shared.height)) pt")
        }
    }

    /// Layers that almost line up with a neighbour, which reads as a mistake rather than a choice.
    private mutating func alignment(_ n: Node) {
        guard let p = n.parentID, let parent = doc.nodes[p], parent.kind == .frame, parent.autoLayout == nil, !n.isInstanceLayer,
              min(parent.width, parent.height) >= 64, parent.childIDs.count <= 100, isAligned(n) else { return }
        let others = parent.childIDs.compactMap { doc.nodes[$0] }.filter { $0.id != n.id && $0.isVisible && isAligned($0) }
        func nearest(_ edges: (Node) -> [Double]) -> (Node, Double)? {
            var best: (Node, Double)?
            for m in others {
                let gaps = zip(edges(n), edges(m)).map { $1 - $0 }
                guard let g = gaps.min(by: { abs($0) < abs($1) }) else { continue }
                if abs(g) <= 0.6 { return nil }   // lined up with something: the rest is intended
                if abs(g) <= 2.5, abs(g) < abs(best?.1 ?? .infinity) { best = (m, g) }
            }
            return best
        }
        let across = nearest { [$0.x, $0.x + $0.width / 2, $0.x + $0.width] }
        let down = nearest { [$0.y, $0.y + $0.height / 2, $0.y + $0.height] }
        for (hit, axis, sides) in [(across, "x", ("right", "left")), (down, "y", ("down", "up"))] {
            guard let (m, g) = hit, pairs.insert([n.id, m.id]).inserted else { continue }
            add(.misaligned, n.id, other: m.id, "is \(f(abs(g))) pt out of line with \"\(m.name)\" (\(axis)); move it \(g > 0 ? sides.0 : sides.1)")
        }
    }

    private func isAligned(_ n: Node) -> Bool {
        [.frame, .rectangle, .image, .text].contains(n.kind) && n.rotation == 0 && min(n.width, n.height) >= 8
    }

    private mutating func spacing(_ n: Node) {
        guard let l = n.autoLayout, !n.isInstanceLayer else { return }
        let values = Self.spacings(l)
        let odd = values.filter { $0.value.truncatingRemainder(dividingBy: 2) != 0 && $0.value > 2 }
        guard !odd.isEmpty, followsFourPoints() else { return }
        add(.spacing, n.id, odd.map { "\($0.name) \(f($0.value))" }.joined(separator: ", ") + " while the rest of the file is spaced in steps of 4")
    }

    private static func spacings(_ l: AutoLayout) -> [(name: String, value: Double)] {
        [("gap", l.spaceBetween ? 0 : l.gap), ("paddingTop", l.paddingTop), ("paddingRight", l.paddingRight),
         ("paddingBottom", l.paddingBottom), ("paddingLeft", l.paddingLeft)].filter { $0.value > 0 }
    }

    private mutating func followsFourPoints() -> Bool {
        if let known = usesFourPointSpacing { return known }
        let own = Set(ids)
        var total = 0, fitting = 0
        for n in doc.nodes.values where !own.contains(n.id) {
            guard let l = n.autoLayout else { continue }
            for s in Self.spacings(l) {
                total += 1
                if s.value.truncatingRemainder(dividingBy: 4) == 0 { fitting += 1 }
            }
        }
        let result = total >= 10 && Double(fitting) >= Double(total) * 0.85
        usesFourPointSpacing = result
        return result
    }

    // MARK: Styles

    private mutating func colors(_ n: Node) {
        guard !n.isInstanceLayer else { return }
        if known == nil {
            known = doc.styles.colors.map { ($0.id, $0.name, $0.color, false) }
            for v in doc.variables.variables where v.kind == .color {
                guard let c = doc.variables.collection(v.collectionID), let m = c.modes.first, let color = doc.variables.value(of: v, in: m.id)?.color else { continue }
                // White on a coloured button isn't "Surface": it must stay white when Surface turns dark.
                if color == .white || color == .black, c.modes.contains(where: { doc.variables.value(of: v, in: $0.id)?.color != color }) { continue }
                known!.append((v.id, v.name, color, true))
            }
        }
        guard let known, !known.isEmpty else { return }
        let used = n.fills.enumerated().filter { $1.isEnabled && $1.kind == .solid && $1.styleID == nil && n.variable(for: .fill($0)) == nil }.map(\.element.color)
            + n.strokes.enumerated().filter { $1.isEnabled && $1.paint == nil && $1.styleID == nil && n.variable(for: .stroke($0)) == nil }.map(\.element.color)
        for c in Set(used) {
            func distance(_ s: RGBA) -> Double { max(abs(s.r - c.r), abs(s.g - c.g), abs(s.b - c.b), abs(s.a - c.a)) }
            guard let near = known.min(by: { distance($0.color) < distance($1.color) }) else { continue }
            let d = distance(near.color)
            if d < 0.002 {
                add(.offStyle, n.id, other: near.id, near.isVariable ? "#\(c.hex) is the variable \"\(near.name)\" but doesn't follow it (set the colour to \"$\(near.name)\")"
                    : "#\(c.hex) is the style \"\(near.name)\" but isn't linked to it (apply_style)")
            } else if d <= 8.5 / 255 {
                add(.offStyle, n.id, other: near.id, "#\(c.hex) is almost the \(near.isVariable ? "variable" : "style") \"\(near.name)\" (#\(near.color.hex)); use that")
            }
        }
    }

    // MARK: Reporting

    /// One line per problem; layers with the very same problem share a line.
    static func report(_ issues: [Issue], in doc: DesignDocument, refs: AgentRefs, limit: Int) -> String {
        var order: [String] = []
        var groups: [String: [Issue]] = [:]
        for rule in Rule.allCases {
            for i in issues where i.rule == rule {
                let key = "[\(rule.rawValue)] " + i.message
                if groups[key] == nil { order.append(key) }
                groups[key, default: []].append(i)
            }
        }
        var lines = order.prefix(limit).map { key -> String in
            let list = groups[key]!
            let names = list.prefix(4).map { "\"\(doc.nodes[$0.id]?.name ?? "")\" [\(refs.short($0.id))]" }.joined(separator: ", ")
            let rule = list[0].rule.rawValue
            return "- \(rule): \(names)\(list.count > 4 ? " and \(list.count - 4) more" : ""): \(list[0].message)"
        }
        if order.count > limit { lines.append("- and \(order.count - limit) more (check_design lists them)") }
        return lines.joined(separator: "\n")
    }
}
