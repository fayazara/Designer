import SwiftUI

/// Opens Home from anywhere (the Dock, closing the last design). SwiftUI hands out
/// `openWindow` only to views, so the windows that have one leave it here.
@MainActor
enum HomeWindow {
    static let id = "home"
    static var openAction: OpenWindowAction?

    static func show() {
        openAction?(id: id)
    }
}

/// Where Designer opens: every design in ~/Documents/Designer, newest first, each shown by the
/// frame last worked on in it. The same list comes in three layouts; search, selection, keys and
/// menus work alike in all of them.
struct HomeView: View {
    private enum Focus { case designs, search }

    /// The page fills the window on every built-in Mac display. On an ultra-wide one it stops
    /// here and stays in the middle.
    private static let maxWidth: CGFloat = 2240
    private static let margin: CGFloat = 28

    @State private var library = DesignsLibrary.shared
    @State private var recents = RecentFrames.shared
    @State private var query = ""
    @State private var selection: URL?
    /// The frame picked under the preview.
    @State private var frame: RecentFrames.Entry.ID?
    @State private var renaming: DesignsLibrary.Item?
    @State private var name = ""
    @State private var gridColumns = 4
    @FocusState private var focus: Focus?
    @AppStorage("homeLayout") private var layout = HomeLayout.grid
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    private var search: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var designs: [HomeDesign] {
        let frames = recents.byDesign(library.items)
        return library.items
            .filter { search.isEmpty || $0.name.localizedStandardContains(search) }
            .map { HomeDesign(item: $0, frames: frames[$0.url] ?? []) }
    }

    var body: some View {
        let designs = designs
        let selected = selected(in: designs)
        Group {
            if library.didLoad && library.items.isEmpty && library.imports.isEmpty {
                empty
            } else {
                VStack(spacing: 0) {
                    header
                    switch layout {
                    case .grid: grid(designs, selected)
                    case .preview: preview(designs, selected)
                    case .index: index(designs, selected)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DS.panel)
        .frame(minWidth: 700, minHeight: 460)
        .focusable()
        .focusEffectDisabled()
        .focused($focus, equals: .designs)
        .onKeyPress(phases: [.down, .repeat]) { press($0) }
        .onDeleteCommand { if let selected { trash(selected.item) } }
        .navigationTitle("Designs")
        .onAppear {
            HomeWindow.openAction = openWindow
            library.start()
            settle()
        }
        .onDisappear { library.pause() }
        .task { await library.followAgents() }
        .onChange(of: layout) { settle() }
        .onChange(of: query) { selection = nil; frame = nil }
        .onChange(of: selection) { frame = nil }
        .alert("Rename Design", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { item in
            TextField("Name", text: $name)
            Button("Rename") { library.rename(item, to: name) }
            Button("Cancel", role: .cancel) {}
        }
    }

    /// The index is for typing; the others for looking.
    private func settle() {
        Task { focus = layout == .index ? .search : .designs }
    }

    /// Part of the page rather than the window's toolbar, so it stays with the designs however
    /// wide the window is.
    private var header: some View {
        HStack(spacing: DS.md) {
            Text("Designs").font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Spacer(minLength: DS.lg)
            // First, so that nothing else moves when the index, which has its own, hides it.
            if layout != .index {
                HomeSearchField(text: $query, isFocused: focus == .search) { field in
                    field.focused($focus, equals: .search).onKeyPress(phases: [.down, .repeat]) { press($0) }
                }
                .frame(width: 200)
            }
            HomeLayoutPicker(layout: $layout)
            HStack(spacing: DS.xxs) {
                IconButton(symbol: "square.and.arrow.down", help: "Import a Figma file (.fig)", size: DS.fieldHeight) { FigmaImport.chooseAndOpen() }
                    .accessibilityLabel("Import Figma File")
                IconButton(symbol: "plus", help: "New Design (⌘N)", size: DS.fieldHeight) { newDesign() }
                    .accessibilityLabel("New Design")
            }
            // The icon's edge, not the button's, lines up with the designs below.
            .padding(.trailing, -8)
        }
        .frame(height: 44)
        .padding(.horizontal, Self.margin)
        .frame(maxWidth: Self.maxWidth)
        .background {
            Button("Find") { focus = .search }.keyboardShortcut("f").opacity(0).accessibilityHidden(true)
        }
    }

    // MARK: Grid

    private func grid(_ designs: [HomeDesign], _ selected: HomeDesign?) -> some View {
        scroller(selected) {
            if designs.isEmpty && library.imports.isEmpty {
                nothingFound
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 20, alignment: .top), count: gridColumns), alignment: .leading, spacing: 30) {
                    ForEach(library.imports) { ImportCard(job: $0) }
                    ForEach(designs) { design in
                        acting(DesignCard(design: design, isSelected: selected?.id == design.id), on: design)
                    }
                }
                .padding(.horizontal, Self.margin)
                .padding(.top, DS.md)
                .padding(.bottom, 44)
                .frame(maxWidth: Self.maxWidth)
                .frame(maxWidth: .infinity)
            }
        }
        .onGeometryChange(for: Int.self) { space in
            // Cards grow a little with the window before there are more of them.
            let width = min(space.size.width, Self.maxWidth) - Self.margin * 2
            return max(2, Int((width + 20) / (min(max(width / 5.5, 220), 300) + 20)))
        } action: { gridColumns = $0 }
    }

    // MARK: List and preview

    private func preview(_ designs: [HomeDesign], _ selected: HomeDesign?) -> some View {
        HStack(alignment: .top, spacing: DS.xxl) {
            scroller(selected) {
                LazyVStack(spacing: 0) {
                    ForEach(library.imports) { job in
                        HStack(spacing: DS.md) {
                            Text(job.name).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 0)
                            Text(job.phase.rawValue).font(.system(size: 11.5)).foregroundStyle(DS.tertiary).fixedSize()
                        }
                        .padding(.horizontal, DS.md).frame(height: 32)
                    }
                    ForEach(designs) { design in
                        acting(DesignListRow(design: design, isSelected: selected?.id == design.id), on: design)
                    }
                }
                .padding(.bottom, 36)
            }
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 40)
                }
            }
            .frame(width: 224)

            if let selected {
                let shown = shownFrame(of: selected)
                VStack(spacing: 14) {
                    HomeStage {
                        HomePicture(design: selected, frame: shown, size: .large)
                            .id("\(selected.id.path)|\(shown?.id ?? "")")
                    }
                    .onTapGesture(count: 2) { open(selected) }
                    .contextMenu { menu(for: selected.item) }
                    HStack(spacing: DS.xl) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(selected.item.name).font(.system(size: 15, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                            HomeDetail(design: selected, frame: shown)
                        }
                        Spacer(minLength: 0)
                        if selected.frames.count > 1 { frames(of: selected, shown) }
                        Button("Open") { open(selected) }
                            .buttonStyle(.glassProminent)
                            .controlSize(.large)
                    }
                    .frame(height: 44)
                    .padding(.horizontal, DS.xs)
                }
                .padding(.bottom, DS.xl)
            } else {
                HomeStage { if library.didLoad && !search.isEmpty { nothingFound } }.padding(.bottom, DS.xl)
            }
        }
        // The rows' text, not their highlight, lines up with the title.
        .padding(.leading, Self.margin - DS.md)
        .padding(.trailing, Self.margin)
        .padding(.top, DS.md)
        .frame(maxWidth: Self.maxWidth)
    }

    /// The frames last worked on in a design, to look at and to open it at.
    private func frames(of design: HomeDesign, _ shown: RecentFrames.Entry?) -> some View {
        HStack(spacing: DS.sm) {
            ForEach(design.frames) { entry in
                Button { frame = entry.id } label: {
                    HomeStage(radius: 7, isSelected: entry.id == shown?.id) { HomePicture(design: design, frame: entry) }
                        .frame(width: 52, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(entry.name)
                .accessibilityLabel(entry.name)
                .accessibilityAddTraits(entry.id == shown?.id ? .isSelected : [])
            }
        }
    }

    private func shownFrame(of design: HomeDesign) -> RecentFrames.Entry? {
        (layout == .preview ? design.frames.first { $0.id == frame } : nil) ?? design.frames.first
    }

    // MARK: Index

    private func index(_ designs: [HomeDesign], _ selected: HomeDesign?) -> some View {
        VStack(spacing: 0) {
            TextField("Find or make a design", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 22, weight: .semibold))
                .focused($focus, equals: .search)
                .onKeyPress(phases: [.down, .repeat]) { press($0) }
                .frame(maxWidth: 560)
                .padding(.horizontal, 30)
                .padding(.top, 36)
                .padding(.bottom, DS.lg)
            scroller(selected) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(library.imports) { job in
                        IndexRow(title: job.name) {
                            ProgressView().controlSize(.small)
                        } detail: {
                            Text(job.phase.rawValue).font(.system(size: 12)).foregroundStyle(DS.secondary)
                        }
                    }
                    // One list, searching or not: rows that moved between two would keep their old look.
                    let headings = search.isEmpty ? HomeDate.headings(designs) : [:]
                    ForEach(designs) { design in
                        VStack(alignment: .leading, spacing: 0) {
                            if let heading = headings[design.id] {
                                Text(heading)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(DS.secondary)
                                    .accessibilityAddTraits(.isHeader)
                                    .padding(.horizontal, 10)
                                    .padding(.top, DS.xl)
                                    .padding(.bottom, DS.xs)
                            }
                            acting(IndexRow(title: design.item.name, date: design.item.modified, isGrouped: search.isEmpty, isSelected: selected?.id == design.id) {
                                HomePicture(design: design, frame: design.frames.first)
                            } detail: {
                                HomeDetail(design: design, frame: design.frames.first, showsDate: false)
                            }, on: design)
                        }
                    }
                    if canMake {
                        IndexRow(title: "Make “\(search)”", isSelected: designs.isEmpty) {
                            Image(icon: "plus").font(.system(size: 14)).foregroundStyle(DS.secondary)
                        } detail: {
                            Text("New design").font(.system(size: 12)).foregroundStyle(DS.secondary)
                        }
                        .onTapGesture { newDesign(named: search) }
                        .accessibilityAction { newDesign(named: search) }
                    }
                }
                .frame(maxWidth: 580)
                .padding(.horizontal, DS.xxl)
                .padding(.bottom, 44)
                .frame(maxWidth: .infinity)
            }
        }
    }

    /// Unless there is one with just that name.
    private var canMake: Bool { !search.isEmpty && !library.items.contains { $0.name.localizedCaseInsensitiveCompare(search) == .orderedSame } }

    // MARK: Shared

    private var nothingFound: some View {
        Text("No designs with that name").font(.system(size: 13)).foregroundStyle(DS.secondary)
            .frame(maxWidth: .infinity).padding(.top, layout == .preview ? 0 : 140)
            .opacity(library.didLoad ? 1 : 0)
    }

    private var empty: some View {
        VStack(spacing: DS.xs) {
            Text("No designs yet").font(.system(size: 15, weight: .semibold))
            Text("What you make is kept in Documents ▸ Designer.").font(DS.bodyFont).foregroundStyle(DS.secondary)
            HStack(spacing: 10) {
                Button("Import Figma File…") { FigmaImport.chooseAndOpen() }
                Button("New Design") { newDesign() }.buttonStyle(.glassProminent)
            }
            .controlSize(.large)
            .padding(.top, DS.xl)
        }
        .padding(.bottom, 40)
    }

    /// Scrolls, keeps the selection in view, and lets go of it on a click beside the designs.
    private func scroller<Content: View>(_ selected: HomeDesign?, @ViewBuilder content: @escaping () -> Content) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                content().background {
                    Color.clear.contentShape(Rectangle()).onTapGesture { selection = nil; focus = .designs }
                }
            }
            .scrollIndicators(.automatic)
            .onChange(of: selection) { _, new in if let new { proxy.scrollTo(new) } }
        }
    }

    /// What a click, a drag and a menu do to a design, however it is shown.
    private func acting(_ view: some View, on design: HomeDesign) -> some View {
        view
            .onTapGesture(count: 2) { open(design) }
            .simultaneousGesture(TapGesture().onEnded {
                selection = design.id
                if layout != .index { focus = .designs }
            })
            .draggable(design.item.url)
            .contextMenu { menu(for: design.item) }
            .accessibilityAction { open(design) }
    }

    @ViewBuilder
    private func menu(for item: DesignsLibrary.Item) -> some View {
        Button("Open") { if let design = designs.first(where: { $0.id == item.url }) { open(design) } }
        Divider()
        Button("Rename…") { name = item.name; renaming = item }
        Button("Duplicate") { library.duplicate(item) }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
        Divider()
        Button("Move to Trash", role: .destructive) { trash(item) }
    }

    private func trash(_ item: DesignsLibrary.Item) {
        library.moveToTrash(item)
        selection = nil
    }

    // MARK: Keys

    /// The preview always shows something, and Return takes the first design found.
    private func selected(in designs: [HomeDesign]) -> HomeDesign? {
        designs.first { $0.id == selection } ?? (layout == .preview || !search.isEmpty ? designs.first : nil)
    }

    private func press(_ press: KeyPress) -> KeyPress.Result {
        let designs = designs, current = selected(in: designs)
        // Left and right move the caret in a field.
        let typing = focus == .search && !query.isEmpty
        let across = layout == .grid && !typing, row = layout == .grid ? gridColumns : 1
        guard press.modifiers.isDisjoint(with: [.command, .option, .control, .shift]) else { return .ignored }
        switch press.key {
        case .downArrow: return move(row, from: current, in: designs)
        case .upArrow: return move(-row, from: current, in: designs)
        case .rightArrow where across: return move(1, from: current, in: designs)
        case .leftArrow where across: return move(-1, from: current, in: designs)
        case .return:
            if let current { open(current) } else if layout == .index, canMake { newDesign(named: search) } else { return .ignored }
            return .handled
        case .escape where !query.isEmpty:
            query = ""
            return .handled
        default: return .ignored
        }
    }

    private func move(_ step: Int, from current: HomeDesign?, in designs: [HomeDesign]) -> KeyPress.Result {
        guard !designs.isEmpty else { return .ignored }
        guard let i = designs.firstIndex(where: { $0.id == current?.id }) else { selection = designs[0].id; return .handled }
        // Off the end of a column it stays put; the last row may be shorter.
        let last = designs.count - 1, to = i + step
        if to < 0 { return .handled }
        if to > last, i / max(1, step) == last / max(1, step) { return .handled }
        selection = designs[min(to, last)].id
        return .handled
    }

    // MARK: Opening

    /// Opens a design where it was left, and hands over to its window; Home comes back when the
    /// last design closes.
    private func open(_ design: HomeDesign) {
        let frame = shownFrame(of: design)
        Task {
            if await library.open(design.item, frame: frame?.frame) { dismissWindow(id: HomeWindow.id) }
        }
    }

    private func newDesign(named name: String = "") {
        Task {
            await library.newDesign(named: name)
            query = ""
            dismissWindow(id: HomeWindow.id)
        }
    }
}

private struct HomeSearchField<Field: View>: View {
    @Binding var text: String
    let isFocused: Bool
    /// Adds focus and keys, which belong to the page.
    @ViewBuilder let field: (AnyView) -> Field
    @State private var hovering = false

    var body: some View {
        HStack(spacing: DS.sm) {
            Image(icon: "magnifyingglass").font(.system(size: 12)).foregroundStyle(DS.secondary)
            field(AnyView(TextField("Search", text: $text).textFieldStyle(.plain).font(.system(size: 13))))
            if !text.isEmpty {
                Button { text = "" } label: { Image(icon: "xmark").font(.system(size: 10, weight: .medium)).foregroundStyle(DS.secondary) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear")
            }
        }
        .padding(.horizontal, 10)
        .fieldChrome(hovering: hovering, focused: isFocused, radius: 9)
        .onHover { hovering = $0 }
    }
}
