import SwiftUI

/// The Design / Prototype switch at the top of the inspector.
struct InspectorModePicker: View {
    @Bindable var editor: Editor

    var body: some View {
        TextSegments(options: InspectorMode.allCases.map { ($0, $0.title) }, selection: editor.inspectorMode) {
            editor.inspectorMode = $0
        }
        .padding(.horizontal, DS.gutter)
        .padding(.top, DS.lg)
        .padding(.bottom, DS.xs)
    }
}

/// The inspector in Prototype mode. With a selection: its interactions, flow starting point and
/// scrolling. With nothing selected: the page's flows and the Present window's background.
struct PrototypeInspector: View {
    @Bindable var editor: Editor
    let nodes: [Node]

    var body: some View {
        let _ = editor.contentVersion
        VStack(alignment: .leading, spacing: 0) {
            if nodes.isEmpty {
                FlowsSection(editor: editor)
                PresentationSection(editor: editor)
            } else {
                if let node = nodes.count == 1 ? nodes.first : nil {
                    InteractionsSection(editor: editor, node: node)
                }
                let frames = editor.selectedFlowFrames
                if frames.count == nodes.count {
                    FlowStartSection(editor: editor, frames: frames)
                }
                if nodes.allSatisfy({ $0.kind == .frame }) {
                    ScrollBehaviorSection(editor: editor, frames: nodes.map(\.id))
                }
            }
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
        InspectorSection("Flow starting point", isEmpty: !all) {
            if !all {
                SectionAddButton(help: "Start a flow from this frame") { editor.setFlowStart(frames, enabled: true) }
            }
        } content: {
            Columns {
                if nodes.count == 1, let name = nodes[0].flowStart {
                    InlineTextField(text: name, placeholder: "Flow name") { editor.renameFlow(nodes[0].id, to: $0) }
                        .span(2)
                } else {
                    StaticField(text: "\(nodes.count) flows").span(2)
                }
                CellButtonGroup(items: [
                    ("minus", "Remove flow starting point", { editor.setFlowStart(frames, enabled: false) }),
                ])
            }
        }
    }
}

private struct ScrollBehaviorSection: View {
    @Bindable var editor: Editor
    let frames: [UUID]

    private static func title(_ o: OverflowScrolling) -> String {
        switch o {
        case .none: "No scrolling"
        case .vertical: "Vertical"
        case .horizontal: "Horizontal"
        case .both: "Both directions"
        }
    }

    var body: some View {
        let current = common(frames.compactMap { editor.document.nodes[$0] }) { $0.resolvedOverflow }
        InspectorSection("Scrolling") {
            FieldMenu(title: current.map(Self.title) ?? "Mixed", icon: "arrow.up.and.down",
                      options: OverflowScrolling.allCases.map { ($0, Self.title($0)) }, selection: current) {
                editor.setOverflowScrolling(frames, to: $0)
            }
            .help("How content past the frame's edge scrolls while presenting. The frame must clip its content.")
        }
    }
}

private struct FlowsSection: View {
    @Bindable var editor: Editor

    var body: some View {
        let doc = editor.document
        let starts = Prototype.flowStarts(in: doc, pageIndex: editor.pageIndex)
        InspectorSection("Flows", isEmpty: starts.isEmpty) {
            VStack(spacing: DS.rowGap) {
                ForEach(starts, id: \.self) { id in
                    if let n = doc.nodes[id] {
                        Columns {
                            SummaryButton(help: "Select \(n.name)", selected: editor.selection == [id]) {
                                editor.selection = [id]
                                editor.zoomToSelection()
                            } label: {
                                Image(icon: "play.fill").font(.system(size: 8)).foregroundStyle(DS.tertiary).frame(width: 14)
                                Text(n.flowStart ?? "Flow").font(DS.bodyFont).lineLimit(1)
                                Spacer(minLength: DS.sm)
                                Text(n.name).font(DS.captionFont).foregroundStyle(DS.tertiary).lineLimit(1)
                            }
                            .span(2)
                            CellButtonGroup(items: [
                                ("play", "Present from \(n.flowStart ?? "this flow")", {
                                    editor.selection = [id]
                                    editor.present()
                                }),
                            ])
                        }
                    }
                }
            }
        }
    }
}

private struct PresentationSection: View {
    @Bindable var editor: Editor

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
    /// The interaction just added with "+", whose details open straight away.
    @State private var opening: UUID?

    var body: some View {
        let list = node.interactions ?? []
        let inherited = inheritedInteractions
        InspectorSection("Interactions", isEmpty: list.isEmpty && inherited.isEmpty) {
            SectionAddButton(help: "Add interaction") {
                let i = Interaction(trigger: .onClick, action: .navigate, target: nil)
                opening = i.id
                editor.addInteraction(i, to: node.id)
            }
        } content: {
            VStack(spacing: DS.rowGap) {
                ForEach(list) { i in
                    InteractionRow(editor: editor, node: node, interaction: i, opening: $opening)
                }
                ForEach(inherited) { i in
                    Columns {
                        SummaryButton(help: "From the main component", selected: false) {} label: {
                            InteractionSummary(interaction: i, document: editor.document)
                        }
                        .disabled(true)
                        .opacity(0.5)
                        .span(3)
                    }
                }
            }
        }
    }

    private var inheritedInteractions: [Interaction] {
        guard let source = node.componentID ?? node.sourceID else { return [] }
        return editor.document.nodes[source]?.interactions ?? []
    }
}

/// "On click   Frame 2": the trigger, quiet, then where it goes.
private struct InteractionSummary: View {
    let interaction: Interaction
    let document: DesignDocument

    var body: some View {
        let i = interaction
        let name = i.target.flatMap { document.nodes[$0]?.name }
        HStack(spacing: DS.sm) {
            Text(i.trigger.title).font(DS.bodyFont).foregroundStyle(DS.secondary).lineLimit(1).layoutPriority(1)
            Text(destination(i, name)).font(DS.bodyFont)
                .foregroundStyle(i.action.needsTarget && name == nil ? DS.tertiary : Color.primary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
    }

    private func destination(_ i: Interaction, _ name: String?) -> String {
        let target = name ?? "None"
        return switch i.action {
        case .navigate: target
        case .back: "Back"
        case .openOverlay: "Open \(target)"
        case .swapOverlay: "Swap to \(target)"
        case .closeOverlay: "Close overlay"
        case .scrollTo: "Scroll to \(target)"
        case .changeTo: "Change to \(target)"
        case .openLink: i.url.flatMap { URL(string: $0)?.host() ?? $0 } ?? "Open link"
        }
    }
}

private struct InteractionRow: View {
    @Bindable var editor: Editor
    let node: Node
    let interaction: Interaction
    @Binding var opening: UUID?
    @State private var presented = false

    var body: some View {
        let ref = ConnectionRef(node: node.id, interaction: interaction.id)
        Columns {
            SummaryButton(help: "Edit interaction", selected: editor.selectedConnection == ref, active: presented) {
                editor.selectedConnection = ref
                presented = true
            } label: {
                InteractionSummary(interaction: interaction, document: editor.document)
            }
            .popover(isPresented: $presented, arrowEdge: .leading) {
                InteractionDetails(editor: editor, node: node, interaction: interaction)
            }
            .span(2)
            CellButtonGroup(items: [
                ("minus", "Remove interaction", { editor.removeInteraction(node.id, interaction.id) }),
            ])
        }
        .onAppear {
            if opening == interaction.id { opening = nil; presented = true }
        }
    }
}

private struct InteractionDetails: View {
    @Bindable var editor: Editor
    let node: Node
    let interaction: Interaction

    private func update(_ change: @escaping (inout Interaction) -> Void) { editor.updateInteraction(node.id, interaction.id, change) }

    private func labelled<V: View>(_ title: String, @ViewBuilder _ field: () -> V) -> some View {
        HStack(spacing: DS.md) {
            Text(title).font(DS.bodyFont).foregroundStyle(DS.secondary).frame(width: 64, alignment: .leading)
            field()
        }
    }

    var body: some View {
        let i = interaction
        VStack(spacing: DS.rowGap) {
            labelled("Trigger") {
                FieldMenu(title: i.trigger.title, options: InteractionTrigger.allCases.map { ($0, $0.title) }, selection: i.trigger) { t in
                    update { $0.trigger = t; if t == .afterDelay, $0.delay == nil { $0.delay = 800 } }
                }
            }
            if i.trigger == .afterDelay {
                labelled("Delay") {
                    NumberField(value: i.delayMilliseconds, decimals: 0, suffix: " ms", range: 0...600_000, step: 100, labelWidth: 0) { v in
                        update { $0.delay = v }
                    }
                }
            }
            labelled("Action") {
                FieldMenu(title: i.action.title, options: InteractionActionKind.allCases.map { ($0, $0.title) }, selection: i.action) { a in
                    update {
                        let old = $0.action
                        $0.action = a
                        let frameish: Set<InteractionActionKind> = [.navigate, .openOverlay, .swapOverlay]
                        if !(frameish.contains(old) && frameish.contains(a)) { $0.target = nil }
                    }
                }
            }
            targetRow(i)
            if i.action == .openLink {
                labelled("URL") {
                    InlineTextField(text: i.url ?? "", placeholder: "https://") { v in update { $0.url = v.isEmpty ? nil : v } }
                }
            }
            if i.action == .openOverlay || i.action == .swapOverlay {
                GroupDivider()
                overlayRows(i)
            }
            if i.action.hasTransition {
                GroupDivider()
                animationRows(i)
            }
        }
        .padding(DS.lg)
        .frame(width: 264)
    }

    // MARK: Target

    @ViewBuilder private func targetRow(_ i: Interaction) -> some View {
        let doc = editor.document
        let chosen = i.target.flatMap { doc.nodes[$0]?.name }
        switch i.action {
        case .navigate, .openOverlay, .swapOverlay:
            let frames = Prototype.frames(in: doc, pageIndex: editor.pageIndex)
            labelled("Frame") {
                FieldMenu(title: chosen ?? "None", options: frames.map { ($0 as UUID?, doc.nodes[$0]?.name ?? "Frame") },
                          selection: i.target) { t in update { $0.target = t } }
            }
        case .closeOverlay:
            let frames = Prototype.frames(in: doc, pageIndex: editor.pageIndex)
            labelled("Overlay") {
                FieldMenu(title: chosen ?? "This overlay",
                          options: [(UUID?.none, "This overlay")] + frames.map { ($0 as UUID?, doc.nodes[$0]?.name ?? "Frame") },
                          selection: i.target) { t in update { $0.target = t } }
            }
        case .scrollTo:
            let layers = Prototype.scrollTargets(in: doc, pageIndex: editor.pageIndex)
            labelled("Layer") {
                FieldMenu(title: chosen ?? "None", options: layers.map { ($0 as UUID?, doc.nodes[$0]?.name ?? "Layer") },
                          selection: i.target) { t in update { $0.target = t } }
            }
        case .changeTo:
            let variants = Prototype.variantChoices(forLayer: node.id, in: doc)
            labelled("Variant") {
                FieldMenu(title: chosen ?? (variants.isEmpty ? "No variants" : "None"),
                          options: variants.map { ($0 as UUID?, doc.nodes[$0]?.name ?? "Variant") },
                          selection: i.target) { t in update { $0.target = t } }
            }
        case .back, .openLink:
            EmptyView()
        }
    }

    // MARK: Overlay

    @ViewBuilder private func overlayRows(_ i: Interaction) -> some View {
        let o = i.resolvedOverlay
        labelled("Position") {
            FieldMenu(title: o.position.title, options: OverlayPosition.allCases.map { ($0, $0.title) }, selection: o.position) { p in
                update { var s = $0.resolvedOverlay; s.position = p; $0.overlay = s }
            }
        }
        labelled("Dismiss") {
            TextSegments(options: [(true, "Click outside"), (false, "Manually")], selection: o.closeOnOutsideClick) { v in
                update { var s = $0.resolvedOverlay; s.closeOnOutsideClick = v; $0.overlay = s }
            }
        }
        labelled("Dim") {
            NumberField(value: o.backgroundDim * 100, decimals: 0, suffix: "%", range: 0...100, labelWidth: 0) { v in
                update { var s = $0.resolvedOverlay; s.backgroundDim = v / 100; $0.overlay = s }
            }
        }
    }

    // MARK: Animation

    @ViewBuilder private func animationRows(_ i: Interaction) -> some View {
        let a = i.resolvedAnimation
        labelled("Animation") {
            FieldMenu(title: a.kind.title, options: TransitionKind.allCases.map { ($0, $0.title) }, selection: a.kind) { k in
                update { var t = $0.resolvedAnimation; t.kind = k; $0.animation = t }
            }
        }
        if a.kind.usesDirection {
            labelled("Direction") {
                IconSegments(options: [(TransitionDirection.left, "arrow.left", "Left"), (.right, "arrow.right", "Right"),
                                       (.up, "arrow.up", "Up"), (.down, "arrow.down", "Down")], selection: a.direction) { d in
                    update { var t = $0.resolvedAnimation; t.direction = d; $0.animation = t }
                }
            }
        }
        if a.kind.usesEasing {
            labelled("Easing") {
                FieldMenu(title: a.easing.title, options: TransitionEasing.allCases.map { ($0, $0.title) }, selection: a.easing) { e in
                    update { var t = $0.resolvedAnimation; t.easing = e; $0.animation = t }
                }
            }
            labelled("Duration") {
                NumberField(value: a.duration, decimals: 0, suffix: " ms", range: 0...10_000, step: 50, labelWidth: 0) { v in
                    update { var t = $0.resolvedAnimation; t.duration = v; $0.animation = t }
                }
            }
        }
    }
}

// MARK: - Pieces

/// A field-shaped row that opens or selects something, like a layout grid or effect row.
private struct SummaryButton<Label: View>: View {
    var help: String
    var selected: Bool
    var active = false
    let action: () -> Void
    @ViewBuilder var label: () -> Label
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.sm) { label() }
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity)
                .fieldChrome(hovering: hovering || active, focused: selected)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// Read-only text in a field's shape, for a value that can't be edited here.
private struct StaticField: View {
    let text: String
    var body: some View {
        Text(text).font(DS.bodyFont).foregroundStyle(DS.secondary).lineLimit(1)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fieldChrome()
    }
}

/// A single-line text field styled like the other fields; commits on Return or focus loss.
private struct InlineTextField: View {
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
            .frame(maxWidth: .infinity)
            .fieldChrome(hovering: hovering, focused: focused)
            .onHover { hovering = $0 }
            .onAppear { draft = text }
            .onChange(of: text) { if !focused { draft = text } }
            .onSubmit { onCommit(draft) }
            .onExitCommand { draft = text; focused = false }
            .onChange(of: focused) { _, isFocused in if !isFocused, draft != text { onCommit(draft) } }
    }
}
