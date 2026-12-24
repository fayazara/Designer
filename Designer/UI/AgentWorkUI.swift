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

/// Says at the top of the canvas that a proposal is waiting.
struct DraftBar: View {
    let editor: Editor

    var body: some View {
        ZStack {
            if let draft = editor.readyDrafts.first, !editor.chrome.isUIHidden {
                let more = editor.readyDrafts.count - 1
                HStack(spacing: DS.lg) {
                    HStack(spacing: DS.md) {
                        AgentLogo(agent: draft.agentName)
                        Text("\(draft.agentName) proposes “\(draft.name)”\(more > 0 ? " and \(more) more" : "")").font(DS.bodyFont.weight(.medium)).lineLimit(1)
                    }
                    Button("Review") { editor.reviewingDraft = draft }.controlSize(.small)
                }
                .padding(.leading, DS.xl).padding(.trailing, DS.md).padding(.vertical, DS.sm)
                .glassEffect(.regular, in: .capsule)
                .frame(maxWidth: 480)
                .padding(.top, DS.lg)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.22), value: editor.readyDrafts.map(\.id))
    }
}

struct DraftReviewSheet: View {
    let editor: Editor
    let draft: AgentDraft
    @Environment(\.dismiss) private var dismiss
    @State private var roots: [UUID] = []
    @State private var index = 0
    @State private var before: CGImage?
    @State private var after: CGImage?
    @State private var isDrawing = true
    @State private var changes: [AgentChange] = []
    @State private var said = ""
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: DS.xs) {
                    HStack(spacing: DS.md) {
                        AgentLogo(agent: draft.agentName).help("Proposed by \(draft.agentName)")
                        Text(draft.name).font(.headline)
                    }
                    Text(draft.note ?? "Proposed by \(draft.agentName)").font(DS.bodyFont).foregroundStyle(DS.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if roots.count > 1 {
                    HStack(spacing: DS.xs) {
                        IconButton(symbol: "chevron.left", help: "Previous") { index = max(0, index - 1) }.disabled(index == 0)
                        Text("\(index + 1) of \(roots.count)").font(DS.captionFont.monospacedDigit()).foregroundStyle(DS.secondary)
                        IconButton(symbol: "chevron.right", help: "Next") { index = min(roots.count - 1, index + 1) }.disabled(index == roots.count - 1)
                    }
                }
            }
            .padding(DS.xl)
            Divider()
            HStack(spacing: DS.xl) {
                side("Before", before, missing: "Not there yet")
                side("After", after, missing: "Removed")
            }
            .padding(DS.xl)
            .frame(maxHeight: .infinity)
            .background(DS.fieldFill)
            Divider()
            changeList
            Divider()
            HStack(spacing: DS.md) {
                TextField("What should be different?", text: $said).textFieldStyle(.roundedBorder).onSubmit(ask)
                Button("Ask for Changes", action: ask).disabled(said.trimmingCharacters(in: .whitespaces).isEmpty)
                Spacer(minLength: DS.xl)
                Button("Discard") { editor.rejectDraft(draft, reason: said); dismiss() }
                Button("Accept", action: accept).keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
            .padding(DS.lg)
        }
        .frame(width: 960, height: 660)
        .onExitCommand { dismiss() }
        .alert("Couldn’t accept the draft", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {} message: { Text(problem ?? "") }
        .onAppear {
            draft.follow(editor)
            roots = draft.changedRoots
            changes = draft.changes
        }
        .task(id: [index, roots.count]) { await draw() }
    }

    private func side(_ title: String, _ image: CGImage?, missing: String) -> some View {
        VStack(spacing: DS.md) {
            Text(title).font(DS.labelFont).foregroundStyle(DS.secondary)
            ZStack {
                if let image {
                    Image(decorative: image, scale: 2).resizable().scaledToFit()
                        .frame(maxWidth: CGFloat(image.width) / 2, maxHeight: CGFloat(image.height) / 2)
                } else if isDrawing { ProgressView().controlSize(.small) } else {
                    Text(roots.isEmpty ? "Nothing on the canvas changes" : missing).font(DS.bodyFont).foregroundStyle(DS.tertiary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var changeList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.xs) {
                ForEach(changes.prefix(100), id: \.id) { c in
                    HStack(alignment: .firstTextBaseline, spacing: DS.md) {
                        Text(c.name).font(DS.bodyFont).lineLimit(1)
                        Text(c.kind == .changed ? Self.words(c.properties.keys) : c.kind.rawValue)
                            .font(DS.captionFont).foregroundStyle(DS.secondary).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                }
                if changes.count > 100 { Text("and \(changes.count - 100) more").font(DS.captionFont).foregroundStyle(DS.tertiary) }
            }
            .padding(.horizontal, DS.xl).padding(.vertical, DS.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: 96)
    }

    /// "textStyle" → "text style"
    private static func words(_ keys: Dictionary<String, (from: JSONValue, to: JSONValue)>.Keys) -> String {
        keys.sorted().map { $0.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression).lowercased() }.joined(separator: ", ")
    }

    private func ask() {
        guard !said.trimmingCharacters(in: .whitespaces).isEmpty else { return }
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

    private func draw() async {
        before = nil; after = nil; isDrawing = true
        guard roots.indices.contains(index) else { isDrawing = false; return }
        let id = roots[index], old = draft.base, new = draft.document
        async let a = LayerPicture.draw(id, old, max: 1200)
        async let b = LayerPicture.draw(id, new, max: 1200)
        let (x, y) = await (a, b)
        guard !Task.isCancelled else { return }
        before = x; after = y; isDrawing = false
    }
}

/// Pictures of layers for sheets, drawn away from the main thread.
nonisolated enum LayerPicture {
    static func draw(_ id: UUID, _ doc: DesignDocument, max side: Double) async -> CGImage? {
        await Task.detached(priority: .userInitiated) {
            guard doc.nodes.contains(id), let b = Exporter.bounds([id], in: doc), b.width > 0, b.height > 0 else { return nil }
            let page = doc.pageIndex(containing: id).map { doc.pages[$0].background }
            return Exporter.image(ids: [id], document: doc, scale: Swift.min(2, side / Swift.max(b.width, b.height)), background: page)
        }.value
    }
}

// MARK: - Stress test

struct StressTestSheet: View {
    let editor: Editor
    let id: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var broken: [(result: StressTest.Result, picture: CGImage?)] = []
    @State private var fine: [String] = []
    @State private var skipped: [StressTest.Result] = []
    @State private var isRunning = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: DS.xs) {
                Text("Stress Test").font(.headline)
                Text(editor.document.nodes[id]?.name ?? "").font(DS.bodyFont).foregroundStyle(DS.secondary)
            }
            .padding(DS.xl)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: DS.xxl) {
                    ForEach(broken, id: \.result.id) { item in
                        HStack(alignment: .top, spacing: DS.xl) {
                            Group {
                                if let p = item.picture { Image(decorative: p, scale: 2).resizable().scaledToFit() } else { Color.clear }
                            }
                            .padding(DS.md)
                            .frame(width: 240, height: 240)
                            .background(RoundedRectangle(cornerRadius: DS.radiusMD, style: .continuous).fill(DS.fieldFill))
                            VStack(alignment: .leading, spacing: DS.sm) {
                                Text(item.result.test.title).font(DS.sectionFont)
                                Text(item.result.test.detail).font(DS.captionFont).foregroundStyle(DS.secondary)
                                ForEach(Array(item.result.issues.prefix(8).enumerated()), id: \.offset) { _, issue in
                                    Button { dismiss(); editor.reveal(issue.id) } label: {
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(item.result.document.nodes[issue.id]?.name ?? "").font(DS.bodyFont).lineLimit(1)
                                            Text(issue.message.prefix(1).uppercased() + issue.message.dropFirst()).font(DS.captionFont).foregroundStyle(DS.secondary).multilineTextAlignment(.leading)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                                if item.result.issues.count > 8 { Text("and \(item.result.issues.count - 8) more").font(DS.captionFont).foregroundStyle(DS.tertiary) }
                            }
                        }
                    }
                    if !isRunning {
                        VStack(alignment: .leading, spacing: DS.xs) {
                            if !fine.isEmpty { Text("Holds up: \(fine.joined(separator: ", "))").font(DS.bodyFont) }
                            ForEach(skipped) { Text("\($0.test.title): \($0.skipped ?? "")").font(DS.captionFont).foregroundStyle(DS.secondary) }
                        }
                    }
                }
                .padding(DS.xl)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .overlay { if isRunning { ProgressView().controlSize(.small) } }
            Divider()
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }.padding(DS.lg)
        }
        .frame(width: 640, height: 600)
        .task {
            let doc = editor.document, id = id
            let results = await Task.detached(priority: .userInitiated) { StressTest.run(id, in: doc) }.value
            for r in results where !r.issues.isEmpty { broken.append((r, await LayerPicture.draw(id, r.document, max: 960))) }
            fine = results.filter { $0.issues.isEmpty && $0.skipped == nil }.map(\.test.title)
            skipped = results.filter { $0.skipped != nil }
            isRunning = false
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
                        Button("Keep") { editor.keepSelectedOption() }.buttonStyle(PanelButtonStyle()).help("Put it in the original’s place and remove the other options")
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
