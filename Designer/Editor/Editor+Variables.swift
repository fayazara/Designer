import Foundation

/// Variables: named values with modes (see Model/Variables.swift). Every edit here is one undo
/// step; `perform` brings the layers that follow along.
extension Editor {
    var variables: VariableLibrary { document.variables }

    /// A new variable in `collection` (the first, or a new one with Light and Dark).
    @discardableResult
    func addVariable(_ kind: VariableKind, to collection: UUID? = nil) -> UUID {
        var made: UUID!
        perform("Add Variable", structure: false) { doc in
            let c = doc.variables.collection(collection) ?? doc.variables.collections.first ?? {
                let c = VariableCollection(name: "Theme", modes: [VariableMode(name: "Light"), VariableMode(name: "Dark")])
                doc.variables.collections.append(c)
                return c
            }()
            let name = StyleName.unique(kind == .color ? "Color" : "Number", among: doc.variables.variables.map(\.name))
            let value: VariableValue = kind == .color ? .color(.shapeDefault) : .number(16)
            let v = DesignVariable(name: name, collectionID: c.id, kind: kind, values: Dictionary(uniqueKeysWithValues: c.modes.map { ($0.id.uuidString, value) }))
            doc.variables.variables.append(v)
            made = v.id
        }
        return made
    }

    func updateVariable(_ id: UUID, key: String = "", _ body: @escaping (inout DesignVariable) -> Void) {
        guard let v = variables.variable(id) else { return }
        var probe = v
        body(&probe)
        guard probe != v else { return }
        let apply: (inout DesignDocument) -> Void = { doc in
            if let i = doc.variables.variables.firstIndex(where: { $0.id == id }) { body(&doc.variables.variables[i]) }
        }
        if key.isEmpty { perform("Edit Variable", structure: false, apply) } else { performCoalesced(key: "variable-\(id)\(key)", name: "Edit Variable", apply) }
    }

    func setVariable(_ id: UUID, mode: UUID, to value: VariableValue) {
        updateVariable(id, key: "value-\(mode)") { $0.values[mode.uuidString] = value }
    }

    /// Layers that followed it keep the value they had.
    func deleteVariable(_ id: UUID) {
        perform("Delete Variable", structure: false) { doc in doc.variables.variables.removeAll { $0.id == id } }
    }

    @discardableResult
    func addVariableCollection(_ name: String = "Collection") -> UUID {
        let c = VariableCollection(name: StyleName.unique(name, among: variables.collections.map(\.name)))
        perform("Add Collection", structure: false) { $0.variables.collections.append(c) }
        return c.id
    }

    func updateCollection(_ id: UUID, _ name: String, _ body: @escaping (inout VariableCollection) -> Void) {
        perform(name, structure: false) { doc in
            if let i = doc.variables.collections.firstIndex(where: { $0.id == id }) { body(&doc.variables.collections[i]) }
        }
    }

    func deleteCollection(_ id: UUID) {
        perform("Delete Collection", structure: false) { doc in
            doc.variables.collections.removeAll { $0.id == id }
            doc.variables.variables.removeAll { $0.collectionID == id }
        }
    }

    /// A new mode starts with the default mode's values.
    func addMode(to id: UUID, name: String? = nil) {
        guard let c = variables.collection(id), let first = c.modes.first else { return }
        let mode = VariableMode(name: name ?? StyleName.unique("Mode", among: c.modes.map(\.name)))
        perform("Add Mode", structure: false) { doc in
            guard let i = doc.variables.collections.firstIndex(where: { $0.id == id }) else { return }
            doc.variables.collections[i].modes.append(mode)
            for j in doc.variables.variables.indices where doc.variables.variables[j].collectionID == id {
                doc.variables.variables[j].values[mode.id.uuidString] = doc.variables.variables[j].values[first.id.uuidString]
            }
        }
    }

    func deleteMode(_ mode: UUID, from id: UUID) {
        guard let c = variables.collection(id), c.modes.count > 1 else { return }
        perform("Delete Mode", structure: false) { doc in
            guard let i = doc.variables.collections.firstIndex(where: { $0.id == id }) else { return }
            doc.variables.collections[i].modes.removeAll { $0.id == mode }
            for j in doc.variables.variables.indices { doc.variables.variables[j].values[mode.uuidString] = nil }
        }
    }

    /// Makes the document's colour styles variables, creating a Light / Dark collection if there is none.
    @discardableResult
    func convertColorStylesToVariables(collection: UUID? = nil) -> Int {
        var count = 0
        perform("Turn Color Styles into Variables", structure: false) { doc in
            if doc.variables.collections.isEmpty {
                doc.variables.collections.append(VariableCollection(name: "Theme", modes: [VariableMode(name: "Light"), VariableMode(name: "Dark")]))
            }
            count = doc.convertColorStyles(to: doc.variables.collection(collection) ?? doc.variables.collections[0])
        }
        return count
    }

    // MARK: Layers

    /// Has a property of every selected layer follow a variable (nil: keep the value, stop following).
    func bindSelection(_ slots: [VariableSlot], to variable: UUID?) {
        let ids = Array(selection)
        update(ids, key: "", name: variable == nil ? "Detach Variable" : "Apply Variable") { n in
            for slot in slots {
                if variable != nil {
                    // A gradient or picture becomes a plain colour first.
                    if case .fill(let i) = slot, n.fills.indices.contains(i) { n.fills[i].kind = .solid }
                    if case .stroke(let i) = slot, n.strokes.indices.contains(i) { n.strokes[i].paint = nil }
                    if slot == .cornerRadius, n.cornerRadii != nil { n.setCornerRadius(n.cornerRadius) }
                }
                n.bind(slot, to: variable)
            }
        }
    }

    /// The variable every selected layer's property follows.
    func boundVariable(_ slot: VariableSlot, in nodes: [Node]) -> DesignVariable? {
        guard let id = common(nodes, { $0.variable(for: slot) }) ?? nil else { return nil }
        return variables.variable(id)
    }

    /// The mode the selection (or, with nothing selected, the page) uses; nil follows what is around it.
    func setMode(_ mode: UUID?, of collection: UUID) {
        let key = collection.uuidString
        func set(_ modes: [String: UUID]?) -> [String: UUID]? {
            var m = modes ?? [:]
            m[key] = mode
            return m.isEmpty ? nil : m
        }
        if selection.isEmpty {
            let i = pageIndex
            perform("Change Mode", structure: false) { $0.pages[i].variableModes = set($0.pages[i].variableModes) }
        } else {
            update(Array(selection), key: "", name: "Change Mode") { $0.variableModes = set($0.variableModes) }
        }
    }
}
