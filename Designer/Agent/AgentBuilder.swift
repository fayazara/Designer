import AppKit
import CoreGraphics
import Foundation

/// Builds layer trees from agent specs, inside one document edit (one undo step).
///
/// A spec is a node patch (see `AgentNodeCodec`) plus `type` and optional `children`. Extra
/// types: `component` (a main component frame), `instance` (of `component`, with optional
/// `variant` and `properties`), `svg` (markup imported as editable vectors), `image` (from
/// `data`, `src`), and `vector` (an alias of `path`, usually with `pathData`).
struct AgentBuilder {
    var doc: DesignDocument
    let pageIndex: Int
    var refs: AgentRefs
    var notes: [String] = []
    /// Created roots in order, with their subtrees, for the reply.
    var created: [UUID] = []
    private var nameCounts: [NodeKind: Int] = [:]
    /// Assets an image or SVG brought in, to add to the document.
    let frameFill: RGBA
    /// Where instances of library components that aren't in the document yet come from.
    var catalog: LibraryCatalog?

    init(doc: DesignDocument, pageIndex: Int, frameFill: RGBA) {
        self.doc = doc
        self.pageIndex = pageIndex
        self.refs = AgentRefs(doc)
        self.frameFill = frameFill
        for n in doc.nodes.values { nameCounts[n.kind, default: 0] += 1 }
    }

    static let types = ["frame", "component", "group", "rectangle", "ellipse", "polygon", "star", "line", "arrow",
                        "vector", "path", "text", "image", "svg", "instance"]

    // MARK: Building

    /// Adds `spec` (and its children) under `parent`, at `index` among its siblings.
    @discardableResult
    mutating func build(_ spec: JSONValue, parent: UUID?, index: Int?) throws -> UUID {
        guard var o = spec.objectValue else { throw AgentError("Each node spec must be an object.") }
        guard let type = (o.removeValue(forKey: "type") ?? o.removeValue(forKey: "kind"))?.stringValue?.lowercased() else {
            throw AgentError("Each node spec needs a \"type\": one of \(Self.types.joined(separator: ", ")).")
        }
        let children = o.removeValue(forKey: "children")?.arrayValue ?? []
        if let parent, let p = doc.nodes[parent], !p.kind.isContainer {
            throw AgentError("\"\(p.name)\" is a \(p.kind.rawValue) and can't hold layers; put children in a frame or group.")
        }

        let positioned = o["x"] != nil || o["y"] != nil
        let id: UUID
        switch type {
        case "instance": id = try buildInstance(&o, parent: parent, index: index)
        case "svg": id = try buildSVG(&o, parent: parent, index: index)
        case "image": id = try buildImage(&o, parent: parent, index: index)
        case "group":
            guard !children.isEmpty else { throw AgentError("A group needs children. Use a frame for an empty container.") }
            id = insert(Node(kind: .group, name: nextName(.group), rect: .zero), parent: parent, index: index)
        default:
            let kindName = ["vector": "path", "component": "frame"][type] ?? type
            guard let kind = NodeKind(rawValue: kindName) else {
                throw AgentError("Unknown type \"\(type)\". Use one of \(Self.types.joined(separator: ", ")).")
            }
            var n = makeNode(kind)
            if type == "component" { n.isComponent = true; n.name = "Component \(nameCounts[.frame, default: 1])" }
            if kind == .text { n.name = String((o["text"]?.stringValue ?? "Text").prefix(40)) }
            id = insert(n, parent: parent, index: index)
        }

        // A frame with auto layout and no size given hugs its content.
        if o["autoLayout"].map({ $0 != .null && $0 != false }) == true {
            if o["width"] == nil { o["width"] = "hug" }
            if o["height"] == nil { o["height"] = "hug" }
        }
        // Children go in before the node's own geometry, so a resize reflows them by their constraints,
        // and before auto layout, so it lays them out.
        for (i, child) in children.enumerated() {
            do { try build(child, parent: id, index: nil) } catch let e as AgentError {
                throw AgentError("children[\(i)] of \"\(doc.nodes[id]?.name ?? type)\": \(e.message)")
            }
        }
        if doc.nodes[id]?.kind == .group { doc.fitGroup(id) }
        refs = AgentRefs(doc)
        // Position: absent x/y on a top-level layer places it clear of everything on the page.
        if parent == nil, !positioned, doc.nodes[id]?.kind != .group {
            let spot = freeSpot(excluding: id)
            o["x"] = .number(spot.x); o["y"] = .number(spot.y)
        }
        let made = doc.nodes[id]
        notes += try AgentNodeCodec.apply(o, to: id, in: &doc, refs: refs, creating: true)
        // What the spec changes on an instance is its own.
        if let made, made.isInstance { Components.recordOverrides(in: &doc, before: [id: made]) }
        if parent == nil { created.append(id) }
        return id
    }

    private mutating func insert(_ node: Node, parent: UUID?, index: Int?) -> UUID {
        var n = node
        // Children start at their parent frame's top-left; the spec's x/y then place them.
        let origin = AgentNodeCodec.frameOrigin(of: parent, in: doc)
        n.x += origin.x; n.y += origin.y
        doc.insert(n, parent: parent, pageIndex: pageIndex, at: index)
        return n.id
    }

    private mutating func nextName(_ kind: NodeKind) -> String {
        nameCounts[kind, default: 0] += 1
        return "\(kind.displayName) \(nameCounts[kind]!)"
    }

    private mutating func makeNode(_ kind: NodeKind) -> Node {
        var n = Node(kind: kind, name: nextName(kind), rect: CGRect(x: 0, y: 0, width: 100, height: 100))
        switch kind {
        case .frame: n.fills = [Paint(frameFill)]
        case .rectangle, .ellipse, .polygon, .star: n.fills = [Paint(.shapeDefault)]; if kind == .polygon { n.sides = 3 }
        case .line, .arrow:
            n.strokes = [Stroke(color: .black, width: 2, align: .center)]
            if kind == .arrow { n.endMarker = .arrow }
            n.height = 0
            n.path = VectorPath(points: [PathPoint(.zero), PathPoint(CGPoint(x: 100, y: 0))])
        case .path:
            n.strokes = [Stroke(color: .black, width: 2, align: .center)]
            n.path = VectorPath(points: [PathPoint(.zero), PathPoint(CGPoint(x: 100, y: 100))])
        case .text:
            n.fills = [Paint(.black)]
            n.textStyle = TextStyle()
            n.text = ""
            n.width = 10; n.height = 20
        case .image, .group: break
        }
        return n
    }

    /// To the right of everything on the page, top-aligned with it.
    private func freeSpot(excluding id: UUID) -> CGPoint {
        let boxes = doc.pages[pageIndex].rootIDs.filter { $0 != id && !created.contains($0) }.map { doc.visualBounds($0) }
            + created.map { doc.visualBounds($0) }
        guard let all = CGRect.union(boxes) else { return .zero }
        return CGPoint(x: (all.maxX + 100).rounded(), y: all.minY.rounded())
    }

    // MARK: Instances

    private mutating func buildInstance(_ o: inout [String: JSONValue], parent: UUID?, index: Int?) throws -> UUID {
        guard let ref = o.removeValue(forKey: "component")?.stringValue else {
            throw AgentError("An instance needs \"component\": the id of a main component (see get_components).")
        }
        guard var mainID = try refs.resolve(ref).flatMap({ doc.nodes.contains($0) ? $0 : nil }) ?? componentNamed(ref) ?? libraryComponent(ref) else { throw AgentError("No component \"\(ref)\". Call get_components.") }
        // A component set stands for its default (first) variant.
        if doc.nodes[mainID]?.isVariantSet == true, let first = Components.variants(of: mainID, in: doc).first { mainID = first }
        guard doc.nodes[mainID]?.isComponent == true else { throw AgentError("\"\(doc.nodes[mainID]?.name ?? ref)\" is not a main component.") }
        guard let made = Components.makeInstance(of: mainID, in: doc) else { throw AgentError("Couldn't make an instance of \(ref).") }
        for n in made.nodes { doc.nodes[n.id] = n }
        let origin = AgentNodeCodec.frameOrigin(of: parent, in: doc)
        let root = doc.nodes[made.root]!
        doc.insert(root, parent: parent, pageIndex: pageIndex, at: index)
        doc.translate(made.root, dx: origin.x - root.x, dy: origin.y - root.y)
        refs = AgentRefs(doc)
        if let variant = o.removeValue(forKey: "variant")?.objectValue {
            for (prop, value) in variant {
                guard let v = value.stringValue else { continue }
                _ = Components.setInstanceVariant(made.root, prop, to: v, in: &doc)
            }
        }
        if let props = o.removeValue(forKey: "properties")?.objectValue {
            try AgentBuilder.setInstanceProperties(made.root, props, in: &doc, refs: refs)
        }
        return made.root
    }

    /// Brings a component of an enabled library into the document. Returns its main.
    private mutating func libraryComponent(_ ref: String) throws -> UUID? {
        guard let catalog else { return nil }
        for library in catalog.libraries {
            let list = library.manifest.listedComponents
            guard let c = list.first(where: { $0.id.uuidString.hasPrefix(ref.uppercased()) && ref.count >= 8 }) ?? list.first(where: { $0.name.caseInsensitiveCompare(ref) == .orderedSame }) else { continue }
            guard doc.libraryUse.enabled.contains(where: { $0.id == library.manifest.id }) else {
                throw AgentError("\"\(c.name)\" is in the library \"\(library.manifest.name)\", which is off in this document. Turn it on with libraries {action:\"enable\"}.")
            }
            guard let snapshot = catalog.snapshot(for: library.manifest.id), LibraryCache.cache(c.id, from: snapshot, in: &doc) else { throw AgentError("Couldn't read \"\(c.name)\" from its library.") }
            refs = AgentRefs(doc)
            return doc.libraryUse.item(c.id)?.mains.first
        }
        return nil
    }

    private func componentNamed(_ name: String) -> UUID? {
        let mains = Components.mainComponents(in: doc) + Components.componentSets(in: doc)
        return mains.first { doc.nodes[$0]?.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// Sets component properties of an instance by property id or name. Booleans may be given as JSON booleans.
    static func setInstanceProperties(_ instance: UUID, _ props: [String: JSONValue], in doc: inout DesignDocument, refs: AgentRefs) throws {
        guard let main = doc.nodes[instance]?.componentID else { throw AgentError("Not an instance.") }
        let defs = Components.properties(ofMain: main, in: doc)
        for (key, value) in props {
            guard let def = defs.first(where: { refs.short($0.id) == key || $0.id.uuidString == key || $0.name.caseInsensitiveCompare(key) == .orderedSame }) else {
                throw AgentError("No property \"\(key)\" on this component. It has: \(defs.map(\.name).joined(separator: ", ")).")
            }
            let text: String
            switch value {
            case .bool(let b): text = b ? "true" : "false"
            case .string(let s): text = def.kind == .instanceSwap ? (refs.resolve(s)?.uuidString ?? s) : s
            case .number(let d): text = String(d)
            default: continue
            }
            Components.setInstanceProperty(instance, def.id, to: text, in: &doc)
        }
    }

    // MARK: Imported content

    private mutating func buildSVG(_ o: inout [String: JSONValue], parent: UUID?, index: Int?) throws -> UUID {
        guard let markup = o.removeValue(forKey: "svg")?.stringValue ?? o.removeValue(forKey: "markup")?.stringValue else {
            throw AgentError("An svg node needs \"svg\": the SVG markup.")
        }
        switch ImportKit.load(Data(markup.utf8), url: nil, fallbackName: "SVG") {
        case .svg(let result, _):
            var content = ImportedContent(svg: result, name: nil)
            if let summary = result.summary { notes.append("SVG: \(summary)") }
            // x/y place the SVG's viewBox, like an <img>, so icons with padding line up.
            let x = o.removeValue(forKey: "x")?.doubleValue, y = o.removeValue(forKey: "y")?.doubleValue
            let at = (x != nil || y != nil) ? CGPoint(x: x ?? 0, y: y ?? 0) : nil
            return try insertImported(&content, name: o["name"]?.stringValue ?? "SVG", parent: parent, index: index, viewBoxAt: at)
        case .content(var content):
            return try insertImported(&content, name: o["name"]?.stringValue ?? "SVG", parent: parent, index: index)
        case .failed(let message):
            throw AgentError(message)
        }
    }

    private mutating func buildImage(_ o: inout [String: JSONValue], parent: UUID?, index: Int?) throws -> UUID {
        let data = try AgentBuilder.imageData(data: o.removeValue(forKey: "data")?.stringValue, src: o.removeValue(forKey: "src")?.stringValue)
        guard let size = ImportKit.pictureSize(data)?.points else {
            // Not a picture: maybe an SVG or PDF given as bytes.
            switch ImportKit.load(data, url: nil, fallbackName: "Image") {
            case .svg(let result, _):
                var content = ImportedContent(svg: result, name: nil)
                return try insertImported(&content, name: o["name"]?.stringValue ?? "Image", parent: parent, index: index)
            case .content(var content):
                return try insertImported(&content, name: o["name"]?.stringValue ?? "Image", parent: parent, index: index)
            case .failed(let message): throw AgentError(message)
            }
        }
        let asset = UUID()
        doc.assets[asset] = data
        var n = makeNode(.image)
        n.name = "Image"
        n.imageRef = asset
        n.lockAspect = true
        let maxSide = 1200.0
        let s = min(1, maxSide / max(size.width, size.height, 1))
        n.width = (size.width * s).rounded(); n.height = (size.height * s).rounded()
        // A width alone keeps the picture's proportions.
        if let w = o["width"]?.doubleValue, o["height"] == nil { o["height"] = .number((w * n.height / max(n.width, 1)).rounded()) }
        if let h = o["height"]?.doubleValue, o["width"] == nil { o["width"] = .number((h * n.width / max(n.height, 1)).rounded()) }
        return insert(n, parent: parent, index: index)
    }

    /// Picture bytes from base64 (optionally a data: URL) or a file path.
    static func imageData(data: String?, src: String?) throws -> Data {
        if let data {
            let body = data.hasPrefix("data:") ? String(data.split(separator: ",", maxSplits: 1).last ?? "") : data
            guard let d = Data(base64Encoded: body, options: .ignoreUnknownCharacters) else { throw AgentError("\"data\" isn't valid base64.") }
            return d
        }
        guard let src else { throw AgentError("An image needs \"data\" (base64) or \"src\" (a file path or data: URL).") }
        if src.hasPrefix("data:") { return try imageData(data: src, src: nil) }
        let url = src.hasPrefix("file://") ? URL(string: src)! : URL(fileURLWithPath: AgentFiles.expand(src))
        guard let d = ImportKit.readFile(url) else {
            throw AgentError("Couldn't read \(src). Designer can read files in ~/Documents/Designer and ~/Downloads; elsewhere, pass the bytes as base64 \"data\".")
        }
        return d
    }

    /// Puts imported artwork's layers in the document under `parent`, top-left at the parent's origin.
    /// With `viewBoxAt`, the file's own origin (an SVG viewBox corner) lands at that point in the
    /// parent instead of the artwork's bounds.
    private mutating func insertImported(_ content: inout ImportedContent, name: String, parent: UUID?, index: Int?, viewBoxAt: CGPoint? = nil) throws -> UUID {
        var payload = content.payload
        guard !payload.roots.isEmpty else { throw AgentError("Nothing in it could be imported.") }
        // A single group for several top-level layers, so the result is one layer.
        if payload.roots.count > 1 {
            let group = Node(kind: .group, name: name, rect: .zero)
            for i in payload.nodes.indices where payload.nodes[i].parentID == nil { payload.nodes[i].parentID = group.id }
            payload.nodes.insert(group, at: 0)
            for i in payload.nodes.indices where payload.nodes[i].id == group.id { payload.nodes[i].childIDs = payload.roots }
            payload.roots = [group.id]
        }
        var idMap: [UUID: UUID] = [:]
        for n in payload.nodes { idMap[n.id] = UUID() }
        var assetMap: [UUID: UUID] = [:]
        for (k, v) in payload.assets {
            let fresh = UUID()
            if let old = UUID(uuidString: k) { assetMap[old] = fresh }
            doc.assets[fresh] = v
        }
        var origin = AgentNodeCodec.frameOrigin(of: parent, in: doc)
        let box: CGPoint
        if let at = viewBoxAt {
            box = content.origin
            origin.x += at.x; origin.y += at.y
        } else {
            box = content.bounds.origin
        }
        var groups: [UUID] = []
        for var n in payload.nodes {
            n.id = idMap[n.id]!
            n.parentID = n.parentID.flatMap { idMap[$0] }
            n.childIDs = n.childIDs.compactMap { idMap[$0] }
            n.remapAssets(assetMap)
            if n.kind != .group || n.childIDs.isEmpty { n.x += origin.x - box.x; n.y += origin.y - box.y }
            if n.kind == .group { groups.append(n.id) }
            doc.nodes[n.id] = n
        }
        let root = idMap[payload.roots[0]]!
        doc.insert(doc.nodes[root]!, parent: parent, pageIndex: pageIndex, at: index)
        for g in groups.reversed() { doc.fitGroup(g) }
        if payload.roots.count == 1, let n = doc.nodes[root], ["Vector", "Group", "SVG", "Image"].contains(n.name) || payload.nodes.count > 1 {
            doc.nodes[root]?.name = name
        }
        return root
    }
}

/// Paths agents pass. Designer is sandboxed, so the real home folder (not the container) is
/// used for `~`, and only files the sandbox allows (~/Documents/Designer, ~/Downloads) can be read or written.
nonisolated enum AgentFiles {
    static var realHome: String {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir { return String(cString: dir) }
        return NSHomeDirectory()
    }

    static var downloads: URL { URL(fileURLWithPath: realHome).appending(path: "Downloads", directoryHint: .isDirectory) }

    static func expand(_ path: String) -> String {
        path.hasPrefix("~") ? realHome + path.dropFirst() : path
    }
}
