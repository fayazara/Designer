import SwiftUI

// MARK: - Menu

struct AgentWorkCommands: Commands {
    @FocusedValue(\.editor) private var editor

    var body: some Commands {
        CommandGroup(after: .textEditing) {
            // C alone is the canvas's: a plain-letter menu shortcut would swallow typing.
            Button("Add Comment") { editor?.commentOnSelection() }.disabled(editor == nil)
        }
        CommandMenu("Design") {
            Button("Variables…") { editor?.isVariablesPresented = true }.disabled(editor == nil)
            Divider()
            Button("Apply Last Change to Similar") { editor?.applyLastChangeToSimilar() }
                .keyboardShortcut("s", modifiers: [.command, .control, .shift]).disabled(editor == nil)
            Button("Stress Test…") { editor?.beginStressTest() }.disabled(!(editor?.canStressTest ?? false))
            Divider()
            Button("Duplicate as Option") { editor?.duplicateAsOption() }.disabled(!(editor?.canDuplicateAsOption ?? false))
            Button("Keep This Option") { editor?.keepSelectedOption() }.disabled(editor?.selectedOption == nil)
            Divider()
            Button("Review Draft…") { editor?.reviewingDraft = editor?.readyDrafts.first }.disabled(editor?.readyDrafts.isEmpty ?? true)
        }
    }
}

extension View {
    /// Hosts the sheets for reviewing drafts, variables and stress tests.
    func agentWorkSupport(_ editor: Editor) -> some View { modifier(AgentWorkModifier(editor: editor)) }
}

private struct AgentWorkModifier: ViewModifier {
    @Bindable var editor: Editor
    func body(content: Content) -> some View {
        content
            .sheet(item: $editor.reviewingDraft) { DraftReviewSheet(editor: editor, draft: $0) }
            .sheet(isPresented: $editor.isVariablesPresented) { VariablesSheet(editor: editor) }
            .sheet(isPresented: Binding(get: { editor.stressTestID != nil }, set: { if !$0 { editor.stressTestID = nil } })) {
                if let id = editor.stressTestID { StressTestSheet(editor: editor, id: id) }
            }
    }
}

// MARK: - Drafts

/// A draft beside the design it would change. Pointing at a change shows where it is.
struct DraftReviewSheet: View {
    let editor: Editor
    let draft: AgentDraft
    @Environment(\.dismiss) private var dismiss
    @AppStorage("draft.compare") private var compare = Compare.sides
    @State private var groups: [Group] = []
    @State private var index = 0
    @State private var before: LayerShot?
    @State private var after: LayerShot?
    @State private var isDrawing = true
    @State private var pointed: UUID?
    @State private var said = ""
    @State private var problem: String?

    enum Compare: String { case sides, wipe }

    /// What changed in one top-level layer; without one, in the document's styles and pages.
    private struct Group: Identifiable {
        struct Item: Identifiable {
            var change: AgentChange
            var symbol: String
            var lines: [ChangeLine]
            var id: UUID { change.id }
        }
        var root: UUID?
        var name: String
        var items: [Item] = []
        var id: UUID? { root }
        /// The layer itself is new or gone; its row says so and there is nothing more to list.
        var whole: AgentChange.Kind? { items.count == 1 && items[0].id == root && items[0].change.kind != .changed ? items[0].change.kind : nil }
    }

    private var root: UUID? { groups[safe: index]?.root }
    private var size: CGSize {
        CGSize(width: max(before?.bounds.width ?? 0, after?.bounds.width ?? 0), height: max(before?.bounds.height ?? 0, after?.bounds.height ?? 0))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetHeader(draft.name, subtitle: draft.note ?? "Proposed by \(draft.agentName)") {
                Avatar(agent: draft.agentName, size: 34).help("Proposed by \(draft.agentName)")
            } trailing: {
                if before != nil, after != nil {
                    TextSegments(options: [(Compare.sides, "Side by Side"), (.wipe, "Slider")], selection: compare) { compare = $0 }.frame(width: 190)
                }
            }
            HStack(alignment: .top, spacing: DS.xl) {
                stages
                changeList.frame(width: 248)
            }
            .frame(height: 500)
            .padding(.horizontal, 20)
            HStack(alignment: .bottom, spacing: 10) {
                Composer(prompt: "Ask \(draft.agentName) for something different", text: $said, help: "Ask for Changes", send: ask)
                    .padding(.trailing, DS.lg)
                Button("Discard") { editor.rejectDraft(draft, reason: said); dismiss() }.controlSize(.large).padding(.bottom, 2)
                // Return belongs to the message once there is one.
                Button("Accept", action: accept).keyboardShortcut(said.isEmpty ? .defaultAction : nil).buttonStyle(.glassProminent).controlSize(.large).padding(.bottom, 2)
            }
            .padding(20)
        }
        .frame(width: 980)
        .onExitCommand { dismiss() }
        .alert("Couldn’t accept the draft", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {} message: { Text(problem ?? "") }
        .onAppear {
            draft.follow(editor)
            groups = Self.groups(draft)
        }
        .task(id: root) { await draw() }
    }

    // MARK: Pictures

    @ViewBuilder private var stages: some View {
        let marks = (before: mark(in: draft.base), after: mark(in: draft.document))
        if let before, let after, compare == .wipe {
            VStack(spacing: 10) {
                WipeStage(before: before, after: after, size: size, marks: marks)
                HStack { caption("Before"); caption("After") }
            }
        } else if let shot = before ?? after, before == nil || after == nil {
            VStack(spacing: 10) {
                LayerStage(shot: shot, mark: before == nil ? marks.after : marks.before)
                caption(before == nil ? "New" : "Removed")
            }
        } else if before == nil {
            LayerStage(isDrawing: isDrawing, missing: "Nothing on the canvas changes")
        } else {
            // Wide designs go above each other, so both get the whole width.
            let layout = size.width > size.height * 1.3 ? AnyLayout(VStackLayout(spacing: DS.lg)) : AnyLayout(HStackLayout(spacing: DS.lg))
            layout {
                VStack(spacing: 10) { LayerStage(shot: before, size: size, mark: marks.before); caption("Before") }
                VStack(spacing: 10) { LayerStage(shot: after, size: size, mark: marks.after); caption("After") }
            }
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.system(size: 12, weight: .medium)).foregroundStyle(DS.secondary).frame(maxWidth: .infinity)
    }

    private func mark(in doc: DesignDocument) -> CGRect? { pointed.flatMap { $0 == root ? nil : doc.nodes[$0]?.aabb } }

    private func draw() async {
        guard let id = root else { before = nil; after = nil; isDrawing = false; return }
        isDrawing = true
        let old = draft.base, new = draft.document
        async let a = LayerPicture.draw(id, old, max: 1400)
        async let b = LayerPicture.draw(id, new, max: 1400)
        let (x, y) = await (a, b)
        guard !Task.isCancelled else { return }
        before = x; after = y; isDrawing = false
    }

    // MARK: Changes

    private var changeList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(Array(groups.enumerated()), id: \.element.id) { i, g in
                    if groups.count > 1 {
                        GroupRow(name: g.name, detail: g.whole.map(Self.word) ?? "\(g.items.count)", isSelected: i == index) { index = i }
                            .padding(.top, i == 0 ? 0 : DS.sm)
                    }
                    ForEach(groups.count > 1 && g.whole != nil ? [] : g.items) { item in
                        ItemRow(item: item, isPointed: pointed == item.id) { inside in
                            if inside { pointed = item.id } else if pointed == item.id { pointed = nil }
                        } action: { index = i }
                    }
                }
            }
            .padding(DS.xs)
        }
        .scrollIndicators(.never)
        .frame(maxHeight: .infinity)
        .sheetTray()
    }

    private static func word(_ kind: AgentChange.Kind) -> String {
        switch kind {
        case .added: "New"
        case .removed: "Removed"
        case .changed: "Changed"
        }
    }

    private struct GroupRow: View {
        let name: String, detail: String, isSelected: Bool
        let action: () -> Void
        @State private var hovering = false
        var body: some View {
            Button(action: action) {
                HStack(spacing: DS.sm) {
                    Text(name).font(DS.sectionFont).lineLimit(1)
                    Spacer(minLength: 0)
                    Text(detail).font(DS.captionFont.monospacedDigit()).foregroundStyle(DS.secondary)
                }
                .padding(.horizontal, DS.md).frame(height: 30)
                .rowFill(selected: isSelected, hovering: hovering).contentShape(Rectangle())
            }
            .buttonStyle(.plain).onHover { hovering = $0 }
        }
    }

    private struct ItemRow: View {
        let item: Group.Item
        let isPointed: Bool
        let onHover: (Bool) -> Void
        let action: () -> Void
        var body: some View {
            Button(action: action) {
                VStack(alignment: .leading, spacing: DS.sm) {
                    HStack(spacing: DS.sm) {
                        Image(icon: item.symbol).font(.system(size: 12)).foregroundStyle(DS.secondary).frame(width: 16)
                        Text(item.change.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                        Spacer(minLength: 0)
                        if item.change.kind != .changed {
                            Text(DraftReviewSheet.word(item.change.kind)).font(DS.captionFont).foregroundStyle(DS.secondary)
                        }
                    }
                    if !item.lines.isEmpty {
                        VStack(alignment: .leading, spacing: DS.sm) {
                            ForEach(Array(item.lines.prefix(6).enumerated()), id: \.offset) { _, l in ChangeLineView(line: l) }
                            if item.lines.count > 6 { Text("and \(item.lines.count - 6) more").font(DS.captionFont).foregroundStyle(DS.tertiary) }
                        }
                        .padding(.leading, 22)
                    }
                }
                .padding(DS.md)
                .rowFill(hovering: isPointed).contentShape(Rectangle())
            }
            .buttonStyle(.plain).onHover(perform: onHover)
        }
    }

    private static func groups(_ draft: AgentDraft) -> [Group] {
        let old = draft.base, new = draft.document
        var out = draft.changedRoots.map { id in Group(root: id, name: (new.nodes[id] ?? old.nodes[id])?.name ?? "") }
        let place = Dictionary(uniqueKeysWithValues: out.enumerated().map { ($1.root!, $0) })
        var rest = Group(root: nil, name: "Document")
        for c in draft.changes {
            let doc = new.nodes.contains(c.id) ? new : old
            guard let n = doc.nodes[c.id] else {
                rest.items.append(.init(change: c, symbol: "swatchpalette", lines: ChangeLine.lines(c)))
                continue
            }
            let item = Group.Item(change: c, symbol: n.booleanOp?.symbol ?? n.kind.symbol, lines: ChangeLine.lines(c))
            if let i = ([c.id] + doc.ancestors(of: c.id)).compactMap({ place[$0] }).first { out[i].items.append(item) } else { rest.items.append(item) }
        }
        return rest.items.isEmpty ? out : out + [rest]
    }

    // MARK: Deciding

    private func ask() {
        guard !said.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        editor.requestChanges(draft, said)
        dismiss()
    }

    private func accept() {
        do {
            let kept = try editor.acceptDraft(draft)
            dismiss()
            if !kept.isEmpty { editor.showNotice("Accepted, except where you changed the same thing", detail: kept.prefix(4).joined(separator: "; ")) }
        } catch { problem = error.localizedDescription }
    }
}

// MARK: - Stress test

/// A screen under each kind of stress, and what breaks. Pointing at a problem shows where it is.
struct StressTestSheet: View {
    let editor: Editor
    let id: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var results: [StressTest.Result] = []
    @State private var chosen: StressTest.Case?
    @State private var shots: [StressTest.Case: LayerShot] = [:]
    @State private var pointed: UUID?

    private var result: StressTest.Result? { results.first { $0.test == chosen } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetHeader("Stress Test", subtitle: subtitle)
            HStack(alignment: .top, spacing: DS.xl) {
                VStack(spacing: 10) {
                    LayerStage(shot: chosen.flatMap { shots[$0] }, mark: pointed.flatMap { result?.document.nodes[$0]?.aabb },
                               isDrawing: results.isEmpty || result?.skipped == nil, missing: result?.skipped ?? "")
                    Text(chosen?.detail ?? " ").font(.system(size: 12)).foregroundStyle(DS.secondary).lineLimit(1)
                }
                list.frame(width: 264)
            }
            .frame(height: 480)
            .padding(.horizontal, 20)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(.glassProminent).controlSize(.large)
            }
            .padding(20)
        }
        .frame(width: 820)
        .task {
            let doc = editor.document, id = id
            let found = await Task.detached(priority: .userInitiated) { StressTest.run(id, in: doc) }.value
            results = found
            chosen = (found.first { !$0.issues.isEmpty } ?? found.first { $0.skipped == nil } ?? found.first)?.test
        }
        .task(id: chosen) {
            guard let r = result, r.skipped == nil, shots[r.test] == nil else { return }
            let shot = await LayerPicture.draw(id, r.document, max: 1200)
            if !Task.isCancelled { shots[r.test] = shot }
        }
    }

    private var subtitle: String {
        let name = editor.document.nodes[id]?.name ?? "", broken = results.count { !$0.issues.isEmpty }
        return results.isEmpty ? name : name + (broken == 0 ? " holds up" : " breaks in \(broken) of \(results.count { $0.skipped == nil })")
    }

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(results) { r in
                    TestRow(result: r, isSelected: r.test == chosen) { chosen = r.test; pointed = nil }
                    if r.test == chosen {
                        ForEach(Array(r.issues.prefix(30).enumerated()), id: \.offset) { _, issue in
                            IssueRow(name: r.document.nodes[issue.id]?.name ?? "", message: Self.plain(issue.message)) { inside in
                                if inside { pointed = issue.id } else if pointed == issue.id { pointed = nil }
                            } action: { dismiss(); editor.reveal(issue.id) }
                        }
                        if r.issues.count > 30 { Text("and \(r.issues.count - 30) more").font(DS.captionFont).foregroundStyle(DS.tertiary).padding(.leading, 30) }
                    }
                }
            }
            .padding(DS.xs)
        }
        .scrollIndicators(.never)
        .frame(maxHeight: .infinity)
        .sheetTray()
    }

    /// Without the advice after the semicolon, which is for agents.
    private static func plain(_ message: String) -> String {
        let said = message.prefix { $0 != ";" }
        return said.prefix(1).uppercased() + said.dropFirst()
    }

    private struct TestRow: View {
        let result: StressTest.Result, isSelected: Bool
        let action: () -> Void
        @State private var hovering = false
        var body: some View {
            Button(action: action) {
                HStack(spacing: DS.md) {
                    Image(icon: result.skipped != nil ? "minus" : result.issues.isEmpty ? "checkmark" : "exclamationmark")
                        .font(.system(size: 10, weight: .bold)).foregroundStyle(result.issues.isEmpty ? DS.tertiary : Color.primary).frame(width: 14)
                    Text(result.test.title).font(.system(size: 12, weight: .medium)).foregroundStyle(result.skipped == nil ? Color.primary : DS.secondary).lineLimit(1)
                    Spacer(minLength: 0)
                    Text(result.skipped != nil ? "Skipped" : result.issues.isEmpty ? "Holds up" : "\(result.issues.count)")
                        .font(.system(size: 11).monospacedDigit()).foregroundStyle(DS.secondary)
                }
                .padding(.horizontal, DS.md).frame(height: 32)
                .rowFill(selected: isSelected, hovering: hovering).contentShape(Rectangle())
            }
            .buttonStyle(.plain).onHover { hovering = $0 }
        }
    }

    private struct IssueRow: View {
        let name: String, message: String
        let onHover: (Bool) -> Void
        let action: () -> Void
        @State private var hovering = false
        var body: some View {
            Button(action: action) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                    Text(message).font(.system(size: 11)).foregroundStyle(DS.secondary).multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, DS.sm).padding(.trailing, DS.md).padding(.leading, 30)
                .rowFill(hovering: hovering).contentShape(Rectangle())
            }
            .buttonStyle(.plain).onHover { hovering = $0; onHover($0) }.help("Show on the canvas")
        }
    }
}

extension Editor {
    /// Selects a layer and brings it into view.
    func reveal(_ id: UUID) {
        guard let page = document.pageIndex(containing: id) else { return }
        selectPage(document.pages[page].id)
        selection = [id]
        zoomToSelection()
    }
}

// MARK: - Inspector

/// What every agent reads first.
struct BriefSection: View {
    let editor: Editor
    var body: some View {
        let _ = editor.contentVersion
        InspectorSection("Brief") {
            NoteField(text: editor.document.brief ?? "", prompt: "Who it’s for, the tone, rules to keep. Agents read this first.", lines: 3...12) { t in
                editor.perform("Edit Brief", structure: false) { $0.brief = t.isEmpty ? nil : t }
            }
        }
    }
}

/// When to use a component, and the source it is built from.
struct ComponentNotesSection: View {
    let editor: Editor
    var body: some View {
        let _ = editor.contentVersion
        if editor.selection.count == 1, let id = editor.selection.first, let n = editor.document.nodes[id], n.isMainComponent || n.isVariantSet, !n.isInstanceLayer {
            InspectorSection("Usage") {
                VStack(spacing: DS.rowGap) {
                    NoteField(text: n.usageNote ?? "", prompt: "When to use it, and when not", lines: 1...8) { t in
                        editor.update([id], key: "", name: "Edit Usage Note") { $0.usageNote = t.isEmpty ? nil : t }
                    }
                    NoteField(text: n.codeLink?.path ?? "", prompt: "Source file, e.g. src/Button.tsx", lines: 1...2) { t in
                        editor.update([id], key: "", name: "Edit Source") { $0.codeLink = t.isEmpty ? nil : CodeLink(path: t, symbol: $0.codeLink?.symbol) }
                    }
                }
            }
            .id(id)
        }
    }
}

/// A field for a sentence or more, saved when it loses focus.
struct NoteField: View {
    let text: String
    let prompt: String
    var lines: ClosedRange<Int>
    let save: (String) -> Void
    @State private var value = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(prompt, text: $value, axis: .vertical)
            .textFieldStyle(.plain).font(DS.bodyFont).lineLimit(lines)
            .focused($focused)
            .onExitCommand { value = text; focused = false }
            .padding(.horizontal, DS.md).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: DS.fieldRadius, style: .continuous).fill(DS.fieldFill))
            .overlay(RoundedRectangle(cornerRadius: DS.fieldRadius, style: .continuous).strokeBorder(focused ? Color.accentColor : .clear, lineWidth: 1))
            .onAppear { value = text }
            .onChange(of: text) { if !focused { value = text } }
            .onChange(of: focused) { if !focused { commit() } }
            .onDisappear { commit() }
    }

    private func commit() {
        let t = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if t != text { save(t) }
    }
}

/// For an option: keep it or not.
struct OptionSection: View {
    let editor: Editor
    var body: some View {
        let _ = editor.contentVersion
        if let id = editor.selectedOption, let o = Exploration.original(of: id, in: editor.document) {
            InspectorSection("Option") {
                VStack(alignment: .leading, spacing: DS.rowGap) {
                    Text("An alternative to \(editor.document.nodes[o]?.name ?? "")").font(DS.bodyFont).foregroundStyle(DS.secondary).lineLimit(1)
                    Columns(count: 2) {
                        Button("Keep") { editor.keepSelectedOption() }.buttonStyle(PanelButtonStyle(isProminent: true)).help("Put it in the original’s place and remove the other options")
                        Button("Discard") { editor.deleteSelection() }.buttonStyle(PanelButtonStyle())
                    }
                }
            }
        }
    }
}

/// Offers to repeat the change just made on the layers like it.
struct SimilarSection: View {
    let editor: Editor
    @State private var found: (version: Int, count: Int)?

    var body: some View {
        let version = editor.contentVersion
        VStack(spacing: 0) {
            if let found, found.version == version, found.count > 0 {
                Button("Apply Change to \(found.count) Similar") { editor.applyLastChangeToSimilar() }
                    .buttonStyle(PanelButtonStyle())
                    .padding(.horizontal, DS.gutter).padding(.top, DS.lg)
            }
        }
        .task(id: version) {
            // Once the user pauses, and never in the way of a drag.
            guard (try? await Task.sleep(for: .milliseconds(500))) != nil, !editor.isInGesture, !editor.recentDocuments.isEmpty else { return }
            let doc = editor.document, history = editor.recentDocuments, near = editor.selection
            let count = await Task.detached(priority: .utility) { Editor.similar(in: doc, history: history, near: near)?.changed.count ?? 0 }.value
            if !Task.isCancelled { found = (version, count) }
        }
    }
}
