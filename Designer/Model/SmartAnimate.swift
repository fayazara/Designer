import CoreGraphics
import Foundation

/// Smart animate: layers of two frames that are "the same" move, resize, rotate and fade into
/// each other instead of cross-dissolving. Layers are matched by identity (a variant change
/// keeps ids), then by their name path, then by a name that is unique on both sides; layers
/// left over fade out or in.
nonisolated enum SmartAnimate {
    struct Pair: Equatable {
        var from: UUID
        var to: UUID
    }

    struct Matching {
        /// Matched descendants, parents before children (the roots are not included).
        var pairs: [Pair] = []
        var removed: [UUID] = []
        var added: [UUID] = []
    }

    /// "/Card/Label", "/Card/Label#1" for repeated names: the layer's place in the hierarchy.
    static func layerPaths(under root: UUID, in doc: DesignDocument) -> [(path: String, id: UUID)] {
        var out: [(String, UUID)] = []
        func walk(_ id: UUID, _ prefix: String) {
            var seen: [String: Int] = [:]
            for c in doc.nodes[id]?.childIDs ?? [] {
                guard let n = doc.nodes[c] else { continue }
                let k = seen[n.name, default: 0]
                seen[n.name] = k + 1
                let path = prefix + "/" + n.name + (k > 0 ? "#\(k)" : "")
                out.append((path, c))
                walk(c, path)
            }
        }
        walk(root, "")
        return out
    }

    static func match(fromDoc: DesignDocument, from: UUID, toDoc: DesignDocument, to: UUID) -> Matching {
        let a = layerPaths(under: from, in: fromDoc)
        let b = layerPaths(under: to, in: toDoc)
        var takenFrom = Set<UUID>(), takenTo = Set<UUID>()
        var pairs: [Pair] = []
        func link(_ f: UUID, _ t: UUID) {
            guard !takenFrom.contains(f), !takenTo.contains(t), fromDoc.nodes[f]?.kind == toDoc.nodes[t]?.kind else { return }
            takenFrom.insert(f); takenTo.insert(t)
            pairs.append(Pair(from: f, to: t))
        }

        // 1. Same layer in both (a variant change keeps its layers' ids).
        let idsTo = Set(b.map(\.id))
        for (_, id) in a where idsTo.contains(id) { link(id, id) }
        // 2. Same place in the hierarchy.
        let pathTo = Dictionary(b.map { ($0.path, $0.id) }, uniquingKeysWith: { x, _ in x })
        for (path, id) in a where !takenFrom.contains(id) {
            if let t = pathTo[path] { link(id, t) }
        }
        // 3. A name only one remaining layer has on each side.
        func key(_ doc: DesignDocument, _ id: UUID) -> String { "\(doc.nodes[id]?.kind.rawValue ?? "")|\(doc.nodes[id]?.name ?? "")" }
        var leftA: [String: [UUID]] = [:], leftB: [String: [UUID]] = [:]
        for (_, id) in a where !takenFrom.contains(id) { leftA[key(fromDoc, id), default: []].append(id) }
        for (_, id) in b where !takenTo.contains(id) { leftB[key(toDoc, id), default: []].append(id) }
        for (k, ids) in leftA where ids.count == 1 && leftB[k]?.count == 1 { link(ids[0], leftB[k]![0]) }

        // Parents before children, in the order the layers are painted in the source frame.
        let order = Dictionary(a.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { x, _ in x })
        pairs.sort { (order[$0.from] ?? .max) < (order[$1.from] ?? .max) }
        return Matching(pairs: pairs, removed: a.map(\.id).filter { !takenFrom.contains($0) }, added: b.map(\.id).filter { !takenTo.contains($0) })
    }

    /// A node's animatable state, the part smart animate interpolates.
    struct State: Equatable {
        var center: CGPoint
        var size: CGSize
        var rotation: Double
        var opacity: Double
        var cornerRadius: Double

        init(_ n: Node) {
            center = n.center
            size = CGSize(width: n.width, height: n.height)
            rotation = n.rotation
            opacity = n.opacity
            cornerRadius = n.cornerRadius
        }

        /// Linear interpolation; rotation takes the short way round.
        func lerp(to o: State, _ t: Double) -> State {
            var s = self
            s.center = CGPoint(x: center.x + (o.center.x - center.x) * t, y: center.y + (o.center.y - center.y) * t)
            s.size = CGSize(width: size.width + (o.size.width - size.width) * t, height: size.height + (o.size.height - size.height) * t)
            var d = (o.rotation - rotation).truncatingRemainder(dividingBy: 360)
            if d > 180 { d -= 360 } else if d < -180 { d += 360 }
            s.rotation = rotation + d * t
            s.opacity = opacity + (o.opacity - opacity) * t
            s.cornerRadius = cornerRadius + (o.cornerRadius - cornerRadius) * t
            return s
        }
    }
}

/// How far a frame's content can be scrolled in Present mode.
nonisolated struct ScrollBounds: Equatable, Sendable {
    /// Offsets are how far the content has moved up and left: 0 shows the frame as designed.
    var min: CGPoint
    var max: CGPoint

    static let none = ScrollBounds(min: .zero, max: .zero)
    var isScrollable: Bool { max.x > min.x || max.y > min.y }

    func clamp(_ p: CGPoint) -> CGPoint {
        CGPoint(x: Swift.min(Swift.max(p.x, min.x), max.x), y: Swift.min(Swift.max(p.y, min.y), max.y))
    }

    /// Bounds for a frame: the extent of its visible children beyond the frame, limited to the
    /// axes its overflow setting allows. A frame that doesn't clip its content never scrolls.
    static func of(_ frame: UUID, in doc: DesignDocument) -> ScrollBounds {
        guard let f = doc.nodes[frame], f.kind == .frame, f.clipsContent, f.resolvedOverflow != .none else { return .none }
        let boxes = f.childIDs.compactMap { id -> CGRect? in
            guard let n = doc.nodes[id], n.isVisible else { return nil }
            return n.kind == .group ? doc.visualBounds(id) : n.aabb
        }
        guard let content = CGRect.union(boxes) else { return .none }
        let r = f.aabb
        var b = ScrollBounds.none
        if f.resolvedOverflow.allowsHorizontal {
            b.max.x = Swift.max(0, content.maxX - r.maxX)
            b.min.x = Swift.min(0, content.minX - r.minX)
        }
        if f.resolvedOverflow.allowsVertical {
            b.max.y = Swift.max(0, content.maxY - r.maxY)
            b.min.y = Swift.min(0, content.minY - r.minY)
        }
        return b
    }
}
