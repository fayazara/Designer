import AppKit
import SwiftUI

// MARK: - Menu

struct LibraryCommands: Commands {
    @FocusedValue(\.editor) private var editor

    var body: some Commands {
        CommandGroup(after: .saveItem) {
            Divider()
            Button("Publish Library…") { editor?.sharedLibraries.beginPublish() }
                .disabled(editor == nil)
            Button("Libraries…") { editor?.sharedLibraries.isLibrariesPresented = true }
                .disabled(editor == nil)
        }
    }
}

// MARK: - Hooking a document window up

extension View {
    /// Hosts the library sheets (publish, libraries, review updates) and keeps the catalog fresh.
    func librarySupport(_ editor: Editor) -> some View {
        modifier(LibrarySupportModifier(editor: editor))
    }
}

private struct LibrarySupportModifier: ViewModifier {
    let editor: Editor

    func body(content: Content) -> some View {
        @Bindable var c = editor.sharedLibraries
        content
            .task { await c.start() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                Task { await c.catalog.refresh() }
            }
            .sheet(isPresented: $c.isPublishPresented) { PublishLibrarySheet(editor: editor) }
            .sheet(isPresented: $c.isLibrariesPresented) { LibrariesSheet(editor: editor) }
            .sheet(isPresented: $c.isReviewPresented) { LibraryUpdatesSheet(editor: editor) }
    }
}

// MARK: - Shared pieces

private struct SheetFooter<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: DS.md) { content() }.controlSize(.regular).padding(DS.lg)
        }
    }
}

private struct ChangeRow: View {
    let name: String
    let kind: LibraryChange.Kind
    let isStyle: Bool

    var body: some View {
        HStack(spacing: DS.md) {
            Image(icon: isStyle ? "circle.grid.2x2" : "diamond.fill").font(.system(size: 9.5)).foregroundStyle(DS.secondary).frame(width: 16)
            Text(name).font(DS.rowFont).lineLimit(1)
            Spacer()
            Text(kind.rawValue.capitalized).font(DS.captionFont).foregroundStyle(DS.secondary)
        }
        .frame(height: DS.rowHeight)
    }
}

// MARK: - Publish

private struct PublishLibrarySheet: View {
    @Bindable var editor: Editor
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var didPublish = false

    private var c: LibraryController { editor.sharedLibraries }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: DS.md) {
                Text("Publish Library").font(.headline)
                Text("Makes this document's components, component sets and styles available to your other documents.")
                    .font(DS.bodyFont).foregroundStyle(DS.secondary)
                TextField("Library name", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: name) { _, v in c.refreshPreview(name: v) }
            }
            .padding(DS.lg)
            Divider()
            changes
            SheetFooter {
                if let error = c.lastError { Text(error).font(DS.captionFont).foregroundStyle(.red).lineLimit(2) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(didPublish ? "Published" : "Publish") {
                    Task { if await c.publish(name: name) { didPublish = true; dismiss() } }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!c.canPublish || c.isPublishing)
            }
        }
        .frame(width: 460, height: 420)
        .onAppear { name = c.defaultName; c.refreshPreview(name: name) }
    }

    @ViewBuilder private var changes: some View {
        if let p = c.preview {
            let previous = c.catalog.manifest(editor.document.documentID)
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(previous == nil ? "First version" : "Version \(previous!.version) → \(p.manifest.version)").font(DS.sectionFont)
                    Spacer()
                    Text("\(p.manifest.listedComponents.count) components · \(p.manifest.styles.colors.count + p.manifest.styles.texts.count + p.manifest.styles.effects.count) styles")
                        .font(DS.captionFont).foregroundStyle(DS.secondary)
                }
                .padding(.horizontal, DS.lg).padding(.vertical, DS.md)
                if p.manifest.components.isEmpty && p.manifest.styles.isEmpty {
                    placeholder("Nothing to publish yet. Create a component (⌥⌘K) or a style first.")
                } else if p.manifest.changes.isEmpty {
                    placeholder("No changes since version \(previous?.version ?? 0).")
                } else {
                    List {
                        ForEach(grouped(p.manifest.changes), id: \.0) { title, rows in
                            Section(title) { ForEach(rows) { ChangeRow(name: $0.name, kind: $0.kind, isStyle: $0.isStyle) } }
                        }
                    }
                    .listStyle(.inset)
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        } else {
            Spacer()
        }
    }

    private func placeholder(_ text: String) -> some View {
        Text(text).font(DS.bodyFont).foregroundStyle(DS.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func grouped(_ changes: [LibraryChange]) -> [(String, [LibraryChange])] {
        [("Components", changes.filter { !$0.isStyle }), ("Styles", changes.filter(\.isStyle))].filter { !$0.1.isEmpty }
    }
}

// MARK: - Libraries

private struct LibrariesSheet: View {
    @Bindable var editor: Editor
    @Environment(\.dismiss) private var dismiss

    private var c: LibraryController { editor.sharedLibraries }

    var body: some View {
        let _ = editor.structureVersion
        let catalog = c.catalog
        let use = editor.document.libraryUse
        // Published libraries first, then ones this document knows that can't be found.
        let available = catalog.libraries.filter { $0.id != editor.document.documentID }
        let missing = use.libraries.filter { sub in !available.contains { $0.id == sub.id } }
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: DS.xs) {
                Text("Libraries").font(.headline)
                Text("Enable a library to use its components and styles in this document.")
                    .font(DS.bodyFont).foregroundStyle(DS.secondary)
            }
            .padding(DS.lg)
            Divider()
            if available.isEmpty && missing.isEmpty {
                Text("No libraries yet. Publish one from a document with File ▸ Publish Library…, or add a library file.")
                    .font(DS.bodyFont).foregroundStyle(DS.secondary).multilineTextAlignment(.center)
                    .padding(DS.xl).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(available) { info in
                        LibraryRow(editor: editor, name: info.name, subtitle: subtitle(info.manifest, use: use, external: info.isExternal),
                                   isOn: use.subscription(info.id)?.isEnabled == true, available: true) { on in editor.setLibrary(info.id, enabled: on) }
                    }
                    ForEach(missing) { sub in
                        LibraryRow(editor: editor, name: sub.name, subtitle: "Not available — copies in this document keep working",
                                   isOn: sub.isEnabled, available: false) { on in
                            if !on { editor.setLibrary(sub.id, enabled: false) }
                        }
                        .contextMenu { if !sub.isEnabled { Button("Remove from Document") { editor.forgetLibrary(sub.id) } } }
                    }
                }
                .listStyle(.inset)
            }
            SheetFooter {
                Button("Add Library File…") { c.chooseLibraryFile() }
                if let error = c.lastError { Text(error).font(DS.captionFont).foregroundStyle(.red).lineLimit(2) }
                Spacer()
                let pending = editor.pendingLibraryUpdates
                if !pending.isEmpty {
                    Button("Review Updates (\(pending.count))…") { dismiss(); c.isReviewPresented = true }
                }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 460, height: 400)
        .task { await c.catalog.refresh() }
    }

    private func subtitle(_ m: LibraryManifest, use: LibraryUsage, external: Bool) -> String {
        var parts = ["Version \(m.version)", "\(m.listedComponents.count) components"]
        let styles = m.styles.colors.count + m.styles.texts.count + m.styles.effects.count
        if styles > 0 { parts.append("\(styles) styles") }
        if external { parts.append("From file") }
        if let sub = use.subscription(m.id), sub.isEnabled, sub.version < m.version { parts.append("Update available") }
        return parts.joined(separator: " · ")
    }
}

private struct LibraryRow: View {
    let editor: Editor
    let name: String
    let subtitle: String
    let isOn: Bool
    let available: Bool
    let onToggle: (Bool) -> Void

    var body: some View {
        HStack(spacing: DS.md) {
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(DS.rowFont.weight(.medium)).lineLimit(1)
                Text(subtitle).font(DS.captionFont).foregroundStyle(DS.secondary).lineLimit(1)
            }
            Spacer()
            Toggle("", isOn: Binding(get: { isOn }, set: onToggle)).toggleStyle(.switch).controlSize(.small).labelsHidden()
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Updates

private struct LibraryUpdatesSheet: View {
    @Bindable var editor: Editor
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let pending = editor.pendingLibraryUpdates
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: DS.xs) {
                Text("Library Updates").font(.headline)
                Text("Accepting an update refreshes the copies in this document. Instances keep their overrides.")
                    .font(DS.bodyFont).foregroundStyle(DS.secondary)
            }
            .padding(DS.lg)
            Divider()
            if pending.isEmpty {
                Text("Everything is up to date.").font(DS.bodyFont).foregroundStyle(DS.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(libraryIDs(pending), id: \.self) { lib in
                        Section(editor.libraryName(lib)) {
                            ForEach(pending.filter { $0.libraryID == lib }) { u in
                                HStack(spacing: DS.md) {
                                    ChangeRow(name: u.name, kind: u.kind, isStyle: u.isStyle)
                                    Button("Accept") { editor.acceptLibraryUpdates([u], name: "Accept Library Update") }
                                        .controlSize(.small)
                                }
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
            SheetFooter {
                Spacer()
                Button("Update All") { editor.updateAllLibraries() }
                    .disabled(pending.isEmpty)
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .frame(width: 460, height: 400)
    }

    private func libraryIDs(_ list: [LibraryUpdate]) -> [UUID] {
        var seen: [UUID] = []
        for u in list where !seen.contains(u.libraryID) { seen.append(u.libraryID) }
        return seen
    }
}

// MARK: - Components list

/// "Library updates available": a quiet row that opens the review sheet.
struct LibraryUpdatesBanner: View {
    @Bindable var editor: Editor
    @State private var hovering = false

    var body: some View {
        let count = editor.pendingLibraryUpdates.count
        if count > 0 {
            Button { editor.sharedLibraries.isReviewPresented = true } label: {
                HStack(spacing: DS.md) {
                    Image(icon: "arrow.triangle.2.circlepath").font(.system(size: 10)).foregroundStyle(DS.secondary).frame(width: 16)
                    Text("Library updates available").font(DS.bodyFont)
                    Spacer()
                    Text("\(count)").font(DS.captionFont).foregroundStyle(DS.tertiary).monospacedDigit()
                }
                .padding(.horizontal, DS.md)
                .frame(height: DS.rowHeight)
                .background(RoundedRectangle(cornerRadius: DS.radiusSM, style: .continuous).fill(hovering ? DS.hoverFill : DS.fieldFill))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .padding(.horizontal, DS.md)
            .help("Review changes in your enabled libraries")
        }
    }
}

/// Enabled libraries' components, one section per library, under the document's own.
struct LibraryComponentSections: View {
    @Bindable var editor: Editor

    var body: some View {
        ForEach(editor.librarySections) { section in
            VStack(spacing: 1) {
                HStack(spacing: DS.sm) {
                    Text(section.name).font(DS.captionFont.weight(.semibold)).foregroundStyle(DS.tertiary).lineLimit(1)
                    if !section.isAvailable {
                        Image(systemName: "exclamationmark.triangle").font(.system(size: 9)).foregroundStyle(DS.tertiary)
                            .help("This library can't be found. Copies in this document keep working.")
                    }
                    Spacer()
                }
                .padding(.leading, DS.md + 2).frame(height: 24)
                if section.components.isEmpty {
                    Text("No components").font(DS.bodyFont).foregroundStyle(DS.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, DS.md + 2).frame(height: DS.rowHeight)
                }
                ForEach(section.components) { row in
                    LibraryComponentRowView(editor: editor, library: section.id, row: row)
                }
            }
            .padding(.horizontal, DS.md)
        }
    }
}

private struct LibraryComponentRowView: View {
    @Bindable var editor: Editor
    let library: UUID
    let row: LibraryComponentRow
    @State private var hovering = false

    var body: some View {
        HStack(spacing: DS.md) {
            Image(icon: "diamond.fill").font(.system(size: 9.5)).foregroundStyle(DS.secondary).frame(width: 16)
            Text(row.name).font(DS.rowFont).lineLimit(1)
            Spacer()
            if row.isSet { Text("Set").font(DS.captionFont).foregroundStyle(DS.tertiary) }
        }
        .padding(.horizontal, DS.md)
        .frame(height: DS.rowHeight)
        .background(RoundedRectangle(cornerRadius: DS.radiusSM, style: .continuous).fill(hovering ? DS.hoverFill : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { if editor.insertLibraryComponent(library: library, component: row.id) != nil { editor.onFocusCanvas?() } }
        .help("Insert an instance of \(row.name)")
    }
}

/// In the instance inspector: where the component comes from, and a warning when it can't be refreshed.
struct LibraryInstanceNote: View {
    @Bindable var editor: Editor
    let main: UUID

    var body: some View {
        if let origin = editor.libraryOrigin(ofMain: main) {
            HStack(alignment: .firstTextBaseline, spacing: DS.sm) {
                Image(systemName: origin.status == .available ? "books.vertical" : "exclamationmark.triangle")
                    .font(.system(size: 10)).foregroundStyle(DS.secondary)
                Text(text(origin)).font(DS.captionFont).foregroundStyle(DS.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func text(_ o: (library: String, status: LibraryItemStatus)) -> String {
        switch o.status {
        case .available: "From \(o.library)"
        case .unavailable: "From \(o.library) — library not available, using the copy in this document"
        case .removed: "Missing from \(o.library) — using the copy in this document"
        }
    }
}

/// A quiet entry to the Libraries sheet at the end of the Components list.
struct LibrariesButton: View {
    @Bindable var editor: Editor
    @State private var hovering = false

    var body: some View {
        Button { editor.sharedLibraries.isLibrariesPresented = true } label: {
            HStack(spacing: DS.md) {
                Image(systemName: "books.vertical").font(.system(size: 10)).foregroundStyle(DS.secondary).frame(width: 16)
                Text("Libraries…").font(DS.bodyFont).foregroundStyle(DS.secondary)
                Spacer()
            }
            .padding(.horizontal, DS.md)
            .frame(height: DS.rowHeight)
            .background(RoundedRectangle(cornerRadius: DS.radiusSM, style: .continuous).fill(hovering ? DS.hoverFill : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .padding(.horizontal, DS.md)
    }
}
