import Foundation

/// Layer types the layers-panel filter can narrow to. Several can be on at once (any matches).
nonisolated enum LayerTypeFilter: String, CaseIterable, Identifiable, Sendable {
    case frames, groups, components, instances, text, images, shapes, vectors

    var id: String { rawValue }

    var title: String {
        switch self {
        case .frames: "Frames"
        case .groups: "Groups"
        case .components: "Components"
        case .instances: "Instances"
        case .text: "Text"
        case .images: "Images"
        case .shapes: "Shapes"
        case .vectors: "Vectors"
        }
    }

    func matches(_ n: Node) -> Bool {
        switch self {
        case .frames: n.kind == .frame && !n.isMainComponent && !n.isInstance
        case .groups: n.kind == .group
        case .components: n.isMainComponent
        case .instances: n.isInstance
        case .text: n.kind == .text
        case .images: n.kind == .image
        case .shapes: [.rectangle, .ellipse, .polygon, .star, .line, .arrow].contains(n.kind)
        case .vectors: n.kind == .path
        }
    }
}

/// One layer found by the layers-panel search.
nonisolated struct LayerHit: Identifiable, Equatable, Sendable {
    var id: UUID
    var pageID: UUID
    var name: String
    var kind: NodeKind
    var symbol: String
    var component: ComponentRole
    /// Ancestor names, outermost first (the page name leads when searching every page).
    var trail: [String]
    /// The matching text content, when the layer matched by its text rather than its name.
    var snippet: String?
}

nonisolated struct LayerFilter: Equatable, Sendable {
    var query = ""
    var types: Set<LayerTypeFilter> = []
    var allPages = false

    var isActive: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty || !types.isEmpty }
}

/// Searches layer names and text content. A flat result list with a breadcrumb per hit: it
/// reads better than a pruned tree and costs one walk over the tree, with no per-row ancestor
/// lookups (the walk carries the trail).
nonisolated enum LayerSearch {
    static let resultLimit = 500

    struct Result: Equatable, Sendable {
        var hits: [LayerHit]
        /// Every layer that matched, including those past `resultLimit`.
        var total: Int
    }

    static func run(_ filter: LayerFilter, in doc: DesignDocument, currentPage: UUID) -> Result {
        let needle = filter.query.trimmingCharacters(in: .whitespaces)
        guard filter.isActive else { return Result(hits: [], total: 0) }
        var hits: [LayerHit] = []
        var total = 0
        let types = filter.types
        let showPage = filter.allPages

        for page in doc.pages where filter.allPages || page.id == currentPage {
            var trail: [String] = showPage ? [page.name] : []
            func walk(_ ids: [UUID]) {
                // Top-most layer first, like the layer tree.
                for id in ids.reversed() {
                    guard let n = doc.nodes[id] else { continue }
                    if types.isEmpty || types.contains(where: { $0.matches(n) }) {
                        let nameHit = needle.isEmpty || n.name.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                        var textHit = false
                        if !nameHit, n.kind == .text, let t = n.text {
                            textHit = t.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                        }
                        if nameHit || textHit {
                            total += 1
                            if hits.count < resultLimit {
                                hits.append(LayerHit(id: id, pageID: page.id, name: n.name, kind: n.kind,
                                                     symbol: n.booleanOp?.symbol ?? n.kind.symbol,
                                                     component: n.isMainComponent ? .main : n.isInstance ? .instance : .none,
                                                     trail: trail, snippet: textHit ? snippet(n.text ?? "", around: needle) : nil))
                            }
                        }
                    }
                    if !n.childIDs.isEmpty {
                        trail.append(n.name)
                        walk(n.childIDs)
                        trail.removeLast()
                    }
                }
            }
            walk(page.rootIDs)
        }
        return Result(hits: hits, total: total)
    }

    /// A one-line excerpt of `text` around the first match.
    static func snippet(_ text: String, around needle: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        guard let r = flat.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) else { return String(flat.prefix(60)) }
        let lo = flat.index(r.lowerBound, offsetBy: -20, limitedBy: flat.startIndex) ?? flat.startIndex
        let hi = flat.index(r.upperBound, offsetBy: 40, limitedBy: flat.endIndex) ?? flat.endIndex
        return (lo > flat.startIndex ? "…" : "") + flat[lo..<hi] + (hi < flat.endIndex ? "…" : "")
    }
}
