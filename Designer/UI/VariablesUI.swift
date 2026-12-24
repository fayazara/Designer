import SwiftUI

extension VariableSlot {
    /// Properties of a layer that a number can drive.
    static let numbers: [(slots: [VariableSlot], title: String)] = [
        ([.gap], "Gap"), ([.paddingTop, .paddingRight, .paddingBottom, .paddingLeft], "Padding"),
        ([.paddingTop], "Padding top"), ([.paddingRight], "Padding right"), ([.paddingBottom], "Padding bottom"), ([.paddingLeft], "Padding left"),
        ([.cornerRadius], "Radius"), ([.fontSize], "Font size"), ([.strokeWidth(0)], "Stroke width"), ([.opacity], "Opacity"),
    ]
}

// MARK: - Inspector

/// The page's modes and a way to the table, when nothing is selected.
struct LocalVariablesSection: View {
    let editor: Editor
    var body: some View {
        let _ = editor.contentVersion
        let lib = editor.variables
        InspectorSection("Variables", isEmpty: lib.isEmpty) {
            if lib.isEmpty { SectionAddButton(help: "Variables: colours and numbers with a value per mode") { editor.isVariablesPresented = true } }
        } content: {
            VStack(spacing: DS.rowGap) {
                ModeRows(editor: editor, own: { editor.currentPage.variableModes?[$0.uuidString] }, inherited: "Default")
                Button("Edit Variables…") { editor.isVariablesPresented = true }.buttonStyle(PanelButtonStyle())
            }
        }
    }
}

/// A menu per collection that has modes.
private struct ModeRows: View {
    let editor: Editor
    /// The mode set here, by collection.
    let own: (UUID) -> UUID?
    let inherited: String

    var body: some View {
        ForEach(editor.variables.switchable) { c in
            Columns {
                Text(c.name).font(DS.bodyFont).foregroundStyle(DS.secondary).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                let mode = own(c.id)
                FieldMenu(title: c.modes.first { $0.id == mode }?.name ?? inherited, options: [(UUID?.none, inherited)] + c.modes.map { (Optional($0.id), $0.name) }, selection: .some(mode)) {
                    editor.setMode($0, of: c.id)
                }
                .span(2)
            }
        }
    }
}

/// The selection's modes, and the numbers that follow variables.
struct VariableBindingsSection: View {
    let editor: Editor
    let nodes: [Node]

    var body: some View {
        let lib = editor.variables
        let numbers = lib.variables.filter { $0.kind == .number }
        let hasModes = !lib.switchable.isEmpty && nodes.allSatisfy { $0.kind.isContainer }
        let bound = VariableSlot.numbers.filter { p in
            guard p.slots.allSatisfy({ editor.boundVariable($0, in: nodes) != nil }) else { return false }
            // Four equal sides show as one.
            let sides = Set([VariableSlot.paddingTop, .paddingRight, .paddingBottom, .paddingLeft].map { editor.boundVariable($0, in: nodes)?.id })
            let isUniform = sides.count == 1 && sides.first! != nil
            if p.slots.count == 4 { return isUniform }
            return !(isUniform && p.title.hasPrefix("Padding"))
        }
        if hasModes || !numbers.isEmpty {
            InspectorSection("Variables", isEmpty: !hasModes && bound.isEmpty) {
                if !numbers.isEmpty {
                    Menu {
                        ForEach(VariableSlot.numbers, id: \.title) { p in
                            if nodes.allSatisfy({ n in p.slots.allSatisfy { $0.value(in: n) != nil } }) {
                                Menu(p.title) { choices(numbers, p.slots) }
                            }
                        }
                    } label: { HeaderIcon() }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                    .help("Have a number follow a variable")
                }
            } content: {
                VStack(spacing: DS.rowGap) {
                    if hasModes { ModeRows(editor: editor, own: { c in common(nodes) { $0.variableModes?[c.uuidString] } ?? nil }, inherited: "Auto") }
                    ForEach(bound, id: \.title) { p in
                        Columns {
                            Text(p.title).font(DS.bodyFont).foregroundStyle(DS.secondary).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                            let v = editor.boundVariable(p.slots[0], in: nodes)
                            Menu {
                                choices(numbers, p.slots)
                                Divider()
                                Button("Detach") { editor.bindSelection(p.slots, to: nil) }
                            } label: { MenuFieldLabel(title: v?.name ?? "") }
                            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                            .help(v?.name ?? "")
                            .span(2)
                        }
                    }
                }
            }
        }
    }

    private func choices(_ list: [DesignVariable], _ slots: [VariableSlot]) -> some View {
        ForEach(list) { v in Button(v.name) { editor.bindSelection(slots, to: v.id) } }
    }
}

// MARK: - Table

struct VariablesSheet: View {
    let editor: Editor
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: UUID?
    @State private var renaming: Rename?
    @State private var newName = ""

    private struct Rename { var title: String; var apply: (String) -> Void }

    private var collection: VariableCollection? { editor.variables.collection(chosen) ?? editor.variables.collections.first }

    var body: some View {
        let _ = editor.contentVersion
        VStack(alignment: .leading, spacing: 0) {
            SheetHeader("Variables", subtitle: "Values with a name. Layers that use one follow it, in every mode.") {} trailing: {
                if let c = collection {
                    Menu {
                        ForEach(editor.variables.collections) { o in Button(o.name) { chosen = o.id } }
                        Divider()
                        Button("New Collection") { chosen = editor.addVariableCollection() }
                        Button("Rename “\(c.name)”…") { ask("Rename Collection", c.name) { n in editor.updateCollection(c.id, "Rename Collection") { $0.name = n } } }
                        Button("Delete “\(c.name)”", role: .destructive) { editor.deleteCollection(c.id) }
                    } label: { MenuFieldLabel(title: c.name) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).frame(width: 170)
                }
            }
            if let c = collection { table(c) } else { empty }
            HStack(spacing: 10) {
                if let c = collection {
                    Button("Add Color") { editor.addVariable(.color, to: c.id) }.controlSize(.large)
                    Button("Add Number") { editor.addVariable(.number, to: c.id) }.controlSize(.large)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(.glassProminent).controlSize(.large)
            }
            .padding(20)
        }
        .frame(width: 760, height: 520)
        // Otherwise the first name opens selected, and typing would rename it.
        .onAppear { DispatchQueue.main.async { NSApp.keyWindow?.makeFirstResponder(nil) } }
        .alert(renaming?.title ?? "", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") { if !newName.isEmpty { renaming?.apply(newName) }; renaming = nil }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
    }

    private var empty: some View {
        VStack(spacing: DS.xl) {
            Image(icon: "circle.lefthalf.filled").font(.system(size: 26, weight: .light)).foregroundStyle(DS.tertiary)
            Text("Give a color or number a name, and a value for each mode, such as Light and Dark.")
                .font(DS.bodyFont).foregroundStyle(DS.secondary).multilineTextAlignment(.center).frame(maxWidth: 280)
            VStack(spacing: DS.md) {
                Button("Add a Color") { editor.addVariable(.color) }.buttonStyle(PanelButtonStyle())
                if !editor.styles.local.colors.isEmpty { Button("Turn Color Styles into Variables") { editor.convertColorStylesToVariables() }.buttonStyle(PanelButtonStyle()) }
            }
            .frame(width: 240)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func ask(_ title: String, _ name: String, _ apply: @escaping (String) -> Void) {
        newName = name
        renaming = Rename(title: title, apply: apply)
    }

    private func table(_ c: VariableCollection) -> some View {
        let list = editor.variables.variables.filter { $0.collectionID == c.id }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        // Few modes share the sheet's width; many scroll.
        let modes = CGFloat(c.modes.count), width = max(150, (720 - 190 - DS.iconButton - DS.lg * (modes + 1)) / modes)
        return ScrollView([.vertical, .horizontal]) {
            Grid(alignment: .leading, horizontalSpacing: DS.lg, verticalSpacing: DS.md) {
                GridRow {
                    Text("Name").font(DS.labelFont).foregroundStyle(DS.secondary)
                    ForEach(c.modes) { m in
                        Menu(m.name) {
                            Button("Rename…") { ask("Rename Mode", m.name) { n in editor.updateCollection(c.id, "Rename Mode") { c in if let i = c.modes.firstIndex(where: { $0.id == m.id }) { c.modes[i].name = n } } } }
                            Button("Delete", role: .destructive) { editor.deleteMode(m.id, from: c.id) }.disabled(c.modes.count == 1)
                        }
                        .menuStyle(.button).buttonStyle(.plain).font(DS.labelFont).foregroundStyle(DS.secondary)
                    }
                    SectionAddButton(help: "Add Mode") { editor.addMode(to: c.id) }.gridColumnAlignment(.center)
                }
                ForEach(list) { v in
                    GridRow {
                        VariableNameField(name: v.name) { n in editor.updateVariable(v.id) { $0.name = n } }.frame(width: 190)
                        ForEach(c.modes) { m in cell(v, m, c).frame(width: width) }
                        IconButton(symbol: "minus", help: "Delete Variable") { editor.deleteVariable(v.id) }
                    }
                }
            }
            .padding(.horizontal, 20).padding(.vertical, DS.xs)
        }
        .scrollIndicators(.never)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private func cell(_ v: DesignVariable, _ m: VariableMode, _ c: VariableCollection) -> some View {
        let lib = editor.variables
        switch v.entry(in: m.id, of: c) {
        case .color(let color)?:
            ColorField(color: color) { if $0 != color { editor.setVariable(v.id, mode: m.id, to: .color($0)) } }.contextMenu { targets(v, m) }
        case .number(let n)?:
            NumberField(icon: "number", value: n) { if $0 != n { editor.setVariable(v.id, mode: m.id, to: .number($0)) } }.contextMenu { targets(v, m) }
        case .alias(let id)?:
            let value = lib.value(of: v, in: m.id)
            Menu {
                targets(v, m)
                if let value { Divider(); Button("Detach") { editor.setVariable(v.id, mode: m.id, to: value) } }
            } label: { MenuFieldLabel(title: lib.variable(id)?.name ?? "") }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .help(value.map { v in "Follows \(lib.variable(id)?.name ?? "")" + (v.color.map { ": #\($0.hex)" } ?? v.number.map { ": \($0.formatted())" } ?? "") } ?? "")
        case nil: Color.clear
        }
    }

    /// The variables this one can follow in a mode.
    @ViewBuilder private func targets(_ v: DesignVariable, _ m: VariableMode) -> some View {
        let lib = editor.variables
        Menu("Follow Variable") {
            ForEach(lib.collections) { c in
                let list = lib.variables.filter { $0.collectionID == c.id && lib.canAlias(v.id, to: $0.id) }
                if !list.isEmpty { Section(c.name) { ForEach(list) { t in Button(t.name) { editor.setVariable(v.id, mode: m.id, to: .alias(t.id)) } } } }
            }
        }
    }
}

private struct VariableNameField: View {
    let name: String
    let save: (String) -> Void
    @State private var text = ""
    @State private var hovering = false
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Name", text: $text).textFieldStyle(.plain).font(DS.bodyFont).focused($focused)
            .onSubmit { focused = false }
            .padding(.horizontal, DS.md)
            .fieldChrome(hovering: hovering, focused: focused)
            .onHover { hovering = $0 }
            .onAppear { text = name }
            .onChange(of: name) { if !focused { text = name } }
            .onChange(of: focused) { if !focused { let t = text.trimmingCharacters(in: .whitespaces); if t.isEmpty { text = name } else if t != name { save(t) } } }
    }
}
