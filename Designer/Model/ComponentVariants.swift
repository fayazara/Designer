import CoreGraphics
import Foundation

// Variants, component properties and instance swap, built on Components.swift.
//
// A component set is a frame (`isComponentSet`) whose children are main components, the
// variants. The set lists its variant properties in order (`variantProperties`, e.g. Size,
// State); each variant stores its value for each (`variantValues`) and is named
// "Size=Small, State=Hover". An instance of a variant shows the set's properties as menus;
// choosing a value retargets the instance to the matching variant (`swapMain`), carrying its
// overrides over to layers that exist in both, matched by layer-name path.
//
// Component properties (`componentProps`) are defined on a main, or on its set for variants.
// A layer of a main binds to one (`boundProps`): a Boolean to its visibility, a Text to its
// content, an Instance swap to a nested instance. An instance holds a property's value as the
// ordinary override of its bound layer, so values survive variant swaps, copies and saves with
// no extra storage; `swapID` records a nested instance swapped to another component.

/// The kind of value a component property holds.
nonisolated enum ComponentPropertyKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case boolean, text, instanceSwap

    var id: String { rawValue }
    var title: String {
        switch self {
        case .boolean: "Boolean"
        case .text: "Text"
        case .instanceSwap: "Instance Swap"
        }
    }
    var binding: PropertyBinding {
        switch self {
        case .boolean: .visible
        case .text: .text
        case .instanceSwap: .component
        }
    }
}

/// What a bound layer's property drives.
nonisolated enum PropertyBinding: String, Codable, CaseIterable, Sendable {
    case visible, text, component

    var kind: ComponentPropertyKind {
        switch self {
        case .visible: .boolean
        case .text: .text
        case .component: .instanceSwap
        }
    }

    var overrideKey: OverrideKey {
        switch self {
        case .visible: .visible
        case .text: .characters
        case .component: .component
        }
    }
}

nonisolated struct ComponentProperty: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var kind: ComponentPropertyKind
    /// "true"/"false", the text, or a component's id; used while no bound layer says otherwise.
    var defaultValue: String
}

extension Node {
    nonisolated var isVariantSet: Bool { kind == .frame && isComponentSet == true }

    /// Variant and property links never travel to instances and their mirrored layers.
    nonisolated mutating func clearVariantMeta() {
        isComponentSet = nil
        variantProperties = nil
        variantValues = nil
        componentProps = nil
        boundProps = nil
        swapID = nil
        usageNote = nil
        codeLink = nil
        variationOf = nil
        componentScale = nil
    }
}

/// One property of an instance as the inspector shows it.
struct InstanceProperty: Identifiable, Equatable {
    var id: UUID
    var name: String
    var kind: ComponentPropertyKind
    var value: String
}

nonisolated extension Components {
    static let setPadding: Double = 20
    static let variantGap: Double = 24

    // MARK: Queries

    static func setContaining(_ main: UUID, in doc: DesignDocument) -> UUID? {
        guard let p = doc.nodes[main]?.parentID, doc.nodes[p]?.isVariantSet == true else { return nil }
        return p
    }

    static func variants(of set: UUID, in doc: DesignDocument) -> [UUID] {
        (doc.nodes[set]?.childIDs ?? []).filter { doc.nodes[$0]?.isMainComponent == true }
    }

    static func componentSets(in doc: DesignDocument) -> [UUID] {
        var out: [UUID] = []
        for page in doc.pages {
            func walk(_ ids: [UUID]) {
                for id in ids {
                    guard let n = doc.nodes[id] else { continue }
                    if n.isVariantSet { out.append(id) }
                    walk(n.childIDs)
                }
            }
            walk(page.rootIDs)
        }
        return out
    }

    /// What an instance of `main` is called: its set's name for a variant, else its own.
    static func displayName(ofMain id: UUID, in doc: DesignDocument) -> String {
        if let s = setContaining(id, in: doc), let n = doc.nodes[s]?.name { return n }
        return doc.nodes[id]?.name ?? "Component"
    }

    /// The node that owns the component properties of `main`: its set, or itself.
    static func propertyOwner(ofMain id: UUID, in doc: DesignDocument) -> UUID { setContaining(id, in: doc) ?? id }

    static func properties(ofMain id: UUID, in doc: DesignDocument) -> [ComponentProperty] {
        doc.nodes[propertyOwner(ofMain: id, in: doc)]?.componentProps ?? []
    }

    /// The mains that share the properties of `owner` (its variants, or itself).
    static func mains(ownedBy owner: UUID, in doc: DesignDocument) -> [UUID] {
        doc.nodes[owner]?.isVariantSet == true ? variants(of: owner, in: doc) : [owner]
    }

    static func variantPropertyNames(of set: UUID, in doc: DesignDocument) -> [String] { doc.nodes[set]?.variantProperties ?? [] }

    /// The distinct values of a variant property, in the order the variants first use them.
    static func values(of prop: String, in set: UUID, doc: DesignDocument) -> [String] {
        var out: [String] = []
        for v in variants(of: set, in: doc) {
            if let val = doc.nodes[v]?.variantValues?[prop], !out.contains(val) { out.append(val) }
        }
        return out
    }

    // MARK: Variant names

    static func variantName(_ values: [String: String], order: [String]) -> String {
        order.compactMap { k in values[k].map { "\(k)=\($0)" } }.joined(separator: ", ")
    }

    /// "Size=Small, State=Hover" → [(Size, Small), (State, Hover)]; nil when it isn't that shape.
    static func parseVariantName(_ name: String) -> [(String, String)]? {
        var out: [(String, String)] = []
        for part in name.split(separator: ",") {
            let kv = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard kv.count == 2, !kv[0].isEmpty, !kv[1].isEmpty else { return nil }
            out.append((kv[0], kv[1]))
        }
        return out.isEmpty ? nil : out
    }

    /// Property names and values can't hold the separators of a variant name.
    static func cleanVariantText(_ s: String) -> String {
        s.replacingOccurrences(of: ",", with: " ").replacingOccurrences(of: "=", with: " ").trimmingCharacters(in: .whitespaces)
    }

    private static func unique(_ base: String, among taken: [String]) -> String {
        if !taken.contains(base) { return base }
        var i = 2
        while taken.contains("\(base) \(i)") { i += 1 }
        return "\(base) \(i)"
    }

    // MARK: Keeping sets consistent

    /// Keeps every set's variants named after their values (a hand-typed "Prop=Value" name
    /// edits the values instead), drops stray variant values and fits each set around its
    /// variants. Returns whether anything changed.
    @discardableResult
    static func normalizeVariants(_ doc: inout DesignDocument) -> Bool {
        var changed = false
        var sets: [UUID] = []
        var stray: [UUID] = []
        for (id, n) in doc.nodes {
            if n.isVariantSet { sets.append(id); continue }
            let inSet = n.isMainComponent && n.parentID.flatMap { doc.nodes[$0]?.isVariantSet } == true
            if (n.variantValues != nil && !inSet) || n.variantProperties != nil { stray.append(id) }
        }
        for id in stray {
            doc.nodes[id]?.variantValues = nil
            doc.nodes[id]?.variantProperties = nil
            changed = true
        }
        for set in sets {
            let vs = variants(of: set, in: doc)
            var order = doc.nodes[set]?.variantProperties ?? []
            var values: [UUID: [String: String]] = [:]
            // Values first (they may add property names), then names.
            for v in vs {
                guard let n = doc.nodes[v] else { continue }
                var vals = n.variantValues ?? [:]
                let expected = variantName(vals, order: order)
                if n.variantValues == nil || (n.name != expected && !order.isEmpty) {
                    if let pairs = parseVariantName(n.name) {
                        for (k, val) in pairs {
                            if !order.contains(k) { order.append(k) }
                            vals[k] = val
                        }
                    }
                }
                values[v] = vals
            }
            if order != (doc.nodes[set]?.variantProperties ?? []) { doc.nodes[set]?.variantProperties = order; changed = true }
            for v in vs {
                var vals = values[v] ?? [:]
                for k in order where vals[k] == nil { vals[k] = "Default" }
                for k in vals.keys where !order.contains(k) { vals[k] = nil }
                let name = order.isEmpty ? doc.nodes[v]?.name ?? "" : variantName(vals, order: order)
                if doc.nodes[v]?.variantValues != vals { doc.nodes[v]?.variantValues = vals; changed = true }
                if doc.nodes[v]?.name != name { doc.nodes[v]?.name = name; changed = true }
            }
            if fit(set: set, in: &doc) { changed = true }
        }
        return changed
    }

    /// Resizes a set to hug its variants with padding.
    @discardableResult
    static func fit(set: UUID, in doc: inout DesignDocument) -> Bool {
        guard let s = doc.nodes[set], s.rotation == 0,
              let u = CGRect.union(s.childIDs.compactMap { doc.nodes[$0]?.aabb }) else { return false }
        let r = u.insetBy(dx: -setPadding, dy: -setPadding)
        guard abs(s.x - r.minX) > 1e-6 || abs(s.y - r.minY) > 1e-6 || abs(s.width - r.width) > 1e-6 || abs(s.height - r.height) > 1e-6 else { return false }
        doc.nodes[set]?.x = r.minX; doc.nodes[set]?.y = r.minY
        doc.nodes[set]?.width = r.width; doc.nodes[set]?.height = r.height
        return true
    }

    // MARK: Combining and adding variants

    /// Wraps `ids` (frames or mains, in z order) in a new component set.
    static func combineAsVariants(_ ids: [UUID], in doc: inout DesignDocument, pageIndex: Int) -> UUID? {
        guard !ids.isEmpty, let box = CGRect.union(ids.compactMap { doc.nodes[$0]?.aabb }), let top = ids.last else { return nil }
        let parent = doc.nodes[top]?.parentID
        let names = ids.map { doc.nodes[$0]?.name ?? "Component" }
        let slashed = slashValues(names)
        var wrapper = Node(kind: .frame, name: slashed?.set ?? (parseVariantName(names[0]) == nil ? names[0] : "Component Set"), rect: box.insetBy(dx: -setPadding, dy: -setPadding).integral)
        // No fill or stroke: the dashed outline is drawn by the canvas, so it never exports.
        wrapper.fills = []
        wrapper.cornerRadius = 4
        wrapper.clipsContent = false
        wrapper.isComponentSet = true
        let index = doc.siblings(of: top).firstIndex(of: top).map { $0 + 1 }
        doc.insert(wrapper, parent: parent, pageIndex: pageIndex, at: index)
        for id in ids {
            doc.move(id, toParent: wrapper.id, pageIndex: pageIndex, at: nil)
            doc.nodes[id]?.isComponent = true
            doc.nodes[id]?.variantValues = nil
        }
        // Names that already read "Prop=Value, …" keep them, and "Button/Primary/Large" gives a value
        // per part. Otherwise one property holds the names.
        let parsed = names.map(parseVariantName)
        if parsed.allSatisfy({ $0 != nil }) {
            var order: [String] = []
            for p in parsed { for (k, _) in p ?? [] where !order.contains(k) { order.append(k) } }
            doc.nodes[wrapper.id]?.variantProperties = order
        } else {
            // A component on its own is about to get its first variant.
            let rows = slashed?.values ?? (names.count == 1 ? [["Default"]] : distinct(names).map { [$0] })
            let order = rows[0].indices.map { "Property \($0 + 1)" }
            doc.nodes[wrapper.id]?.variantProperties = order
            for (id, row) in zip(ids, rows) {
                let vals = Dictionary(uniqueKeysWithValues: zip(order, row))
                doc.nodes[id]?.variantValues = vals
                doc.nodes[id]?.name = variantName(vals, order: order)
            }
        }
        // Variants that overlap are laid out in a row.
        let boxes = ids.compactMap { doc.nodes[$0]?.aabb }
        var overlap = false
        for i in 0..<boxes.count { for j in (i + 1)..<boxes.count where boxes[i].intersects(boxes[j]) { overlap = true } }
        if overlap {
            var x = box.minX
            for id in ids {
                guard let n = doc.nodes[id] else { continue }
                doc.translate(id, dx: x - n.aabb.minX, dy: box.minY - n.aabb.minY)
                x += n.aabb.width + variantGap
            }
        }
        normalizeVariants(&doc)
        return wrapper.id
    }

    /// Reads "Button/Primary/Large" names: the shared first part names the set, and each part after
    /// it is a property's value. Nil unless every name reads that way and no two are the same.
    private static func slashValues(_ names: [String]) -> (set: String, values: [[String]])? {
        let parts = names.map { $0.split(separator: "/").map { cleanVariantText(String($0)) }.filter { !$0.isEmpty } }
        guard names.count > 1, let set = parts[0].first, parts.allSatisfy({ $0.count > 1 && $0[0] == set }) else { return nil }
        let count = parts.map(\.count).max()! - 1
        let values = parts.map { p in (1...count).map { $0 < p.count ? p[$0] : "Default" } }
        return Set(values).count == values.count ? (set, values) : nil
    }

    /// `names` as values of one property, numbered where two are the same.
    private static func distinct(_ names: [String]) -> [String] {
        names.reduce(into: []) { out, name in
            let clean = cleanVariantText(name)
            out.append(unique(clean.isEmpty ? "Variant" : clean, among: out))
        }
    }

    /// Duplicates `variant` inside its set, below the others, with `prop` set to `value`
    /// (or, with no property named, the first property given a fresh value).
    @discardableResult
    static func cloneVariant(_ variant: UUID, setting prop: String? = nil, to value: String? = nil, in doc: inout DesignDocument, pageIndex: Int) -> UUID? {
        guard let set = setContaining(variant, in: doc), let src = doc.nodes[variant], let clone = doc.cloneSubtree(variant) else { return nil }
        var order = doc.nodes[set]?.variantProperties ?? []
        if order.isEmpty { order = ["Property 1"]; doc.nodes[set]?.variantProperties = order }
        let key = prop ?? order[0]
        var vals = src.variantValues ?? [:]
        for k in order where vals[k] == nil { vals[k] = "Default" }
        let taken = values(of: key, in: set, doc: doc)
        vals[key] = cleanVariantText(value ?? "") .isEmpty ? unique("Variant\(taken.count + 1)", among: taken) : cleanVariantText(value ?? "")
        for n in clone.nodes { doc.nodes[n.id] = n }
        let index = (doc.nodes[set]?.childIDs.firstIndex(of: variant)).map { $0 + 1 }
        doc.insert(doc.nodes[clone.root]!, parent: set, pageIndex: pageIndex, at: index)
        doc.nodes[clone.root]?.variantValues = vals
        doc.nodes[clone.root]?.name = variantName(vals, order: order)
        let bottom = variants(of: set, in: doc).filter { $0 != clone.root }.compactMap { doc.nodes[$0]?.aabb.maxY }.max() ?? src.aabb.maxY
        doc.translate(clone.root, dx: 0, dy: bottom + variantGap - src.y)
        normalizeVariants(&doc)
        return clone.root
    }

    // MARK: Variant properties

    /// Rewrites each variant's name from its values; run after changing values or properties
    /// by command so `normalizeVariants` doesn't read the old names as hand-typed edits.
    private static func refreshNames(of set: UUID, in doc: inout DesignDocument) {
        let order = doc.nodes[set]?.variantProperties ?? []
        guard !order.isEmpty else { return }
        for v in variants(of: set, in: doc) {
            var vals = doc.nodes[v]?.variantValues ?? [:]
            for k in order where vals[k] == nil { vals[k] = "Default" }
            doc.nodes[v]?.variantValues = vals
            doc.nodes[v]?.name = variantName(vals, order: order)
        }
    }

    static func addVariantProperty(_ set: UUID, in doc: inout DesignDocument) {
        guard doc.nodes[set]?.isVariantSet == true else { return }
        var order = doc.nodes[set]?.variantProperties ?? []
        let name = unique("Property \(order.count + 1)", among: order)
        order.append(name)
        doc.nodes[set]?.variantProperties = order
        for v in variants(of: set, in: doc) { doc.nodes[v]?.variantValues?[name] = "Default" }
        refreshNames(of: set, in: &doc)
        normalizeVariants(&doc)
    }

    static func renameVariantProperty(_ set: UUID, from old: String, to new: String, in doc: inout DesignDocument) {
        let name = cleanVariantText(new)
        guard var order = doc.nodes[set]?.variantProperties, let i = order.firstIndex(of: old), !name.isEmpty, name != old, !order.contains(name) else { return }
        order[i] = name
        doc.nodes[set]?.variantProperties = order
        for v in variants(of: set, in: doc) {
            if let val = doc.nodes[v]?.variantValues?[old] { doc.nodes[v]?.variantValues?[old] = nil; doc.nodes[v]?.variantValues?[name] = val }
        }
        refreshNames(of: set, in: &doc)
        normalizeVariants(&doc)
    }

    static func removeVariantProperty(_ set: UUID, _ name: String, in doc: inout DesignDocument) {
        guard var order = doc.nodes[set]?.variantProperties, let i = order.firstIndex(of: name) else { return }
        order.remove(at: i)
        doc.nodes[set]?.variantProperties = order
        for v in variants(of: set, in: doc) { doc.nodes[v]?.variantValues?[name] = nil }
        refreshNames(of: set, in: &doc)
        normalizeVariants(&doc)
    }

    static func setVariantValue(_ variant: UUID, _ prop: String, to value: String, in doc: inout DesignDocument) {
        let val = cleanVariantText(value)
        guard let set = setContaining(variant, in: doc), !val.isEmpty,
              doc.nodes[set]?.variantProperties?.contains(prop) == true else { return }
        var vals = doc.nodes[variant]?.variantValues ?? [:]
        vals[prop] = val
        doc.nodes[variant]?.variantValues = vals
        let order = doc.nodes[set]?.variantProperties ?? []
        doc.nodes[variant]?.name = variantName(vals, order: order)
        normalizeVariants(&doc)
    }

    /// The variant of `set` with all of `changes` that is otherwise most like `current`. Nil when
    /// none has them.
    static func bestVariant(in set: UUID, with changes: [String: String], from current: [String: String], doc: DesignDocument) -> UUID? {
        var best: (UUID, Int)?
        for v in variants(of: set, in: doc) {
            let vals = doc.nodes[v]?.variantValues ?? [:]
            guard changes.allSatisfy({ vals[$0.key] == $0.value }) else { continue }
            let score = current.reduce(0) { $0 + (vals[$1.key] == $1.value ? 1 : 0) }
            if best == nil || score > best!.1 { best = (v, score) }
        }
        return best?.0
    }

    /// Moves `instance` to the variant with `values`, as close to its current one otherwise as
    /// there is. Returns whether it shows such a variant now.
    @discardableResult
    static func setInstanceVariant(_ instance: UUID, _ values: [String: String], in doc: inout DesignDocument) -> Bool {
        guard let mainID = doc.nodes[instance]?.componentID, let set = setContaining(mainID, in: doc),
              let target = bestVariant(in: set, with: values, from: doc.nodes[mainID]?.variantValues ?? [:], doc: doc) else { return false }
        return target == mainID || swapMain(instance, to: target, in: &doc)
    }

    // MARK: Swapping

    /// Layer paths under `root` ("Card/Label", repeats get "#n"); `skipSwapped` stops at layers
    /// of an instance that were swapped to another component.
    private static func layerPaths(under root: UUID, in doc: DesignDocument, skipSwapped: Bool) -> [String: UUID] {
        var out: [String: UUID] = [:]
        func walk(_ id: UUID, _ prefix: String) {
            var seen: [String: Int] = [:]
            for c in doc.nodes[id]?.childIDs ?? [] {
                guard let n = doc.nodes[c] else { continue }
                let k = seen[n.name, default: 0]
                seen[n.name] = k + 1
                let path = prefix + "/" + n.name + (k > 0 ? "#\(k)" : "")
                out[path] = c
                if !(skipSwapped && n.hasOverride(.component)) { walk(c, path) }
            }
        }
        walk(root, "")
        return out
    }

    /// Points `instance` at another main component. Layers that exist in both keep their
    /// overrides (matched by name path, so it works across variants whose layer ids differ);
    /// the instance keeps its place, and its size unless it still followed the old main's.
    @discardableResult
    static func swapMain(_ instance: UUID, to newMain: UUID, in doc: inout DesignDocument) -> Bool {
        guard let root = doc.nodes[instance], root.isInstance, let oldID = root.componentID, oldID != newMain,
              let om = doc.nodes[oldID], let nm = doc.nodes[newMain], nm.isMainComponent, !containsItself(instance, main: newMain, in: doc) else { return false }
        let siblings = setContaining(oldID, in: doc).map { $0 == setContaining(newMain, in: doc) } ?? false
        let have = layerPaths(under: instance, in: doc, skipSwapped: true)
        let want = layerPaths(under: newMain, in: doc, skipSwapped: false)
        /// Points a layer at the one it mirrors now, with the overrides that still apply there.
        func relink(_ layer: UUID, to target: UUID) {
            guard var n = doc.nodes[layer], let source = n.sourceID.flatMap({ doc.nodes[$0] }), let t = doc.nodes[target] else { return }
            n.setOverrides(overridesKept(n, from: source, to: t, betweenVariants: siblings))
            n.sourceID = target
            doc.nodes[layer] = n
        }
        var moved: [(text: Node, target: UUID)] = []
        for (path, layer) in have {
            guard let target = want[path], doc.nodes[target]?.kind == doc.nodes[layer]?.kind else { continue }
            relink(layer, to: target)
        }
        // Text moves on even where the layers around it are arranged differently.
        let taken = Set(have.keys.filter { want[$0] != nil }.compactMap { want[$0] })
        for (path, layer) in have where want[path] == nil {
            guard let n = doc.nodes[layer], n.kind == .text, n.hasOverride(.characters) else { continue }
            let same = want.values.filter { !taken.contains($0) && doc.nodes[$0]?.kind == .text && doc.nodes[$0]?.name == n.name }
            if same.count == 1 { moved.append((n, same[0])) }
        }
        doc.nodes[instance]?.setOverrides(overridesKept(root, from: om, to: nm, betweenVariants: siblings).union(root.hasOverride(.name) ? [.name] : []))
        doc.nodes[instance]?.componentID = newMain
        if !moved.isEmpty {
            // Those layers sit elsewhere, so they are only there once the instance is rebuilt.
            sync(&doc, mains: [newMain])
            for m in moved {
                guard let l = instanceLayer(for: m.target, in: instance, doc: doc) else { continue }
                OverrideKey.characters.carry(from: m.text, to: &doc.nodes[l]!)
                doc.nodes[l]?.setOverride(.characters, true)
                TextLayout.fit(&doc.nodes[l]!)
            }
        }
        return true
    }

    // MARK: Component properties

    /// The layers of `main` bound to `prop`.
    static func boundLayers(of prop: UUID, in main: UUID, doc: DesignDocument) -> [(layer: UUID, key: PropertyBinding)] {
        var out: [(UUID, PropertyBinding)] = []
        for id in doc.descendants(of: main) {
            guard let b = doc.nodes[id]?.boundProps else { continue }
            for (k, p) in b where p == prop { if let key = PropertyBinding(rawValue: k) { out.append((id, key)) } }
        }
        return out
    }

    static func layerValue(_ layer: Node, _ key: PropertyBinding) -> String {
        switch key {
        case .visible: layer.isVisible ? "true" : "false"
        case .text: layer.text ?? ""
        case .component: layer.componentID?.uuidString ?? ""
        }
    }

    /// The value a property has in the main: its first bound layer's, else the stored one.
    static func defaultValue(of prop: ComponentProperty, owner: UUID, doc: DesignDocument) -> String {
        for m in mains(ownedBy: owner, in: doc) {
            if let b = boundLayers(of: prop.id, in: m, doc: doc).first, let n = doc.nodes[b.layer] { return layerValue(n, b.key) }
        }
        return prop.defaultValue
    }

    static func instanceLayer(for mainLayer: UUID, in instance: UUID, doc: DesignDocument) -> UUID? {
        doc.descendants(of: instance).first { doc.nodes[$0]?.sourceID == mainLayer }
    }

    /// The component properties of an instance with their current values.
    static func instanceProperties(of instance: UUID, doc: DesignDocument) -> [InstanceProperty] {
        guard let mainID = doc.nodes[instance]?.componentID else { return [] }
        let owner = propertyOwner(ofMain: mainID, in: doc)
        return (doc.nodes[owner]?.componentProps ?? []).map { prop in
            var value = defaultValue(of: prop, owner: owner, doc: doc)
            if let b = boundLayers(of: prop.id, in: mainID, doc: doc).first, let il = instanceLayer(for: b.layer, in: instance, doc: doc), let n = doc.nodes[il] {
                switch b.key {
                case .visible: value = n.isVisible ? "true" : "false"
                case .text: value = n.text ?? ""
                case .component: value = (n.hasOverride(.component) ? n.swapID : nil)?.uuidString ?? doc.nodes[b.layer]?.componentID?.uuidString ?? ""
                }
            } else if let b = boundLayers(of: prop.id, in: mainID, doc: doc).first, let n = doc.nodes[b.layer] {
                value = layerValue(n, b.key)
            }
            return InstanceProperty(id: prop.id, name: prop.name, kind: prop.kind, value: value)
        }
    }

    /// Sets a property's value on an instance by overriding its bound layers.
    static func setInstanceProperty(_ instance: UUID, _ prop: UUID, to value: String, in doc: inout DesignDocument) {
        guard let mainID = doc.nodes[instance]?.componentID else { return }
        for (ml, key) in boundLayers(of: prop, in: mainID, doc: doc) {
            guard let il = instanceLayer(for: ml, in: instance, doc: doc), var n = doc.nodes[il], let m = doc.nodes[ml] else { continue }
            switch key {
            case .visible:
                n.isVisible = value == "true"
                n.setOverride(.visible, n.isVisible != m.isVisible)
            case .text:
                guard n.text != value || m.text != value else { continue }
                if value == m.text {
                    n.text = m.text; n.textRuns = m.textRuns
                    n.setOverride(.characters, false)
                } else {
                    n.text = value
                    n.textRuns = nil
                    n.setOverride(.characters, true)
                }
                TextLayout.fit(&n)
            case .component:
                if let y = UUID(uuidString: value), y != m.componentID, doc.nodes[y]?.isMainComponent == true {
                    n.swapID = y
                    n.setOverride(.component, true)
                } else {
                    n.swapID = nil
                    n.setOverride(.component, false)
                }
            }
            doc.nodes[il] = n
        }
    }

    /// Writes a bound property's value straight onto a layer of a main.
    static func setLayerValue(_ id: UUID, _ key: PropertyBinding, to value: String, in doc: inout DesignDocument) {
        guard var n = doc.nodes[id] else { return }
        switch key {
        case .visible: n.isVisible = value == "true"
        case .text: n.text = value; n.textRuns = nil; TextLayout.fit(&n)
        case .component:
            guard let y = UUID(uuidString: value), doc.nodes[y]?.isMainComponent == true, n.isInstance else { return }
            n.componentID = y
            n.syncedMainSize = nil
        }
        doc.nodes[id] = n
    }

    // MARK: Defining and binding

    /// Whether `layer` can bind `key`: a layer of a main (never the main itself); text for
    /// content, a nested instance for swapping.
    static func canBind(_ layer: UUID, _ key: PropertyBinding, in doc: DesignDocument) -> Bool {
        guard let n = doc.nodes[layer], !n.isInstanceLayer, let m = main(containing: layer, in: doc), m != layer else { return false }
        switch key {
        case .visible: return true
        case .text: return n.kind == .text
        case .component: return n.isInstance
        }
    }

    static func owner(ofLayer layer: UUID, in doc: DesignDocument) -> UUID? {
        main(containing: layer, in: doc).map { propertyOwner(ofMain: $0, in: doc) }
    }

    /// Defines a property on `owner`. With a layer, binds it and takes the layer's value.
    @discardableResult
    static func createProperty(_ kind: ComponentPropertyKind, name: String? = nil, owner: UUID, bindingLayer layer: UUID? = nil, in doc: inout DesignDocument) -> UUID? {
        guard doc.nodes[owner] != nil else { return nil }
        var props = doc.nodes[owner]?.componentProps ?? []
        let base = name ?? layer.flatMap { doc.nodes[$0]?.name } ?? kind.title
        let value: String
        if let layer, let n = doc.nodes[layer] { value = layerValue(n, kind.binding) }
        else {
            switch kind {
            case .boolean: value = "true"
            case .text: value = "Text"
            case .instanceSwap: value = ""
            }
        }
        let prop = ComponentProperty(name: unique(base, among: props.map(\.name)), kind: kind, defaultValue: value)
        props.append(prop)
        doc.nodes[owner]?.componentProps = props
        if let layer {
            var b = doc.nodes[layer]?.boundProps ?? [:]
            b[kind.binding.rawValue] = prop.id
            doc.nodes[layer]?.boundProps = b
        }
        return prop.id
    }

    /// Binds (or, with nil, unbinds) a layer to a property. A layer joining a property takes
    /// the property's current value.
    static func bind(_ layer: UUID, _ key: PropertyBinding, to prop: UUID?, in doc: inout DesignDocument) {
        guard canBind(layer, key, in: doc), let owner = owner(ofLayer: layer, in: doc) else { return }
        var b = doc.nodes[layer]?.boundProps ?? [:]
        if let prop, let def = doc.nodes[owner]?.componentProps?.first(where: { $0.id == prop }), def.kind == key.kind {
            let value = defaultValue(of: def, owner: owner, doc: doc)
            b[key.rawValue] = prop
            doc.nodes[layer]?.boundProps = b
            if !value.isEmpty { setLayerValue(layer, key, to: value, in: &doc) }
        } else {
            b[key.rawValue] = nil
            doc.nodes[layer]?.boundProps = b.isEmpty ? nil : b
        }
    }

    static func renameProperty(_ prop: UUID, owner: UUID, to name: String, in doc: inout DesignDocument) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard var props = doc.nodes[owner]?.componentProps, let i = props.firstIndex(where: { $0.id == prop }), !n.isEmpty,
              !props.contains(where: { $0.name == n && $0.id != prop }) else { return }
        props[i].name = n
        doc.nodes[owner]?.componentProps = props
    }

    static func deleteProperty(_ prop: UUID, owner: UUID, in doc: inout DesignDocument) {
        for m in mains(ownedBy: owner, in: doc) {
            for (l, key) in boundLayers(of: prop, in: m, doc: doc) {
                var b = doc.nodes[l]?.boundProps ?? [:]
                b[key.rawValue] = nil
                doc.nodes[l]?.boundProps = b.isEmpty ? nil : b
            }
        }
        var props = doc.nodes[owner]?.componentProps ?? []
        props.removeAll { $0.id == prop }
        doc.nodes[owner]?.componentProps = props.isEmpty ? nil : props
    }

    /// Changes a property's default: the stored value and every bound layer of the main(s).
    static func setPropertyDefault(_ prop: UUID, owner: UUID, to value: String, in doc: inout DesignDocument) {
        guard var props = doc.nodes[owner]?.componentProps, let i = props.firstIndex(where: { $0.id == prop }) else { return }
        props[i].defaultValue = value
        doc.nodes[owner]?.componentProps = props
        for m in mains(ownedBy: owner, in: doc) {
            for (l, key) in boundLayers(of: prop, in: m, doc: doc) { setLayerValue(l, key, to: value, in: &doc) }
        }
    }
}
