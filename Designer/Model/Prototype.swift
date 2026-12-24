import CoreGraphics
import Foundation

// Prototyping (Figma's Prototype tab). A layer can carry interactions: "when this happens, do
// that". Everything here is optional on the node so older documents open unchanged. The
// runtime that plays them lives in PrototypeSession.swift and Present/.

nonisolated enum InteractionTrigger: String, Codable, CaseIterable, Identifiable, Sendable {
    case onClick, whileHovering, whilePressing, mouseEnter, mouseLeave, afterDelay

    var id: String { rawValue }
    var title: String {
        switch self {
        case .onClick: "On click"
        case .whileHovering: "While hovering"
        case .whilePressing: "While pressing"
        case .mouseEnter: "Mouse enter"
        case .mouseLeave: "Mouse leave"
        case .afterDelay: "After delay"
        }
    }
    /// Triggers whose effect lasts only while the pointer is over (or pressing) the layer.
    var isReverting: Bool { self == .whileHovering || self == .whilePressing }
}

nonisolated enum InteractionActionKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case navigate, back, openOverlay, swapOverlay, closeOverlay, scrollTo, openLink, changeTo

    var id: String { rawValue }
    var title: String {
        switch self {
        case .navigate: "Navigate to"
        case .back: "Back"
        case .openOverlay: "Open overlay"
        case .swapOverlay: "Swap overlay"
        case .closeOverlay: "Close overlay"
        case .scrollTo: "Scroll to"
        case .openLink: "Open link"
        case .changeTo: "Change to"
        }
    }
    /// Does the action point at a layer on the canvas (and so draw a connection)?
    var needsTarget: Bool {
        switch self {
        case .navigate, .openOverlay, .swapOverlay, .scrollTo, .changeTo: true
        case .back, .closeOverlay, .openLink: false
        }
    }
    /// Does the action animate between two frames?
    var hasTransition: Bool {
        switch self {
        case .navigate, .back, .openOverlay, .swapOverlay, .closeOverlay, .changeTo: true
        case .scrollTo, .openLink: false
        }
    }
}

nonisolated enum OverlayPosition: String, Codable, CaseIterable, Identifiable, Sendable {
    case centered, top, bottom, manual
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

nonisolated struct OverlaySettings: Codable, Equatable, Sendable {
    var position: OverlayPosition = .centered
    /// Where the overlay's top-left sits inside the frame underneath, for `.manual`.
    var manualX: Double?
    var manualY: Double?
    var closeOnOutsideClick = true
    /// Opacity of the black layer behind the overlay, 0…1.
    var backgroundDim: Double = 0

    static let standard = OverlaySettings()

    /// The overlay's top-left in the base frame's own coordinates.
    func origin(overlay: CGSize, base: CGSize) -> CGPoint {
        switch position {
        case .centered: CGPoint(x: (base.width - overlay.width) / 2, y: (base.height - overlay.height) / 2)
        case .top: CGPoint(x: (base.width - overlay.width) / 2, y: 0)
        case .bottom: CGPoint(x: (base.width - overlay.width) / 2, y: base.height - overlay.height)
        case .manual: CGPoint(x: manualX ?? (base.width - overlay.width) / 2, y: manualY ?? (base.height - overlay.height) / 2)
        }
    }
}

nonisolated enum TransitionKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case instant, dissolve, smartAnimate, moveIn, moveOut, push, slideIn, slideOut

    var id: String { rawValue }
    var title: String {
        switch self {
        case .instant: "Instant"
        case .dissolve: "Dissolve"
        case .smartAnimate: "Smart animate"
        case .moveIn: "Move in"
        case .moveOut: "Move out"
        case .push: "Push"
        case .slideIn: "Slide in"
        case .slideOut: "Slide out"
        }
    }
    var usesDirection: Bool { self != .instant && self != .dissolve && self != .smartAnimate }
    var usesEasing: Bool { self != .instant }
}

/// For Move/Slide/Push: the side an incoming frame enters from (or, for the "out" kinds, the
/// side the outgoing frame leaves towards).
nonisolated enum TransitionDirection: String, Codable, CaseIterable, Identifiable, Sendable {
    case left, right, up, down

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var opposite: TransitionDirection {
        switch self {
        case .left: .right
        case .right: .left
        case .up: .down
        case .down: .up
        }
    }
    /// Unit vector pointing from the stage centre towards that side (y grows downwards).
    var vector: CGVector {
        switch self {
        case .left: CGVector(dx: -1, dy: 0)
        case .right: CGVector(dx: 1, dy: 0)
        case .up: CGVector(dx: 0, dy: -1)
        case .down: CGVector(dx: 0, dy: 1)
        }
    }
}

nonisolated enum TransitionEasing: String, Codable, CaseIterable, Identifiable, Sendable {
    case linear, easeIn, easeOut, easeInOut, spring

    var id: String { rawValue }
    var title: String {
        switch self {
        case .linear: "Linear"
        case .easeIn: "Ease in"
        case .easeOut: "Ease out"
        case .easeInOut: "Ease in and out"
        case .spring: "Spring"
        }
    }
}

nonisolated struct TransitionAnimation: Codable, Equatable, Sendable {
    var kind: TransitionKind = .instant
    var direction: TransitionDirection = .left
    var easing: TransitionEasing = .easeOut
    /// Milliseconds.
    var duration: Double = 300

    static let instant = TransitionAnimation()
    static let dissolve = TransitionAnimation(kind: .dissolve, direction: .left, easing: .easeOut, duration: 300)

    var seconds: Double { kind == .instant ? 0 : max(0, duration) / 1000 }

    /// What "Back" plays after this animation brought a frame in.
    var reversed: TransitionAnimation {
        var r = self
        switch kind {
        case .moveIn: r.kind = .moveOut
        case .moveOut: r.kind = .moveIn
        case .slideIn: r.kind = .slideOut
        case .slideOut: r.kind = .slideIn
        case .push: r.direction = direction.opposite
        case .instant, .dissolve, .smartAnimate: break
        }
        return r
    }
}

nonisolated struct Interaction: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var trigger: InteractionTrigger = .onClick
    /// Milliseconds, for `.afterDelay`.
    var delay: Double?
    var action: InteractionActionKind = .navigate
    /// The frame (navigate, overlays), layer (scroll to) or variant (change to) the action points at.
    var target: UUID?
    var url: String?
    var overlay: OverlaySettings?
    var animation: TransitionAnimation?

    init(trigger: InteractionTrigger = .onClick, action: InteractionActionKind = .navigate, target: UUID? = nil, animation: TransitionAnimation? = nil) {
        self.trigger = trigger
        self.action = action
        self.target = target
        self.animation = animation
    }

    var resolvedAnimation: TransitionAnimation { animation ?? .instant }
    var resolvedOverlay: OverlaySettings { overlay ?? .standard }
    var delayMilliseconds: Double { max(0, delay ?? 800) }
}

/// Which way a frame with overflowing content scrolls in Present mode.
nonisolated enum OverflowScrolling: String, Codable, CaseIterable, Identifiable, Sendable {
    case none, vertical, horizontal, both

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var allowsHorizontal: Bool { self == .horizontal || self == .both }
    var allowsVertical: Bool { self == .vertical || self == .both }
}

extension Node {
    nonisolated var resolvedOverflow: OverflowScrolling { overflowScroll ?? .none }
    nonisolated var hasInteractions: Bool { interactions?.isEmpty == false }
    nonisolated var isFlowStart: Bool { flowStart != nil }
}

// MARK: - Queries

enum Prototype {
    /// The top-level frame that is `id` or contains it.
    static func topLevelFrame(containing id: UUID, in doc: DesignDocument) -> UUID? {
        var cur = id
        var steps = 0
        while let p = doc.nodes[cur]?.parentID, steps < 1024 { cur = p; steps += 1 }
        return doc.nodes[cur]?.kind == .frame ? cur : nil
    }

    /// The interactions a layer responds to: its own plus, inside an instance, those of the main
    /// component's layer it mirrors (an instance keeps its own set across syncs).
    static func effectiveInteractions(of id: UUID, in doc: DesignDocument) -> [Interaction] {
        guard let n = doc.nodes[id] else { return [] }
        var out = n.interactions ?? []
        let mainSide = n.componentID ?? n.sourceID
        if let m = mainSide, m != id, let source = doc.nodes[m]?.interactions { out += source }
        return out
    }

    /// Top-level frames of a page that interactions can target, in layer order.
    static func frames(in doc: DesignDocument, pageIndex: Int) -> [UUID] {
        doc.pages[pageIndex].rootIDs.filter { doc.nodes[$0]?.kind == .frame }
    }

    /// Frames marked as flow starting points, in layer order.
    static func flowStarts(in doc: DesignDocument, pageIndex: Int) -> [UUID] {
        frames(in: doc, pageIndex: pageIndex).filter { doc.nodes[$0]?.flowStart != nil }
    }

    /// The frame Present starts from: the selection's top-level frame, else the first flow
    /// starting point, else the first top-level frame.
    static func startFrame(in doc: DesignDocument, pageIndex: Int, selection: [UUID]) -> UUID? {
        let frames = frames(in: doc, pageIndex: pageIndex)
        for id in doc.sortedByZ(selection) {
            if let top = topLevelFrame(containing: id, in: doc), frames.contains(top) { return top }
        }
        return flowStarts(in: doc, pageIndex: pageIndex).first ?? frames.first
    }

    /// A name for the next flow ("Flow 1", "Flow 2"…).
    static func nextFlowName(in doc: DesignDocument) -> String {
        let taken = Set(doc.nodes.values.compactMap(\.flowStart))
        var i = 1
        while taken.contains("Flow \(i)") { i += 1 }
        return "Flow \(i)"
    }

    /// Variants a "Change to" on `layer` can point at: the variants of its component set (other
    /// than the one it is in, when authoring inside a main component).
    static func variantChoices(forLayer layer: UUID, in doc: DesignDocument) -> [UUID] {
        if let root = Components.instanceRoot(containing: layer, in: doc), let main = doc.nodes[root]?.componentID,
           let set = Components.setContaining(main, in: doc) {
            return Components.variants(of: set, in: doc)
        }
        if let main = Components.main(containing: layer, in: doc), let set = Components.setContaining(main, in: doc) {
            return Components.variants(of: set, in: doc).filter { $0 != main }
        }
        return []
    }

    /// Layers "Scroll to" can bring into view: everything inside frames that scroll.
    static func scrollTargets(in doc: DesignDocument, pageIndex: Int) -> [UUID] {
        frames(in: doc, pageIndex: pageIndex).filter { (doc.nodes[$0]?.resolvedOverflow ?? OverflowScrolling.none) != OverflowScrolling.none }.flatMap { doc.descendants(of: $0) }
    }

    /// Resolves a "Change to" action: the variant `target` if the instance holding `layer` can
    /// become it (same component set), as (instance, current main, new main).
    static func resolveChangeTo(layer: UUID, target: UUID, in doc: DesignDocument) -> (instance: UUID, from: UUID, to: UUID)? {
        guard let root = Components.instanceRoot(containing: layer, in: doc), let from = doc.nodes[root]?.componentID,
              let set = Components.setContaining(from, in: doc), Components.setContaining(target, in: doc) == set,
              doc.nodes[target]?.isMainComponent == true else { return nil }
        return (root, from, target)
    }
}

// MARK: - Connections

/// One interaction drawn as an arrow ("noodle") on the canvas, in page space.
nonisolated struct PrototypeConnection: Equatable, Sendable {
    var source: UUID
    var interaction: UUID
    var target: UUID?
    var start: CGPoint
    var c1: CGPoint
    var c2: CGPoint
    var end: CGPoint
    /// Direction of travel on arrival, a unit vector.
    var arrival: CGVector
    /// Text for an action that has no target frame ("Back", "Close", a URL).
    var label: String?

    var isNoodle: Bool { target != nil }

    func point(at t: CGFloat) -> CGPoint {
        let u = 1 - t
        let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
        return CGPoint(x: a * start.x + b * c1.x + c * c2.x + d * end.x, y: a * start.y + b * c1.y + c * c2.y + d * end.y)
    }

    func flattened(segments: Int = 28) -> [CGPoint] {
        (0...segments).map { point(at: CGFloat($0) / CGFloat(segments)) }
    }

    /// Shortest distance from `p` to the curve (page units).
    func distance(to p: CGPoint) -> CGFloat {
        let pts = flattened()
        var best = CGFloat.greatestFiniteMagnitude
        for i in 0..<(pts.count - 1) { best = min(best, Self.distance(p, from: pts[i], to: pts[i + 1])) }
        return best
    }

    private static func distance(_ p: CGPoint, from a: CGPoint, to b: CGPoint) -> CGFloat {
        let ab = b - a
        let len2 = ab.x * ab.x + ab.y * ab.y
        guard len2 > 0 else { return p.distance(to: a) }
        let t = clamp(((p.x - a.x) * ab.x + (p.y - a.y) * ab.y) / len2, 0, 1)
        return p.distance(to: CGPoint(x: a.x + ab.x * t, y: a.y + ab.y * t))
    }

    /// The label pill of a targetless action, in page space at the given zoom (it keeps its
    /// on-screen size).
    func pillRect(zoom: CGFloat) -> CGRect? {
        guard let label else { return nil }
        let w = (CGFloat(label.count) * 6.4 + 18) / zoom
        return CGRect(x: start.x + 14 / zoom, y: start.y - 9 / zoom, width: w, height: 18 / zoom)
    }
}

nonisolated enum PrototypeGeometry {
    /// Where a layer's connection handle sits: the middle of its right edge.
    static func handlePoint(of n: Node) -> CGPoint {
        let b = n.aabb
        return CGPoint(x: b.maxX, y: b.midY)
    }

    /// The arrow for one interaction of `node`, or nil when its target is gone.
    static func connection(for i: Interaction, from node: Node, in doc: DesignDocument) -> PrototypeConnection? {
        let s = handlePoint(of: node)
        guard i.action.needsTarget else {
            let label: String = switch i.action {
            case .back: "Back"
            case .closeOverlay: "Close"
            default: "Link"
            }
            return PrototypeConnection(source: node.id, interaction: i.id, target: nil, start: s, c1: s, c2: s, end: s,
                                       arrival: CGVector(dx: 1, dy: 0), label: label)
        }
        guard let tid = i.target, let target = doc.nodes[tid] else { return nil }
        let (end, dir) = entryPoint(into: target.aabb, from: s, sourceBox: node.aabb)
        let dist = hypot(end.x - s.x, end.y - s.y)
        let k = clamp(dist * 0.5, 40, 260)
        return PrototypeConnection(source: node.id, interaction: i.id, target: tid, start: s,
                                   c1: CGPoint(x: s.x + k, y: s.y), c2: CGPoint(x: end.x - dir.dx * k, y: end.y - dir.dy * k),
                                   end: end, arrival: dir, label: nil)
    }

    /// Where an arrow from `s` meets `box`, and the direction it is travelling on arrival: the
    /// left edge for something ahead, the right edge for something behind, else top or bottom.
    static func entryPoint(into box: CGRect, from s: CGPoint, sourceBox: CGRect) -> (CGPoint, CGVector) {
        if box.minX >= s.x + 8 { return (CGPoint(x: box.minX, y: box.midY), CGVector(dx: 1, dy: 0)) }
        if box.maxX <= sourceBox.minX - 8 { return (CGPoint(x: box.maxX, y: box.midY), CGVector(dx: -1, dy: 0)) }
        if box.midY >= s.y { return (CGPoint(x: box.midX, y: box.minY), CGVector(dx: 0, dy: 1)) }
        return (CGPoint(x: box.midX, y: box.maxY), CGVector(dx: 0, dy: -1))
    }

    /// Every connection on a page. Walks only the nodes that carry interactions.
    static func connections(in doc: DesignDocument, pageIndex: Int) -> [PrototypeConnection] {
        var out: [PrototypeConnection] = []
        func walk(_ ids: [UUID]) {
            for id in ids {
                guard let n = doc.nodes[id] else { continue }
                if let list = n.interactions { for i in list { if let c = connection(for: i, from: n, in: doc) { out.append(c) } } }
                walk(n.childIDs)
            }
        }
        walk(doc.pages[pageIndex].rootIDs)
        return out
    }

    /// The connection nearest `p` within `tolerance` (page units); label pills count as hits.
    static func hit(_ connections: [PrototypeConnection], at p: CGPoint, tolerance: CGFloat, zoom: CGFloat) -> PrototypeConnection? {
        var best: (PrototypeConnection, CGFloat)?
        for c in connections {
            let d: CGFloat
            if let pill = c.pillRect(zoom: zoom) {
                d = pill.insetBy(dx: -tolerance, dy: -tolerance).contains(p) ? 0 : .greatestFiniteMagnitude
            } else {
                d = c.distance(to: p)
            }
            if d <= tolerance, best == nil || d < best!.1 { best = (c, d) }
        }
        return best?.0
    }

    /// The topmost visible top-level frame under `p` (what a dragged arrow lands on).
    static func frame(at p: CGPoint, in doc: DesignDocument, pageIndex: Int) -> UUID? {
        for id in doc.pages[pageIndex].rootIDs.reversed() {
            guard let n = doc.nodes[id], n.kind == .frame, n.isVisible else { continue }
            if n.localRect.contains(p.applying(n.transform.inverted())) { return id }
        }
        return nil
    }
}
