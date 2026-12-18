import SwiftUI

/// Auto layout settings of the selected frames: direction, gap, padding, alignment and the
/// frame's own Fixed / Hug sizing.
struct AutoLayoutSection: View {
    @Bindable var editor: Editor
    let nodes: [Node]
    @State private var individualPadding = false

    var body: some View {
        let all = nodes.allSatisfy { $0.autoLayout != nil }
        let canAdd = nodes.count == 1 || !all
        InspectorSection("Auto layout", isEmpty: !all) {
            HStack(spacing: DS.xs) {
                if all {
                    HeaderIconButton(symbol: "rectangle.dashed", help: "Individual padding", isOn: individualPadding) { individualPadding.toggle() }
                    Button { editor.removeAutoLayout() } label: { CircleIcon(symbol: "minus") }
                        .buttonStyle(.plain)
                        .help("Remove Auto Layout (⌥⇧A)")
                } else if canAdd {
                    SectionAddButton(help: "Add Auto Layout (⇧A)") { editor.addAutoLayout() }
                }
            }
        } content: {
            if all { content }
        }
    }

    @ViewBuilder
    private var content: some View {
        let direction = common(nodes) { $0.autoLayout?.direction ?? .horizontal }
        let auto = common(nodes) { $0.autoLayout?.spaceBetween ?? false }
        let vertical = direction == .vertical
        VStack(spacing: DS.rowGap) {
            Columns {
                IconSegments(options: [(LayoutDirection.horizontal, "arrow.right", "Horizontal"), (.vertical, "arrow.down", "Vertical")],
                             selection: direction) { d in
                    editor.updateAutoLayout(key: "", name: "Layout Direction") { $0.direction = d }
                }
                .span(2)
                CellButton(symbol: "distribute.horizontal.center", help: "Auto gap: spread items across the frame", isOn: auto == true) {
                    let on = auto != true
                    editor.updateAutoLayout(key: "", name: "Auto Gap") { $0.spaceBetween = on }
                }
            }
            Columns {
                NumberField(icon: vertical ? "arrow.up.and.down" : "arrow.left.and.right", value: common(nodes) { $0.autoLayout?.gap ?? 0 },
                            range: 0...10_000) { v in
                    editor.updateAutoLayout(key: "alGap", name: "Gap") { $0.gap = v; $0.spaceBetween = false }
                }
                .help(auto == true ? "Gap is Auto" : "Gap between items")
                .opacity(auto == true ? 0.5 : 1)
                if individualPadding {
                    Color.clear.span(2)
                } else {
                    NumberField(icon: "arrow.left.and.right.square", value: common(nodes) { $0.autoLayout?.horizontalPadding }.flatMap { $0 },
                                range: 0...10_000) { v in
                        editor.updateAutoLayout(key: "alPadH", name: "Padding") { $0.paddingLeft = v; $0.paddingRight = v }
                    }
                    .help("Horizontal padding")
                    NumberField(icon: "arrow.up.and.down.square", value: common(nodes) { $0.autoLayout?.verticalPadding }.flatMap { $0 },
                                range: 0...10_000) { v in
                        editor.updateAutoLayout(key: "alPadV", name: "Padding") { $0.paddingTop = v; $0.paddingBottom = v }
                    }
                    .help("Vertical padding")
                }
            }
            if individualPadding {
                Columns(count: 4) {
                    NumberField(label: "T", value: common(nodes) { $0.autoLayout?.paddingTop ?? 0 }, range: 0...10_000) { v in
                        editor.updateAutoLayout(key: "alPadT", name: "Padding") { $0.paddingTop = v }
                    }
                    .help("Top padding")
                    NumberField(label: "R", value: common(nodes) { $0.autoLayout?.paddingRight ?? 0 }, range: 0...10_000) { v in
                        editor.updateAutoLayout(key: "alPadR", name: "Padding") { $0.paddingRight = v }
                    }
                    .help("Right padding")
                    NumberField(label: "B", value: common(nodes) { $0.autoLayout?.paddingBottom ?? 0 }, range: 0...10_000) { v in
                        editor.updateAutoLayout(key: "alPadB", name: "Padding") { $0.paddingBottom = v }
                    }
                    .help("Bottom padding")
                    NumberField(label: "L", value: common(nodes) { $0.autoLayout?.paddingLeft ?? 0 }, range: 0...10_000) { v in
                        editor.updateAutoLayout(key: "alPadL", name: "Padding") { $0.paddingLeft = v }
                    }
                    .help("Left padding")
                }
            }
            HStack(alignment: .top, spacing: DS.column) {
                LayoutAlignGrid(layout: nodes.first?.autoLayout ?? AutoLayout()) { row, column in
                    editor.updateAutoLayout(key: "", name: "Alignment") { l in
                        let a = AutoLayout.alignment(row: row, column: column, direction: l.direction)
                        l.primary = a.primary
                        l.counter = a.counter
                    }
                }
                .frame(width: 84)
                // A frame inside another layout picks Fixed / Hug / Fill in the Layout section.
                if !nodes.contains(where: { LayoutSizingRow.hasLayoutParent($0, editor.document) }) {
                    VStack(spacing: DS.rowGap) {
                        SizingMenu(editor: editor, nodes: nodes, axis: .horizontal)
                        SizingMenu(editor: editor, nodes: nodes, axis: .vertical)
                    }
                }
            }
        }
    }
}

/// A 3×3 grid of points choosing where children sit inside the frame.
private struct LayoutAlignGrid: View {
    var layout: AutoLayout
    var onSelect: (Int, Int) -> Void

    private static let names = ["top", "centre", "bottom"]

    var body: some View {
        let cell = layout.gridCell()
        VStack(spacing: 0) {
            ForEach(0..<3, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(0..<3, id: \.self) { col in
                        let on = cell.row == row && cell.column == col
                        Button { onSelect(row, col) } label: {
                            ZStack {
                                if on {
                                    RoundedRectangle(cornerRadius: 2.5, style: .continuous).fill(Color.accentColor).frame(width: 9, height: 9)
                                } else {
                                    Circle().fill(DS.tertiary).frame(width: 3, height: 3)
                                }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Align \(Self.names[row]) \(["left", "centre", "right"][col])")
                    }
                }
            }
        }
        .padding(4)
        .frame(height: 66)
        .background(RoundedRectangle(cornerRadius: DS.fieldRadius, style: .continuous).fill(DS.fieldFill))
        .animation(.snappy(duration: 0.15), value: layout.gridCell().row * 3 + layout.gridCell().column)
    }
}

/// Fixed / Hug / Fill pop-up for one axis of the selection.
private struct SizingMenu: View {
    @Bindable var editor: Editor
    let nodes: [Node]
    let axis: Axis

    var body: some View {
        let doc = editor.document
        let options = nodes.map { AutoLayoutEngine.availableModes(for: $0, axis, inFlow: AutoLayoutEngine.isInFlow($0.id, in: doc)) }
            .reduce(nil as [LayoutSizeMode]?) { acc, next in acc.map { a in a.filter { next.contains($0) } } ?? next } ?? []
        let current = common(nodes) { AutoLayoutEngine.mode(of: $0, axis, inFlow: AutoLayoutEngine.isInFlow($0.id, in: doc)) }
        let name = axis == .horizontal ? "Width" : "Height"
        FieldMenu(title: current.map { $0.title } ?? "Mixed", icon: axis == .horizontal ? "arrow.left.and.right" : "arrow.up.and.down",
                  options: options.map { ($0, $0.title) }, selection: current) { mode in
            editor.setLayoutSizing(axis, mode)
        }
        .disabled(options.count < 2)
        .opacity(options.count < 2 ? 0.5 : 1)
        .help("\(name): Fixed, Hug contents or Fill container")
    }
}

/// The W/H sizing menus (and absolute position) for layers inside an auto-layout frame, shown
/// under the size fields. Frames with their own layout and text get Hug as well.
struct LayoutSizingRow: View {
    @Bindable var editor: Editor
    let nodes: [Node]

    static func hasLayoutParent(_ n: Node, _ doc: DesignDocument) -> Bool {
        n.parentID.flatMap { doc.nodes[$0]?.isAutoLayoutFrame } == true
    }

    var body: some View {
        let doc = editor.document
        let inLayout = nodes.contains { Self.hasLayoutParent($0, doc) }
        if inLayout {
            let absolute = common(nodes) { $0.layoutSizing?.absolute ?? false }
            Columns {
                SizingMenu(editor: editor, nodes: nodes, axis: .horizontal)
                SizingMenu(editor: editor, nodes: nodes, axis: .vertical)
                CellButton(symbol: "pin", help: "Absolute position: ignore the frame's auto layout", isOn: absolute == true) {
                    editor.toggleAbsolutePosition()
                }
            }
        }
    }
}
