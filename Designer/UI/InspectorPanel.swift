import SwiftUI

/// Value shared by every node, or nil when they differ ("Mixed").
func common<T: Equatable>(_ nodes: [Node], _ value: (Node) -> T) -> T? {
    guard let first = nodes.first.map(value) else { return nil }
    return nodes.dropFirst().allSatisfy { value($0) == first } ? first : nil
}

struct InspectorPanel: View {
    @Bindable var editor: Editor

    var body: some View {
        let nodes = editor.selectedNodes
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if nodes.isEmpty {
                    if editor.tool == .frame {
                        FramePresetsSection(editor: editor)
                    }
                    PageSection(editor: editor)
                    if !editor.currentPage.rootIDs.isEmpty { PageExportSection(editor: editor) }
                } else {
                    AlignSection(editor: editor, count: nodes.count)
                    LayoutSection(editor: editor, nodes: nodes)
                    if nodes.allSatisfy({ $0.kind == .frame }) { FrameSection(editor: editor, nodes: nodes) }
                    if nodes.allSatisfy({ $0.kind == .polygon || $0.kind == .star }) { ShapeSection(editor: editor, nodes: nodes) }
                    LayerSection(editor: editor, nodes: nodes)
                    if nodes.allSatisfy({ $0.kind == .text }) { TypographySection(editor: editor, nodes: nodes) }
                    if !nodes.contains(where: { $0.kind == .group }) {
                        FillSection(editor: editor, nodes: nodes)
                        StrokeSection(editor: editor, nodes: nodes)
                    }
                    if nodes.allSatisfy({ $0.isPathBased }) { MarkerSection(editor: editor, nodes: nodes) }
                    EffectsSection(editor: editor, nodes: nodes)
                    ExportSection(editor: editor, nodes: nodes)
                }
            }
            .padding(.bottom, DS.xxl)
        }
        .scrollIndicators(.never)
        .background(DS.panel.ignoresSafeArea())
        .overlay(alignment: .leading) {
            Rectangle().fill(DS.hairline).frame(width: 0.5).ignoresSafeArea()
        }
    }
}

// MARK: - Page

private struct PageSection: View {
    @Bindable var editor: Editor

    var body: some View {
        let _ = editor.contentVersion
        InspectorSection("Page") {
            HStack(spacing: DS.xs) {
                ColorField(color: editor.currentPage.background) { editor.setPageBackground($0) }
                IconButton(symbol: "arrow.counterclockwise", help: "Reset to default") {
                    editor.setPageBackground(CanvasView.defaultPageBackground)
                }
            }
        }
    }
}

private struct PageExportSection: View {
    @Bindable var editor: Editor

    var body: some View {
        InspectorSection("Export") {
            Button {
                editor.isExportSheetPresented = true
            } label: {
                Label("Export Frames…", icon: "square.and.arrow.up")
            }
            .buttonStyle(PanelButtonStyle())
        }
    }
}

struct FramePreset: Identifiable {
    var id: String { name }
    let name: String
    let size: CGSize
    let symbol: String
}

let framePresets: [(String, [FramePreset])] = [
    ("Phone", [
        FramePreset(name: "iPhone 17 Pro", size: CGSize(width: 402, height: 874), symbol: "iphone"),
        FramePreset(name: "iPhone 17 Pro Max", size: CGSize(width: 440, height: 956), symbol: "iphone"),
        FramePreset(name: "iPhone SE", size: CGSize(width: 375, height: 667), symbol: "iphone.gen1"),
        FramePreset(name: "Android", size: CGSize(width: 412, height: 917), symbol: "smartphone"),
    ]),
    ("Tablet", [
        FramePreset(name: "iPad Pro 11\"", size: CGSize(width: 834, height: 1210), symbol: "ipad"),
        FramePreset(name: "iPad Pro 13\"", size: CGSize(width: 1032, height: 1376), symbol: "ipad"),
    ]),
    ("Desktop", [
        FramePreset(name: "MacBook Air", size: CGSize(width: 1280, height: 832), symbol: "laptopcomputer"),
        FramePreset(name: "MacBook Pro 16\"", size: CGSize(width: 1728, height: 1117), symbol: "laptopcomputer"),
        FramePreset(name: "Desktop", size: CGSize(width: 1440, height: 1024), symbol: "desktopcomputer"),
        FramePreset(name: "TV", size: CGSize(width: 1920, height: 1080), symbol: "tv"),
    ]),
    ("Social", [
        FramePreset(name: "Instagram Post", size: CGSize(width: 1080, height: 1350), symbol: "camera"),
        FramePreset(name: "Instagram Story", size: CGSize(width: 1080, height: 1920), symbol: "camera"),
        FramePreset(name: "X Post", size: CGSize(width: 1200, height: 675), symbol: "text.bubble"),
        FramePreset(name: "Open Graph", size: CGSize(width: 1200, height: 630), symbol: "link"),
    ]),
]

extension Editor {
    /// Creates a frame of `size` beside existing content (or centred in the viewport).
    func addFramePreset(_ preset: FramePreset) {
        var origin: CGPoint
        if let content = contentBounds() {
            origin = CGPoint(x: content.maxX + 80, y: content.minY)
        } else {
            let c = camera.toPage(CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2))
            origin = CGPoint(x: c.x - preset.size.width / 2, y: c.y - preset.size.height / 2)
        }
        var n = makeNode(.frame, rect: CGRect(origin: origin.rounded, size: preset.size))
        n.name = preset.name
        let pi = pageIndex
        perform("Add Frame") { doc in doc.insert(n, parent: nil, pageIndex: pi) }
        selection = [n.id]
        tool = .move
        zoomToSelection()
    }
}

private struct FramePresetsSection: View {
    @Bindable var editor: Editor

    var body: some View {
        InspectorSection("Frame") {
            VStack(alignment: .leading, spacing: DS.lg) {
                ForEach(framePresets, id: \.0) { group in
                    VStack(alignment: .leading, spacing: 0) {
                        Text(group.0.uppercased()).font(DS.captionFont.weight(.semibold)).tracking(0.4).foregroundStyle(DS.tertiary)
                            .padding(.horizontal, DS.md).padding(.bottom, DS.xs)
                        ForEach(group.1) { preset in PresetRow(preset: preset) { editor.addFramePreset(preset) } }
                    }
                }
            }
        }
    }

    private struct PresetRow: View {
        let preset: FramePreset
        let action: () -> Void
        @State private var hovering = false

        var body: some View {
            Button(action: action) {
                HStack(spacing: DS.md) {
                    Image(icon: preset.symbol).font(.system(size: 11)).foregroundStyle(DS.secondary).frame(width: 16)
                    Text(preset.name).font(DS.bodyFont)
                    Spacer()
                    Text("\(Int(preset.size.width))×\(Int(preset.size.height))").font(DS.captionFont.monospacedDigit()).foregroundStyle(DS.tertiary)
                }
                .padding(.horizontal, DS.md)
                .frame(height: 30)
                .background(RoundedRectangle(cornerRadius: DS.fieldRadius, style: .continuous).fill(hovering ? DS.hoverFill : .clear))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
        }
    }
}

// MARK: - Align

private struct AlignSection: View {
    @Bindable var editor: Editor
    let count: Int

    var body: some View {
        HStack(spacing: DS.column) {
            IconTray {
                IconButton(symbol: "align.horizontal.left", help: "Align Left (⌥A)") { editor.align(.left) }
                IconButton(symbol: "align.horizontal.center", help: "Align Horizontal Centers (⌥H)") { editor.align(.hCenter) }
                IconButton(symbol: "align.horizontal.right", help: "Align Right (⌥D)") { editor.align(.right) }
            }
            IconTray {
                IconButton(symbol: "align.vertical.top", help: "Align Top (⌥W)") { editor.align(.top) }
                IconButton(symbol: "align.vertical.center", help: "Align Vertical Centers (⌥V)") { editor.align(.vCenter) }
                IconButton(symbol: "align.vertical.bottom", help: "Align Bottom (⌥S)") { editor.align(.bottom) }
            }
            Spacer(minLength: 0)
            IconTray {
                IconButton(symbol: "distribute.horizontal.center", help: "Distribute Horizontally (⌥⇧H)") { editor.distribute(.horizontal) }
                IconButton(symbol: "distribute.vertical.center", help: "Distribute Vertically (⌥⇧V)") { editor.distribute(.vertical) }
            }
            .opacity(count > 2 ? 1 : 0.4)
            .disabled(count <= 2)
        }
        .padding(.horizontal, DS.gutter)
        .padding(.vertical, DS.lg)
        .overlay(alignment: .bottom) { Rectangle().fill(DS.hairline).frame(height: 0.5) }
    }
}

// MARK: - Layout

private struct LayoutSection: View {
    @Bindable var editor: Editor
    let nodes: [Node]

    var body: some View {
        let single = nodes.count == 1 ? nodes.first : nil
        let box = CGRect.union(nodes.map(\.aabb)) ?? .zero
        let x = single?.x ?? box.minX, y = single?.y ?? box.minY
        let w = single?.width ?? box.width, h = single?.height ?? box.height
        let isGroup = single?.kind == .group

        let rotationDisabled = single == nil || isGroup
        InspectorSection(single.map { $0.kind.displayName } ?? "\(nodes.count) Layers") {
            VStack(spacing: DS.rowGap) {
                FieldRow(trailing: true) {
                    NumberField(label: "X", value: x) { editor.setPosition(x: $0, y: nil) }
                    NumberField(label: "Y", value: y) { editor.setPosition(x: nil, y: $0) }
                }
                HStack(spacing: DS.column) {
                    NumberField(label: "W", value: w, range: 0.01...100_000) { editor.setSize(width: $0, height: nil) }
                    NumberField(label: "H", value: h, range: 0.01...100_000) { editor.setSize(width: nil, height: $0) }
                    let locked = single?.lockAspect ?? false
                    IconButton(symbol: "link", help: "Constrain Proportions", isOn: locked, tint: DS.tertiary) {
                        editor.updateSelection(key: "", name: "Constrain Proportions") { $0.lockAspect.toggle() }
                    }
                    .frame(width: DS.trailing)
                }
                FieldRow(trailing: true) {
                    NumberField(icon: "angle", value: single?.rotation ?? (nodes.count > 1 ? nil : 0), decimals: 1, suffix: "°") { editor.setRotation($0) }
                        .disabled(rotationDisabled)
                        .opacity(rotationDisabled ? 0.45 : 1)
                        .help("Rotation")
                    if nodes.allSatisfy({ $0.kind.supportsCornerRadius }) {
                        NumberField(icon: "square.dashed", value: common(nodes) { $0.cornerRadius }, range: 0...10_000) { r in
                            editor.updateSelection(key: "radius", name: "Corner Radius") { $0.cornerRadius = r }
                        }
                        .help("Corner radius (smooth corners)")
                    } else {
                        Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                    }
                }
            }
        }
    }
}

// MARK: - Frame

private struct FrameSection: View {
    @Bindable var editor: Editor
    let nodes: [Node]

    var body: some View {
        InspectorSection("Frame") {
            VStack(alignment: .leading, spacing: DS.rowGap + 2) {
                Menu {
                    ForEach(framePresets, id: \.0) { group in
                        Section(group.0) {
                            ForEach(group.1) { preset in
                                Button("\(preset.name)  \(Int(preset.size.width))×\(Int(preset.size.height))") {
                                    editor.setSize(width: preset.size.width, height: preset.size.height)
                                }
                            }
                        }
                    }
                } label: {
                    MenuFieldLabel(title: "Resize to preset", icon: "rectangle.dashed")
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)

                HStack {
                    Text("Clip content").font(DS.bodyFont)
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { common(nodes) { $0.clipsContent } ?? true },
                        set: { v in editor.updateSelection(key: "", name: "Clip Content") { $0.clipsContent = v } }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                }
                .frame(height: 24)
            }
        }
    }
}

// MARK: - Shape

private struct ShapeSection: View {
    @Bindable var editor: Editor
    let nodes: [Node]

    var body: some View {
        let isStar = nodes.allSatisfy { $0.kind == .star }
        InspectorSection(isStar ? "Star" : "Polygon") {
            FieldRow(trailing: true) {
                NumberField(icon: isStar ? "star" : "triangle", value: common(nodes) { Double($0.sides) }, decimals: 0, range: 3...60) { v in
                    editor.updateSelection(key: "sides", name: "Points") { $0.sides = Int(v) }
                }
                .help(isStar ? "Points" : "Sides")
                if isStar {
                    NumberField(icon: "circle.dotted", value: common(nodes) { $0.innerRadius * 100 }, decimals: 0, suffix: "%", range: 5...100) { v in
                        editor.updateSelection(key: "inner", name: "Ratio") { $0.innerRadius = v / 100 }
                    }
                    .help("Inner radius")
                } else {
                    Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                }
            }
        }
    }
}

// MARK: - Layer

private struct LayerSection: View {
    @Bindable var editor: Editor
    let nodes: [Node]

    var body: some View {
        InspectorSection("Layer") {
            FieldRow(trailing: true) {
                FieldMenu(title: common(nodes) { $0.blendMode }?.title ?? "Mixed", icon: "circle.lefthalf.filled",
                          options: BlendMode.allCases.map { ($0, $0.title) }, selection: common(nodes) { $0.blendMode }) { mode in
                    editor.updateSelection(key: "", name: "Blend Mode") { $0.blendMode = mode }
                }
                NumberField(icon: "drop", value: common(nodes) { ($0.opacity * 100).rounded() }, decimals: 0, suffix: "%", range: 0...100) { v in
                    editor.updateSelection(key: "opacity", name: "Opacity") { $0.opacity = v / 100 }
                }
                .help("Opacity")
            }
        }
    }
}

// MARK: - Typography

private struct TypographySection: View {
    @Bindable var editor: Editor
    let nodes: [Node]

    private func update(_ name: String, key: String = "", _ body: @escaping (inout TextStyle) -> Void) {
        editor.updateSelection(key: key, name: name) { n in
            var s = n.textStyle ?? TextStyle()
            body(&s)
            n.textStyle = s
        }
    }

    var body: some View {
        let style = { (f: (TextStyle) -> AnyHashable) in common(nodes) { f($0.textStyle ?? TextStyle()) } }
        let family = style { $0.fontFamily } as? String
        let weight = style { $0.weight } as? Int
        let size = style { $0.fontSize } as? Double
        let lineHeight = style { $0.lineHeight } as? Double
        let spacing = style { $0.letterSpacing } as? Double
        let align = style { $0.align } as? TextAlign
        let sizing = style { $0.sizing } as? TextSizing

        InspectorSection("Typography") {
            VStack(spacing: DS.rowGap) {
                FieldRow(trailing: true) {
                    FontFamilyMenu(family: family) { f in update("Font") { $0.fontFamily = f } }
                }
                FieldRow(trailing: true) {
                    FieldMenu(title: weight.map { TextLayout.weightName($0) } ?? "Mixed", options: TextLayout.weights, selection: weight) { w in
                        update("Font Weight") { $0.weight = w }
                    }
                    NumberField(icon: "textformat.size", value: size, range: 1...2000) { v in update("Font Size", key: "fs") { $0.fontSize = v } }
                        .help("Font size")
                }
                FieldRow(trailing: true) {
                    NumberField(icon: "arrow.up.and.down.text.horizontal", value: lineHeight.map { $0 == 0 ? 0 : $0 * 100 }, decimals: 0, suffix: lineHeight == 0 ? "" : "%", range: 0...1000) { v in
                        update("Line Height", key: "lh") { $0.lineHeight = v / 100 }
                    }
                    .help("Line height (0 = auto)")
                    NumberField(icon: "character.cursor.ibeam", value: spacing, decimals: 2, range: -100...1000, step: 0.1) { v in
                        update("Letter Spacing", key: "ls") { $0.letterSpacing = v }
                    }
                    .help("Letter spacing")
                }
                FieldRow(trailing: true) {
                    IconSegments(options: [(TextAlign.left, "text.alignleft", "Align Left"), (.center, "text.aligncenter", "Align Center"), (.right, "text.alignright", "Align Right")],
                                 selection: align) { a in update("Text Alignment") { $0.align = a } }
                    IconSegments(options: [(TextSizing.autoWidth, "arrow.left.and.right.text.vertical", "Auto Width"), (.fixedWidth, "text.justify.left", "Fixed Width")],
                                 selection: sizing) { s in update("Text Sizing") { $0.sizing = s } }
                }
                FieldRow(trailing: true) {
                    IconToggles(items: [
                        (style { $0.italic } as? Bool == true, "italic", "Italic", { update("Italic") { $0.italic.toggle() } }),
                        (style { $0.underline } as? Bool == true, "underline", "Underline", { update("Underline") { $0.underline.toggle() } }),
                    ])
                    Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                }
            }
        }
    }
}

private struct FontFamilyMenu: View {
    var family: String?
    var onSelect: (String) -> Void

    var body: some View {
        Menu {
            Button(TextStyle.systemFamily) { onSelect(TextStyle.systemFamily) }
            Divider()
            ForEach(TextLayout.availableFamilies.dropFirst(), id: \.self) { name in
                Button(name) { onSelect(name) }
            }
        } label: {
            MenuFieldLabel(title: family == TextStyle.systemFamily ? "SF Pro (System)" : family ?? "Mixed", icon: "textformat")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
    }
}

// MARK: - Fill

private struct FillSection: View {
    @Bindable var editor: Editor
    let nodes: [Node]

    var body: some View {
        let fills = common(nodes) { $0.fills.map { Paint.Key($0) } } != nil ? nodes.first?.fills ?? [] : nil
        InspectorSection(nodes.allSatisfy({ $0.kind == .text }) ? "Text Color" : "Fill", isEmpty: fills?.isEmpty ?? false) {
            IconButton(symbol: "plus", help: "Add Fill") {
                editor.updateSelection(key: "", name: "Add Fill") { n in
                    let isText = n.kind == .text
                    n.fills.append(Paint(n.fills.isEmpty ? (isText ? .black : .shapeDefault) : RGBA(white: 1, 0.6)))
                }
            }
        } content: {
            if let fills {
                if !fills.isEmpty {
                    VStack(spacing: DS.rowGap) {
                        ForEach(Array(fills.enumerated()).reversed(), id: \.element.id) { i, paint in
                            PaintRow(editor: editor, index: i, paint: paint)
                        }
                    }
                }
            } else {
                MixedRow(title: "Mixed fills") {
                    let first = nodes.first?.fills ?? []
                    editor.updateSelection(key: "", name: "Fill") { $0.fills = first }
                }
            }
        }
    }
}

extension Paint {
    /// Equatable projection without identity, for "are these fills the same" checks.
    struct Key: Equatable {
        let kind: PaintKind, color: RGBA, stops: [GradientStop], angle: Double, enabled: Bool
        init(_ p: Paint) { kind = p.kind; color = p.color; stops = p.stops; angle = p.angle; enabled = p.isEnabled }
    }
}

private struct MixedRow: View {
    let title: String
    let action: () -> Void
    var body: some View {
        HStack {
            Text(title).font(DS.bodyFont).foregroundStyle(DS.secondary)
            Spacer()
            Button("Unify", action: action).font(DS.captionFont).buttonStyle(.link)
        }
        .frame(height: DS.fieldHeight)
    }
}

private struct PaintRow: View {
    @Bindable var editor: Editor
    let index: Int
    let paint: Paint

    private func update(_ name: String, key: String = "", _ body: @escaping (inout Paint) -> Void) {
        let i = index
        editor.updateSelection(key: key.isEmpty ? "" : "fill\(i)\(key)", name: name) { n in
            guard i < n.fills.count else { return }
            body(&n.fills[i])
        }
    }

    var body: some View {
        VStack(spacing: DS.rowGap) {
            HStack(spacing: DS.xs) {
                Group {
                    if paint.kind == .solid {
                        ColorField(color: paint.color) { c in update("Fill Color", key: "c") { $0.color = c } }
                    } else {
                        GradientField(paint: paint) { stops in update("Gradient", key: "g") { $0.stops = stops } }
                    }
                }
                .padding(.trailing, DS.xxs)
                RowActions(isEnabled: paint.isEnabled, kind: "Fill",
                           toggle: { update(paint.isEnabled ? "Hide Fill" : "Show Fill") { $0.isEnabled.toggle() } },
                           remove: {
                               let i = index
                               editor.updateSelection(key: "", name: "Remove Fill") { n in if i < n.fills.count { n.fills.remove(at: i) } }
                           })
            }
            HStack(spacing: DS.column) {
                Menu {
                    ForEach(PaintKind.allCases, id: \.self) { kind in
                        Button {
                            update("Fill Type") { p in
                                p.kind = kind
                                if kind != .solid && p.stops.count < 2 {
                                    p.stops = [GradientStop(position: 0, color: p.color.withAlpha(1)), GradientStop(position: 1, color: p.color.withAlpha(0))]
                                }
                            }
                        } label: {
                            if kind == paint.kind { Label(kind.title, icon: "checkmark") } else { Text(kind.title) }
                        }
                    }
                } label: {
                    MenuFieldLabel(title: paint.kind.title, icon: paint.kind == .solid ? "square.fill" : paint.kind == .linear ? "square.bottomhalf.filled" : "circle.circle")
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .help("Fill type")

                if paint.kind == .linear {
                    NumberField(icon: "arrow.up.right", value: paint.angle, decimals: 0, suffix: "°", range: -360...360) { a in
                        update("Gradient Angle", key: "a") { $0.angle = a }
                    }
                    .help("Angle")
                } else {
                    Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                }
                Color.clear.frame(width: DS.trailing - DS.column + DS.xxs, height: 1)
            }
    }
        .opacity(paint.isEnabled ? 1 : 0.5)
    }
}

/// Eye + remove buttons at the end of a fill, stroke or effect row.
private struct RowActions: View {
    let isEnabled: Bool
    let kind: String
    let toggle: () -> Void
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            IconButton(symbol: isEnabled ? "eye" : "eye.slash", help: isEnabled ? "Hide \(kind)" : "Show \(kind)", tint: DS.tertiary, action: toggle)
            IconButton(symbol: "minus", help: "Remove \(kind)", tint: DS.tertiary, action: remove)
        }
    }
}

private struct GradientField: View {
    let paint: Paint
    var onChange: ([GradientStop]) -> Void

    var body: some View {
        let stops = paint.gradientStops.sorted { $0.position < $1.position }
        HStack(spacing: DS.sm) {
            ColorSwatch(color: stops.first?.color) { c in var s = stops; s[0].color = c; onChange(s) }
            LinearGradient(stops: stops.map { .init(color: Color(nsColor: $0.color.nsColor), location: $0.position) }, startPoint: .leading, endPoint: .trailing)
                .frame(height: 10)
                .clipShape(Capsule())
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
            ColorSwatch(color: stops.last?.color) { c in var s = stops; s[s.count - 1].color = c; onChange(s) }
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity)
        .fieldChrome()
    }
}

// MARK: - Stroke

private struct StrokeSection: View {
    @Bindable var editor: Editor
    let nodes: [Node]

    var body: some View {
        let strokes = nodes.first?.strokes ?? []
        let isPath = nodes.allSatisfy { $0.isPathBased }
        InspectorSection("Stroke", isEmpty: strokes.isEmpty) {
            IconButton(symbol: "plus", help: "Add Stroke") {
                editor.updateSelection(key: "", name: "Add Stroke") { n in
                    n.strokes.append(Stroke(color: .black, width: 1, align: n.isPathBased ? .center : .inside))
                }
            }
        } content: {
            if !strokes.isEmpty {
                VStack(spacing: DS.lg) {
                    ForEach(Array(strokes.enumerated()).reversed(), id: \.element.id) { i, stroke in
                        StrokeRow(editor: editor, index: i, stroke: stroke, isPath: isPath)
                    }
                }
            }
        }
    }
}

private struct StrokeRow: View {
    @Bindable var editor: Editor
    let index: Int
    let stroke: Stroke
    let isPath: Bool

    private func update(_ name: String, key: String = "", _ body: @escaping (inout Stroke) -> Void) {
        let i = index
        editor.updateSelection(key: key.isEmpty ? "" : "stroke\(i)\(key)", name: name) { n in
            guard i < n.strokes.count else { return }
            body(&n.strokes[i])
        }
    }

    var body: some View {
        VStack(spacing: DS.rowGap) {
            HStack(spacing: DS.xs) {
                ColorField(color: stroke.color) { c in update("Stroke Color", key: "c") { $0.color = c } }
                    .padding(.trailing, DS.xxs)
                RowActions(isEnabled: stroke.isEnabled, kind: "Stroke",
                           toggle: { update("Toggle Stroke") { $0.isEnabled.toggle() } },
                           remove: {
                               let i = index
                               editor.updateSelection(key: "", name: "Remove Stroke") { n in if i < n.strokes.count { n.strokes.remove(at: i) } }
                           })
            }
            HStack(spacing: DS.column) {
                NumberField(icon: "line.3.horizontal", value: stroke.width, range: 0...1000, step: 0.5) { w in update("Stroke Width", key: "w") { $0.width = w } }
                    .help("Weight")
                if !isPath {
                    FieldMenu(title: stroke.align.title, options: StrokeAlign.allCases.map { ($0, $0.title) }, selection: stroke.align) { a in
                        update("Stroke Position") { $0.align = a }
                    }
                }
                NumberField(icon: "circle.dashed", value: stroke.dash, range: 0...1000) { d in update("Dash", key: "d") { $0.dash = d } }
                    .help("Dash length (0 = solid)")
            }
        }
        .opacity(stroke.isEnabled ? 1 : 0.5)
    }
}

// MARK: - Markers

private struct MarkerSection: View {
    @Bindable var editor: Editor
    let nodes: [Node]

    var body: some View {
        let open = nodes.allSatisfy { !($0.path?.closed ?? false) }
        if open {
            InspectorSection("Endpoints") {
                FieldRow(trailing: true) {
                    FieldMenu(title: common(nodes) { $0.startMarker }?.title ?? "Mixed", icon: "arrow.left.to.line",
                              options: Marker.allCases.map { ($0, $0.title) }, selection: common(nodes) { $0.startMarker }) { m in
                        editor.updateSelection(key: "", name: "Start Point") { $0.startMarker = m }
                    }
                    FieldMenu(title: common(nodes) { $0.endMarker }?.title ?? "Mixed", icon: "arrow.right.to.line",
                              options: Marker.allCases.map { ($0, $0.title) }, selection: common(nodes) { $0.endMarker }) { m in
                        editor.updateSelection(key: "", name: "End Point") { $0.endMarker = m }
                    }
                }
            }
        }
    }
}

// MARK: - Effects

private struct EffectsSection: View {
    @Bindable var editor: Editor
    let nodes: [Node]

    var body: some View {
        let shadows = nodes.first?.shadows ?? []
        InspectorSection("Effects", isEmpty: shadows.isEmpty) {
            Menu {
                Button("Drop Shadow") { editor.updateSelection(key: "", name: "Add Shadow") { $0.shadows.append(Shadow()) } }
                Button("Inner Shadow") { editor.updateSelection(key: "", name: "Add Shadow") { $0.shadows.append(Shadow(x: 0, y: 2, blur: 4, isInner: true)) } }
            } label: {
                Image(icon: "plus").font(.system(size: 12.5)).foregroundStyle(DS.secondary)
                    .frame(width: DS.iconButton, height: DS.iconButton).contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .help("Add Effect")
        } content: {
            if !shadows.isEmpty {
                VStack(spacing: DS.lg) {
                    ForEach(Array(shadows.enumerated()), id: \.element.id) { i, shadow in
                        ShadowRow(editor: editor, index: i, shadow: shadow)
                    }
                }
            }
        }
    }
}

private struct ShadowRow: View {
    @Bindable var editor: Editor
    let index: Int
    let shadow: Shadow

    private func update(_ name: String, key: String = "", _ body: @escaping (inout Shadow) -> Void) {
        let i = index
        editor.updateSelection(key: key.isEmpty ? "" : "shadow\(i)\(key)", name: name) { n in
            guard i < n.shadows.count else { return }
            body(&n.shadows[i])
        }
    }

    var body: some View {
        VStack(spacing: DS.rowGap) {
            HStack(spacing: DS.xs) {
                FieldMenu(title: shadow.isInner ? "Inner Shadow" : "Drop Shadow", icon: shadow.isInner ? "square.inset.filled" : "square.on.square",
                          options: [(false, "Drop Shadow"), (true, "Inner Shadow")], selection: shadow.isInner) { v in
                    update("Shadow Type") { $0.isInner = v }
                }
                .padding(.trailing, DS.xxs)
                RowActions(isEnabled: shadow.isEnabled, kind: "Shadow",
                           toggle: { update("Toggle Shadow") { $0.isEnabled.toggle() } },
                           remove: {
                               let i = index
                               editor.updateSelection(key: "", name: "Remove Shadow") { n in if i < n.shadows.count { n.shadows.remove(at: i) } }
                           })
            }
            HStack(spacing: DS.column) {
                NumberField(label: "X", value: shadow.x) { v in update("Shadow", key: "x") { $0.x = v } }
                NumberField(label: "Y", value: shadow.y) { v in update("Shadow", key: "y") { $0.y = v } }
                NumberField(label: "B", value: shadow.blur, range: 0...500) { v in update("Shadow", key: "b") { $0.blur = v } }
                    .help("Blur")
            }
            ColorField(color: shadow.color) { c in update("Shadow Color", key: "c") { $0.color = c } }
        }
        .opacity(shadow.isEnabled ? 1 : 0.5)
    }
}

// MARK: - Export

private struct ExportSection: View {
    @Bindable var editor: Editor
    let nodes: [Node]

    var body: some View {
        let settings = nodes.first?.exports ?? []
        InspectorSection("Export") {
            IconButton(symbol: "plus", help: "Add Export Size") {
                editor.updateSelection(key: "", name: "Add Export") { n in
                    let next: Double = n.exports.isEmpty ? 1 : (n.exports.map(\.scale).max() ?? 1) + 1
                    n.exports.append(ExportSetting(scale: next, format: n.exports.last?.format ?? .png))
                }
            }
        } content: {
            VStack(spacing: DS.rowGap) {
                ForEach(Array(settings.enumerated()), id: \.element.id) { i, s in
                    HStack(spacing: DS.column) {
                        FieldMenu(title: "\(formatNumber(s.scale))×", options: [0.5, 1, 1.5, 2, 3, 4].map { ($0, "\(formatNumber($0))×") }, selection: s.scale) { v in
                            editor.updateSelection(key: "", name: "Export Scale") { n in if i < n.exports.count { n.exports[i].scale = v } }
                        }
                        .opacity(s.format.isRaster ? 1 : 0.4)
                        FieldMenu(title: s.format.title, options: ExportFormat.allCases.map { ($0, $0.title) }, selection: s.format) { f in
                            editor.updateSelection(key: "", name: "Export Format") { n in if i < n.exports.count { n.exports[i].format = f } }
                        }
                        IconButton(symbol: "minus", help: "Remove", tint: DS.tertiary) {
                            editor.updateSelection(key: "", name: "Remove Export") { n in if i < n.exports.count { n.exports.remove(at: i) } }
                        }
                    }
                }
                Button {
                    exportNow()
                } label: {
                    Label(nodes.count == 1 ? "Export \(nodes[0].name)" : "Export \(nodes.count) Layers", icon: "square.and.arrow.up")
                        .lineLimit(1)
                        .padding(.horizontal, DS.md)
                }
                .buttonStyle(PanelButtonStyle())
                .padding(.top, settings.isEmpty ? 0 : DS.xs)
            }
        }
    }

    private func exportNow() {
        var jobs: [(ids: [UUID], node: Node?, setting: ExportSetting)] = []
        for n in nodes {
            let settings = n.exports.isEmpty ? [ExportSetting()] : n.exports
            for s in settings { jobs.append(([n.id], n, s)) }
        }
        Exporter.run(jobs, document: editor.document, window: NSApp.keyWindow)
    }
}
