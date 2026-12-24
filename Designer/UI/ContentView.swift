import SwiftUI

struct ContentView: View {
    let editor: Editor
    @Environment(\.undoManager) private var undoManager
    @Environment(\.openWindow) private var openWindow
    @State private var columnVisibility: NavigationSplitViewVisibility = {
        #if DEBUG
        // DESIGNER_SIDEBAR=0 starts with the layers sidebar collapsed (for screenshots).
        if ProcessInfo.processInfo.environment["DESIGNER_SIDEBAR"] == "0" { return .detailOnly }
        #endif
        return .all
    }()

    var body: some View {
        @Bindable var editor = editor
        NavigationSplitView(columnVisibility: $columnVisibility) {
            LayersPanel(editor: editor)
                .toolbar(removing: .sidebarToggle)
                .toolbar {
                    // Our own toggle (the system one is removed) so it draws a Hugeicon; it sits
                    // where the system one did. Width must be set after these, or it's lost.
                    // The spacer pushes it to the sidebar's trailing edge, like Apple's own apps.
                    ToolbarSpacer(.flexible)
                    ToolbarItem(placement: .automatic) { sidebarToggle }
                }
                .navigationSplitViewColumnWidth(min: 220, ideal: 248, max: 380)
        } detail: {
            // No second toggle here: macOS keeps the sidebar's toolbar items in the titlebar
            // when the sidebar collapses, so one toggle serves both states.
            CanvasArea(editor: editor)
                .inspector(isPresented: $editor.isInspectorPresented) {
                    InspectorPanel(editor: editor)
                        .inspectorColumnWidth(min: 256, ideal: 272, max: 340)
                }
                .toolbar { WindowToolbar(editor: editor) }
        }
        .toolbar(editor.chrome.showsToolbar ? .automatic : .hidden, for: .windowToolbar)
        .onAppear { editor.chrome.sidebarReported(columnVisibility != .detailOnly) }
        .onChange(of: columnVisibility) { _, visibility in editor.chrome.sidebarReported(visibility != .detailOnly) }
        .onChange(of: editor.chrome.showsLayers) { _, shown in
            guard (columnVisibility != .detailOnly) != shown else { return }
            withAnimation(.snappy) { columnVisibility = shown ? .all : .detailOnly }
        }
        .focusedSceneValue(\.editor, editor)
        .batchRenameSheet(editor)
        .versionHistorySupport(editor)
        .librarySupport(editor)
        .agentWorkSupport(editor)
        .recentFramesSupport(editor)
        .sheet(isPresented: $editor.isExportSheetPresented) {
            ExportSheet(editor: editor)
        }
        .onAppear {
            editor.undoManager = undoManager
            HomeWindow.openAction = openWindow
        }
        .onChange(of: undoManager) { _, um in editor.undoManager = um }
        .background(AgentWindowRegistrar(editor: editor))
    }
}

extension ContentView {
    fileprivate var sidebarToggle: some View {
        Button {
            withAnimation(.snappy) { columnVisibility = columnVisibility == .detailOnly ? .all : .detailOnly }
        } label: {
            Label("Layers", icon: "sidebar.leading")
        }
        .help("Toggle Layers (⌃⌘S)")
        .keyboardShortcut("s", modifiers: [.control, .command])
    }
}

private struct CanvasArea: View {
    let editor: Editor

    var body: some View {
        ZStack(alignment: .bottom) {
            CanvasRepresentable(editor: editor)
                .ignoresSafeArea(edges: .bottom)
            EmptyCanvasHint(editor: editor)
                .allowsHitTesting(false)
                .opacity(editor.chrome.isUIHidden ? 0 : 1)
            VStack(spacing: 10) {
                if editor.editingPathID != nil {
                    PathEditBar(editor: editor)
                        .transition(.move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.96, anchor: .bottom)))
                } else if editor.tool == .pen && editor.penPointCount > 0 {
                    PenActions(editor: editor)
                        .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .bottom)))
                }
                ToolDock(editor: editor)
            }
            .padding(.bottom, 18)
            .opacity(editor.chrome.isUIHidden ? 0 : 1)
            .allowsHitTesting(!editor.chrome.isUIHidden)
            .animation(.snappy(duration: 0.2), value: editor.chrome.isUIHidden)
            .animation(.snappy(duration: 0.24), value: editor.editingPathID != nil)
            .animation(.snappy(duration: 0.2), value: min(3, editor.penPointCount))
        }
        .findReplacePanel(editor)
        .overlay(alignment: .top) {
            VStack(spacing: 0) {
                AgentPill(editor: editor)
                ImportNoticeView(editor: editor)
            }
        }
    }
}

struct CanvasRepresentable: NSViewRepresentable {
    let editor: Editor
    func makeNSView(context: Context) -> CanvasView { CanvasView(editor: editor) }
    func updateNSView(_ view: CanvasView, context: Context) {}
}

private struct EmptyCanvasHint: View {
    let editor: Editor

    var body: some View {
        let _ = editor.structureVersion
        if editor.currentPage.rootIDs.isEmpty && editor.tool == .move {
            VStack(spacing: DS.md) {
                Image(icon: "square.dashed")
                    .font(.system(size: 34, weight: .ultraLight))
                    .foregroundStyle(DS.tertiary)
                Text("Start designing")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DS.secondary)
                HStack(spacing: DS.lg) {
                    hint("F", "Frame")
                    hint("R", "Rectangle")
                    hint("T", "Text")
                    hint("P", "Pen")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity)
        }
    }

    private func hint(_ key: String, _ title: String) -> some View {
        HStack(spacing: 5) {
            Text(key)
                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                .frame(width: 18, height: 18)
                .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(DS.fieldFill))
                .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(DS.hairline, lineWidth: 0.5))
            Text(title).font(DS.bodyFont)
        }
        .foregroundStyle(DS.secondary)
    }
}

// MARK: - Toolbar

private struct WindowToolbar: ToolbarContent {
    @Bindable var editor: Editor

    var body: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Button("Zoom In") { editor.zoomIn() }.keyboardShortcut("=", modifiers: .command)
                Button("Zoom Out") { editor.zoomOut() }.keyboardShortcut("-", modifiers: .command)
                Divider()
                Button("Zoom to Fit") { editor.zoomToFit() }
                Button("Zoom to Selection") { editor.zoomToSelection() }.disabled(editor.selection.isEmpty)
                Divider()
                ForEach([0.5, 1, 2, 4], id: \.self) { z in
                    Button("\(Int(z * 100))%") { editor.zoom(to: z) }
                }
            } label: {
                Text("\(Int((editor.zoomLevel * 100).rounded()))%")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .frame(minWidth: 44)
            }
            .menuIndicator(.visible)
            .help("Zoom")
        }

        ToolbarSpacer(.fixed, placement: .primaryAction)

        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                editor.present()
            } label: {
                Label("Present", icon: "play.fill")
            }
            .help("Present (⌥⌘↩)")
            Button {
                editor.isExportSheetPresented = true
            } label: {
                Label("Export", icon: "square.and.arrow.up")
            }
            .help("Export (⇧⌘E)")
            Button {
                withAnimation(.snappy) { editor.isInspectorPresented.toggle() }
            } label: {
                Label("Inspector", icon: "sidebar.trailing")
            }
            .help("Toggle Inspector")
        }
    }
}

// MARK: - Tool dock

/// Floating Liquid Glass tool palette at the bottom of the canvas.
private struct ToolDock: View {
    @Bindable var editor: Editor
    @Namespace private var selectionNS

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 2) {
                    tool(.move)
                    tool(.hand)
                }
                .padding(5)
                .glassEffect(.regular, in: .capsule)

                HStack(spacing: 2) {
                    tool(.frame)
                    shapeTool
                    tool(.pen)
                    tool(.pencil)
                    tool(.text)
                    tool(.comment)
                    DockButton(symbol: "photo", isSelected: false, help: "Place Image (⇧⌘K)", namespace: selectionNS) {
                        editor.placeImageFromPanel()
                    }
                }
                .padding(5)
                .glassEffect(.regular, in: .capsule)
            }
        }
        .animation(.snappy(duration: 0.22), value: editor.tool)
    }

    private func tool(_ t: Tool) -> some View {
        DockButton(symbol: t.symbol, isSelected: editor.tool == t, help: t.title + (t.shortcut.map { " (\($0))" } ?? ""), namespace: selectionNS) {
            editor.tool = t
            editor.onFocusCanvas?()
        }
    }

    private var shapeTool: some View {
        let current = editor.tool.isShape ? editor.tool : editor.lastShapeTool
        return HStack(spacing: 0) {
            DockButton(symbol: current.symbol, isSelected: editor.tool.isShape, help: current.title + (current.shortcut.map { " (\($0))" } ?? ""), namespace: selectionNS) {
                editor.tool = current
                editor.onFocusCanvas?()
            }
            Menu {
                ForEach(Tool.shapeTools) { t in
                    Button {
                        editor.tool = t
                        editor.onFocusCanvas?()
                    } label: {
                        Label(t.title + (t.shortcut.map { "  \($0)" } ?? ""), icon: t.symbol)
                    }
                }
            } label: {
                Image(icon: "chevron.down")
                    .font(.system(size: 7.5, weight: .heavy))
                    .foregroundStyle(DS.secondary)
                    .frame(width: 12, height: 34)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }
}

// MARK: - Vector edit bar

private struct PenActions: View {
    let editor: Editor
    @Namespace private var namespace

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 2) {
                button(.undo, "arrow.counterclockwise", "Remove Last Point (Delete)")
                if editor.penPointCount >= 3 {
                    button(.close, "square.on.circle", "Close Path")
                }
                if editor.penPointCount >= 2 {
                    button(.finish, "checkmark", "Finish Open Path (Return)")
                }
            }
            .padding(5)
            .glassEffect(.regular, in: .capsule)
        }
    }

    private func button(_ action: Editor.PenAction, _ symbol: String, _ help: String) -> some View {
        DockButton(symbol: symbol, isSelected: false, help: help, namespace: namespace) {
            editor.onPenAction?(action)
        }
        .accessibilityLabel(help)
    }
}

private struct PathEditBar: View {
    @Bindable var editor: Editor
    @Namespace private var selectionNS

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 2) {
                ForEach(PathEditTool.allCases) { t in
                    EditBarButton(title: t.title, symbol: t.symbol, isSelected: editor.pathEditTool == t,
                                  help: "\(t.title) (\(t.shortcut))", namespace: selectionNS) {
                        editor.pathEditTool = t
                        editor.onFocusCanvas?()
                    }
                }
                Rectangle()
                    .fill(Color.primary.opacity(0.12))
                    .frame(width: 1, height: 18)
                    .padding(.horizontal, 5)
                EditBarButton(title: nil, symbol: "xmark", isSelected: false, help: "Done (Esc)", namespace: selectionNS) {
                    editor.editingPathID = nil
                    editor.onFocusCanvas?()
                }
            }
            .padding(5)
            .glassEffect(.regular, in: .capsule)
        }
        .animation(.snappy(duration: 0.22), value: editor.pathEditTool)
    }
}

private struct EditBarButton: View {
    let title: String?
    let symbol: String
    let isSelected: Bool
    let help: String
    let namespace: Namespace.ID
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme

    // Accent-on-faint-tint reads well on light glass but disappears on dark glass, so dark
    // mode uses a stronger accent bead with a white glyph.
    private var selectedForeground: Color { colorScheme == .dark ? .white : .accentColor }
    private var selectedTint: Double { colorScheme == .dark ? 0.62 : 0.14 }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(icon: symbol)
                    .font(.system(size: 13.5, weight: .medium))
                if let title {
                    Text(title).font(.system(size: 13, weight: .medium))
                }
            }
            .foregroundStyle(isSelected ? selectedForeground : Color.primary.opacity(hovering ? 1 : 0.82))
            .padding(.horizontal, title == nil ? 0 : 12)
            .frame(width: title == nil ? 32 : nil, height: 32)
            .background {
                if !isSelected && hovering {
                    Capsule().fill(Color.primary.opacity(0.06))
                }
            }
            // Same clear, lightly tinted glass bead as the dock's active tool.
            .glassEffect(isSelected ? .clear.tint(Color.accentColor.opacity(selectedTint)).interactive() : .identity, in: .capsule)
            .glassEffectID(isSelected ? "selection" : symbol, in: namespace)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

private struct DockButton: View {
    let symbol: String
    let isSelected: Bool
    let help: String
    let namespace: Namespace.ID
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme

    // Accent-on-faint-tint reads well on light glass but disappears on dark glass, so dark
    // mode uses a stronger accent bead with a white glyph.
    private var selectedForeground: Color { colorScheme == .dark ? .white : .accentColor }
    private var selectedTint: Double { colorScheme == .dark ? 0.62 : 0.14 }

    var body: some View {
        Button(action: action) {
            Image(icon: symbol)
                .font(.system(size: 14.5, weight: .medium))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(isSelected ? selectedForeground : Color.primary.opacity(hovering ? 1 : 0.82))
                .frame(width: 34, height: 34)
                .background {
                    if !isSelected && hovering {
                        Circle().fill(Color.primary.opacity(0.06))
                    }
                }
                // The active tool sits in a clear, lightly tinted glass bead — no solid fill, no shadow.
                .glassEffect(isSelected ? .clear.tint(Color.accentColor.opacity(selectedTint)).interactive() : .identity, in: .circle)
                .glassEffectID(isSelected ? "selection" : symbol, in: namespace)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}
