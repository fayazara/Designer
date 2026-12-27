import CoreGraphics
import Foundation

// How agents see and change layers.
//
// Reading: a node's own Codable form, with what an agent doesn't need taken out (defaults,
// paint ids, parent links), colours as hex and ids shortened. Writing: the same shape, merged
// into the node as a deep patch, so every property the app stores is reachable without a
// hand-written mapping per field; a few shorthands (fill: "#hex", width: "fill", fontSize at
// the top level, padding: 16) cover the common cases in fewer tokens. Geometry goes through
// the app's own resize, rotate and translate so text refits, frames reflow their children by
// their constraints and groups refit. x and y are relative to the nearest parent frame, as in
// Figma; top-level layers use page coordinates.

// MARK: - Ids

/// Short ids for the agent: the first 8 characters of a UUID, longer only where two would
/// clash. Every id argument accepts a short id or a full UUID.
struct AgentRefs {
    private var byPrefix: [String: [UUID]] = [:]

    init(_ doc: DesignDocument) {
        var all: [UUID] = Array(doc.nodes.keys) + doc.pages.map(\.id) + Array(doc.assets.keys)
        all += doc.styles.colors.map(\.id) + doc.styles.texts.map(\.id) + doc.styles.effects.map(\.id)
        all += doc.comments.map(\.id) + doc.variables.variables.map(\.id) + doc.variables.collections.map(\.id)
        for n in doc.nodes.values { all += (n.componentProps ?? []).map(\.id) }
        for id in all { byPrefix[Self.prefix(id), default: []].append(id) }
    }

    private static func prefix(_ id: UUID) -> String { String(id.uuidString.prefix(8)) }

    func short(_ id: UUID) -> String {
        (byPrefix[Self.prefix(id)]?.count ?? 0) > 1 ? id.uuidString : Self.prefix(id)
    }

    func resolve(_ s: String) -> UUID? {
        let t = s.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        if let full = UUID(uuidString: t) { return full }
        guard t.count >= 6 else { return nil }
        let key = String(t.uppercased().prefix(8))
        let matches = (byPrefix[key] ?? []).filter { $0.uuidString.hasPrefix(t.uppercased()) }
        return matches.count == 1 ? matches[0] : nil
    }
}

// MARK: - Codec

enum AgentNodeCodec {
    /// Node fields that name other things by id; shortened on the way out, expanded on the way in.
    static let referenceKeys: Set<String> = ["target", "componentID", "swapID", "styleID", "textStyleID", "effectStyleID", "imageRef", "sourceID", "variationOf"]

    /// Every property a node stores (its CodingKeys). Anything else in a patch is reported back.
    static let nodeKeys: Set<String> = [
        "id", "kind", "name", "parentID", "childIDs", "x", "y", "width", "height", "rotation", "flipX", "flipY",
        "opacity", "blendMode", "isVisible", "isLocked", "fills", "strokes", "shadows", "layerBlur", "backgroundBlur",
        "surfaceEffects", "cornerRadius", "cornerRadii", "cornerSmoothing", "strokeSides", "clipsContent", "sides", "innerRadius", "arc",
        "booleanOp", "path", "startMarker", "endMarker", "text", "textStyle", "textStyleID", "effectStyleID", "textRuns",
        "imageRef", "lockAspect", "isMask", "exports", "autoLayout", "layoutSizing", "layoutGrids", "constraints",
        "isComponent", "componentID", "sourceID", "overrides", "syncedMainSize", "componentScale", "isComponentSet", "variantProperties",
        "variantValues", "componentProps", "boundProps", "swapID", "interactions", "flowStart", "overflowScroll", "usageNote", "codeLink", "variationOf",
    ]

    /// Fields the app maintains itself; patches can't set them.
    static let readOnlyKeys: Set<String> = ["id", "kind", "parentID", "childIDs", "sourceID", "overrides", "syncedMainSize", "componentScale", "isComponentSet"]

    /// Top-level shorthands accepted on top of `nodeKeys`.
    static let textStyleShorthands: [String: String] = [
        "fontFamily": "fontFamily", "fontSize": "fontSize", "fontWeight": "weight", "weight": "weight",
        "italic": "italic", "textAlign": "align", "lineHeight": "lineHeight", "letterSpacing": "letterSpacing",
        "textCase": "textCase", "underline": "underline", "strikethrough": "strikethrough", "textSizing": "sizing",
        "verticalAlign": "verticalAlign", "paragraphSpacing": "paragraphSpacing", "paragraphIndent": "paragraphIndent",
        "maxLines": "maxLines", "truncate": "truncate", "list": "list", "openType": "openType",
    ]
    static let shorthandKeys: Set<String> = ["type", "fill", "stroke", "color", "visible", "hidden", "locked", "pathData"]

    // MARK: Templates

    /// Defaults for nested values a patch may give only partly: the patch is merged over these
    /// when the node has no value yet (and over each element of these arrays).
    static let templates: [String: JSONValue] = {
        var t: [String: JSONValue] = [:]
        func add<T: Encodable>(_ key: String, _ value: T) { t[key] = try? JSONValue.from(value) }
        add("fills", Paint(.black))
        add("strokes", Stroke())
        add("shadows", Shadow())
        add("textStyle", TextStyle())
        add("autoLayout", AutoLayout())
        add("layoutSizing", LayoutSizing())
        add("constraints", NodeConstraints())
        add("arc", EllipseArc())
        add("layerBlur", Blur())
        add("backgroundBlur", Blur())
        add("ramp", BlurRamp())
        add("surfaceEffects", SurfaceEffects())
        add("noise", NoiseEffect())
        add("texture", TextureEffect())
        add("cornerRadii", CornerRadii(0))
        add("strokeSides", StrokeSides(0))
        add("layoutGrids", LayoutGrid())
        add("interactions", Interaction())
        add("animation", TransitionAnimation())
        add("overlay", OverlaySettings())
        add("exports", ExportSetting())
        add("imageAdjust", ImageAdjustments())
        add("openType", OpenTypeFeatures())
        add("textRuns", TextRun(length: 0))
        add("style", TextRunStyle())
        return t
    }()

    /// Keys of array elements always shown even when they equal the default, so a black fill
    /// still says it's black.
    static let essentialKeys: [String: Set<String>] = [
        "fills": ["kind", "color"], "strokes": ["color", "width"], "shadows": ["color", "x", "y", "blur"],
        "layoutGrids": ["kind"], "interactions": ["trigger", "action"], "exports": ["format", "scale"], "textRuns": ["length"],
    ]

    // MARK: Colours

    static func isHexColor(_ s: String) -> Bool {
        guard s.hasPrefix("#") else { return false }
        let body = s.dropFirst()
        return [3, 6, 8].contains(body.count) && body.allSatisfy(\.isHexDigit)
    }

    static func rgbaJSON(_ hex: String) -> JSONValue? {
        guard let c = RGBA(hex: hex) else { return nil }
        return ["r": .number(c.r), "g": .number(c.g), "b": .number(c.b), "a": .number(c.a)]
    }

    static func hex(fromRGBA o: [String: JSONValue]) -> String? {
        guard o.count == 4, let r = o["r"]?.doubleValue, let g = o["g"]?.doubleValue,
              let b = o["b"]?.doubleValue, let a = o["a"]?.doubleValue else { return nil }
        let c = RGBA(r, g, b, a)
        return "#" + c.hex + (a < 0.999 ? String(format: "%02X", Int((clamp(a, 0, 1) * 255).rounded())) : "")
    }

    // MARK: Reading

    /// The parent frame a node's x/y are relative to (groups have no space of their own).
    static func frameOrigin(of parent: UUID?, in doc: DesignDocument) -> CGPoint {
        var cur = parent
        while let c = cur, let n = doc.nodes[c] {
            if n.kind == .frame { return CGPoint(x: n.x, y: n.y) }
            cur = n.parentID
        }
        return .zero
    }

    /// A node as agents read it. `depth` nests that many levels of children; beyond that,
    /// children are listed by id.
    static func describe(_ id: UUID, in doc: DesignDocument, refs: AgentRefs, depth: Int = 0) -> JSONValue? {
        guard let n = doc.nodes[id], let raw = (try? JSONValue.from(n))?.objectValue else { return nil }
        let template = (try? JSONValue.from(Node(kind: n.kind, name: "", rect: .zero)))?.objectValue ?? [:]
        let origin = frameOrigin(of: n.parentID, in: doc)
        var out: [String: JSONValue] = [
            "id": .string(refs.short(id)),
            "type": .string(n.kind.rawValue),
            "name": .string(n.name),
            "x": .rounded(n.x - origin.x, places: 100),
            "y": .rounded(n.y - origin.y, places: 100),
            "width": .rounded(n.width, places: 100),
            "height": .rounded(n.height, places: 100),
        ]
        let skip: Set<String> = ["id", "kind", "name", "x", "y", "width", "height", "parentID", "childIDs", "syncedMainSize", "componentScale", "overrides", "variableBindings", "variableModes"]
        for (k, v) in raw where !skip.contains(k) {
            if template[k] == v { continue }
            out[k] = present(v, key: k, refs: refs)
        }
        if n.kind == .group, !n.isBoolean {
            let held = Set(ConstraintEngine.holders(of: id, in: doc).compactMap { doc.nodes[$0] }.map { $0.resolvedConstraints.horizontal.rawValue + "," + $0.resolvedConstraints.vertical.rawValue })
            if held.count == 1, held != ["start,start"], let parts = held.first?.split(separator: ",") {
                out["constraints"] = ["horizontal": .string(String(parts[0])), "vertical": .string(String(parts[1]))]
            }
        }
        if n.parentID != nil, origin != .zero || doc.nodes[n.parentID!]?.kind == .group {
            out["absoluteX"] = .rounded(n.x, places: 100)
            out["absoluteY"] = .rounded(n.y, places: 100)
        }
        if let main = n.componentID, n.isInstance {
            out["componentName"] = .string(Components.displayName(ofMain: main, in: doc))
        }
        if let bound = n.variableBindings {
            let names = bound.compactMapValues { doc.variables.variable($0).map { JSONValue.string("$" + $0.name) } }
            if !names.isEmpty { out["variables"] = .object(names) }
        }
        if let modes = modeNames(n.variableModes, in: doc) { out["modes"] = modes }
        if !n.childIDs.isEmpty {
            if depth > 0 {
                out["children"] = .array(n.childIDs.compactMap { describe($0, in: doc, refs: refs, depth: depth - 1) })
            } else {
                out["children"] = .array(n.childIDs.map { .string(refs.short($0)) })
            }
        }
        return .object(out)
    }

    /// Rounds numbers, writes colours as hex, shortens ids and drops element defaults.
    static func present(_ v: JSONValue, key: String?, refs: AgentRefs) -> JSONValue {
        switch v {
        case .number(let d): return .rounded(d)
        case .string(let s):
            if let key, referenceKeys.contains(key), let id = UUID(uuidString: s) { return .string(refs.short(id)) }
            return v
        case .object(let o):
            if let hex = hex(fromRGBA: o) { return .string(hex) }
            var out: [String: JSONValue] = [:]
            for (k, x) in o { out[k] = present(x, key: k, refs: refs) }
            return .object(out)
        case .array(let items):
            guard let key, let template = templates[key]?.objectValue else {
                return .array(items.map { present($0, key: key, refs: refs) })
            }
            let keep = essentialKeys[key] ?? []
            return .array(items.map { item in
                guard var o = item.objectValue else { return present(item, key: nil, refs: refs) }
                if key != "interactions" { o["id"] = nil }
                for (k, x) in o where !keep.contains(k) && template[k] == x && k != "id" { o[k] = nil }
                return present(.object(o), key: nil, refs: refs)
            })
        default: return v
        }
    }

    /// Modes as {collection name: mode name}.
    static func modeNames(_ modes: [String: UUID]?, in doc: DesignDocument) -> JSONValue? {
        guard let modes else { return nil }
        var out: [String: JSONValue] = [:]
        for c in doc.variables.collections {
            if let id = modes[c.id.uuidString], let m = c.modes.first(where: { $0.id == id }) { out[c.name] = .string(m.name) }
        }
        return out.isEmpty ? nil : .object(out)
    }

    // MARK: Variables

    static func variable(_ name: String, in doc: DesignDocument) throws -> DesignVariable {
        let plain = name.hasPrefix("$") ? String(name.dropFirst()) : name
        if let v = doc.variables.named(plain) { return v }
        if let v = doc.variables.variables.first(where: { $0.id.uuidString.hasPrefix(plain.uppercased()) }), plain.count >= 6 { return v }
        let known = doc.variables.variables.prefix(40).map(\.name).joined(separator: ", ")
        throw AgentError("No variable \"\(plain)\"\(known.isEmpty ? "; this document has none yet (see the variables tool)." : ". Variables: \(known).")")
    }

    /// Merges {collection: mode name | null} into stored modes.
    static func modes(_ patch: JSONValue, over old: [String: UUID]?, in doc: DesignDocument) throws -> [String: UUID]? {
        guard let patch = patch.objectValue else { return nil }
        var out = old ?? [:]
        for (name, value) in patch {
            guard let c = doc.variables.collections.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame || $0.id.uuidString.hasPrefix(name.uppercased()) }) else {
                throw AgentError("No variable collection \"\(name)\". Collections: \(doc.variables.collections.map(\.name).joined(separator: ", ")).")
            }
            guard let mode = value.stringValue else { out[c.id.uuidString] = nil; continue }
            guard let m = c.modes.first(where: { $0.name.caseInsensitiveCompare(mode) == .orderedSame }) else {
                throw AgentError("\"\(c.name)\" has no mode \"\(mode)\". Modes: \(c.modes.map(\.name).joined(separator: ", ")).")
            }
            out[c.id.uuidString] = m.id
        }
        return out.isEmpty ? nil : out
    }

    /// Replaces every "$Name" in a patch with that variable's value for the layer, and returns
    /// which properties should follow it. Applies `modes` right away.
    private static func takeVariables(_ patch: inout [String: JSONValue], for id: UUID, in doc: inout DesignDocument) throws -> [(VariableSlot, UUID?)] {
        var links: [(VariableSlot, UUID?)] = []
        if let modes = patch.removeValue(forKey: "modes") {
            let merged = try Self.modes(modes, over: doc.nodes[id]?.variableModes, in: doc)
            doc.nodes[id]?.variableModes = merged
        }
        if let own = patch.removeValue(forKey: "variables")?.objectValue {
            for (key, value) in own {
                guard let slot = VariableSlot(key) else { throw AgentError("\"\(key)\" can't follow a variable. Use fill.0, stroke.0, strokeWidth.0, gap, paddingTop/Right/Bottom/Left, cornerRadius, fontSize or opacity.") }
                guard let name = value.stringValue else { links.append((slot, nil)); continue }
                let v = try variable(name, in: doc)
                guard v.kind == slot.kind else { throw AgentError("\(key) needs a \(slot.kind.rawValue) variable; \"\(v.name)\" is a \(v.kind.rawValue).") }
                links.append((slot, v.id))
            }
        }
        let source = doc
        func link(_ value: JSONValue?, _ slots: [VariableSlot]) throws -> JSONValue? {
            guard let name = value?.stringValue, name.hasPrefix("$"), let kind = slots.first?.kind else { return value }
            let v = try variable(name, in: source)
            guard v.kind == kind else { throw AgentError("\"\(v.name)\" is a \(v.kind.rawValue) variable, which doesn't fit \(slots[0].key).") }
            links += slots.map { ($0, v.id) }
            var resolver = VariableResolver(source.variables)
            switch resolver.value(v.id, for: id, slot: slots[0], in: source) {
            case .color(let c)?: return .string(c.css)
            case .number(let n)?: return .number(n)
            case nil, .alias?: throw AgentError("\"\(v.name)\" has no value.")
            }
        }
        func paint(_ value: JSONValue, _ slot: VariableSlot) throws -> JSONValue {
            guard var o = value.objectValue else { return try link(value, [slot]) ?? value }
            if let c = o["color"] { o["color"] = try link(c, [slot]) }
            if case .stroke(let i) = slot, let w = o["width"] { o["width"] = try link(w, [.strokeWidth(i)]) }
            return .object(o)
        }
        for key in ["fill", "color"] { if let v = patch[key] { patch[key] = try paint(v, .fill(0)) } }
        if let v = patch["stroke"] { patch["stroke"] = try paint(v, .stroke(0)) }
        if let list = patch["fills"]?.arrayValue { patch["fills"] = .array(try list.enumerated().map { try paint($1, .fill($0)) }) }
        if let list = patch["strokes"]?.arrayValue { patch["strokes"] = .array(try list.enumerated().map { try paint($1, .stroke($0)) }) }
        for (key, slot) in [("cornerRadius", VariableSlot.cornerRadius), ("fontSize", .fontSize), ("opacity", .opacity)] {
            if let v = patch[key] { patch[key] = try link(v, [slot]) }
        }
        if var o = patch["autoLayout"]?.objectValue {
            for key in ["gap", "spacing", "itemSpacing"] { if let v = o[key] { o[key] = try link(v, [.gap]) } }
            for (key, slots) in [("paddingX", [VariableSlot.paddingLeft, .paddingRight]), ("paddingHorizontal", [.paddingLeft, .paddingRight]),
                                 ("paddingY", [.paddingTop, .paddingBottom]), ("paddingVertical", [.paddingTop, .paddingBottom]),
                                 ("paddingTop", [.paddingTop]), ("paddingRight", [.paddingRight]), ("paddingBottom", [.paddingBottom]), ("paddingLeft", [.paddingLeft])] {
                if let v = o[key] { o[key] = try link(v, slots) }
            }
            if let list = o["padding"]?.arrayValue {
                let sides: [[VariableSlot]] = list.count == 2 ? [[.paddingTop, .paddingBottom], [.paddingRight, .paddingLeft]]
                    : list.count == 4 ? [[.paddingTop], [.paddingRight], [.paddingBottom], [.paddingLeft]] : []
                if !sides.isEmpty { o["padding"] = .array(try zip(list, sides).map { try link($0, $1) ?? $0 }) }
            } else if let v = o["padding"] { o["padding"] = try link(v, [.paddingTop, .paddingRight, .paddingBottom, .paddingLeft]) }
            patch["autoLayout"] = .object(o)
        }
        return links
    }

    // MARK: Writing

    /// What a patch asks of a node's geometry, handled apart from the property merge.
    struct Geometry {
        var x: Double?
        var y: Double?
        var width: Double?
        var height: Double?
        var horizontalSizing: LayoutSizeMode?
        var verticalSizing: LayoutSizeMode?
        var rotation: Double?
        var pathData: String?
        var isEmpty: Bool { x == nil && y == nil && width == nil && height == nil && rotation == nil && pathData == nil }
    }

    /// Applies a patch to one node in place. Returns notes for the agent (ignored keys).
    @discardableResult
    /// `creating` is true for a layer `create_nodes` just made: it has no arrangement of its own yet,
    /// so auto layout starts from plain defaults instead of being inferred from it.
    static func apply(_ patch: [String: JSONValue], to id: UUID, in doc: inout DesignDocument, refs: AgentRefs, creating: Bool = false) throws -> [String] {
        guard let original = doc.nodes[id] else { throw AgentError("No layer \(refs.short(id)).") }
        var notes: [String] = []
        var patch = patch
        let links = try takeVariables(&patch, for: id, in: &doc)
        defer { for (slot, variable) in links { doc.nodes[id]?.bind(slot, to: variable) } }
        var (props, geometry) = try normalize(patch, node: original, notes: &notes)

        if original.sourceID != nil { notes += dropMainOnly(&props, &geometry, of: original, in: doc, refs: refs) }
        // A group holds no constraints of its own: they go to the layers in it.
        if original.kind == .group, !original.isBoolean, let constraints = props.removeValue(forKey: "constraints") {
            for child in original.childIDs { notes += try apply(["constraints": constraints], to: child, in: &doc, refs: refs, creating: creating) }
        }

        // Auto layout switched on. A new frame starts from zero gap and padding, like CSS flex;
        // `autoLayout: true` on an existing frame infers everything from how its children sit
        // (as Add Auto Layout does); an object on an existing frame keeps the inferred direction
        // and child order, but anything it leaves out is 0.
        if let al = props["autoLayout"], !al.isNull, original.autoLayout == nil {
            guard original.kind == .frame else { throw AgentError("autoLayout applies to frames; \"\(original.name)\" is a \(original.kind.rawValue).") }
            if creating {
                var layout = AutoLayout()
                layout.gap = 0
                doc.nodes[id]?.autoLayout = layout
            } else {
                Editor.addLayout(toFrame: id, in: &doc)
                if patch["autoLayout"]?.boolValue != true, var layout = doc.nodes[id]?.autoLayout {
                    layout.gap = 0
                    layout.paddingTop = 0; layout.paddingRight = 0; layout.paddingBottom = 0; layout.paddingLeft = 0
                    doc.nodes[id]?.autoLayout = layout
                }
            }
            if geometry.horizontalSizing == nil, geometry.width == nil, original.layoutSizing == nil, patch["layoutSizing"] == nil {
                geometry.horizontalSizing = original.childIDs.isEmpty ? nil : .hug
            }
            if geometry.verticalSizing == nil, geometry.height == nil, original.layoutSizing == nil, patch["layoutSizing"] == nil {
                geometry.verticalSizing = original.childIDs.isEmpty ? nil : .hug
            }
        }

        var n = doc.nodes[id]!
        if !props.isEmpty {
            guard let base = (try? JSONValue.from(n))?.objectValue else { throw AgentError("Couldn't read layer \(n.name).") }
            // null resets a property: optional ones are removed, the rest go back to their default.
            let defaults = (try? JSONValue.from(Node(kind: n.kind, name: n.name, rect: .zero)))?.objectValue ?? [:]
            var props = props
            for (k, v) in props where v.isNull { if let d = defaults[k] { props[k] = d } }
            let merged = try merge(base: .object(base), patch: .object(expandRefs(props, refs: refs)), key: nil)
            do {
                var decoded = try merged.decode(Node.self)
                decoded.id = n.id; decoded.kind = n.kind; decoded.parentID = n.parentID; decoded.childIDs = n.childIDs
                decoded.sourceID = n.sourceID; decoded.overrides = n.overrides; decoded.syncedMainSize = n.syncedMainSize
                decoded.componentScale = n.componentScale
                decoded.isComponentSet = n.isComponentSet
                if props["cornerRadius"] != nil, props["path"] == nil, decoded.path?.hasPointRadii == true { decoded.setCornerRadius(decoded.cornerRadius) }
                if decoded.text != n.text, props["textRuns"] == nil { decoded.textRuns = nil }
                // A style linked here gives the layer its look right away.
                if ["fills", "strokes", "textStyleID", "effectStyleID"].contains(where: { props[$0] != nil }) {
                    let styled = doc.followingStyles(decoded)
                    if Set(styled.linkedStyleIDs) != Set(decoded.linkedStyleIDs) {
                        notes.append("\"\(n.name)\": a style it was given doesn't exist or doesn't apply to it, so it wasn't linked. See get_styles.")
                    }
                    if props["textStyle"] != nil, styled.textStyle != decoded.textStyle {
                        notes.append("\"\(n.name)\": its text style sets the font, size, weight, line height, letter spacing, paragraph spacing and case, so different values given with it were not used.")
                    }
                    decoded = styled
                }
                n = decoded
            } catch let error as DecodingError {
                throw AgentError("Invalid properties for \"\(n.name)\": \(describe(error))")
            }
        }
        if let d = geometry.pathData {
            guard n.isPathBased else { throw AgentError("pathData applies to vector, line and arrow layers.") }
            var parser = PathDataParser()
            let contours = parser.parse(d).filter { $0.points.count >= 2 }
            guard !contours.isEmpty else { throw AgentError("pathData \"\(d.prefix(40))\" has no drawable segments.") }
            var points: [PathPoint] = []
            var starts: [Int] = []
            for c in contours {
                if !points.isEmpty { starts.append(points.count) }
                points += c.points
            }
            let flags = contours.map(\.closed)
            n.path = VectorPath(points: points, closed: flags.count == 1 ? flags[0] : false,
                                contourStarts: starts.isEmpty ? nil : starts, closedContours: flags.count > 1 ? flags : nil)
            // The path's own (0, 0) sits at the layer's x/y, like an icon drawn in a 24×24 box;
            // the layer then hugs the path, so its bounds start where the ink does.
            n.width = 0; n.height = 0; n.rotation = 0
            let origin = CGPoint(x: n.x, y: n.y)
            Editor.normalizePath(&n)
            if let x = geometry.x { geometry.x = x + (n.x - origin.x) }
            if let y = geometry.y { geometry.y = y + (n.y - origin.y) }
        }
        if n.kind == .text { TextLayout.fit(&n) }
        doc.nodes[id] = n

        try applyGeometry(geometry, to: id, in: &doc)
        if let final = doc.nodes[id] {
            if final.kind == .text, let h = geometry.height, abs(final.height - h) > 0.5, final.textStyle?.sizing == .autoWidth {
                notes.append("\"\(final.name)\": height is ignored on auto-width text (it sizes to its content). Set textSizing:\"fixedSize\" to fix its height, or width to wrap it.")
            }
            if let l = final.autoLayout {
                let s = final.layoutSizing ?? LayoutSizing()
                if s.horizontal == .fixed, l.paddingLeft + l.paddingRight > final.width + 0.5 {
                    notes.append("\"\(final.name)\": left + right padding (\(Int(l.paddingLeft + l.paddingRight))) is wider than the frame (\(Int(final.width))), so its children overflow.")
                }
                if s.vertical == .fixed, l.paddingTop + l.paddingBottom > final.height + 0.5 {
                    notes.append("\"\(final.name)\": top + bottom padding (\(Int(l.paddingTop + l.paddingBottom))) is taller than the frame (\(Int(final.height))), so its children overflow.")
                }
            }
        }
        notes += props.keys.filter { !nodeKeys.contains($0) }.sorted().map { "Ignored unknown property \"\($0)\"." }
        return notes
    }

    /// Takes out of a patch what a layer inside an instance always gets from the main component,
    /// and says so. Values that are already the layer's own (read, then sent back) go quietly.
    private static func dropMainOnly(_ props: inout [String: JSONValue], _ g: inout Geometry, of n: Node, in doc: DesignDocument, refs: AgentRefs) -> [String] {
        let origin = frameOrigin(of: n.parentID, in: doc)
        var dropped: [String] = []
        func drop(_ value: inout Double?, _ name: String, _ current: Double) {
            if let v = value, abs(v - current) > 0.01 { dropped.append(name) }
            value = nil
        }
        drop(&g.x, "x", n.x - origin.x)
        drop(&g.y, "y", n.y - origin.y)
        drop(&g.rotation, "rotation", n.rotation)
        if g.pathData != nil { dropped.append("pathData"); g.pathData = nil }
        let raw = (try? JSONValue.from(n))?.objectValue ?? [:]
        let defaults = (try? JSONValue.from(Node(kind: n.kind, name: n.name, rect: .zero)))?.objectValue ?? [:]
        for key in ["flipX", "flipY", "constraints", "path", "isMask", "booleanOp"] {
            guard let v = props.removeValue(forKey: key) else { continue }
            let current = raw[key].map { present($0, key: key, refs: refs) } ?? .null
            if v != current, v != raw[key], !(v.isNull && raw[key] == defaults[key]) { dropped.append(key) }
        }
        guard !dropped.isEmpty else { return [] }
        return ["\"\(n.name)\" is inside an instance, where \(dropped.joined(separator: ", ")) always follow\(dropped.count == 1 ? "s" : "") the main component; not changed. Edit the main, give it a variant, or detach the instance."]
    }

    private static func applyGeometry(_ g: Geometry, to id: UUID, in doc: inout DesignDocument) throws {
        guard var n = doc.nodes[id] else { return }
        var g = g
        // Writing back the size a layer already has (a read, edited, sent back) changes nothing,
        // so it mustn't pin hug or auto-width sizing either.
        if let w = g.width, abs(w - n.width) < 0.01 { g.width = nil }
        if let h = g.height, abs(h - n.height) < 0.01 { g.height = nil }
        if g.width != nil || g.height != nil {
            let w = max(g.width ?? n.width, 0), h = max(g.height ?? n.height, 0)
            if n.kind == .group {
                let box = n.aabb
                Editor.scale(n.childIDs, from: box, to: CGRect(x: box.minX, y: box.minY, width: max(w, 0.01), height: max(h, 0.01)), in: &doc)
                doc.fitGroup(id)
            } else {
                let before = n
                Editor.resize(&n, width: n.isPathBased ? w : max(w, 0.01), height: n.isPathBased ? h : max(h, 0.01), anchorTopLeft: true)
                doc.nodes[id] = n
                if n.kind == .frame, !before.childIDs.isEmpty { ConstraintEngine.reflow(frame: id, from: before, in: &doc) }
            }
            n = doc.nodes[id]!
        }
        if g.horizontalSizing != nil || g.verticalSizing != nil {
            var s = n.layoutSizing ?? LayoutSizing()
            if let m = g.horizontalSizing { s.horizontal = m }
            if let m = g.verticalSizing { s.vertical = m }
            n.layoutSizing = s
            if n.kind == .text, g.horizontalSizing == .fill, n.textStyle?.sizing == .autoWidth { n.textStyle?.sizing = .fixedWidth }
            if n.kind == .text, g.horizontalSizing == .hug { n.textStyle?.sizing = .autoWidth; TextLayout.fit(&n) }
            doc.nodes[id] = n
        }
        if let r = g.rotation, abs(r - n.rotation) > 1e-9, n.kind != .group {
            doc.rotate(id, by: r - n.rotation, around: n.center)
            n = doc.nodes[id]!
        }
        if g.x != nil || g.y != nil {
            let origin = frameOrigin(of: n.parentID, in: doc)
            let dx = g.x.map { origin.x + $0 - n.x } ?? 0
            let dy = g.y.map { origin.y + $0 - n.y } ?? 0
            if dx != 0 || dy != 0 { doc.translate(id, dx: dx, dy: dy) }
        }
        doc.refreshGroups(from: id)
    }

    /// Splits a patch into node properties and geometry, expanding shorthands.
    static func normalize(_ patch: [String: JSONValue], node: Node, notes: inout [String]) throws -> ([String: JSONValue], Geometry) {
        var props: [String: JSONValue] = [:]
        var g = Geometry()
        var textStyle = patch["textStyle"]?.objectValue ?? [:]

        func number(_ key: String) throws -> Double? {
            guard let v = patch[key], !v.isNull else { return nil }
            guard let d = v.doubleValue else { throw AgentError("\"\(key)\" must be a number.") }
            return d
        }
        func sizing(_ key: String) throws -> (Double?, LayoutSizeMode?) {
            guard let v = patch[key], !v.isNull else { return (nil, nil) }
            if let d = v.doubleValue { return (d, nil) }
            if let s = v.stringValue, let m = LayoutSizeMode(rawValue: s.lowercased()) { return (nil, m) }
            throw AgentError("\"\(key)\" must be a number or \"fixed\", \"hug\" or \"fill\".")
        }
        g.x = try number("x")
        g.y = try number("y")
        g.rotation = try number("rotation")
        (g.width, g.horizontalSizing) = try sizing("width")
        (g.height, g.verticalSizing) = try sizing("height")
        g.pathData = patch["pathData"]?.stringValue

        for (key, value) in patch {
            switch key {
            case "x", "y", "width", "height", "rotation", "pathData", "textStyle", "type", "kind": continue
            case "visible": props["isVisible"] = value
            case "hidden": props["isVisible"] = value.boolValue.map { .bool(!$0) } ?? value
            case "locked": props["isLocked"] = value
            case "fill", "color": props["fills"] = value.isNull ? [] : .array([paint(value)])
            case "fills": props["fills"] = .array((value.arrayValue ?? []).map(paint))
            case "stroke": props["strokes"] = value.isNull ? [] : .array([stroke(value)])
            case "strokes": props["strokes"] = .array((value.arrayValue ?? []).map(stroke))
            case "cornerRadius":
                if let all = value.arrayValue?.compactMap(\.doubleValue), all.count == 4 {
                    props["cornerRadii"] = ["topLeft": .number(all[0]), "topRight": .number(all[1]), "bottomRight": .number(all[2]), "bottomLeft": .number(all[3])]
                    props["cornerRadius"] = .number(all.max() ?? 0)
                } else {
                    props["cornerRadius"] = value
                    props["cornerRadii"] = .null
                }
            case "autoLayout":
                if value.boolValue == true { props["autoLayout"] = [:] } else if value.boolValue == false || value.isNull { props["autoLayout"] = .null } else {
                    props["autoLayout"] = try autoLayout(value, notes: &notes)
                }
            default:
                if let mapped = textStyleShorthands[key] { textStyle[mapped] = value } else { props[key] = value }
            }
        }
        if !textStyle.isEmpty {
            if node.kind != .text { notes.append("Text properties apply only to text layers; ignored on \"\(node.name)\".") } else {
                let size = textStyle["fontSize"]?.doubleValue ?? node.textStyle?.fontSize ?? 16
                if let s = textStyle["lineHeight"]?.stringValue { textStyle["lineHeight"] = .number(try lineHeight(s, fontSize: size)) }
                if let w = textStyle["weight"]?.stringValue { textStyle["weight"] = .number(Double(weight(w) ?? 400)) }
                props["textStyle"] = .object(textStyle)
            }
        }
        return (props, g)
    }

    /// "24px" → a multiple of the font size; "150%" → 1.5; "auto" → 0.
    static func lineHeight(_ s: String, fontSize: Double) throws -> Double {
        let t = s.trimmingCharacters(in: .whitespaces).lowercased()
        if t == "auto" { return 0 }
        if t.hasSuffix("px"), let v = Double(t.dropLast(2)) { return fontSize > 0 ? v / fontSize : 0 }
        if t.hasSuffix("%"), let v = Double(t.dropLast()) { return v / 100 }
        if let v = Double(t) { return v }
        throw AgentError("lineHeight \"\(s)\" should be a multiple (1.5), \"24px\", \"150%\" or \"auto\".")
    }

    static func weight(_ s: String) -> Int? {
        let names = ["thin": 100, "extralight": 200, "ultralight": 200, "light": 300, "regular": 400, "normal": 400, "medium": 500,
                     "semibold": 600, "demibold": 600, "bold": 700, "extrabold": 800, "heavy": 800, "black": 900]
        return Int(s) ?? names[s.lowercased().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "-", with: "")]
    }

    private static func paint(_ v: JSONValue) -> JSONValue {
        if let s = v.stringValue { return ["kind": "solid", "color": .string(s)] }
        guard var o = v.objectValue else { return v }
        if let t = o.removeValue(forKey: "type") { o["kind"] = t }
        return .object(o)
    }

    private static func stroke(_ v: JSONValue) -> JSONValue {
        if let s = v.stringValue { return ["color": .string(s)] }
        return v
    }

    /// The keys an `autoLayout` object may hold once aliases are expanded.
    static let autoLayoutKeys: Set<String> = {
        var keys = Set((try? JSONValue.from(AutoLayout()))?.objectValue?.keys.map { $0 } ?? [])
        keys.insert("crossGap")
        return keys
    }()

    private static func autoLayout(_ v: JSONValue, notes: inout [String]) throws -> JSONValue {
        guard var o = v.objectValue else { throw AgentError("autoLayout must be true, false or an object.") }
        // CSS and Figma spellings agents reach for.
        for (alias, key) in [("distribute", "justify"), ("justifyContent", "justify"), ("primaryAxisAlign", "justify"),
                             ("alignment", "align"), ("counterAxisAlign", "align"), ("itemSpacing", "gap"),
                             ("flexDirection", "direction"), ("layoutMode", "direction"), ("flexWrap", "wrap")] {
            if let value = o.removeValue(forKey: alias), o[key] == nil { o[key] = value }
        }
        if let g = o["gap"]?.stringValue, g.lowercased() == "auto" { o["gap"] = nil; o["spaceBetween"] = true }
        if let w = o["wrap"]?.stringValue { o["wrap"] = .bool(w.lowercased() == "wrap") }
        for (key, side) in [("paddingX", ["paddingLeft", "paddingRight"]), ("paddingY", ["paddingTop", "paddingBottom"]),
                            ("paddingHorizontal", ["paddingLeft", "paddingRight"]), ("paddingVertical", ["paddingTop", "paddingBottom"])] {
            if let value = o.removeValue(forKey: key) { for k in side where o[k] == nil { o[k] = value } }
        }
        if let d = o["direction"]?.stringValue {
            let map = ["row": "horizontal", "column": "vertical", "x": "horizontal", "y": "vertical"]
            o["direction"] = map[d.lowercased()].map { .string($0) } ?? .string(d.lowercased())
        }
        if let s = o.removeValue(forKey: "spacing") { o["gap"] = s }
        if let p = o.removeValue(forKey: "padding") {
            var t = 0.0, r = 0.0, b = 0.0, l = 0.0
            if let d = p.doubleValue { (t, r, b, l) = (d, d, d, d) } else if let a = p.arrayValue?.compactMap(\.doubleValue) {
                switch a.count {
                case 1: (t, r, b, l) = (a[0], a[0], a[0], a[0])
                case 2: (t, r, b, l) = (a[0], a[1], a[0], a[1])
                case 4: (t, r, b, l) = (a[0], a[1], a[2], a[3])
                default: throw AgentError("padding takes a number, [vertical, horizontal] or [top, right, bottom, left].")
                }
            }
            o["paddingTop"] = .number(t); o["paddingRight"] = .number(r); o["paddingBottom"] = .number(b); o["paddingLeft"] = .number(l)
        }
        func align(_ s: String) -> String {
            switch s.lowercased() {
            case "flex-start", "left", "top", "start", "min": "start"
            case "flex-end", "right", "bottom", "end", "max": "end"
            default: s.lowercased()
            }
        }
        if let j = o.removeValue(forKey: "justify")?.stringValue ?? o["primary"]?.stringValue {
            if ["space-between", "spacebetween", "space_between"].contains(j.lowercased()) { o["spaceBetween"] = true; o["primary"] = nil } else { o["primary"] = .string(align(j)) }
        }
        if let a = o.removeValue(forKey: "align")?.stringValue ?? o.removeValue(forKey: "alignItems")?.stringValue ?? o["counter"]?.stringValue {
            if a.lowercased() == "baseline" { o["alignBaseline"] = true } else { o["counter"] = .string(align(a)) }
        }
        for key in o.keys.sorted() where !autoLayoutKeys.contains(key) {
            o[key] = nil
            notes.append("Ignored unknown autoLayout key \"\(key)\". Use direction (row/column), gap, padding, justify (start/center/end/space-between), align (start/center/end/baseline) or wrap. To stretch a child, give it width or height \"fill\".")
        }
        return .object(o)
    }

    /// Shortened ids inside a patch (targets, style ids) become full UUIDs before decoding.
    static func expandRefs(_ props: [String: JSONValue], refs: AgentRefs) -> [String: JSONValue] {
        func walk(_ v: JSONValue, key: String?) -> JSONValue {
            switch v {
            case .string(let s):
                if let key, referenceKeys.contains(key), UUID(uuidString: s) == nil, let id = refs.resolve(s) { return .string(id.uuidString) }
                return v
            case .object(let o): return .object(o.reduce(into: [:]) { $0[$1.key] = walk($1.value, key: $1.key) })
            case .array(let a): return .array(a.map { walk($0, key: key) })
            default: return v
            }
        }
        return props.reduce(into: [:]) { $0[$1.key] = walk($1.value, key: $1.key) }
    }

    /// RFC 7386-style deep merge with templates: objects merge key by key, arrays are replaced
    /// (each element merged over its template), null resets, and "#hex" strings become colours.
    static func merge(base: JSONValue?, patch: JSONValue, key: String?) throws -> JSONValue {
        switch patch {
        case .object(let p):
            var b = base?.objectValue ?? (key.flatMap { templates[$0]?.objectValue }) ?? [:]
            if base == nil || base == .null, let key, let t = templates[key]?.objectValue { b = t }
            let parentTemplate = key.flatMap { templates[$0]?.objectValue }
            for (k, v) in p {
                if v.isNull {
                    b[k] = parentTemplate?[k]
                } else {
                    b[k] = try merge(base: b[k], patch: v, key: k)
                }
            }
            return .object(b)
        case .array(let items):
            if let key, let t = templates[key], t.objectValue != nil {
                return .array(try items.map { item in
                    var element = try merge(base: t, patch: item, key: nil).objectValue ?? [:]
                    // Every element gets its own id unless the patch gave one.
                    if element["id"] != nil, item["id"] == nil { element["id"] = .string(UUID().uuidString) }
                    return .object(element)
                })
            }
            return .array(try items.map { try merge(base: nil, patch: $0, key: key) })
        case .string(let s):
            let wantsColor = base?.objectValue.map { $0["r"] != nil && $0["g"] != nil } ?? false
            if isHexColor(s), wantsColor || ["color", "secondColor", "background"].contains(key ?? "") {
                guard let c = rgbaJSON(s) else { throw AgentError("\"\(s)\" isn't a colour.") }
                return c
            }
            return patch
        default:
            return patch
        }
    }

    /// A decoding failure as a path and a reason the model can act on.
    static func describe(_ error: DecodingError) -> String {
        func path(_ c: [CodingKey]) -> String { c.map { $0.intValue.map { "[\($0)]" } ?? ".\($0.stringValue)" }.joined().trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
        switch error {
        case .typeMismatch(let type, let ctx): return "\(path(ctx.codingPath)) should be \(type)."
        case .valueNotFound(let type, let ctx): return "\(path(ctx.codingPath)) needs a \(type) value."
        case .keyNotFound(let key, let ctx): return "\(path(ctx.codingPath + [key])) is required."
        case .dataCorrupted(let ctx):
            return "\(path(ctx.codingPath)): \(ctx.debugDescription)"
        @unknown default: return error.localizedDescription
        }
    }
}
