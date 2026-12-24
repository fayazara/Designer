import Foundation

// Figma's variables, and what a layer that uses them looks like.
//
// A paint, an effect or a number that follows a variable is stored with the last value someone
// worked out for it. That copy goes stale (an instance keeps the colour its component had when it
// was placed), so what counts is the variable itself, in the mode that applies to the layer.
// Shared colour styles work the same way.

nonisolated struct FigmaVariables {
    /// The mode chosen for each collection, by Figma id.
    typealias Modes = [String: String]

    private struct Entry { var collection: String; var kind: String; var values: [String: KiwiValue]; var node: FigNode }
    private var entries: [String: Entry] = [:]
    /// Each collection's modes, the default first.
    private var modes: [String: [(id: String, name: String)]] = [:]
    private var byKey: [String: String] = [:]
    private var order: [FigNode] = []

    /// Designer's ids for what `library` holds.
    private(set) var ids: [String: UUID] = [:]
    private var modeIDs: [String: UUID] = [:]
    private(set) var library = VariableLibrary()

    init() {}

    init(_ nodes: some Collection<FigNode>) {
        func position(_ n: FigNode) -> [UInt8] { Array((n["sortPosition"]?.string ?? n["parentIndex"]?["position"]?.string ?? "").utf8) }
        order = nodes.filter { $0.type == "VARIABLE" || $0.type == "VARIABLE_SET" }
            .map { (position($0), $0) }.sorted { $0.0 == $1.0 ? $0.1.guid < $1.1.guid : $0.0.lexicographicallyPrecedes($1.0) }.map(\.1)
        for n in order { if let k = n["key"]?.string { byKey[k] = n.guid } }
        for n in order {
            if n.type == "VARIABLE_SET" {
                modes[n.guid] = (n["variableSetModes"]?.array ?? []).compactMap { m in
                    FigmaBuilder.guid(m["id"]).map { (Array((m["sortPosition"]?.string ?? "").utf8), $0, m["name"]?.string ?? "Mode") }
                }.sorted { $0.0.lexicographicallyPrecedes($1.0) }.map { ($0.1, $0.2) }
            } else if let set = id(n["variableSetID"]) {
                var values: [String: KiwiValue] = [:]
                for e in n["variableDataValues"]?["entries"]?.array ?? [] { if let m = FigmaBuilder.guid(e["modeID"]) { values[m] = e["variableData"] } }
                entries[n.guid] = Entry(collection: set, kind: n["variableResolvedType"]?.string ?? "", values: values, node: n)
            }
        }
        makeLibrary()
    }

    var isEmpty: Bool { entries.isEmpty }
    /// Text and on/off variables, which Designer has no counterpart for.
    var hasOtherKinds: Bool { entries.values.contains { $0.kind != "COLOR" && $0.kind != "FLOAT" } }

    /// The id a reference names, in this file or by the key of a library's.
    private func id(_ ref: KiwiValue?) -> String? {
        ref?["assetRef"]?["key"]?.string.flatMap { byKey[$0] } ?? FigmaBuilder.guid(ref?["guid"])
    }

    /// The modes for a layer: those around it, and the ones it sets itself.
    func modes(_ around: Modes, setBy layer: KiwiValue?) -> Modes {
        var out = around
        for e in layer?["entries"]?.array ?? [] {
            if let set = id(e["variableSetID"]), let mode = FigmaBuilder.guid(e["variableModeID"]) { out[set] = mode }
        }
        return out
    }

    /// The value a binding stands for; nil when it can't be worked out here (an expression, or a
    /// variable that isn't in the file), and the stored copy is all there is.
    func value(_ data: KiwiValue?, _ around: Modes) -> KiwiValue? {
        var data = data, seen: Set<String> = []
        while let alias = data?["value"]?["alias"] {
            guard let v = id(alias), seen.insert(v).inserted, let e = entries[v] else { return nil }
            let known = modes[e.collection] ?? []
            let chosen = around[e.collection].flatMap { m in known.contains { $0.id == m } ? m : nil }
            data = chosen.flatMap { e.values[$0] } ?? known.first.flatMap { e.values[$0.id] } ?? e.values.min { $0.key < $1.key }?.value
        }
        guard data?["dataType"]?.string != "EXPRESSION" else { return nil }
        return data?["value"]
    }

    /// The document's variable a binding follows.
    func variable(_ data: KiwiValue?) -> UUID? { id(data?["value"]?["alias"]).flatMap { ids[$0] } }

    /// The modes a layer or page sets, in the document's terms.
    func chosen(_ map: KiwiValue?) -> [String: UUID]? {
        let set = modes([:], setBy: map)
        let out = Dictionary(set.compactMap { s, m in ids[s].flatMap { s in modeIDs[m].map { (s.uuidString, $0) } } }, uniquingKeysWith: { a, _ in a })
        return out.isEmpty ? nil : out
    }

    private mutating func makeLibrary() {
        let usable = entries.filter { $1.kind == "COLOR" || $1.kind == "FLOAT" }
        for id in usable.keys { ids[id] = UUID() }
        for n in order where n.type == "VARIABLE_SET" && usable.values.contains(where: { $0.collection == n.guid }) {
            var c = VariableCollection(name: n.name)
            c.modes = (modes[n.guid] ?? []).map { m in
                let mode = VariableMode(name: m.name)
                modeIDs[m.id] = mode.id
                return mode
            }
            guard !c.modes.isEmpty else { continue }
            ids[n.guid] = c.id
            library.collections.append(c)
        }
        for n in order {
            guard let e = usable[n.guid], let collection = ids[e.collection], let made = ids[n.guid] else { ids[n.guid] = n.type == "VARIABLE" ? nil : ids[n.guid]; continue }
            var v = DesignVariable(id: made, name: n.name, collectionID: collection, kind: e.kind == "COLOR" ? .color : .number, values: [:])
            for (mode, data) in e.values {
                guard let key = modeIDs[mode]?.uuidString else { continue }
                if let target = variable(data), id(data["value"]?["alias"]).flatMap({ entries[$0]?.kind }) == e.kind { v.values[key] = .alias(target); continue }
                // An expression has no counterpart; what it comes to is kept.
                v.values[key] = Self.plain(value(data, [e.collection: mode]))
            }
            if let note = n["description"]?.string, !note.isEmpty { v.note = note }
            library.variables.append(v)
        }
    }

    private static func plain(_ v: KiwiValue?) -> VariableValue? {
        if let n = v?["floatValue"]?.double { return .number(n) }
        guard let c = v?["colorValue"], let r = c["r"]?.double, let g = c["g"]?.double, let b = c["b"]?.double else { return nil }
        return .color(RGBA(r, g, b, c["a"]?.double ?? 1))
    }
}

nonisolated extension FigmaBuilder {
    /// Fields a number, text or on/off variable can drive, by the name bindings use.
    /// Sizes aren't here: Figma stores the layout they led to.
    static let variableFields: [String: String] = [
        "CORNER_RADIUS": "cornerRadius", "RECTANGLE_TOP_LEFT_CORNER_RADIUS": "rectangleTopLeftCornerRadius",
        "RECTANGLE_TOP_RIGHT_CORNER_RADIUS": "rectangleTopRightCornerRadius", "RECTANGLE_BOTTOM_LEFT_CORNER_RADIUS": "rectangleBottomLeftCornerRadius",
        "RECTANGLE_BOTTOM_RIGHT_CORNER_RADIUS": "rectangleBottomRightCornerRadius", "STROKE_WEIGHT": "strokeWeight",
        "BORDER_TOP_WEIGHT": "borderTopWeight", "BORDER_RIGHT_WEIGHT": "borderRightWeight", "BORDER_BOTTOM_WEIGHT": "borderBottomWeight",
        "BORDER_LEFT_WEIGHT": "borderLeftWeight", "STACK_SPACING": "stackSpacing", "STACK_COUNTER_SPACING": "stackCounterSpacing",
        "STACK_PADDING_LEFT": "stackHorizontalPadding", "STACK_PADDING_TOP": "stackVerticalPadding", "STACK_PADDING_RIGHT": "stackPaddingRight",
        "STACK_PADDING_BOTTOM": "stackPaddingBottom", "FONT_SIZE": "fontSize", "PARAGRAPH_SPACING": "paragraphSpacing",
        "PARAGRAPH_INDENT": "paragraphIndent", "OPACITY": "opacity", "VISIBLE": "visible", "TEXT_DATA": "textData",
    ]
    static let styleFields: [String: String] = [
        "fillPaints": "styleIdForFill", "strokePaints": "styleIdForStrokeFill", "effects": "styleIdForEffect", "layoutGrids": "styleIdForGrid",
    ]

    /// Adds bindings to a layer's own, field by field.
    static func addBindings(_ added: [KiwiValue], to props: inout [String: KiwiValue]) {
        let names = Set(added.compactMap { $0["variableField"]?.string })
        let kept = (props["variableConsumptionMap"]?["entries"]?.array ?? []).filter { !names.contains($0["variableField"]?.string ?? "") }
        props["variableConsumptionMap"] = .object(["entries": .array(kept + added)])
    }

    /// Fields given a value of their own stop following the style or variable they had.
    static func release(_ fields: some Sequence<String>, in props: inout [String: KiwiValue]) {
        let fields = Set(fields)
        for (field, style) in styleFields where fields.contains(field) && !fields.contains(style) { props[style] = nil }
        guard let bound = props["variableConsumptionMap"]?["entries"]?.array, !bound.isEmpty else { return }
        let kept = bound.filter { e in e["variableField"]?.string.flatMap { variableFields[$0] }.map { !fields.contains($0) } ?? true }
        if kept.count != bound.count { props["variableConsumptionMap"] = .object(["entries": .array(kept)]) }
    }

    /// The layer with every shared colour style and variable it follows put in place of the
    /// copies stored with it.
    func resolved(_ f: FigNode, _ modes: FigmaVariables.Modes) -> FigNode {
        var out = f
        for (field, style) in [("fillPaints", "styleIdForFill"), ("strokePaints", "styleIdForStrokeFill")] {
            if let paints = self.style(f[style])?["fillPaints"] { out.props[field] = paints }
        }
        guard !variables.isEmpty else { return out }
        for field in ["fillPaints", "strokePaints"] { if let v = out[field] { out.props[field] = .array(v.array.map { paintNow($0, modes) }) } }
        if let effects = out["effects"]?.array, !effects.isEmpty { out.props["effects"] = .array(effects.map { effectNow($0, modes) }) }
        // Parts of a text, and regions of a vector, have paints of their own.
        for field in ["textData", "vectorData"] {
            guard var data = out[field]?.object, let table = data["styleOverrideTable"]?.array, !table.isEmpty else { continue }
            data["styleOverrideTable"] = .array(table.map { row in
                guard var r = row.object, let paints = self.style(r["styleIdForFill"])?["fillPaints"] ?? r["fillPaints"] else { return row }
                r["fillPaints"] = .array(paints.array.map { paintNow($0, modes) })
                return .object(r)
            })
            out.props[field] = .object(data)
        }
        for e in out["variableConsumptionMap"]?["entries"]?.array ?? [] {
            guard let name = e["variableField"]?.string, let field = Self.variableFields[name], let v = variables.value(e["variableData"], modes) else { continue }
            switch name {
            case "VISIBLE": if let b = v["boolValue"] { out.props[field] = b }
            case "TEXT_DATA":
                guard let s = v["textValue"], var data = out["textData"]?.object else { continue }
                data["characters"] = s
                out.props[field] = .object(data)
            // An opacity variable counts in percent.
            case "OPACITY": if let n = v["floatValue"]?.double { out.props[field] = .float(min(max(n / 100, 0), 1)) }
            default: if let n = v["floatValue"] { out.props[field] = n }
            }
        }
        return out
    }

    private func paintNow(_ p: KiwiValue, _ modes: FigmaVariables.Modes) -> KiwiValue {
        guard var o = p.object else { return p }
        // The paint's opacity is the variable's: Figma moves it there and keeps the colour opaque.
        if let c = variables.value(o["colorVar"], modes)?["colorValue"]?.object {
            o["opacity"] = c["a"] ?? .float(1)
            o["color"] = .object(c.merging(["a": .float(1)]) { _, new in new })
        }
        if let bound = o["stopsVar"]?.array, let stops = o["stops"]?.array, bound.count == stops.count {
            o["stops"] = .array(zip(stops, bound).map { s, b in
                guard let c = variables.value(b["colorVar"], modes)?["colorValue"], var stop = s.object else { return s }
                stop["color"] = c
                return .object(stop)
            })
        }
        return .object(o)
    }

    private func effectNow(_ e: KiwiValue, _ modes: FigmaVariables.Modes) -> KiwiValue {
        guard var o = e.object else { return e }
        if let c = variables.value(o["colorVar"], modes)?["colorValue"] { o["color"] = c }
        for (bound, field) in [("radiusVar", "radius"), ("spreadVar", "spread")] {
            if let n = variables.value(o[bound], modes)?["floatValue"] { o[field] = n }
        }
        for (bound, axis) in [("xVar", "x"), ("yVar", "y")] {
            guard let n = variables.value(o[bound], modes)?["floatValue"] else { continue }
            var offset = o["offset"]?.object ?? [:]
            offset[axis] = n
            o["offset"] = .object(offset)
        }
        return .object(o)
    }

    /// Has the converted layer follow the variables the Figma one does.
    func bindVariables(_ f: FigNode, to n: inout Node) {
        guard !variables.isEmpty else { return }
        n.variableModes = variables.chosen(f["variableModeBySetMap"])
        func bind(_ slot: VariableSlot, _ data: KiwiValue?, is value: VariableValue?) {
            // Only where the layer shows what the variable says; a style may have stepped in.
            guard let v = variables.variable(data), let has = slot.value(in: n), let value, has.isClose(to: value) else { return }
            n.bind(slot, to: v)
        }
        func paints(_ field: String, _ count: Int, _ slot: (Int) -> VariableSlot, _ converted: (KiwiValue) -> Bool) {
            let list = f[field]?.array ?? []
            guard list.contains(where: { $0["colorVar"] != nil }) else { return }
            for (i, p) in list.filter(converted).enumerated() where i < count && p["colorVar"] != nil {
                bind(slot(i), p["colorVar"], is: color(p["color"], opacity: p["opacity"]?.double ?? 1).map { .color($0) })
            }
        }
        paints("fillPaints", n.fills.count, { .fill($0) }) { paint($0, size: n.rect.size) != nil }
        paints("strokePaints", n.strokes.count, { .stroke($0) }) { strokeColor($0) != nil }
        var bound: [String: KiwiValue] = [:]
        for e in f["variableConsumptionMap"]?["entries"]?.array ?? [] { if let k = e["variableField"]?.string { bound[k] = e["variableData"] } }
        func number(_ name: String, _ slot: VariableSlot) {
            guard let data = bound[name], let field = Self.variableFields[name] else { return }
            bind(slot, data, is: f[field]?.double.map { .number($0) })
        }
        number("STACK_SPACING", .gap)
        number("STACK_PADDING_TOP", .paddingTop)
        number("STACK_PADDING_RIGHT", .paddingRight)
        number("STACK_PADDING_BOTTOM", .paddingBottom)
        number("STACK_PADDING_LEFT", .paddingLeft)
        number("FONT_SIZE", .fontSize)
        for i in n.strokes.indices { number("STROKE_WEIGHT", .strokeWidth(i)) }
        // Designer binds one radius: the layer's, or all four corners following the same variable.
        let corners = ["TOP_LEFT", "TOP_RIGHT", "BOTTOM_LEFT", "BOTTOM_RIGHT"].map { "RECTANGLE_\($0)_CORNER_RADIUS" }
        if corners.allSatisfy({ bound[$0] != nil }), Set(corners.map { variables.variable(bound[$0]) }).count == 1 { number(corners[0], .cornerRadius) } else if corners.allSatisfy({ bound[$0] == nil }) { number("CORNER_RADIUS", .cornerRadius) }
    }
}

nonisolated extension VariableValue {
    /// Equal but for the rounding of the file's smaller numbers.
    func isClose(to other: VariableValue) -> Bool {
        switch (self, other) {
        case (.color(let a), .color(let b)): max(abs(a.r - b.r), abs(a.g - b.g), abs(a.b - b.b), abs(a.a - b.a)) < 1e-4
        case (.number(let a), .number(let b)): abs(a - b) < 1e-3
        default: self == other
        }
    }
}
