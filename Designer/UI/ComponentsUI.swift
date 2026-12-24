import SwiftUI

/// The Components asset list in the layers sidebar: click a component to insert an instance.
struct ComponentsListSection: View {
    @Bindable var editor: Editor
    @State private var expanded = true
    @State private var expandedSets = Set<UUID>()

    var body: some View {
        let items = editor.componentItems
        let _ = editor.structureVersion
        let libs = editor.document.libraryUse
        if !items.isEmpty || !libs.enabled.isEmpty || editor.libraryCatalog.libraries.contains(where: { $0.id != editor.document.documentID }) {
            VStack(spacing: 1) {
                Button {
                    withAnimation(.snappy(duration: 0.2)) { expanded.toggle() }
                } label: {
                    HStack(spacing: 5) {
                        Text("Components").font(DS.sectionFont).foregroundStyle(DS.secondary)
                        Image(icon: "chevron.right")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(DS.tertiary)
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                        Spacer()
                    }
                    .padding(.leading, DS.lg + 4)
                    .frame(height: 34)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if expanded {
                    let tops = items.filter { $0.setID == nil }
                    ForEach(tops.prefix(8)) { item in
                        ComponentRow(editor: editor, item: item, expanded: $expandedSets)
                        if item.isSet && expandedSets.contains(item.id) {
                            ForEach(items.filter { $0.setID == item.id }) { ComponentRow(editor: editor, item: $0, expanded: $expandedSets) }
                        }
                    }
                    .padding(.horizontal, DS.md)
                    LibraryComponentSections(editor: editor)
                    LibraryUpdatesBanner(editor: editor)
                    LibrariesButton(editor: editor)
                    Spacer().frame(height: DS.sm)
                }
                Rectangle().fill(DS.hairline).frame(height: 0.5).padding(.horizontal, DS.lg)
            }
        }
    }
}

private struct ComponentRow: View {
    @Bindable var editor: Editor
    let item: ComponentItem
    @Binding var expanded: Set<UUID>
    @State private var hovering = false

    private var isOpen: Bool { expanded.contains(item.id) }
    private var insertID: UUID? {
        item.isSet ? Components.variants(of: item.id, in: editor.document).first : item.id
    }

    var body: some View {
        HStack(spacing: DS.md) {
            if item.isSet {
                Image(icon: "chevron.right")
                    .font(.system(size: 8, weight: .bold)).foregroundStyle(DS.tertiary)
                    .rotationEffect(.degrees(isOpen ? 90 : 0)).frame(width: 16)
            } else {
                Image(icon: "diamond.fill").font(.system(size: 9.5)).foregroundStyle(DS.secondary).frame(width: 16)
            }
            Text(item.name).font(DS.rowFont).lineLimit(1)
            Spacer()
            Text("\(item.instanceCount)").font(DS.rowFont).foregroundStyle(DS.tertiary).monospacedDigit()
        }
        .padding(.leading, item.setID == nil ? DS.md : DS.md + 18)
        .padding(.trailing, DS.md)
        .frame(height: DS.rowHeight)
        .background(RoundedRectangle(cornerRadius: DS.radiusSM, style: .continuous).fill(hovering ? DS.hoverFill : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture {
            if item.isSet {
                withAnimation(.snappy(duration: 0.2)) { if isOpen { expanded.remove(item.id) } else { expanded.insert(item.id) } }
            } else {
                editor.insertInstance(of: item.id); editor.onFocusCanvas?()
            }
        }
        .help(item.isSet ? "Show the variants of \(item.name)" : "Insert an instance of \(item.name)")
        .contextMenu {
            if let id = insertID { Button("Insert Instance") { editor.insertInstance(of: id) } }
            Button(item.isSet ? "Go to Component Set" : "Go to Main Component") { editor.goToMainComponent(item.id) }
        }
    }
}

extension Editor {
    /// The selection is a component, a variant or an instance, not a layer that could become one.
    var selectionIsComponent: Bool { !selectedInstanceRoots.isEmpty || selectedVariantSet != nil || !selectedMainComponents.isEmpty }
}

/// Inspector sections for components: create, act on an instance, define variants and properties.
struct ComponentSection: View {
    @Bindable var editor: Editor
    let nodes: [Node]

    var body: some View {
        let _ = editor.contentVersion
        let roots = editor.selectedInstanceRoots
        let mains = editor.selectedMainComponents
        if !roots.isEmpty {
            InstanceSection(editor: editor, roots: roots)
        } else if let set = editor.selectedVariantSet {
            VariantSetSection(editor: editor, set: set)
            PropertiesSection(editor: editor, owner: set)
        } else if !mains.isEmpty {
            if let v = editor.selectedVariant { VariantSection(editor: editor, variant: v) }
            InspectorSection("Component") {
                VStack(spacing: DS.rowGap) {
                    Button { editor.createInstancesOfSelection() } label: { Text("Create Instance") }
                        .buttonStyle(PanelButtonStyle())
                        .help("Duplicate as an instance (⌘D)")
                    if mains.count == 1, editor.selectedVariant == nil {
                        Button { editor.addVariant() } label: { Text("Add Variant") }
                            .buttonStyle(PanelButtonStyle()).help("Turn into a component set and add a variant")
                    }
                }
            }
            if let owner = editor.selectedPropertyOwner { PropertiesSection(editor: editor, owner: owner) }
        } else if editor.canCombineAsVariants {
            InspectorSection("Component", accessory: {
                SectionAddButton(help: "Create Component (⌥⌘K)") { editor.createComponent() }
            }, content: {
                Button { editor.combineAsVariants() } label: { Text("Combine as Variants") }
                    .buttonStyle(PanelButtonStyle())
            })
        } else if editor.canCreateComponent {
            InspectorSection("Component", isEmpty: true, accessory: {
                SectionAddButton(help: "Create Component (⌥⌘K)") { editor.createComponent() }
            }, content: { EmptyView() })
        }
        if let layer = editor.selectedBindableLayer, roots.isEmpty { BindingSection(editor: editor, layer: layer) }
    }
}

// MARK: - Instances

private struct InstanceSection: View {
    @Bindable var editor: Editor
    let roots: [UUID]

    var body: some View {
        let doc = editor.document
        let single = roots.count == 1 ? roots[0] : nil
        let mainID = roots.first.flatMap { doc.nodes[$0]?.componentID }
        let main = mainID.flatMap { doc.nodes[$0] }
        InspectorSection("Instance") {
            VStack(spacing: DS.rowGap) {
                Text(mainID.map { "Instance of \(Components.displayName(ofMain: $0, in: doc))" } ?? "Instance")
                    .font(DS.bodyFont).foregroundStyle(DS.secondary).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let mainID { LibraryInstanceNote(editor: editor, main: mainID) }
                if let single, let mainID {
                    if let set = Components.setContaining(mainID, in: doc) {
                        ForEach(Components.variantPropertyNames(of: set, in: doc), id: \.self) { prop in
                            let options = Components.values(of: prop, in: set, doc: doc)
                            let current = main?.variantValues?[prop]
                            LabeledRow(prop) {
                                FieldMenu(title: current ?? "—", options: options.map { ($0, $0) }, selection: current) { v in
                                    editor.setInstanceVariant(single, prop, to: v)
                                }
                            }
                        }
                    }
                    ForEach(Components.instanceProperties(of: single, doc: doc)) { p in
                        InstancePropertyRow(editor: editor, instance: single, property: p)
                    }
                    ComponentPicker(editor: editor, title: "Swap Instance", icon: "arrow.left.arrow.right", selected: mainID, options: editor.swapTargets(for: single)) { target in
                        editor.swapInstance(single, to: target)
                    }
                }
                Columns(count: 2) {
                    Button { editor.goToMainComponent() } label: { Text("Go to Main") }
                        .buttonStyle(PanelButtonStyle()).help("Go to Main Component")
                    Button { editor.detachInstance() } label: { Text("Detach") }
                        .buttonStyle(PanelButtonStyle()).help("Detach Instance (⌥⌘B)")
                }
                let changed = editor.selectionHasOverrides, pushes = editor.canPushOverrides
                Columns(count: 2) {
                    Menu { ResetMenuItems(editor: editor) } label: { Text("Reset") }
                        .menuStyle(.button).buttonStyle(PanelButtonStyle()).menuIndicator(.hidden)
                        .disabled(!changed).opacity(changed ? 1 : 0.45)
                        .help("Put changed properties back to the main component's")
                    Button { editor.pushOverrides() } label: { Text("Push to Main") }
                        .buttonStyle(PanelButtonStyle()).disabled(!pushes).opacity(pushes ? 1 : 0.45)
                        .help("Push Changes to Main Component")
                }
            }
        }
    }
}

/// The changed properties of the selection, each to reset on its own, then all of them.
struct ResetMenuItems: View {
    let editor: Editor

    var body: some View {
        ForEach(editor.resettableProperties, id: \.title) { p in
            Button("Reset \(p.title)") { editor.resetOverrides(p.keys) }
        }
        Divider()
        Button("Reset All Changes") { editor.resetAllOverrides() }
    }
}

private struct InstancePropertyRow: View {
    @Bindable var editor: Editor
    let instance: UUID
    let property: InstanceProperty

    var body: some View {
        LabeledRow(property.name) {
            switch property.kind {
            case .boolean:
                HStack {
                    Spacer(minLength: 0)
                    Toggle("", isOn: Binding(get: { property.value == "true" }, set: { editor.setInstanceProperty(instance, property.id, to: $0 ? "true" : "false") }))
                        .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                }
                .frame(height: DS.fieldHeight)
            case .text:
                CommitField(text: property.value) { editor.setInstanceProperty(instance, property.id, to: $0) }
            case .instanceSwap:
                ComponentPicker(editor: editor, title: nil, icon: nil, selected: UUID(uuidString: property.value),
                                options: editor.swapTargets(for: instance)) { editor.setInstanceProperty(instance, property.id, to: $0.uuidString) }
            }
        }
    }
}

// MARK: - Variants

private struct VariantSetSection: View {
    @Bindable var editor: Editor
    let set: UUID

    var body: some View {
        let doc = editor.document
        let names = Components.variantPropertyNames(of: set, in: doc)
        InspectorSection("Variants", accessory: {
            SectionAddButton(help: "Add Variant Property") { editor.addVariantProperty(set) }
        }, content: {
            VStack(spacing: DS.rowGap) {
                ForEach(names, id: \.self) { name in
                    VStack(alignment: .leading, spacing: DS.xs) {
                        HStack(spacing: DS.xs) {
                            CommitField(text: name) { editor.renameVariantProperty(set, from: name, to: $0) }
                            IconButton(symbol: "plus", help: "Add Value (adds a variant)") { editor.addVariantValue(set, to: name) }
                            IconButton(symbol: "minus", help: "Remove Property") { editor.removeVariantProperty(set, name) }
                        }
                        Text(Components.values(of: name, in: set, doc: doc).joined(separator: ", "))
                            .font(DS.captionFont).foregroundStyle(DS.tertiary).lineLimit(2)
                            .padding(.leading, DS.sm)
                    }
                }
                Button { editor.addVariant() } label: { Text("Add Variant") }
                    .buttonStyle(PanelButtonStyle()).help("Duplicate the last variant")
            }
        })
    }
}

private struct VariantSection: View {
    @Bindable var editor: Editor
    let variant: UUID

    var body: some View {
        let doc = editor.document
        if let set = Components.setContaining(variant, in: doc), let n = doc.nodes[variant] {
            InspectorSection("Variant", accessory: {
                SectionAddButton(help: "Add Variant") { editor.addVariant() }
            }, content: {
                VStack(spacing: DS.rowGap) {
                    ForEach(Components.variantPropertyNames(of: set, in: doc), id: \.self) { prop in
                        let options = Components.values(of: prop, in: set, doc: doc)
                        LabeledRow(prop) {
                            HStack(spacing: DS.xs) {
                                CommitField(text: n.variantValues?[prop] ?? "") { editor.setVariantValue(variant, prop, to: $0) }
                                Menu {
                                    ForEach(options, id: \.self) { v in Button(v) { editor.setVariantValue(variant, prop, to: v) } }
                                } label: {
                                    Image(icon: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(DS.tertiary)
                                        .frame(width: 20, height: DS.fieldHeight).contentShape(Rectangle())
                                }
                                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                            }
                        }
                    }
                }
            })
        }
    }
}

// MARK: - Properties

/// The component properties of a main or a set: define them, set their defaults.
private struct PropertiesSection: View {
    @Bindable var editor: Editor
    let owner: UUID

    var body: some View {
        let doc = editor.document
        let props = doc.nodes[owner]?.componentProps ?? []
        InspectorSection("Properties", isEmpty: props.isEmpty, accessory: {
            Menu {
                ForEach(ComponentPropertyKind.allCases) { kind in
                    Button(kind.title) { editor.createComponentProperty(kind, owner: owner) }
                }
            } label: { HeaderIcon() }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .help("Add Component Property")
        }, content: {
            VStack(spacing: DS.rowGap + 4) {
                ForEach(props) { prop in
                    PropertyDefinitionRow(editor: editor, owner: owner, property: prop)
                }
            }
        })
    }
}

private struct PropertyDefinitionRow: View {
    @Bindable var editor: Editor
    let owner: UUID
    let property: ComponentProperty

    var body: some View {
        let doc = editor.document
        let value = Components.defaultValue(of: property, owner: owner, doc: doc)
        let bound = Components.mains(ownedBy: owner, in: doc).reduce(0) { $0 + Components.boundLayers(of: property.id, in: $1, doc: doc).count }
        VStack(alignment: .leading, spacing: DS.xs) {
            HStack(spacing: DS.xs) {
                Image(icon: property.kind == .boolean ? "eye" : property.kind == .text ? "textformat" : "diamond.fill")
                    .font(.system(size: 10)).foregroundStyle(DS.tertiary).frame(width: 16)
                CommitField(text: property.name) { editor.renameComponentProperty(property.id, owner: owner, to: $0) }
                IconButton(symbol: "minus", help: "Delete Property") { editor.deleteComponentProperty(property.id, owner: owner) }
            }
            switch property.kind {
            case .boolean:
                FieldMenu(title: value == "true" ? "True" : "False", options: [("true", "True"), ("false", "False")], selection: value) {
                    editor.setComponentPropertyDefault(property.id, owner: owner, to: $0)
                }
            case .text:
                CommitField(text: value) { editor.setComponentPropertyDefault(property.id, owner: owner, to: $0) }
            case .instanceSwap:
                ComponentPicker(editor: editor, title: nil, icon: nil, selected: UUID(uuidString: value),
                                options: Components.mainComponents(in: doc).filter { Components.propertyOwner(ofMain: $0, in: doc) != owner }) {
                    editor.setComponentPropertyDefault(property.id, owner: owner, to: $0.uuidString)
                }
            }
            Text(bound == 0 ? "Not bound to a layer" : bound == 1 ? "Bound to 1 layer" : "Bound to \(bound) layers")
                .font(DS.captionFont).foregroundStyle(DS.tertiary).padding(.leading, DS.sm)
        }
    }
}

/// Binding of the selected layer's visibility, text and nested instance to properties.
private struct BindingSection: View {
    @Bindable var editor: Editor
    let layer: UUID

    var body: some View {
        let doc = editor.document
        if let n = doc.nodes[layer], let owner = Components.owner(ofLayer: layer, in: doc) {
            let props = doc.nodes[owner]?.componentProps ?? []
            InspectorSection("Bind to Property") {
                VStack(spacing: DS.rowGap) {
                    if Components.canBind(layer, .visible, in: doc) {
                        LabeledRow("Visible") {
                            HStack(spacing: DS.xs) {
                                IconButton(symbol: n.isVisible ? "eye" : "eye.slash", help: n.isVisible ? "Visible" : "Hidden", isOn: false, size: DS.fieldHeight) {
                                    editor.setMainLayerValue(layer, .visible, to: n.isVisible ? "false" : "true")
                                }
                                Spacer(minLength: 0)
                                BindButton(editor: editor, layer: layer, key: .visible, props: props, bound: n.boundProps?["visible"])
                            }
                        }
                    }
                    if Components.canBind(layer, .text, in: doc) {
                        LabeledRow("Text") {
                            HStack(spacing: DS.xs) {
                                CommitField(text: n.text ?? "") { if $0 != n.text { editor.setMainLayerValue(layer, .text, to: $0) } }
                                BindButton(editor: editor, layer: layer, key: .text, props: props, bound: n.boundProps?["text"])
                            }
                        }
                    }
                    if Components.canBind(layer, .component, in: doc) {
                        LabeledRow("Instance") {
                            HStack(spacing: DS.xs) {
                                ComponentPicker(editor: editor, title: nil, icon: nil, selected: n.componentID,
                                                options: Components.mainComponents(in: doc).filter { !Components.containsItself(layer, main: $0, in: doc) }) {
                                    editor.setMainLayerValue(layer, .component, to: $0.uuidString)
                                }
                                BindButton(editor: editor, layer: layer, key: .component, props: props, bound: n.boundProps?["component"])
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct BindButton: View {
    @Bindable var editor: Editor
    let layer: UUID
    let key: PropertyBinding
    let props: [ComponentProperty]
    let bound: UUID?

    var body: some View {
        let candidates = props.filter { $0.kind == key.kind }
        let current = props.first { $0.id == bound }
        Menu {
            if let current {
                Button("Unbind from \(current.name)") { editor.bind(layer, key, to: nil) }
                Divider()
            }
            ForEach(candidates.filter { $0.id != bound }) { p in
                Button("Bind to \(p.name)") { editor.bind(layer, key, to: p.id) }
            }
            if !candidates.isEmpty { Divider() }
            Button("Create \(key.kind.title) Property") { editor.createAndBind(layer, key) }
        } label: {
            Image(icon: "link")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(current != nil ? Color.accentColor : DS.secondary)
                .frame(width: DS.fieldHeight, height: DS.fieldHeight)
                .background(RoundedRectangle(cornerRadius: DS.fieldRadius, style: .continuous).fill(current != nil ? Color.accentColor.opacity(0.14) : .clear))
                .contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .help(current.map { "Bound to \($0.name)" } ?? "Bind to a component property")
    }
}

// MARK: - Shared controls

/// A secondary label with a control beside it.
private struct LabeledRow<Content: View>: View {
    let label: String
    @ViewBuilder var content: () -> Content

    init(_ label: String, @ViewBuilder content: @escaping () -> Content) {
        self.label = label
        self.content = content
    }

    var body: some View {
        HStack(spacing: DS.md) {
            Text(label).font(DS.bodyFont).foregroundStyle(DS.secondary).lineLimit(1)
                .frame(width: 64, alignment: .leading)
            content()
        }
    }
}

/// A text field that commits on Return or when it loses focus.
private struct CommitField: View {
    var text: String
    var onCommit: (String) -> Void
    @State private var draft = ""
    @State private var hovering = false
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $draft)
            .textFieldStyle(.plain)
            .font(DS.bodyFont)
            .padding(.horizontal, 8)
            .fieldChrome(hovering: hovering, focused: focused)
            .onHover { hovering = $0 }
            .focused($focused)
            .onSubmit(commit)
            .onAppear { draft = text }
            .onChange(of: text) { if !focused { draft = text } }
            .onChange(of: focused) { _, f in if !f { commit() } }
    }

    private func commit() {
        if draft != text { onCommit(draft) }
    }
}

/// A pop-up of the document's components: sets open into their variants.
private struct ComponentPicker: View {
    @Bindable var editor: Editor
    var title: String?
    var icon: String?
    var selected: UUID?
    var options: [UUID]
    var onPick: (UUID) -> Void

    var body: some View {
        let doc = editor.document
        let allowed = Set(options)
        let sets = Components.componentSets(in: doc)
        let setVariants = Set(sets.flatMap { Components.variants(of: $0, in: doc) })
        Menu {
            ForEach(sets, id: \.self) { set in
                let vs = Components.variants(of: set, in: doc).filter { allowed.contains($0) }
                if !vs.isEmpty {
                    Menu(doc.nodes[set]?.name ?? "Set") {
                        ForEach(vs, id: \.self) { v in item(v, doc.nodes[v]?.name ?? "Variant") }
                    }
                }
            }
            ForEach(options.filter { !setVariants.contains($0) }, id: \.self) { m in item(m, doc.nodes[m]?.name ?? "Component") }
        } label: {
            MenuFieldLabel(title: title ?? selected.map { Components.displayName(ofMain: $0, in: doc) } ?? "None", icon: icon)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
    }

    @ViewBuilder private func item(_ id: UUID, _ name: String) -> some View {
        Button { onPick(id) } label: {
            if id == selected { Label(name, icon: "checkmark") } else { Text(name) }
        }
    }
}
