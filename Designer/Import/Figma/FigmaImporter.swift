import CoreGraphics
import AppKit
import CoreText
import Foundation

/// Opens a Figma `.fig` file (File ▸ Save local copy) as a Designer document.
///
/// - Pages, frames, groups, sections, rectangles, ellipses (arcs and donuts), polygons, stars,
///   lines, vectors (from their vector networks, so they stay editable), booleans, masks and text
///   with mixed styles.
/// - Fills (solid, every gradient with its handles, pictures with their scale mode, adjustments
///   and opacity), strokes (alignment, caps, joins, dashes, per-side widths), corner radii and
///   smoothing, drop and inner shadows, layer and background blur, blend modes, constraints,
///   auto layout and export settings.
/// - Components become main components (and component sets keep their variant values); instances
///   are expanded from their component with overrides, component properties and Figma's resized
///   layout applied, and linked back to the main when it is in the file.
///
/// What can't be carried over is listed in `Result.notes`.
nonisolated enum FigmaImporter {
    struct Result: Sendable {
        var document: DesignDocument
        /// Text layers to measure (`finish`).
        var textIDs: [UUID]
        /// Groups to fit to their children once text is measured, children before parents.
        var groupIDs: [UUID]
        /// Text layers whose line height is a percentage of the font's own line height.
        var naturalLineHeights: [UUID: Double]
        var notes: [String]
        var missingFonts: [String]
        var layerCount: Int

        /// One line for the user, or nil when everything came through.
        var summary: String? {
            if !missingFonts.isEmpty {
                let list = missingFonts.prefix(3).joined(separator: ", ") + (missingFonts.count > 3 ? "…" : "")
                return "Fonts not installed: \(list)"
            }
            return notes.isEmpty ? nil : "Imported with some approximations"
        }

        var detail: String? {
            let lines = (missingFonts.isEmpty ? notes : ["Saved glyphs are used where available. Editing uses a substitute font."] + notes).prefix(3)
            return lines.isEmpty ? nil : lines.joined(separator: " · ")
        }
    }

    static func isFigmaFile(_ url: URL) -> Bool { url.pathExtension.lowercased() == "fig" }

    /// Reads and converts a `.fig` file. Call `finish` before using the document.
    /// Both stages can run on the import worker, which owns its text layouts.
    static func load(_ data: Data, name: String) throws -> Result {
        let file = try FigFile(data: data)
        let builder = FigmaBuilder(file: file)
        try builder.run()
        return builder.result()
    }

    /// Measures text with the fonts on this Mac and fits groups around their content.
    static func finish(_ r: inout Result) {
        for id in r.textIDs {
            guard var n = r.document.nodes[id], var style = n.textStyle else { continue }
            if let k = r.naturalLineHeights[id] {
                let font = TextLayout.font(style)
                let natural = (font.ascender - font.descender + font.leading) / max(font.pointSize, 1)
                style.lineHeight = Double(natural) * k
                n.textStyle = style
            }
            if n.importedGlyphs != nil {
                n.importedGlyphs?.style = style
            } else if style.sizing != .fixedSize { TextLayout.fit(&n) }
            r.document.nodes[id] = n
        }
        for g in r.groupIDs { r.document.fitGroup(g) }
    }
}

/// A Figma node with its children in paint order (bottom first).
nonisolated struct FigNode {
    var guid: String
    var props: [String: KiwiValue]
    var children: [FigNode] = []
    /// Instance contents have been filled in from the component.
    var isExpanded = false
    /// Properties an instance override changed (Figma field names).
    var overridden: Set<String> = []
    /// The ones changed by the outermost instance itself, not by an instance its component holds.
    var ownOverrides: Set<String> = []

    subscript(key: String) -> KiwiValue? { props[key] }
    /// What override paths call this node: its `overrideKey` when it has one (always, for
    /// components that came from a library), otherwise its id.
    var matchKey: String { FigmaBuilder.guid(props["overrideKey"]) ?? guid }
    var type: String { props["type"]?.string ?? "" }
    var name: String { props["name"]?.string ?? type.capitalized }
    var size: CGSize { CGSize(width: props["size"]?["x"]?.double ?? 0, height: props["size"]?["y"]?.double ?? 0) }
}

/// One override of an instance's content: the path of node ids it targets and the properties it sets.
nonisolated struct FigOverride {
    var path: [String]
    var props: [String: KiwiValue]
    /// Set by the outermost instance.
    var isOwn = false
}

nonisolated final class FigmaBuilder {
    private let file: FigFile
    let blobs: [Data]
    var byGuid: [String: FigNode] = [:]

    var doc = DesignDocument()
    var textIDs: [UUID] = []
    var groupIDs: [UUID] = []
    var naturalLineHeights: [UUID: Double] = [:]
    var assetByHash: [String: UUID] = [:]
    private var noteOrder: [String] = []
    private var noteSet: Set<String> = []
    private var fonts: Set<String> = []
    private var skipped: [String: Int] = [:]
    private var layerCount = 0
    private var expanding = Set<String>()
    private typealias Overrides = [String: [FigOverride]]

    /// Main components converted onto a page: Figma id → Designer id.
    private var mains: [String: UUID] = [:]
    /// The layers of each main by their path of Figma ids below it, for linking instances.
    private var mainLayers: [String: [String: UUID]] = [:]
    /// Instance links resolved once every main exists.
    private var pendingInstances: [(id: UUID, symbol: String, scale: Double, overrides: Set<OverrideKey>)] = []
    private var pendingMirrors: [(id: UUID, instance: UUID, symbol: String, path: String, overrides: Set<OverrideKey>, swap: String?)] = []
    /// Shared styles by the key references use.
    private lazy var stylesByKey: [String: FigNode] = {
        var out: [String: FigNode] = [:]
        for n in byGuid.values where (n["styleType"]?.string ?? "NONE") != "NONE" { if let k = n["key"]?.string { out[k] = n } }
        return out
    }()

    var variables = FigmaVariables()

    init(file: FigFile) {
        self.file = file
        blobs = (file.message["blobs"]?.array ?? []).map { $0["bytes"]?.data ?? Data() }
    }

    func note(_ s: String) {
        if noteSet.insert(s).inserted { noteOrder.append(s) }
    }

    func usedFont(_ family: String) { fonts.insert(family) }

    static func guid(_ v: KiwiValue?) -> String? {
        guard let v, let s = v["sessionID"]?.int, let l = v["localID"]?.int else { return nil }
        return "\(s):\(l)"
    }

    func blob(_ index: KiwiValue?) -> Data? {
        guard let i = index?.int, i >= 0, i < blobs.count else { return nil }
        return blobs[i]
    }

    /// The asset for a picture hash, stored once however many paints use it.
    func asset(forHash hash: Data) -> UUID? {
        let hex = hash.map { String(format: "%02x", $0) }.joined()
        if let id = assetByHash[hex] { return id }
        guard let bytes = file.image(hex) else { return nil }
        let id = UUID()
        doc.assets[id] = bytes
        assetByHash[hex] = id
        return id
    }

    // MARK: Tree

    func run() throws {
        var flat: [String: [String: KiwiValue]] = [:]
        var order: [String] = []
        var removed = Set<String>()
        let changes = file.message["nodeChanges"]?.array ?? []
        flat.reserveCapacity(changes.count)
        order.reserveCapacity(changes.count)
        for change in changes {
            guard let o = change.object, let id = Self.guid(o["guid"]) else { continue }
            if o["phase"]?.string == "REMOVED" {
                if flat.removeValue(forKey: id) != nil { removed.insert(id) }
                continue
            }
            if flat[id] == nil {
                if !removed.contains(id) { order.append(id) }
                // Most changes are whole nodes. Share the decoded property dictionary.
                flat[id] = o
            } else {
                flat[id]?.merge(o) { _, new in new }
            }
        }
        guard !flat.isEmpty else { throw FigFile.ReadError(message: "This Figma file has no layers.") }
        var kids: [String: [(pos: [UInt8], id: String)]] = [:]
        var topLevel: [String] = []
        for id in order {
            guard let o = flat[id] else { continue }
            if let parent = Self.guid(o["parentIndex"]?["guid"]), flat[parent] != nil {
                kids[parent, default: []].append((Array((o["parentIndex"]?["position"]?.string ?? "").utf8), id))
            } else {
                topLevel.append(id)
            }
        }
        byGuid.reserveCapacity(flat.count)
        func build(_ id: String, depth: Int) -> FigNode {
            var n = FigNode(guid: id, props: flat[id] ?? [:])
            if let children = kids[id], depth < 200 {
                let sorted = children.sorted { $0.pos.lexicographicallyPrecedes($1.pos) }
                n.children = sorted.map { build($0.id, depth: depth + 1) }
            } else if kids[id] != nil {
                note("Some layers exceeded the nesting limit")
            }
            // Older files keep a component set as a frame that says it is one.
            if n["isStateGroup"]?.bool == true { n.props["type"] = .enumCase("COMPONENT_SET") }
            byGuid[id] = n
            return n
        }
        let roots = topLevel.map { build($0, depth: 0) }
        if byGuid.count != flat.count { note("Some layers had an invalid or excessively deep parent hierarchy") }

        let canvases = roots.flatMap { $0.type == "DOCUMENT" ? $0.children : [$0] }.filter { $0.type == "CANVAS" }
        var pages: [Page] = []
        variables = FigmaVariables(byGuid.values)
        doc.variables = variables.library
        if variables.hasOtherKinds { note("Text and on/off variables aren't supported. Layers keep the values they had") }
        for canvas in canvases where canvas["internalOnly"]?.bool != true {
            var page = Page(name: canvas.name)
            page.variableModes = variables.chosen(canvas["variableModeBySetMap"])
            var around = Ctx()
            around.modes = variables.modes([:], setBy: canvas["variableModeBySetMap"])
            if let bg = color(canvas["backgroundColor"]) { page.background = RGBA(bg.r, bg.g, bg.b, 1) }
            for child in canvas.children {
                if let id = convert(child, parentWorld: .identity, parent: nil, ctx: around) { page.rootIDs.append(id) }
            }
            pages.append(page)
        }
        guard !pages.isEmpty else { throw FigFile.ReadError(message: "This Figma file has no pages.") }
        doc.pages = pages
        linkInstances()
    }

    func result() -> FigmaImporter.Result {
        let installed = TextLayoutFonts.families
        let missing = fonts.filter { $0 != TextStyle.systemFamily && !installed.contains($0) }.sorted()
        var notes = noteOrder
        if !skipped.isEmpty {
            let total = skipped.values.reduce(0, +)
            let kinds = skipped.sorted { $0.value > $1.value }.prefix(3).map { $0.key }.joined(separator: ", ")
            notes.insert("\(total) layer\(total == 1 ? "" : "s") not imported (\(kinds))", at: 0)
        }
        return FigmaImporter.Result(document: doc, textIDs: textIDs, groupIDs: groupIDs, naturalLineHeights: naturalLineHeights,
                                    notes: notes, missingFonts: missing, layerCount: layerCount)
    }

    // MARK: Instances

    /// Fills an instance with its component's layers, applying its overrides. Nested instances
    /// are expanded too, with the overrides meant for them.
    func expand(_ inst: FigNode, inherited: [FigOverride], derived: [FigOverride], depth: Int) -> FigNode {
        var out = inst
        out.isExpanded = true
        let symbolID = Self.guid(inst["overriddenSymbolID"]) ?? Self.guid(inst["symbolData"]?["symbolID"])
        guard let symbolID, let symbol = byGuid[symbolID] else {
            note("Some library components were unavailable. Only embedded layers could be imported")
            return out
        }
        guard depth < 24, expanding.insert(symbolID).inserted else {
            note("Recursive or deeply nested instances were cut short")
            out.children = []
            return out
        }
        defer { expanding.remove(symbolID) }
        out.props["__symbol"] = .string(symbolID)
        func parse(_ list: KiwiValue?, own: Bool = false) -> [FigOverride] {
            (list?.array ?? []).compactMap { o in
                guard var props = o.object else { return nil }
                let path = (props["guidPath"]?["guids"]?.array ?? []).compactMap { Self.guid($0) }
                guard !path.isEmpty else { return nil }
                props["guidPath"] = nil
                props["guid"] = nil
                return FigOverride(path: path, props: resolvingStyles(props), isOwn: own)
            }
        }
        // Paths are nonempty by construction. Grouping preserves last-writer order
        // while avoiding a scan of every override for every layer in the instance.
        let overrides = Dictionary(grouping: parse(inst["symbolData"]?["symbolOverrides"], own: depth == 0) + inherited) { $0.path[0] }
        // The instance holds its own resolved values; this only says which of them it changed.
        if depth == 0 {
            for o in overrides[symbol.matchKey] ?? [] where o.path.count == 1 { out.ownOverrides.formUnion(o.props.keys) }
        }
        let derivedAll = Dictionary(grouping: parse(inst["derivedSymbolData"]) + derived) { $0.path[0] }
        var assignments: [String: KiwiValue] = [:]
        for a in inst["componentPropAssignments"]?.array ?? [] {
            if let id = Self.guid(a["defID"]) { assignments[id] = Self.propValue(a) }
        }
        let ownAssignments = depth == 0 || inst.ownOverrides.contains("componentPropAssignments")
        out.children = symbol.children.map { applyOverrides($0, overrides, derivedAll, assignments, own: ownAssignments, depth: depth) }
        return out
    }

    /// The shared style a reference names. One that was taken off refers to nothing.
    func style(_ ref: KiwiValue?) -> FigNode? {
        guard let ref else { return nil }
        return ref["assetRef"]?["key"]?.string.flatMap { stylesByKey[$0] } ?? Self.guid(ref["guid"]).flatMap { byGuid[$0] }
    }

    /// Overrides can name a shared style without the values it stands for; those are the style's.
    /// (A colour style beside paints is settled in `resolved`, once overrides are in place.)
    private func resolvingStyles(_ props: [String: KiwiValue]) -> [String: KiwiValue] {
        var out = props
        func take(_ reference: String, _ fields: [(style: String, layer: String)]) {
            guard let ref = props[reference], !fields.contains(where: { props[$0.layer] != nil }),
                  let style = style(ref) else { return }
            for f in fields { if let v = style[f.style] { out[f.layer] = v } }
        }
        take("styleIdForFill", [("fillPaints", "fillPaints")])
        take("styleIdForStrokeFill", [("fillPaints", "strokePaints")])
        take("styleIdForEffect", [("effects", "effects")])
        take("styleIdForGrid", [("layoutGrids", "layoutGrids")])
        take("styleIdForText", ["fontName", "fontSize", "lineHeight", "letterSpacing", "textCase", "textDecoration", "paragraphSpacing", "paragraphIndent"].map { ($0, $0) })
        return out
    }

    /// A component property's value: `value`, or the variable-style `varValue.value` newer files write.
    static func propValue(_ a: KiwiValue) -> KiwiValue {
        var out = a["value"]?.object ?? [:]
        for (k, v) in a["varValue"]?["value"]?.object ?? [:] where out[k] == nil { out[k] = v }
        return .object(out)
    }

    /// What Figma works out for an instance's layers: their layout, and, when the instance was
    /// scaled, every property with a size.
    private static let derivedKeys: Set<String> = [
        "size", "transform", "fillGeometry", "strokeGeometry", "derivedTextData",
        "cornerRadius", "rectangleTopLeftCornerRadius", "rectangleTopRightCornerRadius",
        "rectangleBottomLeftCornerRadius", "rectangleBottomRightCornerRadius",
        "strokeWeight", "borderTopWeight", "borderRightWeight", "borderBottomWeight", "borderLeftWeight", "dashPattern",
        "effects", "fillPaints", "strokePaints",
        "stackSpacing", "stackCounterSpacing", "stackPadding", "stackHorizontalPadding", "stackVerticalPadding",
        "stackPaddingRight", "stackPaddingBottom", "minSize", "maxSize",
        "fontSize", "lineHeight", "letterSpacing", "paragraphSpacing", "paragraphIndent",
    ]

    static func text(_ value: KiwiValue) -> String? { (value["textValue"] ?? value["textDataValue"])?["characters"]?.string }

    /// The component properties a layer is bound to, field → property id. Newer files bind
    /// through `parameterConsumptionMap` (PROP_REF entries), which wins over the older
    /// `componentPropRefs` when both name the same field.
    static func propBindings(_ n: FigNode) -> [(field: String, def: String)] {
        var out: [String: String] = [:]
        var order: [String] = []
        for ref in n["componentPropRefs"]?.array ?? [] where ref["isDeleted"]?.bool != true {
            guard let field = ref["componentPropNodeField"]?.string, let def = guid(ref["defID"]) else { continue }
            if out[field] == nil { order.append(field) }
            out[field] = def
        }
        for e in n["parameterConsumptionMap"]?["entries"]?.array ?? [] {
            guard let field = e["variableField"]?.string,
                  let def = guid(e["variableData"]?["value"]?["propRefValue"]?["defId"]) else { continue }
            if out[field] == nil { order.append(field) }
            out[field] = def
        }
        return order.map { ($0, out[$0]!) }
    }

    private func applyOverrides(_ node: FigNode, _ overrides: Overrides, _ derived: Overrides,
                                _ assignments: [String: KiwiValue], own: Bool, depth: Int) -> FigNode {
        var n = node
        let key = n.matchKey
        for o in overrides[key] ?? [] where o.path.count == 1 {
            var props = o.props
            // Property assignments add to the nested instance's own rather than replacing them.
            if let added = props["componentPropAssignments"]?.array {
                var byDef: [String: KiwiValue] = [:]
                var order: [String] = []
                for a in (n["componentPropAssignments"]?.array ?? []) + added {
                    guard let id = Self.guid(a["defID"]) else { continue }
                    if byDef[id] == nil { order.append(id) }
                    byDef[id] = a
                }
                props["componentPropAssignments"] = .array(order.compactMap { byDef[$0] })
            }
            // What an override binds to a variable counts as changing that property.
            let bound = props.removeValue(forKey: "variableConsumptionMap")?["entries"]?.array ?? []
            let fields = Set(o.props.keys).union(bound.compactMap { $0["variableField"]?.string.flatMap { Self.variableFields[$0] } })
            Self.release(fields, in: &n.props)
            n.props.merge(props) { _, new in new }
            if !bound.isEmpty { Self.addBindings(bound, to: &n.props) }
            n.overridden.formUnion(fields)
            if o.isOwn { n.ownOverrides.formUnion(fields) }
        }
        for d in derived[key] ?? [] where d.path.count == 1 {
            let computed = d.props.filter { Self.derivedKeys.contains($0.key) }
            Self.release(computed.keys, in: &n.props)
            n.props.merge(computed) { _, new in new }
        }
        func assigned(_ field: String) {
            n.overridden.insert(field)
            if own { n.ownOverrides.insert(field) }
        }
        var slot: FigNode?
        for (field, def) in Self.propBindings(n) {
            guard let value = assignments[def] else { continue }
            if value["alias"] != nil, let name = Self.variableFields[field] {
                Self.addBindings([.object(["variableField": .enumCase(field), "variableData": .object(["value": value])])], to: &n.props)
                assigned(name)
                continue
            }
            switch field {
            case "VISIBLE":
                if let b = value["boolValue"]?.bool { n.props["visible"] = .bool(b); assigned("visible") }
            case "TEXT_DATA":
                if let chars = Self.text(value) {
                    var data = n["textData"]?.object ?? [:]
                    data["characters"] = .string(chars)
                    if (data["characterStyleIDs"]?.array.count ?? 0) > chars.utf16.count { data["characterStyleIDs"] = nil }
                    n.props["textData"] = .object(data)
                    assigned("textData")
                }
            case "OVERRIDDEN_SYMBOL_ID":
                if let g = value["guidValue"] ?? value["symbolIdValue"] { n.props["overriddenSymbolID"] = g; assigned("overriddenSymbolID") }
            case "SLOT_CONTENT_ID":
                // A slot: the instance supplies this frame's content, stored as a frame of its own.
                if let id = Self.guid(value["slotContentIdValue"]?["guid"]), let content = byGuid[id] {
                    slot = content
                }
            default: break
            }
        }
        if n.type == "INSTANCE" {
            if n.overridden.contains("overriddenSymbolID") { takeLook(ofSwapped: &n, computed: Set((derived[key] ?? []).filter { $0.path.count == 1 }.flatMap(\.props.keys))) }
            func inner(_ list: Overrides) -> [FigOverride] {
                (list[key] ?? []).filter { $0.path.count > 1 }.map { FigOverride(path: Array($0.path.dropFirst()), props: $0.props, isOwn: $0.isOwn) }
            }
            return expand(n, inherited: inner(overrides), derived: inner(derived), depth: depth + 1)
        }
        if let slot {
            // Slot content is the instance's own: its layers carry their own overrides.
            n.children = slot.children.map { applyOverrides($0, [:], [:], [:], own: false, depth: depth + 1) }
            return n
        }
        n.children = n.children.map { applyOverrides($0, overrides, derived, assignments, own: own, depth: depth) }
        return n
    }

    /// What a layer keeps from the component it shows rather than from its place in another.
    private static let lookFields: [String] = [
        "size", "fillPaints", "strokePaints", "strokeWeight", "strokeAlign", "strokeCap", "strokeJoin", "dashPattern", "effects",
        "borderTopWeight", "borderRightWeight", "borderBottomWeight", "borderLeftWeight", "borderStrokeWeightsIndependent",
        "cornerRadius", "rectangleTopLeftCornerRadius", "rectangleTopRightCornerRadius", "rectangleBottomLeftCornerRadius",
        "rectangleBottomRightCornerRadius", "rectangleCornerRadiiIndependent", "cornerSmoothing", "frameMaskDisabled", "proportionsConstrained",
        "stackMode", "stackWrap", "stackSpacing", "stackCounterSpacing", "stackPadding", "stackHorizontalPadding", "stackVerticalPadding",
        "stackPaddingRight", "stackPaddingBottom", "stackPrimaryAlignItems", "stackJustify", "stackCounterAlignItems", "stackCounterAlign",
        "stackCounterAlignContent", "stackReverseZIndex", "strokesIncludedInLayout", "layoutGrids", "variableModeBySetMap",
    ]

    /// A nested instance swapped to another component still holds the values of the first one; it
    /// looks like the second, except where an override or Figma's own result says otherwise.
    private func takeLook(ofSwapped n: inout FigNode, computed: Set<String>) {
        guard let id = Self.guid(n["overriddenSymbolID"]), id != Self.guid(n["symbolData"]?["symbolID"]), let symbol = byGuid[id] else { return }
        // A slot that was given a size of its own keeps it.
        let was = Self.guid(n["symbolData"]?["symbolID"]).flatMap { byGuid[$0]?.size }
        let resized = was.map { abs($0.width - n.size.width) > 0.01 || abs($0.height - n.size.height) > 0.01 } ?? false
        for f in Self.lookFields where !n.overridden.contains(f) && !computed.contains(f) && !(f == "size" && resized) { n.props[f] = symbol[f] }
        // The styles and variables behind that look come along.
        func isKept(_ field: String) -> Bool { n.overridden.contains(field) || computed.contains(field) }
        for (field, style) in Self.styleFields where !isKept(field) && !isKept(style) { n.props[style] = symbol[style] }
        func isKept(_ e: KiwiValue) -> Bool { e["variableField"]?.string.flatMap { Self.variableFields[$0] }.map(isKept) ?? true }
        let own = (n["variableConsumptionMap"]?["entries"]?.array ?? []).filter { isKept($0) }
        let new = (symbol["variableConsumptionMap"]?["entries"]?.array ?? []).filter { !isKept($0) }
        n.props["variableConsumptionMap"] = own.isEmpty && new.isEmpty ? nil : .object(["entries": .array(own + new)])
    }

    /// Points instances at their mains and their layers at the layers they mirror.
    private func linkInstances() {
        // A nested instance swapped to a component that isn't in the file can't be followed, and
        // syncing would bring back the original, so the whole instance stays as plain layers.
        let unfollowed = Set(pendingMirrors.filter { $0.swap.map { mains[$0] == nil } ?? false }.map(\.instance))
        for p in pendingInstances where !unfollowed.contains(p.id) {
            guard let main = mains[p.symbol], let m = doc.nodes[main], var n = doc.nodes[p.id] else { continue }
            n.componentID = main
            n.componentScale = p.scale == 1 ? nil : p.scale
            n.setOverrides(p.overrides.subtracting(OverrideKey.placement))
            n.setOverride(.name, n.name != Components.displayName(ofMain: main, in: doc))
            n.syncedMainSize = CGSize(width: m.width * p.scale, height: m.height * p.scale)
            // Scaled sizes are rounded in the file; one that was never resized follows its main.
            if p.scale != 1, abs(m.width * p.scale - n.width) < 0.01, abs(m.height * p.scale - n.height) < 0.01 { n.syncedMainSize = n.rect.size }
            doc.nodes[p.id] = n
        }
        for p in pendingMirrors where !unfollowed.contains(p.instance) {
            guard mains[p.symbol] != nil, let src = mainLayers[p.symbol]?[p.path], var n = doc.nodes[p.id] else { continue }
            n.sourceID = src
            n.setOverrides(p.overrides)
            n.swapID = p.swap.flatMap { mains[$0] }
            doc.nodes[p.id] = n
        }
    }

    // MARK: Layers

    struct Ctx {
        /// Inside a main component: its Figma id and the path of ids from it to here.
        var main: (symbol: String, path: [String])?
        /// Inside an instance: the component it shows and the path of ids below it.
        var mirror: (symbol: String, path: [String])?
        /// The instance `mirror` is about.
        var instance: UUID?
        /// The variable modes that apply here.
        var modes: FigmaVariables.Modes = [:]
        /// The parent is an auto-layout frame in this direction.
        var parentStack: LayoutDirection?
        /// The parent is a component set.
        var inComponentSet = false

        func descending(_ guid: String) -> Ctx {
            var c = self
            c.main = main.map { ($0.symbol, $0.path + [guid]) }
            c.mirror = mirror.map { ($0.symbol, $0.path + [guid]) }
            c.parentStack = nil
            c.inComponentSet = false
            return c
        }
    }

    private static let silentTypes: Set<String> = ["SLICE", "DOCUMENT", "CANVAS", "VARIABLE", "STYLE", "ASSISTED_LAYOUT"]

    func convert(_ source: FigNode, parentWorld: CGAffineTransform, parent: UUID?, ctx: Ctx) -> UUID? {
        var f = source.type == "CONNECTOR" ? connectorLine(source) : source
        let type = f.type
        if type == "INSTANCE" && !f.isExpanded { f = expand(f, inherited: [], derived: [], depth: 0) }
        // An instance uses the modes its component sets unless it sets its own.
        if type == "INSTANCE", f["variableModeBySetMap"] == nil { f.props["variableModeBySetMap"] = f["__symbol"]?.string.flatMap { byGuid[$0]?["variableModeBySetMap"] } }
        let modes = variables.modes(ctx.modes, setBy: f["variableModeBySetMap"])
        f = resolved(f, modes)

        let kind: NodeKind
        switch type {
        case "FRAME", "SYMBOL", "INSTANCE", "COMPONENT_SET", "SECTION":
            let looksLikeGroup = type == "FRAME" && f["resizeToFit"]?.bool == true && (f["stackMode"]?.string ?? "NONE") == "NONE"
                && !(f["fillPaints"]?.array ?? []).contains { $0["visible"]?.bool != false }
                && (f["strokePaints"]?.array ?? []).isEmpty
            kind = looksLikeGroup ? .group : .frame
        case "GROUP", "BOOLEAN_OPERATION": kind = .group
        case "RECTANGLE", "ROUNDED_RECTANGLE": kind = .rectangle
        case "ELLIPSE": kind = .ellipse
        case "REGULAR_POLYGON": kind = .polygon
        case "STAR": kind = .star
        case "LINE": kind = .line
        case "VECTOR": kind = .path
        case "TEXT": kind = .text
        default:
            if !Self.silentTypes.contains(type) {
                skipped[type.lowercased().replacingOccurrences(of: "_", with: " "), default: 0] += 1
            }
            return nil
        }

        let local = CGAffineTransform(fig: f["transform"]) ?? .identity
        let world = local.concatenating(parentWorld)
        let size = f.size
        let place = FigPlacement(size: size, world: world)
        var n = Node(kind: kind, name: f.name, rect: place.rect)
        n.parentID = parent
        n.rotation = place.rotation
        n.flipX = place.flipX
        n.opacity = f["opacity"]?.double ?? 1
        n.isVisible = f["visible"]?.bool ?? true
        n.isLocked = f["locked"]?.bool ?? false
        n.blendMode = blendMode(f["blendMode"]?.string)
        if f["mask"]?.bool == true {
            n.isMask = true
            n.maskType = maskType(f)
        }
        if f["proportionsConstrained"]?.bool == true { n.lockAspect = true }
        n.constraints = constraints(f)
        n.exports = exports(f)
        // Groups are refitted to their children, which already carry the world transform.
        if kind != .group { n.axisTilt = place.axisTilt }

        switch kind {
        case .frame:
            n.fills = fills(f["fillPaints"], size: n.rect.size)
            applyStrokes(f, to: &n)
            applyCorners(f, to: &n)
            n.clipsContent = type == "SECTION" ? false : !(f["frameMaskDisabled"]?.bool ?? false)
            applyAutoLayout(f, to: &n)
            n.layoutGrids = layoutGrids(f)
            if type == "SYMBOL" { n.isComponent = true }
            if type == "COMPONENT_SET" { n.isComponentSet = true }
        case .group:
            if type == "BOOLEAN_OPERATION" {
                n.booleanOp = switch f["booleanOperation"]?.string {
                case "SUBTRACT": .subtract
                case "INTERSECT": .intersect
                case "XOR": .exclude
                default: .union
                }
                n.fills = fills(f["fillPaints"], size: n.rect.size)
                applyStrokes(f, to: &n)
            }
        case .rectangle:
            n.fills = fills(f["fillPaints"], size: n.rect.size)
            applyStrokes(f, to: &n)
            applyCorners(f, to: &n)
        case .ellipse:
            n.fills = fills(f["fillPaints"], size: n.rect.size)
            applyStrokes(f, to: &n)
            if let arc = f["arcData"] {
                let start = arc["startingAngle"]?.double ?? 0, end = arc["endingAngle"]?.double ?? 2 * .pi
                var e = EllipseArc()
                e.start = start * 180 / .pi
                e.sweep = min(max((end - start) / (2 * .pi), 0), 1)
                e.ratio = min(max(arc["innerRadius"]?.double ?? 0, 0), 1)
                if !e.isFullEllipse { n.arc = e }
            }
        case .polygon, .star:
            n.fills = fills(f["fillPaints"], size: n.rect.size)
            applyStrokes(f, to: &n)
            n.sides = max(3, f["count"]?.int ?? (kind == .star ? 5 : 3))
            if kind == .star { n.innerRadius = f["starInnerScale"]?.double ?? 0.382 }
            n.cornerRadius = f["cornerRadius"]?.double ?? 0
            n.cornerSmoothing = f["cornerSmoothing"]?.double ?? 0
        case .line:
            applyStrokes(f, to: &n)
            n.height = 0
            n.y = place.rect.midY
            n.path = VectorPath(points: [PathPoint(.zero), PathPoint(CGPoint(x: n.width, y: 0))])
            var ends = FigGeometry.Network()
            ends.vertices = [.zero, CGPoint(x: n.width, y: 0)]
            ends.styles = [0, 0]
            applyEndCaps(f, network: ends, vertices: ends.vertices, contours: [Contour(points: n.path!.points, closed: false)], to: &n)
        case .path:
            guard vectorGeometry(f, place: place, into: &n) else {
                skipped["vector without readable geometry", default: 0] += 1
                return nil
            }
        case .text:
            applyText(f, to: &n)
            applyStrokes(f, to: &n)
            textIDs.append(n.id)
        case .image, .arrow:
            break
        }
        applyEffects(f, to: &n)
        applySizing(f, ctx: ctx, to: &n)
        bindVariables(f, to: &n)
        if ctx.inComponentSet, type == "SYMBOL" { n.variantValues = Self.variantValues(f.name) }

        // Component links, resolved once every main has been converted.
        let isInstanceRoot = type == "INSTANCE" && ctx.mirror == nil
        var swappedTo: String?
        if let mirror = ctx.mirror, !mirror.path.isEmpty {
            let swap = type == "INSTANCE" && f.ownOverrides.contains("overriddenSymbolID") ? f["__symbol"]?.string : nil
            var keys = FigmaOverrides.keys(for: f, parentStack: ctx.parentStack)
            if swap == nil { keys.remove(.component) }
            pendingMirrors.append((n.id, ctx.instance ?? n.id, mirror.symbol, mirror.path.joined(separator: "/"), keys, swap))
            // What is inside mirrors the component it was swapped to.
            if let swap { swappedTo = swap }
        }
        if let main = ctx.main, !main.path.isEmpty { mainLayers[main.symbol, default: [:]][main.path.joined(separator: "/")] = n.id }
        if type == "SYMBOL" { mains[f.guid] = n.id; mainLayers[f.guid] = [:] }
        if isInstanceRoot, let symbol = f["__symbol"]?.string {
            let scale = f["symbolData"]?["uniformScaleFactor"]?.double ?? 1
            pendingInstances.append((n.id, symbol, scale > 0 ? scale : 1, FigmaOverrides.keys(for: f, parentStack: ctx.parentStack)))
        }

        var childCtx = ctx
        childCtx.modes = modes
        if type == "SYMBOL" { childCtx.main = (f.guid, []) }
        if isInstanceRoot, let symbol = f["__symbol"]?.string { childCtx.mirror = (symbol, []); childCtx.instance = n.id }
        if let swappedTo { childCtx.mirror = (swappedTo, []) }
        childCtx.inComponentSet = type == "COMPONENT_SET"
        let stack = n.autoLayout?.direction
        for child in f.children {
            var c = childCtx.descending(child.guid)
            c.parentStack = stack
            c.inComponentSet = childCtx.inComponentSet
            if let id = convert(child, parentWorld: world, parent: n.id, ctx: c) { n.childIDs.append(id) }
        }
        if n.isComponentSet == true {
            var names: [String] = []
            for c in n.childIDs { for k in doc.nodes[c]?.variantValues?.keys.sorted() ?? [] where !names.contains(k) { names.append(k) } }
            n.variantProperties = names
        }
        if kind == .group {
            // A group with nothing visible to hold has no geometry.
            guard !n.childIDs.isEmpty else { return nil }
            groupIDs.append(n.id)
        }
        doc.nodes[n.id] = n
        layerCount += 1
        return n.id
    }

    /// A frame's layout guides, hidden ones included: layers are pinned to their columns and rows.
    private func layoutGrids(_ f: FigNode) -> [LayoutGrid]? {
        let grids = (f["layoutGrids"]?.array ?? []).map { g -> LayoutGrid in
            let isBands = g["pattern"]?.string == "STRIPES"
            var out = LayoutGrid(kind: !isBands ? .grid : g["axis"]?.string == "Y" ? .rows : .columns)
            out.isVisible = g["visible"]?.bool ?? true
            if let c = color(g["color"]) { out.color = c }
            let section = max(g["sectionSize"]?.double ?? 0, 0.01)
            guard isBands else { out.size = section; return out }
            // Auto is stored as the largest count there is.
            out.count = g["numSections"]?.int.flatMap { $0 > LayoutGrid.maxCount ? nil : max($0, 1) }
            out.alignment = switch g["type"]?.string { case "MIN": .start; case "MAX": .end; case "CENTER": .center; default: .stretch }
            out.sectionSize = section
            out.gutter = g["gutterSize"]?.double ?? 0
            out.offset = g["offset"]?.double ?? 0
            return out
        }
        return grids.isEmpty ? nil : grids
    }

    /// "Size=Large, State=Hover" → ["Size": "Large", "State": "Hover"].
    static func variantValues(_ name: String) -> [String: String]? {
        var out: [String: String] = [:]
        for part in name.split(separator: ",") {
            let kv = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if kv.count == 2, !kv[0].isEmpty { out[kv[0]] = kv[1] }
        }
        return out.isEmpty ? nil : out
    }

    /// A connector as the vector it draws. Figma generates a small frame for each one: the routed
    /// line is a hidden layer in it, with its geometry in one list and its look in another.
    private func connectorLine(_ f: FigNode) -> FigNode {
        let derived = f["derivedImmutableFrameData"]?["overrides"]?.array ?? []
        let looks = f["nodeGenerationData"]?["overrides"]?.array ?? []
        func path(_ v: KiwiValue) -> [String] { (v["guidPath"]?["guids"]?.array ?? []).compactMap { Self.guid($0) } }
        guard let line = derived.first(where: { $0["vectorData"] != nil })?.object else { return f }
        let id = path(.object(line))
        var out = f
        out.props["type"] = .enumCase("VECTOR")
        if let look = looks.first(where: { path($0) == id })?.object { out.props.merge(look) { _, new in new } }
        for key in ["size", "vectorData", "fillGeometry", "strokeGeometry"] { out.props[key] = line[key] }
        // The line's place inside the connector.
        if let inner = CGAffineTransform(fig: line["transform"]), inner != .identity {
            let m = inner.concatenating(CGAffineTransform(fig: f["transform"]) ?? .identity)
            func n(_ v: CGFloat) -> KiwiValue { .float(Double(v)) }
            out.props["transform"] = .object(["m00": n(m.a), "m01": n(m.c), "m02": n(m.tx), "m10": n(m.b), "m11": n(m.d), "m12": n(m.ty)])
        }
        out.props["guidPath"] = nil
        if looks.contains(where: { !($0["textData"]?["characters"]?.string ?? "").isEmpty }) { note("Labels on connectors weren't imported") }
        return out
    }

    // MARK: Geometry

    /// A vector's outline: its vector network (editable points), or the outline Figma computed.
    private func vectorGeometry(_ f: FigNode, place: FigPlacement, into n: inout Node) -> Bool {
        var contours: [Contour] = []
        var evenOdd = false
        var network: FigGeometry.Network?
        var vertices: [CGPoint] = []
        let size = f.size
        if let vd = f["vectorData"], let data = blob(vd["vectorNetworkBlob"]), let net = FigGeometry.network(data),
           !net.segments.isEmpty || (f["fillGeometry"]?.array ?? []).isEmpty {
            let ns = CGSize(width: vd["normalizedSize"]?["x"]?.double ?? size.width, height: vd["normalizedSize"]?["y"]?.double ?? size.height)
            let k = CGSize(width: ns.width > 1e-9 ? size.width / ns.width : 1, height: ns.height > 1e-9 ? size.height / ns.height : 1)
            // Points can override the layer's corner radius, one by one.
            var radii: [Int: Double] = [:]
            for style in vd["styleOverrideTable"]?.array ?? [] {
                if let id = style["styleID"]?.int, let r = style["cornerRadius"]?.double { radii[id] = r }
            }
            (contours, evenOdd) = FigGeometry.contours(net, scale: k, radii: radii)
            network = net
            vertices = net.vertices.map { CGPoint(x: $0.x * k.width, y: $0.y * k.height) }
        }
        if contours.isEmpty {
            for g in f["fillGeometry"]?.array ?? [] {
                guard let data = blob(g["commandsBlob"]) else { continue }
                contours += FigGeometry.contours(commands: data)
                if g["windingRule"]?.string == "ODD" { evenOdd = true }
            }
        }
        guard !contours.isEmpty else { return false }
        n.fills = fills(f["fillPaints"], size: n.rect.size)
        applyStrokes(f, to: &n)
        if let network { applyEndCaps(f, network: network, vertices: vertices, contours: contours, to: &n) }
        n.cornerRadius = f["cornerRadius"]?.double ?? 0
        if place.scale != CGSize(width: 1, height: 1) {
            contours = contours.map { $0.applying(CGAffineTransform(scaleX: place.scale.width, y: place.scale.height)) }
        }
        guard let path = FigGeometry.path(contours, evenOdd: evenOdd) else { return false }
        n.path = path
        return true
    }

    private func applyCorners(_ f: FigNode, to n: inout Node) {
        let r = f["cornerRadius"]?.double ?? 0
        let tl = f["rectangleTopLeftCornerRadius"]?.double, tr = f["rectangleTopRightCornerRadius"]?.double
        let br = f["rectangleBottomRightCornerRadius"]?.double, bl = f["rectangleBottomLeftCornerRadius"]?.double
        if f["rectangleCornerRadiiIndependent"]?.bool == true || tl != nil {
            let radii = CornerRadii(topLeft: tl ?? r, topRight: tr ?? r, bottomRight: br ?? r, bottomLeft: bl ?? r)
            if radii.isUniform { n.cornerRadius = radii.topLeft } else { n.cornerRadius = radii.maxValue; n.cornerRadii = radii }
        } else {
            n.cornerRadius = r
        }
        // Figma's default is plain circular corners; Designer's unset value means iOS-style.
        n.cornerSmoothing = f["cornerSmoothing"]?.double ?? 0
    }

    /// Figma masks clip by alpha unless set to outline or luminance. An opaque solid shape's
    /// alpha is its outline, so those keep the cheaper outline clip.
    private func maskType(_ f: FigNode) -> MaskType? {
        switch f["maskType"]?.string {
        case "LUMINANCE": return .luminance
        case "OUTLINE", "VECTOR": return nil
        default:
            let plain = (f["fillPaints"]?.array ?? []).allSatisfy { p in
                p["visible"]?.bool == false || ((p["type"]?.string ?? "SOLID") == "SOLID" &&
                    (p["opacity"]?.double ?? 1) >= 0.999 && (p["color"]?["a"]?.double ?? 1) >= 0.999)
            }
            let blurred = (f["effects"]?.array ?? []).contains { $0["type"]?.string == "FOREGROUND_BLUR" && $0["visible"]?.bool != false }
            let opaque = (f["opacity"]?.double ?? 1) >= 0.999
            let content = f.type == "FRAME" && !f.children.isEmpty
            return plain && opaque && !blurred && !content ? nil : .alpha
        }
    }

    func blendMode(_ s: String?) -> BlendMode {
        let map: [String: BlendMode] = [
            "MULTIPLY": .multiply, "SCREEN": .screen, "OVERLAY": .overlay, "DARKEN": .darken, "LIGHTEN": .lighten,
            "COLOR_DODGE": .colorDodge, "COLOR_BURN": .colorBurn, "SOFT_LIGHT": .softLight, "HARD_LIGHT": .hardLight,
            "DIFFERENCE": .difference, "EXCLUSION": .exclusion, "HUE": .hue, "SATURATION": .saturation,
            "COLOR": .color, "LUMINOSITY": .luminosity, "LINEAR_DODGE": .plusLighter, "LINEAR_BURN": .plusDarker,
        ]
        guard let s, !["NORMAL", "PASS_THROUGH", "UNSET"].contains(s) else { return .normal }
        if let m = map[s] { return m }
        note("Some blend modes aren't supported")
        return .normal
    }

    private func constraints(_ f: FigNode) -> NodeConstraints? {
        func k(_ s: String?) -> ConstraintKind {
            switch s {
            case "MAX": .end
            case "CENTER": .center
            case "STRETCH": .both
            case "SCALE": .scale
            default: .start
            }
        }
        let c = NodeConstraints(horizontal: k(f["horizontalConstraint"]?.string), vertical: k(f["verticalConstraint"]?.string))
        return c.isDefault ? nil : c
    }

    private func exports(_ f: FigNode) -> [ExportSetting] {
        (f["exportSettings"]?.array ?? []).compactMap { e in
            var s = ExportSetting()
            switch e["imageType"]?.string {
            case "JPEG": s.format = .jpg
            case "SVG": s.format = .svg
            case "PDF": s.format = .pdf
            default: s.format = .png
            }
            s.suffix = e["suffix"]?.string ?? ""
            if e["constraint"]?["type"]?.string == "CONTENT_SCALE" { s.scale = e["constraint"]?["value"]?.double ?? 1 }
            return s
        }
    }

    // MARK: Auto layout

    private func applyAutoLayout(_ f: FigNode, to n: inout Node) {
        let mode = f["stackMode"]?.string ?? "NONE"
        guard mode == "HORIZONTAL" || mode == "VERTICAL" else {
            if mode == "GRID" { note("Grid auto layout became a plain frame") }
            return
        }
        var a = AutoLayout()
        a.direction = mode == "HORIZONTAL" ? .horizontal : .vertical
        a.gap = f["stackSpacing"]?.double ?? 0
        let pad = f["stackPadding"]?.double ?? 0
        a.paddingLeft = f["stackHorizontalPadding"]?.double ?? pad
        a.paddingTop = f["stackVerticalPadding"]?.double ?? pad
        a.paddingRight = f["stackPaddingRight"]?.double ?? a.paddingLeft
        a.paddingBottom = f["stackPaddingBottom"]?.double ?? a.paddingTop
        switch f["stackPrimaryAlignItems"]?.string ?? f["stackJustify"]?.string {
        case "CENTER": a.primary = .center
        case "MAX": a.primary = .end
        case "SPACE_BETWEEN", "SPACE_EVENLY", "SPACE_AROUND": a.spaceBetween = true
        default: a.primary = .start
        }
        switch f["stackCounterAlignItems"]?.string ?? f["stackCounterAlign"]?.string {
        case "CENTER": a.counter = .center
        case "MAX": a.counter = .end
        case "BASELINE": a.counter = .start; a.alignBaseline = true
        default: a.counter = .start
        }
        a.wrap = f["stackWrap"]?.string == "WRAP"
        if let g = f["stackCounterSpacing"]?.double, a.wrap { a.crossGap = g }
        a.firstOnTop = f["stackReverseZIndex"]?.bool ?? false
        a.includeStrokes = f["strokesIncludedInLayout"]?.bool ?? false
        n.autoLayout = a
        func hugs(_ s: String?) -> Bool { s == "RESIZE_TO_FIT" || s == "RESIZE_TO_FIT_WITH_IMPLICIT_SIZE" }
        let primaryHug = hugs(f["stackPrimarySizing"]?.string), counterHug = hugs(f["stackCounterSizing"]?.string)
        if primaryHug || counterHug {
            var s = n.layoutSizing ?? LayoutSizing()
            let horizontal = a.direction == .horizontal
            if horizontal ? primaryHug : counterHug { s.horizontal = .hug }
            if horizontal ? counterHug : primaryHug { s.vertical = .hug }
            n.layoutSizing = s
        }
    }

    /// How a child sits in its auto-layout parent: fill, absolute, and min / max sizes.
    private func applySizing(_ f: FigNode, ctx: Ctx, to n: inout Node) {
        var s = n.layoutSizing ?? LayoutSizing()
        if let dir = ctx.parentStack {
            let horizontal = dir == .horizontal
            if (f["stackChildPrimaryGrow"]?.double ?? 0) > 0 { if horizontal { s.horizontal = .fill } else { s.vertical = .fill } }
            if f["stackChildAlignSelf"]?.string == "STRETCH" { if horizontal { s.vertical = .fill } else { s.horizontal = .fill } }
            if f["stackPositioning"]?.string == "ABSOLUTE" { s.absolute = true }
            if n.kind == .text, n.textStyle?.sizing == .autoWidth, s.horizontal == .fixed { s.horizontal = .hug }
        }
        if let m = f["minSize"] { s.minWidth = m["value"]?["x"]?.double ?? m["x"]?.double; s.minHeight = m["value"]?["y"]?.double ?? m["y"]?.double }
        if let m = f["maxSize"] { s.maxWidth = m["value"]?["x"]?.double ?? m["x"]?.double; s.maxHeight = m["value"]?["y"]?.double ?? m["y"]?.double }
        if s != LayoutSizing() || n.layoutSizing != nil { n.layoutSizing = s }
    }
}

/// Font families on this Mac, readable off the main thread.
nonisolated enum TextLayoutFonts {
    static let families: Set<String> = {
        let names = CTFontManagerCopyAvailableFontFamilyNames() as? [String] ?? []
        return Set(names)
    }()
}
