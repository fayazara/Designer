import SwiftUI

/// Layout grids of the selected frames (Figma-style): square grid, columns and rows. Each row
/// shows the grid's type and summary, a show/hide and a remove button; clicking it opens the
/// details in a popover.
struct LayoutGridSection: View {
    @Bindable var editor: Editor
    let nodes: [Node]

    var body: some View {
        let grids = nodes.first?.layoutGrids ?? []
        InspectorSection("Layout grid", isEmpty: grids.isEmpty) {
            SectionAddButton(help: "Add Layout Grid") { editor.addLayoutGrid() }
        } content: {
            VStack(spacing: DS.rowGap) {
                ForEach(Array(grids.enumerated()), id: \.element.id) { i, grid in
                    LayoutGridRow(editor: editor, index: i, grid: grid)
                }
            }
        }
    }
}

private struct LayoutGridRow: View {
    @Bindable var editor: Editor
    let index: Int
    let grid: LayoutGrid
    @State private var presented = false
    @State private var hovering = false

    var body: some View {
        Columns {
            Button { presented = true } label: {
                HStack(spacing: DS.sm) {
                    Image(icon: grid.kind.symbol).font(.system(size: 11)).foregroundStyle(DS.tertiary).frame(width: 14)
                    Text(grid.summary).font(DS.bodyFont).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity)
                .fieldChrome(hovering: hovering || presented)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
            }
            .buttonStyle(.plain)
            .help("Edit layout grid")
            .opacity(grid.isVisible ? 1 : 0.5)
            .popover(isPresented: $presented, arrowEdge: .leading) {
                LayoutGridEditor(editor: editor, index: index, grid: grid)
            }
            .span(2)
            CellButtonGroup(items: [
                (grid.isVisible ? "eye" : "eye.slash", grid.isVisible ? "Hide Layout Grid" : "Show Layout Grid",
                 { update("Toggle Layout Grid") { $0.isVisible.toggle() } }),
                ("minus", "Remove Layout Grid",
                 { let i = index; editor.updateLayoutGrids(key: "", name: "Remove Layout Grid") { if i < $0.count { $0.remove(at: i) } } }),
            ])
        }
    }

    private func update(_ name: String, key: String = "", _ body: @escaping (inout LayoutGrid) -> Void) {
        let i = index
        editor.updateLayoutGrids(key: key.isEmpty ? "" : "\(i)\(key)", name: name) { grids in
            guard i < grids.count else { return }
            body(&grids[i])
        }
    }
}

private struct LayoutGridEditor: View {
    @Bindable var editor: Editor
    let index: Int
    let grid: LayoutGrid

    private func update(_ name: String, key: String = "", _ body: @escaping (inout LayoutGrid) -> Void) {
        let i = index
        editor.updateLayoutGrids(key: key.isEmpty ? "" : "\(i)\(key)", name: name) { grids in
            guard i < grids.count else { return }
            body(&grids[i])
        }
    }

    private func labelled<V: View>(_ title: String, @ViewBuilder _ field: () -> V) -> some View {
        HStack(spacing: DS.md) {
            Text(title).font(DS.bodyFont).foregroundStyle(DS.secondary).frame(width: 64, alignment: .leading)
            field()
        }
    }

    var body: some View {
        let rows = grid.kind == .rows
        let sectionTitle = rows ? "Height" : "Width"
        VStack(spacing: DS.rowGap) {
            labelled("Type") {
                FieldMenu(title: grid.kind.title, icon: grid.kind.symbol, options: LayoutGridKind.allCases.map { ($0, $0.title) },
                          selection: grid.kind) { kind in
                    update("Layout Grid Type") { g in
                        guard g.kind != kind else { return }
                        // Keep the colour; reset the numbers to the new type's defaults.
                        var fresh = LayoutGrid(kind: kind)
                        fresh.id = g.id; fresh.isVisible = g.isVisible; fresh.color = g.color
                        g = fresh
                    }
                }
            }
            if grid.kind == .grid {
                labelled("Size") {
                    NumberField(label: "#", value: grid.size, range: 1...1000) { v in update("Grid Size", key: "size") { $0.size = v } }
                }
            } else {
                labelled("Align") {
                    FieldMenu(title: grid.alignment.title(rows: rows), options: LayoutGridAlignment.allCases.map { ($0, $0.title(rows: rows)) },
                              selection: grid.alignment) { a in update("Alignment") { $0.alignment = a } }
                }
                .help("How \(rows ? "rows" : "columns") are laid out")
                labelled("Count") {
                    HStack(spacing: DS.column) {
                        NumberField(label: "#", value: grid.count.map(Double.init), decimals: 0, range: 1...Double(LayoutGrid.maxCount)) { v in
                            update("Count", key: "count") { $0.count = Int(v) }
                        }
                        .opacity(grid.count == nil ? 0.4 : 1)
                        CellButton(symbol: "arrow.left.and.right", help: "Auto: as many as fit", isOn: grid.count == nil) {
                            update("Auto Count") { $0.count = $0.count == nil ? 5 : nil }
                        }
                        .frame(width: 44)
                    }
                }
                if grid.alignment != .stretch || grid.count == nil {
                    labelled(grid.alignment == .stretch ? "Min \(sectionTitle.lowercased())" : sectionTitle) {
                        NumberField(label: rows ? "H" : "W", value: grid.sectionSize, range: 1...10_000) { v in
                            update(sectionTitle, key: "size") { $0.sectionSize = v }
                        }
                    }
                }
                labelled("Gutter") {
                    NumberField(label: "G", value: grid.gutter, range: 0...10_000) { v in update("Gutter", key: "gutter") { $0.gutter = v } }
                }
                if grid.alignment != .center {
                    labelled(grid.alignment == .stretch ? "Margin" : "Offset") {
                        NumberField(label: "M", value: grid.offset, range: -10_000...10_000) { v in update("Margin", key: "offset") { $0.offset = v } }
                    }
                }
            }
            labelled("Color") {
                ColorField(color: grid.color) { c in update("Layout Grid Color", key: "color") { $0.color = c } }
            }
        }
        .padding(DS.lg)
        .frame(width: 252)
    }
}
