import CoreGraphics
import Foundation

// The navigation state machine behind Present mode. It owns a working copy of the document
// (variant changes edit it, the real document is never touched), the frame being shown, the
// Back stack and the open overlays, and turns triggers into effects for the view to animate.
// No UI in here, so it can be tested directly.

/// An overlay that is open on top of the current frame.
struct OverlayEntry: Equatable {
    var frame: UUID
    /// The layer whose interaction opened it.
    var source: UUID?
    /// The frame it sits on.
    var base: UUID
    var settings: OverlaySettings
    /// How it came in; closing it plays this in reverse unless the action says otherwise.
    var animation: TransitionAnimation
}

enum PrototypeEffect {
    /// The shown frame changes. `isBack` means it is returning to an earlier frame.
    case transition(from: UUID, to: UUID, animation: TransitionAnimation, isBack: Bool)
    case openOverlay(OverlayEntry)
    case closeOverlay(OverlayEntry, animation: TransitionAnimation)
    case swapOverlay(old: OverlayEntry, new: OverlayEntry, animation: TransitionAnimation)
    case scroll(frame: UUID, to: CGPoint, animation: TransitionAnimation)
    case openURL(URL)
    /// A variant changed inside `frame`; `before` is the document as it was.
    case variantChanged(frame: UUID, before: DesignDocument, animation: TransitionAnimation)
    /// Back to the starting state.
    case reset(frame: UUID)
}

final class PrototypeSession {
    private(set) var doc: DesignDocument
    let original: DesignDocument
    let pageIndex: Int
    let start: UUID
    private(set) var current: UUID
    /// Frames Back returns to, each with the animation that left it.
    private(set) var history: [(frame: UUID, animation: TransitionAnimation)] = []
    private(set) var overlays: [OverlayEntry] = []
    private(set) var scroll: [UUID: CGPoint] = [:]
    /// Bumped per top-level frame whenever its content changes, so cached images can be dropped.
    private(set) var revisions: [UUID: Int] = [:]
    private var reverts: [String: (interaction: Interaction, revert: Revert)] = [:]

    private enum Revert {
        case variant(instance: UUID, main: UUID)
        case overlay(UUID)
    }

    init?(document: DesignDocument, pageIndex: Int, start: UUID? = nil, selection: [UUID] = []) {
        guard document.pages.indices.contains(pageIndex),
              let first = start ?? Prototype.startFrame(in: document, pageIndex: pageIndex, selection: selection) else { return nil }
        doc = document
        original = document
        self.pageIndex = pageIndex
        self.start = first
        current = first
    }

    // MARK: Frames

    /// Top-level frames in reading order, for the arrow keys.
    var frameOrder: [UUID] {
        let frames = Prototype.frames(in: doc, pageIndex: pageIndex).compactMap { id -> (id: UUID, rect: CGRect)? in
            guard let n = doc.nodes[id], n.isVisible else { return nil }
            return (id, n.aabb)
        }
        return FrameOrder.readingOrder(frames)
    }

    func isFrame(_ id: UUID?) -> Bool {
        guard let id, let n = doc.nodes[id] else { return false }
        return n.kind == .frame && n.parentID == nil
    }

    func revision(of frame: UUID) -> Int { revisions[frame] ?? 0 }

    // MARK: Interactions

    func interactions(on node: UUID, trigger: InteractionTrigger) -> [Interaction] {
        Prototype.effectiveInteractions(of: node, in: doc).filter { $0.trigger == trigger }
    }

    /// Fires `trigger` on the deepest layer of `chain` (root first) that responds to it, the way
    /// events bubble: the layer under the pointer first, then its parents.
    @discardableResult
    func fire(_ trigger: InteractionTrigger, chain: [UUID]) -> [PrototypeEffect] {
        for id in chain.reversed() {
            let matches = interactions(on: id, trigger: trigger)
            if matches.isEmpty { continue }
            return matches.flatMap { perform($0, from: id) }
        }
        return []
    }

    /// Does anything in `chain` respond to a click (for the pointing-hand cursor)?
    func hasHotspot(chain: [UUID]) -> Bool {
        chain.contains { id in interactions(on: id, trigger: .onClick).isEmpty == false || interactions(on: id, trigger: .whilePressing).isEmpty == false }
    }

    /// Layers entered and left as the pointer moves from `old` to `new` (chains, root first).
    func hoverChanged(from old: [UUID], to new: [UUID]) -> [PrototypeEffect] {
        var out: [PrototypeEffect] = []
        let oldSet = Set(old), newSet = Set(new)
        for id in old.reversed() where !newSet.contains(id) {
            out += leave(id)
        }
        for id in new.reversed() where !oldSet.contains(id) {
            for i in interactions(on: id, trigger: .mouseEnter) { out += perform(i, from: id) }
            for i in interactions(on: id, trigger: .whileHovering) { out += perform(i, from: id, revertible: true) }
        }
        return out
    }

    private func leave(_ id: UUID) -> [PrototypeEffect] {
        var out: [PrototypeEffect] = []
        for i in interactions(on: id, trigger: .mouseLeave) { out += perform(i, from: id) }
        out += undoReverts(of: id, trigger: .whileHovering)
        return out
    }

    func pressChanged(chain: [UUID], down: Bool) -> [PrototypeEffect] {
        var out: [PrototypeEffect] = []
        for id in chain.reversed() {
            if down {
                let list = interactions(on: id, trigger: .whilePressing)
                if list.isEmpty { continue }
                for i in list { out += perform(i, from: id, revertible: true) }
                break
            }
            let undone = undoReverts(of: id, trigger: .whilePressing)
            if !undone.isEmpty { out += undone; break }
        }
        return out
    }

    /// A click that landed outside the top overlay.
    func clickOutsideOverlay() -> [PrototypeEffect] {
        guard let top = overlays.last, top.settings.closeOnOutsideClick else { return [] }
        overlays.removeLast()
        return [.closeOverlay(top, animation: top.animation.reversed)]
    }

    /// Interactions that fire on their own once `frame` (or an overlay) is showing.
    func delayed(in frame: UUID) -> [(node: UUID, interaction: Interaction)] {
        var out: [(UUID, Interaction)] = []
        func walk(_ id: UUID) {
            for i in Prototype.effectiveInteractions(of: id, in: doc) where i.trigger == .afterDelay { out.append((id, i)) }
            for c in doc.nodes[id]?.childIDs ?? [] { walk(c) }
        }
        walk(frame)
        return out
    }

    // MARK: Performing

    func perform(_ i: Interaction, from node: UUID, revertible: Bool = false) -> [PrototypeEffect] {
        let animation = i.resolvedAnimation
        switch i.action {
        case .navigate:
            guard let target = i.target, isFrame(target) else { return [] }
            return navigate(to: target, animation: animation)

        case .back:
            if let top = overlays.popLast() { return [.closeOverlay(top, animation: top.animation.reversed)] }
            guard let prev = history.popLast() else { return [] }
            let from = current
            current = prev.frame
            scroll[from] = nil
            return [.transition(from: from, to: prev.frame, animation: i.animation ?? prev.animation.reversed, isBack: true)]

        case .openOverlay:
            guard let target = i.target, isFrame(target), target != current, !overlays.contains(where: { $0.frame == target }) else { return [] }
            let entry = OverlayEntry(frame: target, source: node, base: current, settings: i.resolvedOverlay, animation: animation)
            overlays.append(entry)
            if revertible { reverts[key(node, i)] = (i, .overlay(target)) }
            return [.openOverlay(entry)]

        case .swapOverlay:
            guard let target = i.target, isFrame(target) else { return [] }
            let entry = OverlayEntry(frame: target, source: node, base: current, settings: i.resolvedOverlay, animation: animation)
            if let idx = overlayIndex(containing: node) ?? overlays.indices.last {
                let old = overlays[idx]
                overlays[idx] = entry
                return [.swapOverlay(old: old, new: entry, animation: animation)]
            }
            overlays.append(entry)
            return [.openOverlay(entry)]

        case .closeOverlay:
            let idx: Int?
            if let target = i.target { idx = overlays.firstIndex { $0.frame == target } } else { idx = overlayIndex(containing: node) ?? overlays.indices.last }
            guard let idx else { return [] }
            let entry = overlays.remove(at: idx)
            return [.closeOverlay(entry, animation: i.animation ?? entry.animation.reversed)]

        case .scrollTo:
            guard let target = i.target, let t = doc.nodes[target], let top = Prototype.topLevelFrame(containing: target, in: doc),
                  let f = doc.nodes[top] else { return [] }
            let wanted = CGPoint(x: t.aabb.minX - f.aabb.minX, y: t.aabb.minY - f.aabb.minY)
            let clamped = ScrollBounds.of(top, in: doc).clamp(wanted)
            scroll[top] = clamped
            return [.scroll(frame: top, to: clamped, animation: i.animation ?? .instant)]

        case .openLink:
            guard var s = i.url?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return [] }
            if !s.contains("://"), !s.hasPrefix("mailto:") { s = "https://" + s }
            guard let url = URL(string: s) else { return [] }
            return [.openURL(url)]

        case .changeTo:
            guard let target = i.target, let r = Prototype.resolveChangeTo(layer: node, target: target, in: doc) else { return [] }
            if revertible { reverts[key(node, i)] = (i, .variant(instance: r.instance, main: r.from)) }
            return changeVariant(of: r.instance, to: r.to, animation: animation)
        }
    }

    /// Undoes what `node`'s hover or press interactions did, by what was recorded when they fired
    /// (the layer may have been replaced by a variant change since, so its current interactions say nothing).
    private func undoReverts(of node: UUID, trigger: InteractionTrigger) -> [PrototypeEffect] {
        let prefix = "\(node)|\(trigger.rawValue)|"
        var out: [PrototypeEffect] = []
        for k in reverts.keys where k.hasPrefix(prefix) {
            guard let entry = reverts.removeValue(forKey: k) else { continue }
            out += undo(entry.interaction, entry.revert)
        }
        return out
    }

    private func undo(_ i: Interaction, _ revert: Revert) -> [PrototypeEffect] {
        switch revert {
        case let .variant(instance, main):
            guard doc.nodes[instance] != nil, doc.nodes[main]?.isMainComponent == true else { return [] }
            return changeVariant(of: instance, to: main, animation: i.resolvedAnimation)
        case let .overlay(frame):
            guard let idx = overlays.firstIndex(where: { $0.frame == frame }) else { return [] }
            let entry = overlays.remove(at: idx)
            return [.closeOverlay(entry, animation: entry.animation.reversed)]
        }
    }

    private func key(_ node: UUID, _ i: Interaction) -> String { "\(node)|\(i.trigger.rawValue)|\(i.id)" }

    private func overlayIndex(containing node: UUID) -> Int? {
        guard let top = Prototype.topLevelFrame(containing: node, in: doc) else { return nil }
        return overlays.firstIndex { $0.frame == top }
    }

    private func navigate(to target: UUID, animation: TransitionAnimation) -> [PrototypeEffect] {
        let from = current
        if target != from { history.append((from, animation)) }
        current = target
        overlays = []
        scroll[target] = nil
        return [.transition(from: from, to: target, animation: animation, isBack: false)]
    }

    private func changeVariant(of instance: UUID, to main: UUID, animation: TransitionAnimation) -> [PrototypeEffect] {
        guard let frame = Prototype.topLevelFrame(containing: instance, in: doc) else { return [] }
        let before = doc
        guard Components.swapMain(instance, to: main, in: &doc) else { return [] }
        _ = Components.sync(&doc, mains: [main])
        revisions[frame, default: 0] += 1
        return [.variantChanged(frame: frame, before: before, animation: animation)]
    }

    // MARK: Whole-prototype commands

    func restart() -> [PrototypeEffect] {
        doc = original
        current = start
        history = []
        overlays = []
        scroll = [:]
        reverts = [:]
        for id in revisions.keys { revisions[id, default: 0] += 1 }
        return [.reset(frame: start)]
    }

    /// The arrow keys: the next or previous frame in reading order, shown instantly.
    func step(forward: Bool) -> [PrototypeEffect] {
        guard let target = FrameOrder.step(frameOrder, from: current, forward: forward), target != current else { return [] }
        let from = current
        current = target
        overlays = []
        history = []
        scroll[target] = nil
        return [.transition(from: from, to: target, animation: .instant, isBack: false)]
    }

    // MARK: Scrolling

    func scrollBounds(of frame: UUID) -> ScrollBounds { ScrollBounds.of(frame, in: doc) }

    func offset(of frame: UUID) -> CGPoint { scroll[frame] ?? .zero }

    /// Scrolls by a wheel or trackpad delta (content moves opposite the gesture); returns the new offset.
    @discardableResult
    func scrollBy(_ delta: CGPoint, frame: UUID) -> CGPoint {
        let next = scrollBounds(of: frame).clamp(offset(of: frame) + delta)
        scroll[frame] = next
        return next
    }
}

// MARK: - Hit testing

/// Which layers are under a point, honouring clipping frames and masks.
enum PrototypeHitTest {
    /// The layers under `p` (page space, as the frame is designed), root frame first. `scroll` shifts
    /// the frame's content under the pointer; the frame itself stays put. Empty when outside.
    static func chain(at p: CGPoint, frame: UUID, scroll: CGPoint = .zero, in doc: DesignDocument) -> [UUID] {
        guard let root = doc.nodes[frame], root.isVisible, root.localRect.contains(p.applying(root.transform.inverted())) else { return [] }
        let shifted = CGPoint(x: p.x + scroll.x, y: p.y + scroll.y)
        return [frame] + (search(root.childIDs, parent: root, at: shifted, in: doc) ?? [])
    }

    private static func maskedOut(_ ids: [UUID], at p: CGPoint, firstOnTop: Bool, in doc: DesignDocument) -> Set<UUID> {
        var hidden = Set<UUID>()
        var outside = false
        for id in firstOnTop ? ids.reversed() : ids {
            guard let n = doc.nodes[id] else { continue }
            if outside { hidden.insert(id) }
            if n.isActiveMask && !outside && !Masks.path(for: id, in: doc).contains(p) { outside = true }
        }
        return hidden
    }

    private static func search(_ ids: [UUID], parent: Node, at p: CGPoint, in doc: DesignDocument) -> [UUID]? {
        let firstOnTop = parent.paintsFirstOnTop
        let clipped = Masks.containsMask(ids, in: doc) ? maskedOut(ids, at: p, firstOnTop: firstOnTop, in: doc) : []
        for id in firstOnTop ? ids : ids.reversed() {
            guard let n = doc.nodes[id], n.isVisible, !clipped.contains(id), !n.isActiveMask else { continue }
            switch n.kind {
            case .group where !n.isBoolean:
                guard n.aabb.contains(p) else { continue }
                if let chain = search(n.childIDs, parent: n, at: p, in: doc) { return [id] + chain }
            case .frame:
                let inside = contains(n, p, in: doc)
                if n.clipsContent && !inside { continue }
                if let chain = search(n.childIDs, parent: n, at: p, in: doc) { return [id] + chain }
                if inside { return [id] }
            default:
                if contains(n, p, in: doc) { return [id] }
            }
        }
        return nil
    }

    static func contains(_ n: Node, _ p: CGPoint, in doc: DesignDocument) -> Bool {
        let local = p.applying(n.transform.inverted())
        if n.isBoolean { return BooleanGeometry.localPath(for: n, in: doc).contains(local) }
        switch n.kind {
        case .text, .group: return n.localRect.contains(local)
        case .rectangle, .image, .frame:
            if n.effectiveRadii.maxValue > 0.01 { return ShapeGeometry.path(for: n).contains(local) }
            return n.localRect.contains(local)
        case .ellipse, .polygon, .star:
            return ShapeGeometry.path(for: n).contains(local)
        case .line, .arrow, .path:
            let path = ShapeGeometry.path(for: n)
            if (n.path?.closed ?? false) && path.contains(local) { return true }
            let w = CGFloat(n.strokes.first { $0.isEnabled }?.width ?? 1)
            return path.copy(strokingWithWidth: max(w, 8), lineCap: .round, lineJoin: .round, miterLimit: 10).contains(local)
        }
    }
}
