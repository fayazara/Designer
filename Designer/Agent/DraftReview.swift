//  What a draft changes, cut into the places a person would look at.
//
//  A change to a logo is one place, however many shapes the logo has; the same logo in a light and
//  a dark screen is two. Each place knows the part of its screen that shows it.

import CoreGraphics
import Foundation

/// One spot on the canvas where a draft differs.
nonisolated struct ChangePlace: Identifiable, Sendable {
    /// The changed layers themselves, topmost only.
    var ids: [UUID]
    /// The top-level layer they are in.
    var root: UUID
    var name: String
    var rootName: String
    /// Where that layer is, before and after. Nil where it isn't there.
    var oldRoot: CGRect?
    var newRoot: CGRect?
    /// The changed layers in each, on the page. Nil where none of them is there.
    var before: CGRect?
    var after: CGRect?
    /// Everything here is new, or everything is gone.
    var whole: AgentChange.Kind?

    /// A layer taken from one screen to another is a place in both.
    var id: String { ids[0].uuidString + root.uuidString }
    var title: String { ids == [root] || name == rootName ? rootName : "\(name) in \(rootName)" }

    /// What changed, measured from the corner of the top-level layer, so a screen that moved
    /// meanwhile shows the same part of itself before and after.
    fileprivate var area: CGRect {
        CGRect.union([before.flatMap { b in oldRoot.map { b.offsetBy(dx: -$0.minX, dy: -$0.minY) } },
                      after.flatMap { a in newRoot.map { a.offsetBy(dx: -$0.minX, dy: -$0.minY) } }].compactMap { $0 }) ?? .zero
    }

    /// Something new needs no picture of its absence, and a screen that is gone has no after.
    var showsBefore: Bool { oldRoot != nil && whole != .added }
    var showsAfter: Bool { newRoot != nil }

    /// The part of the screen to show in a picture of `size`: the change with some of what is around
    /// it, moved to stay on the screen where it can.
    func window(for size: CGSize) -> CGRect {
        let area = area, pad = max(12, max(area.width, area.height) * 0.12)
        // Any closer, and a small icon is all there is to see, without what it sits next to.
        let closest = size.width > 300 ? 2 : 1.2
        var w = max(area.width + pad * 2, size.width / closest), h = max(area.height + pad * 2, size.height / closest)
        if w / h < size.width / size.height { w = h * size.width / size.height } else { h = w * size.height / size.width }
        let screen = CGSize(width: max(oldRoot?.width ?? 0, newRoot?.width ?? 0), height: max(oldRoot?.height ?? 0, newRoot?.height ?? 0))
        func start(_ mid: CGFloat, _ length: CGFloat, in all: CGFloat) -> CGFloat {
            length >= all ? (all - length) / 2 : min(max(0, mid - length / 2), all - length)
        }
        // What hangs out of its screen must not be pushed out of the picture.
        let stays = CGRect(origin: .zero, size: screen).contains(area)
        return CGRect(x: stays ? start(area.midX, w, in: screen.width) : area.midX - w / 2,
                      y: stays ? start(area.midY, h, in: screen.height) : area.midY - h / 2, width: w, height: h)
    }

    /// Width by height of the change with its surroundings.
    var aspect: CGFloat { max(area.width + 24, 112) / max(area.height + 24, 64) }

    /// A layer as it is, for a picture of what an agent is working on.
    static func showing(_ id: UUID, in doc: DesignDocument) -> ChangePlace? {
        guard let n = doc.nodes[id], let box = Exporter.bounds([id], in: doc) else { return nil }
        let root = doc.ancestors(of: id).last ?? id
        guard let screen = Exporter.bounds([root], in: doc) else { return nil }
        return ChangePlace(ids: [id], root: root, name: n.name, rootName: doc.nodes[root]?.name ?? "", newRoot: screen, after: box)
    }
}

nonisolated struct DraftReview: Sendable {
    var places: [ChangePlace] = []
    /// What changed in each place, by the place's id.
    var details: [ChangePlace.ID: [AgentChange]] = [:]
    /// Styles, variables and pages: nothing to take a picture of.
    var rest: [AgentChange] = []

    var count: Int { places.count + rest.count }

    /// Puts the layer the user commented on first, or else its screen.
    mutating func lead(with node: UUID, in doc: DesignDocument) {
        let chain = [node] + doc.ancestors(of: node)
        guard let i = places.firstIndex(where: { !Set($0.ids).isDisjoint(with: chain) }) ?? places.firstIndex(where: { $0.root == chain.last }) else { return }
        places.insert(places.remove(at: i), at: 0)
    }

    /// What tells the places apart: their layers, their screens, or both.
    var labels: [String] {
        if Set(places.map(\.root)).count <= 1 { return places.map(\.name) }
        return Set(places.map(\.rootName)).count == places.count ? places.map(\.rootName) : places.map(\.title)
    }

    init() {}

    init(from old: DesignDocument, to new: DesignDocument, changes: [AgentChange]) {
        rest = changes.filter { !new.nodes.contains($0.id) && !old.nodes.contains($0.id) }
        let layers = changes.filter { new.nodes.contains($0.id) || old.nodes.contains($0.id) }
        let all = Set(layers.map(\.id))
        // A frame that only grew around what changed in it isn't a change to look at.
        var grown = Set<UUID>()
        for c in layers where c.kind == .changed && Set(c.properties.keys).isSubset(of: ["width", "height", "x", "y"]) { grown.insert(c.id) }
        if !grown.isEmpty { grown.formIntersection(all.subtracting(grown).flatMap { new.ancestors(of: $0) + old.ancestors(of: $0) }) }
        let seen = layers.filter { c in !grown.contains(c.id) && (new.isEffectivelyVisible(c.id) || old.isEffectivelyVisible(c.id)) }
        let kept = Set((seen.isEmpty ? layers : seen).map(\.id))

        func root(_ id: UUID, _ doc: DesignDocument) -> UUID? { doc.nodes.contains(id) ? doc.ancestors(of: id).last ?? id : nil }
        var found: [ChangePlace] = [], owner: [UUID: Int] = [:]
        func add(_ id: UUID, root r: UUID, before: CGRect?, after: CGRect?, kind: AgentChange.Kind) {
            let name = (new.nodes[id] ?? old.nodes[id])?.name ?? ""
            var p = ChangePlace(ids: [id], root: r, name: name, rootName: (new.nodes[r] ?? old.nodes[r])?.name ?? "",
                                oldRoot: Exporter.bounds([r], in: old), newRoot: Exporter.bounds([r], in: new), before: before, after: after,
                                whole: kind == .changed ? nil : kind)
            // A layer kept in the document that is no longer at the top has no screen of its own.
            if root(r, old) != r { p.oldRoot = nil; p.before = nil }
            if root(r, new) != r { p.newRoot = nil; p.after = nil }
            found.append(p)
            if owner[id] == nil { owner[id] = found.count - 1 }
        }
        for c in layers where kept.contains(c.id) {
            let id = c.id, doc = new.nodes.contains(id) ? new : old
            // The layer around it already shows it.
            guard !doc.ancestors(of: id).contains(where: kept.contains) else { continue }
            let from = root(id, old), to = root(id, new)
            let was = Exporter.bounds([id], in: old), now = Exporter.bounds([id], in: new)
            if let to { add(id, root: to, before: from == to ? was : nil, after: now, kind: from == to ? c.kind : .added) }
            if let from, from != to, to == nil || root(from, new) == from { add(id, root: from, before: was, after: nil, kind: .removed) }
        }
        let (merged, places) = Self.merge(found)
        // In reading order: screens as they are layered, and inside one from the top.
        let screens = new.sortedByZ(Array(Set(merged.map(\.root).filter { new.nodes.contains($0) }))).reversed() + old.sortedByZ(Array(Set(merged.map(\.root).filter { !new.nodes.contains($0) }))).reversed()
        let rank = Dictionary(uniqueKeysWithValues: screens.enumerated().map { ($1, $0) })
        self.places = merged.sorted {
            $0.root != $1.root ? rank[$0.root, default: 0] < rank[$1.root, default: 0] : ($0.area.minY, $0.area.minX) < ($1.area.minY, $1.area.minX)
        }.map { p in
            var p = p
            if p.ids.count > 1 { p.name = Self.name(p.ids, new, old) ?? "\(p.ids.count) layers" }
            return p
        }
        for c in layers {
            let doc = new.nodes.contains(c.id) ? new : old
            if let i = ([c.id] + doc.ancestors(of: c.id)).lazy.compactMap({ owner[$0] }).first { details[merged[places[i]].id, default: []].append(c) }
        }
    }

    /// What several layers are called together: the layer around them, unless that is the screen.
    private static func name(_ ids: [UUID], _ new: DesignDocument, _ old: DesignDocument) -> String? {
        let chains = ids.map { id in new.nodes.contains(id) ? new.ancestors(of: id) : old.ancestors(of: id) }
        guard let first = chains.first, let common = first.dropLast().first(where: { a in chains.allSatisfy { $0.contains(a) } }) else { return nil }
        return (new.nodes[common] ?? old.nodes[common])?.name
    }

    /// Joins what is close enough to be seen in one picture. Also says where each one went.
    private static func merge(_ all: [ChangePlace]) -> ([ChangePlace], [Int]) {
        var out: [ChangePlace] = [], went: [Int] = []
        for p in all {
            if let i = out.firstIndex(where: { $0.root == p.root && isNear($0.area, p.area) }) {
                out[i] = join(out[i], p)
                went.append(i)
            } else { out.append(p); went.append(out.count - 1) }
        }
        // Grown together, places can reach one another.
        return out.count == all.count ? (out, went) : { let (o, w) = merge(out); return (o, went.map { w[$0] }) }()
    }

    private static let reach = CGSize(width: 280, height: 200)
    private static func isNear(_ a: CGRect, _ b: CGRect) -> Bool {
        let u = a.union(b)
        return u.width <= reach.width && u.height <= reach.height || a.contains(b) || b.contains(a)
    }

    private static func join(_ a: ChangePlace, _ b: ChangePlace) -> ChangePlace {
        var out = a
        out.ids += b.ids
        out.before = CGRect.union([a.before, b.before].compactMap { $0 })
        out.after = CGRect.union([a.after, b.after].compactMap { $0 })
        out.whole = a.whole == b.whole ? a.whole : nil
        return out
    }
}
