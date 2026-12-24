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
            HStack(spacing: DS.xxs) {
                if all {
                    options
                    HeaderIconButton(symbol: "square.inset.filled", help: "Individual padding", isOn: individualPadding) { individualPadding.toggle() }
                    Button { editor.removeAutoLayout() } label: { HeaderIcon(symbol: "minus") }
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
        let wrapped = common(nodes) { $0.autoLayout?.wraps ?? false }
        let vertical = direction == .vertical
        let flow: Flow? = wrapped == true ? .wrap : direction.map { $0 == .vertical ? Flow.vertical : .horizontal }
        VStack(spacing: DS.rowGap) {
            Columns {
                IconSegments(options: [(Flow.horizontal, "arrow.right", "Horizontal"), (.vertical, "arrow.down", "Vertical"),
                                       (.wrap, "arrow.turn.down.left", "Horizontal, wrap onto new rows")],
                             selection: flow) { f in
                    editor.updateAutoLayout(key: "", name: "Layout Direction") { l in
                        l.direction = f == .vertical ? .vertical : .horizontal
                        l.wrap = f == .wrap
                    }
                }
                .span(2)
                CellButton(symbol: "distribute.horizontal.center", help: "Auto gap: spread items across the frame", isOn: auto == true) {
                    let on = auto != true
                    editor.updateAutoLayout(key: "", name: "Auto Gap") { $0.spaceBetween = on }
                }
            }
            // Where the items sit, beside how far apart they are and how far from the edges.
            Columns {
                LayoutAlignGrid(layout: nodes.first?.autoLayout ?? AutoLayout()) { row, column in
                    editor.updateAutoLayout(key: "", name: "Alignment") { l in
                        let a = AutoLayout.alignment(row: row, column: column, direction: l.direction)
                        l.primary = a.primary
                        l.counter = a.counter
                    }
                }
                .frame(height: CGFloat(individualPadding ? 3 : 2) * (DS.fieldHeight + DS.rowGap) - DS.rowGap)
                VStack(spacing: DS.rowGap) {
                    Columns(count: 2) {
                        NumberField(icon: vertical ? "arrow.up.and.down" : "arrow.left.and.right", value: auto == true ? nil : common(nodes) { $0.autoLayout?.gap ?? 0 },
                                    range: -10_000...10_000, empty: auto == true ? "Auto" : "Mixed") { v in
                            editor.updateAutoLayout(key: "alGap", name: "Gap") { $0.gap = v; $0.spaceBetween = false }
                        }
                        .help(auto == true ? "Gap is Auto" : wrapped == true ? "Horizontal gap between items (negative overlaps)" : "Gap between items (negative overlaps)")
                        .span(wrapped == true ? 1 : 2)
                        if wrapped == true {
                            NumberField(icon: "arrow.up.and.down", value: common(nodes) { $0.autoLayout?.rowGap ?? 0 }, range: -10_000...10_000) { v in
                                editor.updateAutoLayout(key: "alRowGap", name: "Row Gap") { $0.crossGap = v }
                            }
                            .help("Vertical gap between rows")
                        }
                    }
                    if individualPadding {
                        Columns(count: 2) {
                            side("L", "Left padding", \.paddingLeft)
                            side("R", "Right padding", \.paddingRight)
                        }
                        Columns(count: 2) {
                            side("T", "Top padding", \.paddingTop)
                            side("B", "Bottom padding", \.paddingBottom)
                        }
                    } else {
                        Columns(count: 2) {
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
                }
                .span(2)
            }
        }
    }

    private func side(_ label: String, _ help: String, _ path: WritableKeyPath<AutoLayout, Double>) -> some View {
        NumberField(label: label, value: common(nodes) { $0.autoLayout?[keyPath: path] ?? 0 }, range: 0...10_000) { v in
            editor.updateAutoLayout(key: "alPad\(label)", name: "Padding") { $0[keyPath: path] = v }
        }
        .help(help)
    }

    /// Settings most frames never need. The icon is tinted while one is on.
    private var options: some View {
        let firstOnTop = common(nodes) { $0.autoLayout?.firstOnTop ?? false }
        let strokes = common(nodes) { $0.autoLayout?.includeStrokes ?? false }
        let baseline = common(nodes) { $0.autoLayout?.alignBaseline ?? false }
        let canAlign = nodes.allSatisfy { $0.autoLayout?.direction == .horizontal && $0.autoLayout?.counter == .start }
        return Menu {
            Toggle("First item on top", isOn: Binding(get: { firstOnTop == true }, set: { on in
                editor.updateAutoLayout(key: "", name: "Canvas Stacking") { $0.firstOnTop = on }
            }))
            Toggle("Include strokes in layout", isOn: Binding(get: { strokes == true }, set: { on in
                editor.updateAutoLayout(key: "", name: "Include Strokes") { $0.includeStrokes = on }
            }))
            if canAlign {
                Toggle("Align text baselines", isOn: Binding(get: { baseline == true }, set: { on in
                    editor.updateAutoLayout(key: "", name: "Align Baselines") { $0.alignBaseline = on }
                }))
            }
        } label: {
            HeaderIcon(symbol: "ellipsis", isOn: firstOnTop != false || strokes != false || (canAlign && baseline != false))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More layout options")
    }

    /// The direction control: a stack either way, or a horizontal stack that wraps.
    private enum Flow: Hashable { case horizontal, vertical, wrap }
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
        .padding(DS.xs)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: DS.fieldRadius, style: .continuous).fill(DS.fieldFill))
        .animation(.snappy(duration: 0.15), value: layout.gridCell().row * 3 + layout.gridCell().column)
    }
}

/// Fixed / Hug / Fill pop-up for one axis of the selection, plus Figma's "Add min / max…" items.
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
        let limitable = nodes.allSatisfy { AutoLayoutEngine.supportsLimits($0, inFlow: AutoLayoutEngine.isInFlow($0.id, in: doc)) }
        let hasMin = nodes.contains { $0.layoutSizing?.minimum(axis) != nil }
        let hasMax = nodes.contains { $0.layoutSizing?.maximum(axis) != nil }
        let lower = name.lowercased()
        Menu {
            if options.count > 1 {
                ForEach(options, id: \.self) { mode in
                    Button { editor.setLayoutSizing(axis, mode) } label: {
                        if mode == current { Label(mode.title, icon: "checkmark") } else { Text(mode.title) }
                    }
                }
            }
            if limitable {
                if options.count > 1 { Divider() }
                Button(hasMin ? "Remove min \(lower)" : "Add min \(lower)…") {
                    if hasMin { editor.setSizeLimit(axis, maximum: false, nil) } else { editor.addSizeLimit(axis, maximum: false) }
                }
                Button(hasMax ? "Remove max \(lower)" : "Add max \(lower)…") {
                    if hasMax { editor.setSizeLimit(axis, maximum: true, nil) } else { editor.addSizeLimit(axis, maximum: true) }
                }
            }
        } label: {
            MenuFieldLabel(title: current.map { $0.title } ?? "Mixed")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .disabled(options.count < 2 && !limitable)
        .opacity(options.count < 2 && !limitable ? 0.5 : 1)
        .help("\(name): Fixed, Hug contents or Fill container; min and max sizes")
    }
}

/// The min / max width and height that are set on the selection, as small removable fields.
struct SizeLimitFields: View {
    @Bindable var editor: Editor
    let nodes: [Node]

    private struct Limit: Identifiable {
        let axis: Axis
        let maximum: Bool
        var id: String { "\(axis)\(maximum)" }
        var title: String { (maximum ? "Max " : "Min ") + (axis == .horizontal ? "W" : "H") }
    }

    var body: some View {
        let doc = editor.document
        let targets = nodes.filter { AutoLayoutEngine.supportsLimits($0, inFlow: AutoLayoutEngine.isInFlow($0.id, in: doc)) }
        let limits = [Limit(axis: .horizontal, maximum: false), Limit(axis: .horizontal, maximum: true),
                      Limit(axis: .vertical, maximum: false), Limit(axis: .vertical, maximum: true)]
            .filter { l in targets.contains { (l.maximum ? $0.layoutSizing?.maximum(l.axis) : $0.layoutSizing?.minimum(l.axis)) != nil } }
        if !targets.isEmpty && !limits.isEmpty {
            VStack(spacing: DS.rowGap) {
                ForEach(stride(from: 0, to: limits.count, by: 2).map { Array(limits[$0..<min($0 + 2, limits.count)]) }, id: \.first?.id) { pair in
                    Columns(count: 2) {
                        ForEach(pair) { l in
                            LimitField(title: l.title,
                                       value: common(targets) { (l.maximum ? $0.layoutSizing?.maximum(l.axis) : $0.layoutSizing?.minimum(l.axis)) ?? 0 },
                                       onChange: { editor.setSizeLimit(l.axis, maximum: l.maximum, $0) },
                                       onRemove: { editor.setSizeLimit(l.axis, maximum: l.maximum, nil) })
                        }
                        if pair.count == 1 { Color.clear }
                    }
                }
            }
        }
    }
}

private struct LimitField: View {
    var title: String
    var value: Double?
    var onChange: (Double) -> Void
    var onRemove: () -> Void
    @State private var hovering = false

    var body: some View {
        NumberField(label: title, value: value, range: 0...100_000, labelWidth: 36, onChange: onChange)
            .overlay(alignment: .trailing) {
                if hovering {
                    Button(action: onRemove) {
                        Image(icon: "xmark").font(.system(size: 8, weight: .semibold)).foregroundStyle(DS.secondary)
                            .frame(width: 16, height: DS.fieldHeight).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Remove")
                    .padding(.trailing, 2)
                }
            }
            .onHover { hovering = $0 }
            .help("\(title) of the layer")
    }
}

/// The W/H sizing menus (and absolute position) for layers inside an auto-layout frame, shown
/// under the size fields. Frames with their own layout and text get Hug as well.
struct LayoutSizingRow: View {
    @Bindable var editor: Editor
    let nodes: [Node]
    /// Frames with their own layout that aren't inside another: Fixed or Hug.
    var sizesItself = false

    static func hasLayoutParent(_ n: Node, _ doc: DesignDocument) -> Bool {
        n.parentID.flatMap { doc.nodes[$0]?.isAutoLayoutFrame } == true
    }

    var body: some View {
        let doc = editor.document
        let inLayout = nodes.contains { Self.hasLayoutParent($0, doc) }
        if inLayout || sizesItself {
            let absolute = common(nodes) { $0.layoutSizing?.absolute ?? false }
            Columns {
                SizingMenu(editor: editor, nodes: nodes, axis: .horizontal)
                SizingMenu(editor: editor, nodes: nodes, axis: .vertical)
                if inLayout {
                    CellButton(symbol: "pin", help: "Absolute position: ignore the frame's auto layout", isOn: absolute == true) {
                        editor.toggleAbsolutePosition()
                    }
                } else {
                    ClipButton(editor: editor, nodes: nodes)
                }
            }
            SizeLimitFields(editor: editor, nodes: nodes)
        }
    }
}
