import AppKit
import SwiftUI

// MARK: - Menu

struct VersionHistoryCommands: Commands {
    @FocusedValue(\.editor) private var editor

    var body: some Commands {
        CommandGroup(after: .saveItem) {
            Divider()
            Button("Save to Version History…") { editor?.versionHistory.isNamingNewVersion = true }
                .keyboardShortcut("s", modifiers: [.command, .option])
                .disabled(editor == nil)
            Button("Show Version History") { editor?.versionHistory.isPresented = true }
                .disabled(editor == nil)
        }
    }
}

// MARK: - Hooking a document window up

extension View {
    /// Starts the history's checkpoint timer with the window and hosts the history sheet and the
    /// "Save to Version History" prompt.
    func versionHistorySupport(_ editor: Editor) -> some View {
        modifier(VersionHistoryModifier(editor: editor))
    }
}

private struct VersionHistoryModifier: ViewModifier {
    let editor: Editor
    @State private var name = ""

    func body(content: Content) -> some View {
        @Bindable var history = editor.versionHistory
        content
            .background(WindowReader { history.window = $0 })
            .onAppear { history.start() }
            .onDisappear { history.stop() }
            .sheet(isPresented: $history.isPresented) { VersionHistoryView(history: history) }
            .alert("Save to Version History", isPresented: $history.isNamingNewVersion) {
                TextField("Version name", text: $name)
                Button("Save") { history.saveNamedVersion(name); name = "" }
                Button("Cancel", role: .cancel) { name = "" }
            } message: {
                Text("Name this version so it is easy to find later. Named versions are never removed automatically.")
            }
    }
}

private struct WindowReader: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    final class Probe: NSView {
        var onWindow: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() { onWindow?(window) }
    }

    func makeNSView(context: Context) -> Probe {
        let v = Probe()
        v.onWindow = onWindow
        return v
    }

    func updateNSView(_ view: Probe, context: Context) { view.onWindow = onWindow }
}

// MARK: - Panel

struct VersionHistoryView: View {
    @Bindable var history: VersionHistory
    @Environment(\.dismiss) private var dismiss
    @State private var renaming: UUID?
    @State private var renameText = ""
    @State private var deleting: UUID?

    var body: some View {
        HStack(spacing: 0) {
            list
                .frame(width: 270)
            Divider()
            detail
        }
        .frame(width: 780, height: 520)
        .task { await history.refresh() }
        .alert("Rename Version", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Version name", text: $renameText)
            Button("Rename") { if let id = renaming { history.rename(id, to: renameText) }; renaming = nil }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .confirmationDialog("Delete this version?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) { if let id = deleting { history.delete(id) }; deleting = nil }
        } message: {
            Text("This can’t be undone.")
        }
    }

    // MARK: List

    private var list: some View {
        VStack(spacing: 0) {
            if history.entries.isEmpty {
                VStack(spacing: DS.sm) {
                    Text("No Versions Yet").font(DS.sectionFont)
                    Text("Versions are saved automatically as you work. Use File ▸ Save to Version History to name one.")
                        .font(DS.bodyFont)
                        .foregroundStyle(DS.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(DS.xl)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: $history.selectedID) {
                    ForEach(history.groups) { group in
                        Section(Self.title(for: group.day)) {
                            ForEach(group.entries) { entry in
                                row(entry).tag(entry.id)
                                    .contextMenu {
                                        Button("Rename…") { beginRename(entry) }
                                        Button("Delete…", role: .destructive) { deleting = entry.id }
                                    }
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
            }
            Divider()
            HStack {
                Button("Name Current Version…") { history.isNamingNewVersion = true }
                    .controlSize(.small)
                Spacer()
            }
            .padding(DS.md)
        }
    }

    private func row(_ entry: VersionEntry) -> some View {
        let time = entry.date.formatted(date: .omitted, time: .shortened)
        return VStack(alignment: .leading, spacing: 1) {
            Text(entry.name ?? time)
                .font(entry.isNamed ? DS.rowFont.weight(.medium) : DS.rowFont)
                .lineLimit(1)
            Text(entry.isNamed ? "\(time) · Named" : "\(time) · \(entry.kind == .save ? "Saved" : "Automatic")")
                .font(DS.captionFont)
                .foregroundStyle(DS.secondary)
        }
        .padding(.vertical, 1)
    }

    static func title(for day: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(day) { return "Today" }
        if cal.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(date: .complete, time: .omitted)
    }

    private func beginRename(_ entry: VersionEntry) {
        renameText = entry.name ?? ""
        renaming = entry.id
    }

    // MARK: Detail

    private var detail: some View {
        VStack(spacing: 0) {
            ZStack {
                Rectangle().fill(DS.fieldFill)
                if let image = history.preview {
                    Image(decorative: image, scale: 2)
                        .resizable()
                        .scaledToFit()
                        .padding(DS.xl)
                } else if history.isLoadingPreview {
                    ProgressView().controlSize(.small)
                } else if history.selectedEntry != nil {
                    Text("Nothing to preview").font(DS.bodyFont).foregroundStyle(DS.secondary)
                } else {
                    Text("Select a version to preview it.").font(DS.bodyFont).foregroundStyle(DS.secondary)
                }
            }
            Divider()
            footer
        }
    }

    private var footer: some View {
        HStack(spacing: DS.md) {
            if let entry = history.selectedEntry {
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.name ?? entry.date.formatted(date: .abbreviated, time: .shortened))
                        .font(DS.sectionFont).lineLimit(1)
                    Text("\(entry.nodeCount) layers · \(entry.date.formatted(date: .abbreviated, time: .shortened))")
                        .font(DS.captionFont).foregroundStyle(DS.secondary)
                }
                Spacer()
                Button("Rename…") { beginRename(entry) }
                Button("Delete…") { deleting = entry.id }
                Button("Duplicate…") { Task { await history.duplicateAsNewDocument(entry.id) } }
                    .help("Save this version as a new document")
                Button("Restore This Version") {
                    Task { if await history.restore(entry.id) { dismiss() } }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            } else {
                Spacer()
            }
            Button("Done") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .controlSize(.regular)
        .padding(DS.lg)
    }
}
