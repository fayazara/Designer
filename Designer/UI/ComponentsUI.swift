import SwiftUI

/// The Components asset list in the layers sidebar: click a component to insert an instance.
struct ComponentsListSection: View {
    @Bindable var editor: Editor
    @State private var expanded = true

    var body: some View {
        let items = editor.componentItems
        if !items.isEmpty {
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
                    ForEach(items.prefix(8)) { ComponentRow(editor: editor, item: $0) }
                        .padding(.horizontal, DS.md)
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
    @State private var hovering = false

    var body: some View {
        HStack(spacing: DS.md) {
            Image(icon: "diamond.fill").font(.system(size: 9.5)).foregroundStyle(DS.secondary).frame(width: 16)
            Text(item.name).font(DS.rowFont).lineLimit(1)
            Spacer()
            Text("\(item.instanceCount)").font(DS.rowFont).foregroundStyle(DS.tertiary).monospacedDigit()
        }
        .padding(.horizontal, DS.md)
        .frame(height: DS.rowHeight)
        .background(RoundedRectangle(cornerRadius: DS.radiusSM, style: .continuous).fill(hovering ? DS.hoverFill : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { editor.insertInstance(of: item.id); editor.onFocusCanvas?() }
        .help("Insert an instance of \(item.name)")
        .contextMenu {
            Button("Insert Instance") { editor.insertInstance(of: item.id) }
            Button("Go to Main Component") { editor.goToMainComponent(item.id) }
        }
    }
}

/// Inspector section for components: create, or act on an instance.
struct ComponentSection: View {
    @Bindable var editor: Editor
    let nodes: [Node]

    var body: some View {
        let _ = editor.contentVersion
        let roots = editor.selectedInstanceRoots
        let mains = editor.selectedMainComponents
        if !roots.isEmpty {
            let main = roots.first.flatMap { editor.document.nodes[$0]?.componentID }.flatMap { editor.document.nodes[$0] }
            InspectorSection("Instance") {
                VStack(spacing: DS.rowGap) {
                    Text(main.map { "Instance of \($0.name)" } ?? "Instance")
                        .font(DS.bodyFont).foregroundStyle(DS.secondary).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Columns(count: 2) {
                        Button { editor.goToMainComponent() } label: { Text("Go to Main") }
                            .buttonStyle(PanelButtonStyle()).help("Go to Main Component")
                        Button { editor.detachInstance() } label: { Text("Detach") }
                            .buttonStyle(PanelButtonStyle()).help("Detach Instance (⌥⌘B)")
                    }
                    let has = editor.selectionHasOverrides
                    Button { editor.resetAllOverrides() } label: { Text("Reset All Overrides") }
                        .buttonStyle(PanelButtonStyle()).disabled(!has).opacity(has ? 1 : 0.45)
                }
            }
        } else if !mains.isEmpty {
            InspectorSection("Component") {
                Button { editor.createInstancesOfSelection() } label: { Text("Create Instance") }
                    .buttonStyle(PanelButtonStyle())
                    .help("Duplicate as an instance (⌘D)")
            }
        } else if editor.canCreateComponent {
            InspectorSection("Component", isEmpty: true, accessory: {
                SectionAddButton(help: "Create Component (⌥⌘K)") { editor.createComponent() }
            }, content: { EmptyView() })
        }
    }
}
