import SwiftUI

/// The Design / Prototype switch at the top of the inspector.
struct InspectorModePicker: View {
    @Bindable var editor: Editor

    var body: some View {
        Picker("Mode", selection: $editor.inspectorMode) {
            ForEach(InspectorMode.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .padding(.horizontal, DS.gutter)
        .padding(.top, DS.md)
        .padding(.bottom, DS.xs)
    }
}

/// The inspector in Prototype mode: interactions of the selected layer, flow starting points,
/// scrolling and the Present window's background.
struct PrototypeInspector: View {
    @Bindable var editor: Editor
    let nodes: [Node]

    var body: some View {
        let _ = editor.contentVersion
        VStack(alignment: .leading, spacing: 0) {
            PresentButton(editor: editor)
            if let node = nodes.count == 1 ? nodes.first : nil {
                InteractionsSection(editor: editor, node: node)
            }
            let frames = editor.selectedFlowFrames
            if !nodes.isEmpty, frames.count == nodes.count {
                FlowStartSection(editor: editor, frames: frames)
            }
            if !nodes.isEmpty, nodes.allSatisfy({ $0.kind == .frame }) {
                ScrollBehaviorSection(editor: editor, frames: nodes.map(\.id))
            }
            GroupDivider()
            FlowsSection(editor: editor)
            PresentationSection(editor: editor)
        }
    }
}

private struct PresentButton: View {
    let editor: Editor

    var body: some View {
        InspectorSection("Present") {
            Button {
                editor.present()
            } label: {
                Label("Present", icon: "play.fill")
            }
            .buttonStyle(PanelButtonStyle())
            .help("Present (⌥⌘↩)")
        }
    }
}

// MARK: - Flows

private struct FlowStartSection: View {
    @Bindable var editor: Editor
    let frames: [UUID]

    var body: some View {
        let nodes = frames.compactMap { editor.document.nodes[$0] }
        let all = !nodes.isEmpty && nodes.allSatisfy { $0.flowStart != nil }
        InspectorSection("Flow starting point") {
            VStack(alignment: .leading, spacing: DS.rowGap) {
                Toggle("Start a flow from here", isOn: Binding(get: { all }, set: { editor.setFlowStart(frames, enabled: $0) }))
                    .toggleStyle(.checkbox)
                    .font(DS.bodyFont)
                if nodes.count == 1, let name = nodes[0].flowStart {
                    PrototypeTextField(text: name, placeholder: "Flow name") { editor.renameFlow(nodes[0].id, to: $0) }
                }
            }
        }
    }
}

private struct ScrollBehaviorSection: View {
    @Bindable var editor: Editor
    let frames: [UUID]

    var body: some View {
        let current = common(frames.compactMap { editor.document.nodes[$0] }) { $0.resolvedOverflow }
        InspectorSection("Scroll behavior") {
            VStack(alignment: .leading, spacing: DS.rowGap) {
                FieldMenu(title: current?.title ?? "Mixed", icon: "arrow.up.and.down",
                          options: OverflowScrolling.allCases.map { ($0, $0.title) }, selection: current) {
                    editor.setOverflowScrolling(frames, to: $0)
                }
                .help("Overflow scrolling in Present mode")
                Text("Content past the frame's edge scrolls while presenting. The frame has to clip its content.")
                    .font(DS.captionFont)
                    .foregroundStyle(DS.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct FlowsSection: View {
    @Bindable var editor: Editor

    var body: some View {
        let doc = editor.document
        let starts = Prototype.flowStarts(in: doc, pageIndex: editor.pageIndex)
        InspectorSection("Flows", isEmpty: starts.isEmpty) {
            VStack(spacing: 2) {
                ForEach(starts, id: \.self) { id in
                    if let n = doc.nodes[id] {
                        FlowRow(name: n.flowStart ?? "Flow", frame: n.name, selected: editor.selection == [id]) {
                            editor.selection = [id]
                            editor.zoomToSelection()
                        }
                    }
                }
            }
        }
        if starts.isEmpty {
            Text("Select a frame and add a flow starting point to list it here.")
                .font(DS.captionFont)
                .foregroundStyle(DS.tertiary)
                .padding(.horizontal, DS.gutter)
                .padding(.bottom, DS.sm)
        }
    }
}

private struct FlowRow: View {
    let name: String
    let frame: String
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.sm) {
                Image(icon: "play.fill").font(.system(size: 9)).foregroundStyle(Color.accentColor).frame(width: 14)
                Text(name).font(DS.rowFont).lineLimit(1)
                Spacer(minLength: DS.sm)
                Text(frame).font(DS.captionFont).foregroundStyle(DS.tertiary).lineLimit(1)
            }
            .padding(.horizontal, DS.sm)
            .frame(height: DS.rowHeight)
            .background(RoundedRectangle(cornerRadius: DS.radiusSM, style: .continuous)
                .fill(selected ? Color.accentColor.opacity(0.14) : hovering ? DS.hoverFill : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

private struct PresentationSection: View {
    @Bindable var editor: Editor
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let _ = editor.contentVersion
        let stored = editor.currentPage.presentationBackground
        let shown = stored ?? PresentController.defaultBackground
        InspectorSection("Presentation") {
            Columns {
                ColorField(color: shown) { c in
                    if c != shown { editor.setPresentationBackground(c) }
                }.span(2)
                CellButton(symbol: "arrow.counterclockwise", help: "Reset to default") { editor.setPresentationBackground(nil) }
                    .disabled(stored == nil)
                    .opacity(stored == nil ? 0.45 : 1)
            }
        }
    }
}

// MARK: - Interactions

private struct InteractionsSection: View {
    @Bindable var editor: Editor
    let node: Node

    var body: some View {
        let list = node.interactions ?? []
        let inherited = inheritedInteractions
        InspectorSection("Interactions", isEmpty: list.isEmpty && inherited.isEmpty, accessory: {
            SectionAddButton(help: "Add interaction") {
                editor.addInteraction(Interaction(trigger: .onClick, action: .navigate, target: nil), to: node.id)
            }
        }) {
            VStack(spacing: DS.lg) {
                ForEach(list) { i in
                    InteractionEditor(editor: editor, node: node, interaction: i,
                                      selected: editor.selectedConnection == ConnectionRef(node: node.id, interaction: i.id))
                }
                if !inherited.isEmpty {
                    Text("\(inherited.count) from the main component")
                        .font(DS.captionFont)
                        .foregroundStyle(DS.tertiary)
                }
            }
        }
        if list.isEmpty && inherited.isEmpty {
            Text("Drag the + on the layer's right edge to a frame, or add one here.")
                .font(DS.captionFont)
                .foregroundStyle(DS.tertiary)
                .padding(.horizontal, DS.gutter)
                .padding(.bottom, DS.sm)
        }
    }

    private var inheritedInteractions: [Interaction] {
        guard let source = node.componentID ?? node.sourceID else { return [] }
        return editor.document.nodes[source]?.interactions ?? []
    }
}

private struct InteractionEditor: View {
    @Bindable var editor: Editor
    let node: Node
    let interaction: Interaction
    let selected: Bool

    private func update(_ change: @escaping (inout Interaction) -> Void) { editor.updateInteraction(node.id, interaction.id, change) }

    var body: some View {
        let i = interaction
        VStack(alignment: .leading, spacing: DS.rowGap) {
            HStack(spacing: DS.sm) {
                FieldMenu(title: i.trigger.title, icon: "cursorarrow.click",
                          options: InteractionTrigger.allCases.map { ($0, $0.title) }, selection: i.trigger) { t in
                    update { $0.trigger = t; if t == .afterDelay, $0.delay == nil { $0.delay = 800 } }
                }
                IconButton(symbol: "trash", help: "Delete interaction") { editor.removeInteraction(node.id, i.id) }
            }
            if i.trigger == .afterDelay {
                Columns {
                    NumberField(label: "ms", value: i.delayMilliseconds, decimals: 0, range: 0...600_000, step: 100, labelWidth: 20) { v in update { $0.delay = v } }
                }
            }
            FieldMenu(title: i.action.title, icon: "arrow.right",
                      options: InteractionActionKind.allCases.map { ($0, $0.title) }, selection: i.action) { a in
                update {
                    let old = $0.action
                    $0.action = a
                    let frameish: Set<InteractionActionKind> = [.navigate, .openOverlay, .swapOverlay]
                    if !(frameish.contains(old) && frameish.contains(a)) { $0.target = nil }
                }
            }
            targetRow(i)
            if i.action == .openLink {
                PrototypeTextField(text: i.url ?? "", placeholder: "https://") { v in update { $0.url = v.isEmpty ? nil : v } }
            }
            if i.action == .openOverlay || i.action == .swapOverlay { overlayRows(i) }
            if i.action.hasTransition { animationRows(i) }
        }
        .padding(DS.sm)
        .background(RoundedRectangle(cornerRadius: DS.radiusMD, style: .continuous).fill(selected ? Color.accentColor.opacity(0.07) : .clear))
        .overlay(RoundedRectangle(cornerRadius: DS.radiusMD, style: .continuous).strokeBorder(selected ? Color.accentColor.opacity(0.55) : DS.hairline, lineWidth: 0.75))
        .contentShape(Rectangle())
        .onTapGesture { editor.selectedConnection = ConnectionRef(node: node.id, interaction: i.id) }
    }

    // MARK: Target

    @ViewBuilder private func targetRow(_ i: Interaction) -> some View {
        let doc = editor.document
        switch i.action {
        case .navigate, .openOverlay, .swapOverlay:
            let frames = Prototype.frames(in: doc, pageIndex: editor.pageIndex)
            FieldMenu(title: i.target.flatMap { doc.nodes[$0]?.name } ?? "Choose frame", icon: "number",
                      options: frames.map { ($0 as UUID?, doc.nodes[$0]?.name ?? "Frame") }, selection: i.target) { t in update { $0.target = t } }
        case .closeOverlay:
            let open = Prototype.frames(in: doc, pageIndex: editor.pageIndex)
            FieldMenu(title: i.target.flatMap { doc.nodes[$0]?.name } ?? "This overlay", icon: "number",
                      options: [(UUID?.none, "This overlay")] + open.map { ($0 as UUID?, doc.nodes[$0]?.name ?? "Frame") }, selection: i.target) { t in update { $0.target = t } }
        case .scrollTo:
            let layers = Prototype.scrollTargets(in: doc, pageIndex: editor.pageIndex)
            FieldMenu(title: i.target.flatMap { doc.nodes[$0]?.name } ?? "Choose layer", icon: "arrow.up.and.down",
                      options: layers.map { ($0 as UUID?, doc.nodes[$0]?.name ?? "Layer") }, selection: i.target) { t in update { $0.target = t } }
        case .changeTo:
            let variants = Prototype.variantChoices(forLayer: node.id, in: doc)
            FieldMenu(title: i.target.flatMap { doc.nodes[$0]?.name } ?? (variants.isEmpty ? "No variants" : "Choose variant"), icon: "square.on.square",
                      options: variants.map { ($0 as UUID?, doc.nodes[$0]?.name ?? "Variant") }, selection: i.target) { t in update { $0.target = t } }
        case .back, .openLink:
            EmptyView()
        }
    }

    // MARK: Overlay

    @ViewBuilder private func overlayRows(_ i: Interaction) -> some View {
        let o = i.resolvedOverlay
        FieldMenu(title: o.position.title, icon: "rectangle.center.inset.filled",
                  options: OverlayPosition.allCases.map { ($0, $0.title) }, selection: o.position) { p in
            update { var s = $0.resolvedOverlay; s.position = p; $0.overlay = s }
        }
        Toggle("Close when clicking outside", isOn: Binding(get: { o.closeOnOutsideClick }, set: { v in update { var s = $0.resolvedOverlay; s.closeOnOutsideClick = v; $0.overlay = s } }))
            .toggleStyle(.checkbox)
            .font(DS.bodyFont)
        Columns {
            NumberField(label: "Dim", value: o.backgroundDim * 100, decimals: 0, suffix: "%", range: 0...100, labelWidth: 26) { v in
                update { var s = $0.resolvedOverlay; s.backgroundDim = v / 100; $0.overlay = s }
            }
        }
    }

    // MARK: Animation

    @ViewBuilder private func animationRows(_ i: Interaction) -> some View {
        let a = i.resolvedAnimation
        FieldMenu(title: a.kind.title, icon: "sparkles",
                  options: TransitionKind.allCases.map { ($0, $0.title) }, selection: a.kind) { k in
            update { var t = $0.resolvedAnimation; t.kind = k; $0.animation = t }
        }
        if a.kind.usesDirection {
            IconSegments(options: [(TransitionDirection.left, "arrow.left", "Left"), (.right, "arrow.right", "Right"),
                                   (.up, "arrow.up", "Up"), (.down, "arrow.down", "Down")], selection: a.direction) { d in
                update { var t = $0.resolvedAnimation; t.direction = d; $0.animation = t }
            }
        }
        if a.kind.usesEasing {
            HStack(spacing: DS.sm) {
                FieldMenu(title: a.easing.title, icon: "chart.xyaxis.line",
                          options: TransitionEasing.allCases.map { ($0, $0.title) }, selection: a.easing) { e in
                    update { var t = $0.resolvedAnimation; t.easing = e; $0.animation = t }
                }
                NumberField(label: "ms", value: a.duration, decimals: 0, range: 0...10_000, step: 50, labelWidth: 20) { v in
                    update { var t = $0.resolvedAnimation; t.duration = v; $0.animation = t }
                }
                .frame(width: 84)
            }
        }
    }
}

/// A single-line text field styled like the other fields; commits on Return or focus loss.
private struct PrototypeTextField: View {
    let text: String
    var placeholder = ""
    let onCommit: (String) -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool
    @State private var hovering = false

    var body: some View {
        TextField(placeholder, text: $draft)
            .textFieldStyle(.plain)
            .font(DS.bodyFont)
            .focused($focused)
            .padding(.horizontal, 8)
            .frame(height: DS.fieldHeight)
            .fieldChrome(hovering: hovering, focused: focused)
            .onHover { hovering = $0 }
            .onAppear { draft = text }
            .onChange(of: text) { if !focused { draft = text } }
            .onSubmit { onCommit(draft) }
            .onChange(of: focused) { _, isFocused in if !isFocused, draft != text { onCommit(draft) } }
    }
}
