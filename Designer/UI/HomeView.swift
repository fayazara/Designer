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

/// Where Designer opens: every design in ~/Documents/Designer as a card with a preview,
/// most recently edited first.
struct HomeView: View {
    @State private var library = DesignsLibrary.shared
    @State private var scrollPosition = ScrollPosition(edge: .top)
    @State private var query = ""
    @State private var selection: URL?
    @State private var renaming: DesignsLibrary.Item?
    @State private var newName = ""
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    private var shown: [DesignsLibrary.Item] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? library.items : library.items.filter { $0.name.localizedStandardContains(q) }
    }

    var body: some View {
        Group {
            if library.didLoad && library.items.isEmpty && library.imports.isEmpty {
                ContentUnavailableView {
                    Label("No designs yet", systemImage: "square.on.square")
                } description: {
                    Text("Designs are saved in Documents ▸ Designer as you work.")
                } actions: {
                    Button("New Design") { newDesign() }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                grid
            }
        }
        .frame(minWidth: 640, minHeight: 420)
        .background(Color(nsColor: .windowBackgroundColor))
        .navigationTitle("Designer")
        .searchable(text: $query, placement: .toolbar, prompt: "Search designs")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { DesignsFolder.reveal() } label: {
                    Label("Show in Finder", systemImage: "folder")
                }
                .help("Show the Designer folder in Finder")
                Button { FigmaImport.chooseAndOpen() } label: {
                    Label("Import Figma File", systemImage: "square.and.arrow.down")
                }
                .help("Import a Figma file (.fig)")
                Button { newDesign() } label: {
                    Label("New Design", systemImage: "plus")
                }
                .help("New Design (⌘N)")
            }
        }
        .onAppear {
            HomeWindow.openAction = openWindow
            library.start()
        }
        .onDisappear { library.pause() }
        .alert("Rename Design", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") {
                if let item = renaming { library.rename(item, to: newName) }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
    }

    private var grid: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                Text(query.isEmpty ? "Recently edited designs" : "Results")
                    .font(.system(size: 26, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                if shown.isEmpty && library.imports.isEmpty {
                    Text("No designs match “\(query)”.")
                        .font(.system(size: 13))
                        .foregroundStyle(DS.secondary)
                        .padding(.top, DS.md)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 240, maximum: 360), spacing: 32)], alignment: .leading, spacing: 36) {
                    ForEach(library.imports) { job in
                        ImportCard(job: job)
                    }
                    ForEach(shown) { item in
                        DesignCard(item: item, preview: library.previews[item.url], isSelected: selection == item.url)
                            .onTapGesture(count: 2) { open(item) }
                            .simultaneousGesture(TapGesture().onEnded { selection = item.url })
                            .contextMenu { menu(for: item) }
                    }
                }
            }
            .padding(.horizontal, 48)
            .padding(.top, 36)
            .padding(.bottom, 48)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollPosition($scrollPosition)
        .onChange(of: library.imports.count) { old, new in
            if new > old { scrollPosition.scrollTo(edge: .top) }
        }
        .contentShape(Rectangle())
        .onTapGesture { selection = nil }
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.return) {
            guard let url = selection, let item = library.items.first(where: { $0.url == url }) else { return .ignored }
            open(item)
            return .handled
        }
        .onDeleteCommand {
            guard let url = selection, let item = library.items.first(where: { $0.url == url }) else { return }
            library.moveToTrash(item)
            selection = nil
        }
    }

    @ViewBuilder
    private func menu(for item: DesignsLibrary.Item) -> some View {
        Button("Open") { open(item) }
        Divider()
        Button("Rename…") {
            newName = item.name
            renaming = item
        }
        Button("Duplicate") { library.duplicate(item) }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
        Divider()
        Button("Move to Trash", role: .destructive) { library.moveToTrash(item) }
    }

    /// Opening a design hands over to its window; Home comes back when the last design closes.
    private func open(_ item: DesignsLibrary.Item) {
        library.open(item)
        dismissWindow(id: HomeWindow.id)
    }

    private func newDesign() {
        library.newDesign()
        dismissWindow(id: HomeWindow.id)
    }
}

/// A design: its first page as a rounded tile, with the name and when it was last edited under it.
/// No card chrome; the preview is the object.
private struct DesignCard: View {
    let item: DesignsLibrary.Item
    let preview: NSImage?
    let isSelected: Bool
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(alignment: .leading, spacing: DS.lg) {
            Color(nsColor: .quaternarySystemFill)
                .aspectRatio(16 / 10, contentMode: .fit)
                .overlay {
                    if let preview {
                        Image(nsImage: preview)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fill)
                    }
                }
                .clipShape(shape)
                .overlay {
                    // A hairline keeps light previews off a light window; the selection ring sits outside it.
                    shape.strokeBorder(Color.primary.opacity(hovering ? 0.16 : 0.08), lineWidth: 1)
                }
                .overlay {
                    // Drawn 4pt outside the tile (2pt ring, 2pt gap) without changing the layout, with a
                    // radius that stays concentric with the tile's corners.
                    if isSelected {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(Color.accentColor, lineWidth: 2)
                            .padding(-4)
                    }
                }

            VStack(alignment: .leading, spacing: 3) {
                Text(item.name)
                    .font(.system(size: 14, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                TimelineView(.everyMinute) { context in
                    Text(Self.edited(item.modified, now: context.date))
                        .font(.system(size: 11.5))
                        .foregroundStyle(DS.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, DS.xs)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .help(item.url.path)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    /// "Edited just now", "Edited 3m ago", "Edited 2h ago", "Edited yesterday", then a date.
    static func edited(_ date: Date, now: Date) -> String {
        let seconds = now.timeIntervalSince(date)
        switch seconds {
        case ..<60: return "Edited just now"
        case ..<3600: return "Edited \(Int(seconds / 60))m ago"
        case ..<86_400: return "Edited \(Int(seconds / 3600))h ago"
        default:
            if Calendar.current.isDateInYesterday(date) { return "Edited yesterday" }
            if seconds < 7 * 86_400 { return "Edited \(Int(seconds / 86_400))d ago" }
            let sameYear = Calendar.current.isDate(date, equalTo: now, toGranularity: .year)
            return "Edited " + date.formatted(sameYear ? .dateTime.month(.abbreviated).day() : .dateTime.month(.abbreviated).day().year())
        }
    }
}

/// A quiet dot display in the same footprint as a finished preview. Only the
/// active job animates, so a batch of queued designs costs no animation frames.
private struct ImportCard: View {
    let job: DesignsLibrary.ImportJob
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let paused = reduceMotion || job.phase == .queued
        VStack(alignment: .leading, spacing: DS.lg) {
            Color(white: colorScheme == .dark ? 22 / 255 : 248 / 255)
                .aspectRatio(16 / 10, contentMode: .fit)
                .overlay {
                    ImportSweep(paused: paused)
                        .opacity(job.phase == .queued ? 0.45 : 1)
                }
                .clipShape(shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
            VStack(alignment: .leading, spacing: 3) {
                Text(job.name)
                    .font(.system(size: 14, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(job.phase.rawValue)
                    .font(.system(size: 11.5))
                    .foregroundStyle(DS.secondary)
            }
            .padding(.horizontal, DS.xs)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(job.name)
        .accessibilityValue(job.phase.rawValue)
    }
}
