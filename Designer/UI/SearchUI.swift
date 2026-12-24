import SwiftUI

// MARK: - Layers panel search

/// The filter field above the layer list: a native-looking search field with a type-filter menu.
struct LayerSearchBar: View {
    let editor: Editor
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var s = editor.search
        let filtered = !s.types.isEmpty || s.allPages
        HStack(spacing: 5) {
            Image(icon: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(DS.tertiary)
            TextField("Search layers", text: $s.query)
                .textFieldStyle(.plain)
                .font(DS.bodyFont)
                .focused($focused)
                .onExitCommand {
                    if s.isFiltering { editor.clearLayerSearch() } else { focused = false; editor.onFocusCanvas?() }
                }
            if !s.query.isEmpty {
                Button { s.query = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(DS.tertiary)
                }
                .buttonStyle(.plain)
                .help("Clear")
            }
            Menu {
                Section("Layer Type") {
                    ForEach(LayerTypeFilter.allCases) { type in
                        Toggle(type.title, isOn: Binding(
                            get: { s.types.contains(type) },
                            set: { on in if on { s.types.insert(type) } else { s.types.remove(type) } }))
                    }
                }
                Section {
                    Toggle("Search All Pages", isOn: $s.allPages)
                }
                if filtered {
                    Button("Reset Filters") { s.types = []; s.allPages = false }
                }
            } label: {
                Image(icon: "line.3.horizontal.decrease")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(filtered ? Color.accentColor : DS.secondary)
                    .frame(width: 20, height: 20)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Filter by layer type or page")
        }
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(RoundedRectangle(cornerRadius: DS.radiusSM, style: .continuous).fill(focused ? DS.panel : DS.fieldFill))
        .overlay(RoundedRectangle(cornerRadius: DS.radiusSM, style: .continuous).strokeBorder(focused ? Color.accentColor : .clear, lineWidth: 1))
        .padding(.horizontal, DS.md)
        .padding(.bottom, DS.sm)
        .onChange(of: s.focusToken) { _, _ in focused = true }
    }
}

/// Matching layers as a flat list: each row shows where the layer lives (or the text that matched).
struct LayerSearchResults: View {
    let editor: Editor

    private struct Key: Equatable {
        var filter: LayerFilter
        var version: Int
        var page: UUID
    }

    @State private var result = LayerSearch.Result(hits: [], total: 0)
    @State private var searched = false

    var body: some View {
        let s = editor.search
        let key = Key(filter: s.filter, version: editor.structureVersion, page: editor.currentPageID)
        ScrollView {
            LazyVStack(spacing: 1) {
                ForEach(result.hits) { hit in
                    LayerHitRow(editor: editor, hit: hit, query: s.query.trimmingCharacters(in: .whitespaces), showsPage: s.allPages)
                }
                if result.total > result.hits.count {
                    Text("Showing \(result.hits.count) of \(result.total) — refine your search")
                        .font(DS.captionFont).foregroundStyle(DS.tertiary)
                        .frame(maxWidth: .infinity).padding(.vertical, DS.md)
                }
            }
            .padding(.horizontal, DS.md)
            .padding(.bottom, DS.xl)
        }
        .overlay {
            if searched && result.hits.isEmpty {
                VStack(spacing: DS.sm) {
                    Image(icon: "magnifyingglass").font(.system(size: 20, weight: .light)).foregroundStyle(DS.tertiary)
                    Text("No matching layers").font(DS.bodyFont).foregroundStyle(DS.secondary)
                }
            }
        }
        .task(id: key) {
            // Debounce typing; structure changes re-run it too.
            if searched { try? await Task.sleep(for: .milliseconds(60)) }
            if Task.isCancelled { return }
            result = LayerSearch.run(key.filter, in: editor.document, currentPage: key.page)
            searched = true
        }
    }
}

private struct LayerHitRow: View {
    let editor: Editor
    let hit: LayerHit
    let query: String
    let showsPage: Bool
    @State private var hovering = false

    var body: some View {
        let selected = editor.selection.contains(hit.id)
        let symbol = hit.component == .main ? "diamond.fill" : hit.component == .instance ? "diamond" : hit.symbol
        HStack(spacing: 7) {
            Image(icon: symbol)
                .font(.system(size: 11, weight: hit.kind == .frame ? .semibold : .medium))
                .foregroundStyle(selected ? Color.white.opacity(0.9) : DS.secondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                highlighted(hit.name)
                    .font(DS.rowFont)
                    .foregroundStyle(selected ? Color.white : Color.primary)
                    .lineLimit(1)
                Group {
                    if let snippet = hit.snippet {
                        highlighted(snippet)
                    } else if !hit.trail.isEmpty {
                        Text(hit.trail.joined(separator: " › "))
                    }
                }
                .font(DS.captionFont)
                .foregroundStyle(selected ? Color.white.opacity(0.75) : DS.tertiary)
                .lineLimit(1)
                .truncationMode(.head)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .frame(height: 38)
        .background(
            RoundedRectangle(cornerRadius: DS.radiusSM, style: .continuous)
                .fill(selected ? Color.accentColor : hovering ? DS.hoverFill : .clear)
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { editor.revealLayer(hit.id) }
    }

    /// The text with the query's first match in bold.
    private func highlighted(_ text: String) -> Text {
        guard !query.isEmpty, let r = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) else { return Text(text) }
        return Text("\(Text(text[..<r.lowerBound]))\(Text(text[r]).bold())\(Text(text[r.upperBound...]))")
    }
}

// MARK: - Find & replace

struct FindReplacePanel: View {
    let editor: Editor
    private enum Field { case find, replace }
    @FocusState private var focus: Field?

    var body: some View {
        @Bindable var s = editor.search
        if s.findPresented {
            VStack(alignment: .leading, spacing: DS.md) {
                HStack {
                    Text("Find and Replace").font(DS.sectionFont)
                    Spacer()
                    IconButton(symbol: "xmark", help: "Close (Esc)", size: 22) { editor.closeFindReplace() }
                }
                HStack(spacing: 6) {
                    TextField("Find", text: $s.find)
                        .textFieldStyle(.plain)
                        .font(DS.bodyFont)
                        .focused($focus, equals: .find)
                        .onSubmit { editor.findNext(); focus = .find }
                    Text(countLabel(s))
                        .font(DS.captionFont.monospacedDigit())
                        .foregroundStyle(DS.tertiary)
                    optionToggle("Aa", help: "Match Case", isOn: $s.options.matchCase)
                    optionToggle("ab", help: "Whole Word", isOn: $s.options.wholeWord, underline: true)
                }
                .padding(.horizontal, DS.md)
                .fieldChrome(focused: focus == .find)

                TextField("Replace with", text: $s.replacement)
                    .textFieldStyle(.plain)
                    .font(DS.bodyFont)
                    .focused($focus, equals: .replace)
                    .onSubmit { editor.replaceCurrent(); focus = .replace }
                    .padding(.horizontal, DS.md)
                    .fieldChrome(focused: focus == .replace)

                Picker("", selection: $s.options.allPages) {
                    Text("This Page").tag(false)
                    Text("All Pages").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                HStack(spacing: DS.sm) {
                    IconButton(symbol: "chevron.up", help: "Previous Match") { editor.findPrevious() }
                    IconButton(symbol: "chevron.down", help: "Next Match (Return)") { editor.findNext() }
                    Spacer()
                    Button("Replace") { editor.replaceCurrent() }
                        .disabled(s.matches.isEmpty)
                    Button("Replace All") { editor.replaceAll() }
                        .disabled(s.matches.isEmpty)
                }
                .controlSize(.small)
                .disabled(s.find.isEmpty)
            }
            .padding(DS.lg)
            .frame(width: 300)
            .background(RoundedRectangle(cornerRadius: DS.radiusLG, style: .continuous).fill(.regularMaterial))
            .overlay(RoundedRectangle(cornerRadius: DS.radiusLG, style: .continuous).strokeBorder(DS.hairline, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
            .padding(DS.lg)
            .onExitCommand { editor.closeFindReplace() }
            .onChange(of: s.find) { _, _ in editor.refreshFindMatches() }
            .onChange(of: s.options) { _, _ in editor.refreshFindMatches() }
            .onChange(of: editor.structureVersion) { _, _ in editor.refreshFindMatches() }
            .onChange(of: editor.currentPageID) { _, _ in editor.refreshFindMatches() }
            .onChange(of: s.findFocusToken) { _, _ in focus = .find }
            .onAppear { focus = .find }
            .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .topTrailing)))
        }
    }

    private func countLabel(_ s: SearchState) -> String {
        if s.find.isEmpty { return "" }
        if s.matches.isEmpty { return "No results" }
        if let c = s.current { return "\(c + 1) of \(s.matches.count)" }
        return "\(s.matches.count) found"
    }

    private func optionToggle(_ title: String, help: String, isOn: Binding<Bool>, underline: Bool = false) -> some View {
        Button { isOn.wrappedValue.toggle() } label: {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .underline(underline)
                .foregroundStyle(isOn.wrappedValue ? Color.accentColor : DS.secondary)
                .frame(width: 24, height: 20)
                .background(RoundedRectangle(cornerRadius: DS.radiusXS, style: .continuous).fill(isOn.wrappedValue ? Color.accentColor.opacity(0.14) : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

// MARK: - Batch rename

struct BatchRenameSheet: View {
    let editor: Editor
    @Environment(\.dismiss) private var dismiss
    @State private var spec = RenameSpec()
    @State private var oldNames: [String] = []

    var body: some View {
        let new = BatchRename.names(for: oldNames, spec)
        VStack(alignment: .leading, spacing: DS.lg) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Rename \(oldNames.count) Layers").font(.system(size: 14, weight: .semibold))
                Text("Use $& for the current name and $n, $nn, $nnn for a number.")
                    .font(DS.captionFont).foregroundStyle(DS.tertiary)
            }

            labeled("Rename to") {
                TextField("$&", text: $spec.pattern).textFieldStyle(.plain).font(DS.bodyFont)
                    .padding(.horizontal, DS.md).fieldChrome()
            }
            HStack(spacing: DS.lg) {
                labeled("Start at") {
                    TextField("1", value: $spec.start, format: .number).textFieldStyle(.plain).font(DS.fieldFont)
                        .padding(.horizontal, DS.md).fieldChrome().frame(width: 80)
                }
                labeled("Order") {
                    Picker("", selection: $spec.descending) {
                        Text("Ascending").tag(false)
                        Text("Descending").tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden()
                }
            }
            HStack(spacing: DS.lg) {
                labeled("Match") {
                    TextField("Text to find", text: $spec.match).textFieldStyle(.plain).font(DS.bodyFont)
                        .padding(.horizontal, DS.md).fieldChrome()
                }
                labeled("Replace with") {
                    TextField("Replacement", text: $spec.replace).textFieldStyle(.plain).font(DS.bodyFont)
                        .padding(.horizontal, DS.md).fieldChrome()
                }
            }
            Toggle("Match case", isOn: $spec.matchCase).font(DS.bodyFont).toggleStyle(.checkbox)

            VStack(alignment: .leading, spacing: 3) {
                Text("Preview").font(DS.labelFont).foregroundStyle(DS.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(oldNames.prefix(5).enumerated()), id: \.offset) { i, old in
                        HStack(spacing: 6) {
                            Text(old).foregroundStyle(DS.tertiary).lineLimit(1)
                            Image(icon: "arrow.right").font(.system(size: 9)).foregroundStyle(DS.tertiary)
                            Text(new[i]).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .font(DS.bodyFont)
                    }
                    if oldNames.count > 5 {
                        Text("and \(oldNames.count - 5) more…").font(DS.captionFont).foregroundStyle(DS.tertiary)
                    }
                }
                .padding(DS.md)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: DS.radiusMD, style: .continuous).fill(DS.fieldFill))
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Rename") { editor.renameSelection(spec); dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
            }
        }
        .padding(20)
        .frame(width: 400)
        .onAppear { oldNames = editor.orderedSelection().compactMap { editor.document.nodes[$0]?.name } }
    }

    private func labeled<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(DS.labelFont).foregroundStyle(DS.secondary)
            content()
        }
    }
}

private struct BatchRenameModifier: ViewModifier {
    let editor: Editor

    func body(content: Content) -> some View {
        @Bindable var s = editor.search
        content.sheet(isPresented: $s.renamePresented) { BatchRenameSheet(editor: editor) }
    }
}

extension View {
    /// The floating Find and Replace card, pinned to the canvas's top-right corner.
    func findReplacePanel(_ editor: Editor) -> some View {
        overlay(alignment: .topTrailing) { FindReplacePanel(editor: editor) }
            .animation(.snappy(duration: 0.2), value: editor.search.findPresented)
    }

    func batchRenameSheet(_ editor: Editor) -> some View { modifier(BatchRenameModifier(editor: editor)) }
}

// MARK: - Menu commands

struct SearchCommands: Commands {
    @FocusedValue(\.editor) private var editor

    var body: some Commands {
        CommandGroup(after: .textEditing) {
            Button("Find Layers") { editor?.focusLayerSearch() }
                .keyboardShortcut("f", modifiers: .command)
            Button("Find and Replace…") { editor?.openFindReplace() }
                .keyboardShortcut("f", modifiers: [.command, .shift])
            Button("Rename Selection…") { editor?.beginRename() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(editor?.selection.isEmpty ?? true)
        }
    }
}
