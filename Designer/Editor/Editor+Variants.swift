import AppKit

/// Commands for variants, component properties and instance swap. Everything goes through
/// `perform`, so undo, the canvas and instance syncing behave as for any other edit.
extension Editor {
    // MARK: Selection context

    /// The one selected component set, if that is what is selected.
    var selectedVariantSet: UUID? {
        guard selection.count == 1, let id = selection.first, document.nodes[id]?.isVariantSet == true else { return nil }
        return id
    }

    /// The one selected variant (a main inside a set).
    var selectedVariant: UUID? {
        guard selection.count == 1, let id = selection.first, Components.setContaining(id, in: document) != nil,
              document.nodes[id]?.isMainComponent == true else { return nil }
        return id
    }

    /// The one selected main component or set: where component properties are defined.
    var selectedPropertyOwner: UUID? {
        guard selection.count == 1, let id = selection.first, let n = document.nodes[id] else { return nil }
        if n.isVariantSet { return id }
        if n.isMainComponent { return Components.propertyOwner(ofMain: id, in: document) }
        return nil
    }

    /// The one selected layer inside a main component (a layer that can bind properties).
    var selectedBindableLayer: UUID? {
        guard selection.count == 1, let id = selection.first,
              PropertyBinding.allCases.contains(where: { Components.canBind(id, $0, in: document) }) else { return nil }
        return id
    }

    var canCombineAsVariants: Bool {
        let ids = topLevelSelection
        guard ids.count >= 2 else { return false }
        return ids.allSatisfy { id in
            guard let n = document.nodes[id] else { return false }
            return n.kind == .frame && !n.isInstance && !n.isInstanceLayer && !n.isVariantSet
        }
    }

    /// A variant, a set, or a lone main component (which becomes a set of two).
    var canAddVariant: Bool {
        if selectedVariant != nil || selectedVariantSet != nil { return true }
        return selection.count == 1 && selection.first.map { document.nodes[$0]?.isMainComponent == true } == true
    }

    // MARK: Variants

    /// Wraps the selected frames or components in a component set.
    func combineAsVariants() {
        guard canCombineAsVariants else { return }
        let ids = document.sortedByZ(topLevelSelection)
        let pi = pageIndex
        var set: UUID?
        perform("Combine as Variants") { doc in
            for id in ids where doc.nodes[id]?.isComponent != true { doc.nodes[id]?.isComponent = true }
            set = Components.combineAsVariants(ids, in: &doc, pageIndex: pi)
        }
        if let set { selection = [set] }
    }

    /// Duplicates the selected variant (or the set's last one) inside its set.
    func addVariant() {
        guard canAddVariant else { return }
        let source: UUID
        if let v = selectedVariant { source = v }
        else if let s = selectedVariantSet, let last = Components.variants(of: s, in: document).last { source = last }
        else if let m = selection.first { source = m }
        else { return }
        let pi = pageIndex
        var made: UUID?
        perform("Add Variant") { doc in
            if Components.setContaining(source, in: doc) == nil { _ = Components.combineAsVariants([source], in: &doc, pageIndex: pi) }
            made = Components.cloneVariant(source, in: &doc, pageIndex: pi)
        }
        if let made { selection = [made] }
    }

    func addVariantProperty(_ set: UUID) {
        perform("Add Variant Property") { Components.addVariantProperty(set, in: &$0) }
    }

    func renameVariantProperty(_ set: UUID, from old: String, to new: String) {
        guard Components.cleanVariantText(new) != old else { return }
        perform("Rename Variant Property") { Components.renameVariantProperty(set, from: old, to: new, in: &$0) }
    }

    func removeVariantProperty(_ set: UUID, _ name: String) {
        perform("Remove Variant Property") { Components.removeVariantProperty(set, name, in: &$0) }
    }

    /// A new variant of `set` whose `prop` has a fresh value.
    func addVariantValue(_ set: UUID, to prop: String) {
        guard let source = Components.variants(of: set, in: document).last else { return }
        let pi = pageIndex
        perform("Add Variant Value") { _ = Components.cloneVariant(source, setting: prop, in: &$0, pageIndex: pi) }
    }

    func setVariantValue(_ variant: UUID, _ prop: String, to value: String) {
        guard document.nodes[variant]?.variantValues?[prop] != Components.cleanVariantText(value) else { return }
        perform("Set Variant Value") { Components.setVariantValue(variant, prop, to: value, in: &$0) }
    }

    /// An instance's variant property changed: it moves to the matching variant.
    func setInstanceVariant(_ instance: UUID, _ prop: String, to value: String) {
        perform("Change Variant") { _ = Components.setInstanceVariant(instance, prop, to: value, in: &$0) }
    }

    // MARK: Swap

    func swapInstance(_ instance: UUID, to main: UUID) {
        perform("Swap Instance") { _ = Components.swapMain(instance, to: main, in: &$0) }
    }

    /// Mains that `instance` may be swapped to: everything but itself and the mains that would contain it.
    func swapTargets(for instance: UUID) -> [UUID] {
        Components.mainComponents(in: document).filter { !Components.containsItself(instance, main: $0, in: document) }
    }

    // MARK: Component properties

    @discardableResult
    func createComponentProperty(_ kind: ComponentPropertyKind, owner: UUID) -> UUID? {
        var id: UUID?
        perform("Add Component Property") { id = Components.createProperty(kind, owner: owner, in: &$0) }
        return id
    }

    func renameComponentProperty(_ prop: UUID, owner: UUID, to name: String) {
        perform("Rename Property") { Components.renameProperty(prop, owner: owner, to: name, in: &$0) }
    }

    func deleteComponentProperty(_ prop: UUID, owner: UUID) {
        perform("Delete Property") { Components.deleteProperty(prop, owner: owner, in: &$0) }
    }

    func setComponentPropertyDefault(_ prop: UUID, owner: UUID, to value: String) {
        perform("Set Property Default") { Components.setPropertyDefault(prop, owner: owner, to: value, in: &$0) }
    }

    /// Defines a new property from a layer and binds the layer to it.
    func createAndBind(_ layer: UUID, _ key: PropertyBinding) {
        guard let owner = Components.owner(ofLayer: layer, in: document) else { return }
        perform("Create Property") { _ = Components.createProperty(key.kind, owner: owner, bindingLayer: layer, in: &$0) }
    }

    func bind(_ layer: UUID, _ key: PropertyBinding, to prop: UUID?) {
        perform(prop == nil ? "Unbind Property" : "Bind Property") { Components.bind(layer, key, to: prop, in: &$0) }
    }

    func setInstanceProperty(_ instance: UUID, _ prop: UUID, to value: String) {
        perform("Change Property") { Components.setInstanceProperty(instance, prop, to: value, in: &$0) }
    }

    /// Edits a bound layer's own value in the main (a property's default).
    func setMainLayerValue(_ layer: UUID, _ key: PropertyBinding, to value: String) {
        perform("Edit Layer") { Components.setLayerValue(layer, key, to: value, in: &$0) }
    }
}
