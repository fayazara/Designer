import CoreGraphics
import Foundation

// Named values that can differ by mode: one "Surface" that is white in Light and near-black in
// Dark, one "Card padding" that is tighter in Compact. Like styles, layers keep the resolved
// value (so drawing and export never look anything up) plus the variable each property follows;
// `applyVariables` rewrites the values whenever a variable, a mode or a layer's place changes.

nonisolated enum VariableKind: String, Codable, CaseIterable, Sendable {
    case color, number
    var title: String { rawValue.capitalized }
}

nonisolated enum VariableValue: Codable, Equatable, Sendable {
    case color(RGBA), number(Double)
    /// Whatever another variable is, in the mode that applies to that one.
    case alias(UUID)

    private struct Alias: Codable { var alias: UUID }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let d = try? c.decode(Double.self) { self = .number(d) }
        else if let a = try? c.decode(Alias.self) { self = .alias(a.alias) }
        else { self = .color(try c.decode(RGBA.self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .color(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .alias(let v): try c.encode(Alias(alias: v))
        }
    }

    /// Nil for an alias: that depends on what it names.
    var kind: VariableKind? { switch self { case .color: .color; case .number: .number; case .alias: nil } }
    var color: RGBA? { if case .color(let c) = self { c } else { nil } }
    var number: Double? { if case .number(let n) = self { n } else { nil } }
    var alias: UUID? { if case .alias(let v) = self { v } else { nil } }
}

nonisolated struct VariableMode: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
}

nonisolated struct VariableCollection: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    /// The first is the default.
    var modes: [VariableMode] = [VariableMode(name: "Default")]
}

nonisolated struct DesignVariable: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    /// "Group/Name", as styles are named.
    var name: String
    var collectionID: UUID
    var kind: VariableKind
    /// By mode id. A mode without a value uses the default mode's.
    var values: [String: VariableValue]
    /// When to use it, for people and agents.
    var note: String?

    /// As it was entered, which may be an alias; `VariableLibrary.value` follows those.
    func entry(in mode: UUID, of collection: VariableCollection) -> VariableValue? {
        values[mode.uuidString] ?? collection.modes.first.flatMap { values[$0.id.uuidString] }
    }
}

nonisolated struct VariableLibrary: Codable, Equatable, Sendable {
    var collections: [VariableCollection] = []
    var variables: [DesignVariable] = []

    var isEmpty: Bool { collections.isEmpty && variables.isEmpty }
    func variable(_ id: UUID?) -> DesignVariable? { id.flatMap { id in variables.first { $0.id == id } } }
    func collection(_ id: UUID?) -> VariableCollection? { id.flatMap { id in collections.first { $0.id == id } } }
    /// Collections whose layers have a choice of mode.
    var switchable: [VariableCollection] { collections.filter { $0.modes.count > 1 } }

    /// The colour or number a variable is in one of its modes. Aliases to other collections use
    /// their default mode, as nothing here says otherwise.
    func value(of variable: DesignVariable, in mode: UUID) -> VariableValue? {
        VariableResolver(self).value(variable.id, modes: [variable.collectionID.uuidString: mode])
    }

    func kind(of value: VariableValue) -> VariableKind? { value.kind ?? variable(value.alias)?.kind }

    /// Whether `variable` could stand for `other`: the same kind, and not itself made from it.
    func canAlias(_ variable: UUID, to other: UUID) -> Bool {
        guard let v = self.variable(variable), let o = self.variable(other), v.kind == o.kind else { return false }
        var seen: Set<UUID> = [], next = [other]
        while let id = next.popLast() {
            if id == variable { return false }
            if seen.insert(id).inserted { next += self.variable(id)?.values.values.compactMap(\.alias) ?? [] }
        }
        return true
    }

    /// Aliases to variables that are gone become the value they had.
    mutating func settleAliases(from before: VariableLibrary) {
        let known = Set(variables.map(\.id))
        for i in variables.indices {
            for (mode, value) in variables[i].values {
                guard let target = value.alias, !known.contains(target) else { continue }
                variables[i].values[mode] = UUID(uuidString: mode).flatMap { before.value(of: variables[i], in: $0) }
            }
        }
    }

    /// By name, with or without its group when that names just one.
    func named(_ name: String) -> DesignVariable? {
        if let v = variables.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) { return v }
        let leaves = variables.filter { StyleName.split($0.name).leaf.caseInsensitiveCompare(name) == .orderedSame }
        return leaves.count == 1 ? leaves[0] : nil
    }
}

/// A property of a layer that can follow a variable. Its `key` is what `Node.variableBindings` stores.
nonisolated enum VariableSlot: Hashable, Sendable {
    case fill(Int), stroke(Int), strokeWidth(Int)
    case gap, paddingTop, paddingRight, paddingBottom, paddingLeft
    case cornerRadius, fontSize, opacity

    private static let plain: [(String, VariableSlot)] = [
        ("gap", .gap), ("paddingTop", .paddingTop), ("paddingRight", .paddingRight), ("paddingBottom", .paddingBottom),
        ("paddingLeft", .paddingLeft), ("cornerRadius", .cornerRadius), ("fontSize", .fontSize), ("opacity", .opacity),
    ]

    init?(_ key: String) {
        if let p = Self.plain.first(where: { $0.0 == key }) { self = p.1; return }
        let parts = key.split(separator: ".")
        guard let i = parts.count == 2 ? Int(parts[1]) : parts.count == 1 ? 0 : nil, i >= 0 else { return nil }
        switch parts[0] {
        case "fill": self = .fill(i)
        case "stroke": self = .stroke(i)
        case "strokeWidth": self = .strokeWidth(i)
        default: return nil
        }
    }

    var key: String {
        switch self {
        case .fill(let i): "fill.\(i)"
        case .stroke(let i): "stroke.\(i)"
        case .strokeWidth(let i): "strokeWidth.\(i)"
        default: Self.plain.first { $0.1 == self }!.0
        }
    }

    var kind: VariableKind {
        switch self {
        case .fill, .stroke: .color
        default: .number
        }
    }

    /// The overrides an instance records for it.
    var overrides: [OverrideKey] {
        switch self {
        case .fill: [.fills]
        case .stroke: [.strokePaints]
        case .strokeWidth: [.strokeWeight]
        case .gap: [.gap]
        case .paddingTop: [.paddingTop]
        case .paddingRight: [.paddingRight]
        case .paddingBottom: [.paddingBottom]
        case .paddingLeft: [.paddingLeft]
        case .cornerRadius: OverrideKey.corners
        case .fontSize: [.fontSize]
        case .opacity: [.opacity]
        }
    }

    /// The property's own value; nil when the layer has no such property, or a style decides it.
    func value(in n: Node) -> VariableValue? {
        switch self {
        case .fill(let i): n.fills.indices.contains(i) && n.fills[i].kind == .solid && n.fills[i].styleID == nil ? .color(n.fills[i].color) : nil
        case .stroke(let i): n.strokes.indices.contains(i) && n.strokes[i].paint == nil && n.strokes[i].styleID == nil ? .color(n.strokes[i].color) : nil
        case .strokeWidth(let i): n.strokes.indices.contains(i) ? .number(n.strokes[i].width) : nil
        case .gap: n.autoLayout.map { .number($0.gap) }
        case .paddingTop: n.autoLayout.map { .number($0.paddingTop) }
        case .paddingRight: n.autoLayout.map { .number($0.paddingRight) }
        case .paddingBottom: n.autoLayout.map { .number($0.paddingBottom) }
        case .paddingLeft: n.autoLayout.map { .number($0.paddingLeft) }
        case .cornerRadius: n.cornerRadii == nil && n.path?.hasPointRadii != true ? .number(n.cornerRadius) : nil
        case .fontSize: n.kind == .text && n.textStyleID == nil ? .number((n.textStyle ?? TextStyle()).fontSize) : nil
        case .opacity: .number(n.opacity)
        }
    }

    func set(_ value: VariableValue, in n: inout Node) {
        switch (self, value) {
        case (.fill(let i), .color(let c)): if n.fills.indices.contains(i) { n.fills[i].color = c }
        case (.stroke(let i), .color(let c)): if n.strokes.indices.contains(i) { n.strokes[i].color = c }
        case (.strokeWidth(let i), .number(let v)): if n.strokes.indices.contains(i) { n.strokes[i].width = Swift.max(v, 0) }
        case (.gap, .number(let v)): n.autoLayout?.gap = v
        case (.paddingTop, .number(let v)): n.autoLayout?.paddingTop = v
        case (.paddingRight, .number(let v)): n.autoLayout?.paddingRight = v
        case (.paddingBottom, .number(let v)): n.autoLayout?.paddingBottom = v
        case (.paddingLeft, .number(let v)): n.autoLayout?.paddingLeft = v
        case (.cornerRadius, .number(let v)): n.setCornerRadius(Swift.max(v, 0))
        case (.fontSize, .number(let v)):
            var s = n.textStyle ?? TextStyle()
            s.fontSize = Swift.max(v, 1)
            n.textStyle = s
        case (.opacity, .number(let v)): n.opacity = clamp(v, 0, 1)
        default: break
        }
    }

    /// Hands the property to a variable: a style can't decide it as well.
    func release(in n: inout Node) {
        switch self {
        case .fill(let i): if n.fills.indices.contains(i) { n.fills[i].styleID = nil }
        case .stroke(let i): if n.strokes.indices.contains(i) { n.strokes[i].styleID = nil }
        case .fontSize: n.textStyleID = nil
        default: break
        }
    }
}

nonisolated extension Node {
    func variable(for slot: VariableSlot) -> UUID? { variableBindings?[slot.key] }

    mutating func bind(_ slot: VariableSlot, to variable: UUID?) {
        var all = variableBindings ?? [:]
        all[slot.key] = variable
        variableBindings = all.isEmpty ? nil : all
        if variable != nil { slot.release(in: &self) }
    }

    /// The bindings an instance's override covers.
    func bindings(coveredBy key: OverrideKey) -> [String: UUID] {
        (variableBindings ?? [:]).filter { VariableSlot($0.key)?.overrides.contains(key) == true }
    }

    /// Takes over another layer's bindings for what an override covers.
    mutating func takeBindings(coveredBy key: OverrideKey, from other: Node) {
        guard variableBindings != nil || other.variableBindings != nil else { return }
        var all = (variableBindings ?? [:]).filter { VariableSlot($0.key)?.overrides.contains(key) != true }
        all.merge(other.bindings(coveredBy: key)) { _, new in new }
        variableBindings = all.isEmpty ? nil : all
    }
}

/// Looks modes up the tree, remembering the answers for the layers of one pass.
nonisolated struct VariableResolver {
    private let collections: [UUID: VariableCollection]
    private let variables: [UUID: DesignVariable]
    private var known: [UUID: [String: UUID]] = [:]

    init(_ library: VariableLibrary) {
        collections = Dictionary(library.collections.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        variables = Dictionary(library.variables.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// The modes chosen for a layer: its own, then those around it, then its page's.
    mutating func modes(_ id: UUID, in doc: DesignDocument) -> [String: UUID] {
        if let m = known[id] { return m }
        var chain = [id]
        while let p = doc.nodes.parent(of: chain.last!), known[p] == nil, chain.count < 1024 { chain.append(p) }
        var modes: [String: UUID]
        let top = chain.last!
        if let p = doc.nodes.parent(of: top) { modes = known[p] ?? [:] } else {
            modes = doc.pages.first { $0.rootIDs.contains(top) }?.variableModes ?? [:]
        }
        for c in chain.reversed() {
            if let own = doc.nodes[c]?.variableModes { modes.merge(own) { _, new in new } }
            known[c] = modes
        }
        return modes
    }

    /// The value a layer gets from a variable; nil when the variable is gone or of another kind.
    mutating func value(_ variable: UUID, for id: UUID, slot: VariableSlot, in doc: DesignDocument) -> VariableValue? {
        guard variables[variable]?.kind == slot.kind else { return nil }
        return value(variable, modes: modes(id, in: doc))
    }

    /// The colour or number a variable is under these modes. An alias picks the mode of the
    /// collection it points into; one that goes round in circles has no value.
    func value(_ variable: UUID, modes: [String: UUID]) -> VariableValue? {
        var next = variable, kind: VariableKind?, seen: Set<UUID> = []
        while seen.insert(next).inserted {
            guard let v = variables[next], kind == nil || v.kind == kind, let c = collections[v.collectionID] else { return nil }
            let chosen = modes[c.id.uuidString].flatMap { m in c.modes.contains { $0.id == m } ? m : nil }
            guard let mode = chosen ?? c.modes.first?.id, let value = v.entry(in: mode, of: c) else { return nil }
            guard let target = value.alias else { return value.kind == v.kind ? value : nil }
            (next, kind) = (target, v.kind)
        }
        return nil
    }
}

extension DesignDocument {
    /// Properties that were set by hand stop following their variable. `ids` are the layers an
    /// edit changed, `before` the document it changed.
    nonisolated mutating func releaseEditedVariables(_ ids: [UUID], before: DesignDocument) {
        guard !variables.isEmpty else { return }
        var resolver = VariableResolver(variables)
        for id in ids {
            guard let bound = nodes[id]?.variableBindings, let old = before.nodes[id] else { continue }
            for (key, variable) in bound where old.variableBindings?[key] == variable {
                guard let slot = VariableSlot(key), let n = nodes[id] else { continue }
                let now = slot.value(in: n)
                // The same value as before may only be waiting for `applyVariables`.
                if now == slot.value(in: old) || now == resolver.value(variable, for: id, slot: slot, in: self) { continue }
                nodes[id]?.bind(slot, to: nil)
            }
        }
    }

    /// Writes the value of every variable `ids` follow (nil: every layer that follows one).
    /// Bindings to variables that are gone, or of a property the layer lacks, are dropped, and
    /// the layer keeps the last value.
    @discardableResult
    nonisolated mutating func applyVariables(_ ids: [UUID]? = nil) -> [UUID] {
        guard !variables.isEmpty else { return [] }
        let ids = ids ?? nodes.compactMap { $0.value.variableBindings == nil ? nil : $0.key }
        var resolver = VariableResolver(variables)
        var changed: [UUID] = []
        for id in ids {
            guard var n = nodes[id], let bound = n.variableBindings else { continue }
            let before = n
            for (key, variable) in bound {
                guard let slot = VariableSlot(key), let has = slot.value(in: n),
                      let value = resolver.value(variable, for: id, slot: slot, in: self) else {
                    n.variableBindings?[key] = nil
                    continue
                }
                if has != value { slot.set(value, in: &n) }
            }
            if n.variableBindings?.isEmpty == true { n.variableBindings = nil }
            guard n != before else { continue }
            if n.kind == .text { TextLayout.fit(&n) }
            nodes[id] = n
            changed.append(id)
        }
        for id in changed { refreshAncestorGroups(of: id) }
        return changed
    }

    /// Brings variables up to date after an edit that changed `ids`.
    nonisolated mutating func applyVariables(after ids: [UUID], before: DesignDocument) {
        guard !variables.isEmpty || !before.variables.isEmpty else { return }
        if variables != before.variables { variables.settleAliases(from: before.variables) }
        if variables.isEmpty {
            // The last variable went: layers keep the values they have.
            for id in Array(nodes.keys) where nodes[id]?.variableBindings != nil { nodes[id]?.variableBindings = nil }
            return
        }
        if variables != before.variables || pages.map(\.variableModes) != before.pages.map(\.variableModes) { applyVariables(); return }
        var reached: [UUID] = [], seen = Set<UUID>()
        for id in ids {
            guard let n = nodes[id] else { continue }
            if seen.insert(id).inserted { reached.append(id) }
            // A new mode or a new place reaches everything inside.
            if let old = before.nodes[id], old.parentID == n.parentID, old.variableModes == n.variableModes { continue }
            for d in descendants(of: id) where seen.insert(d).inserted { reached.append(d) }
        }
        applyVariables(reached)
    }

    /// The layers that follow a variable.
    nonisolated func users(ofVariable id: UUID) -> [UUID] {
        nodes.compactMap { $0.value.variableBindings?.values.contains(id) == true ? $0.key : nil }
    }

    /// Turns the document's own colour styles into colour variables of `collection`, and has the
    /// layers that followed a style follow its variable instead. The styles go.
    @discardableResult
    nonisolated mutating func convertColorStyles(to collection: VariableCollection) -> Int {
        let own = styles.colors.filter { $0.libraryID == nil }
        guard !own.isEmpty else { return 0 }
        var map: [UUID: UUID] = [:]
        for s in own {
            let v = DesignVariable(name: s.name, collectionID: collection.id, kind: .color,
                                   values: Dictionary(uniqueKeysWithValues: collection.modes.map { ($0.id.uuidString, .color(s.color)) }))
            variables.variables.append(v)
            map[s.id] = v.id
        }
        for id in Array(nodes.keys) {
            guard var n = nodes[id], !n.linkedStyleIDs.isEmpty else { continue }
            for i in n.fills.indices { if let v = n.fills[i].styleID.flatMap({ map[$0] }) { n.bind(.fill(i), to: v) } }
            for i in n.strokes.indices { if let v = n.strokes[i].styleID.flatMap({ map[$0] }) { n.bind(.stroke(i), to: v) } }
            if n.variableBindings != nodes[id]?.variableBindings { nodes[id] = n }
        }
        styles.colors.removeAll { map[$0.id] != nil }
        return own.count
    }
}
