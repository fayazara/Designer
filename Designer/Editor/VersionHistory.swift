import AppKit
import Observation
import UniformTypeIdentifiers

/// Per-window controller for a document's version history: periodic and on-save checkpoints,
/// named versions, restore and duplicate. Storage and all encoding live in `VersionStore`
/// (off the main thread); this class only snapshots the editor's value-type document.
@MainActor @Observable
final class VersionHistory {
    @ObservationIgnored weak var editor: Editor?
    @ObservationIgnored weak var window: NSWindow?
    /// Where version folders live; tests point this at a temporary directory.
    @ObservationIgnored var root: URL
    /// Minimum time between periodic checkpoints while the document is being edited.
    @ObservationIgnored var interval: TimeInterval = 10 * 60

    private(set) var entries: [VersionEntry] = []
    var isPresented = false
    var isNamingNewVersion = false
    var selectedID: UUID? { didSet { if oldValue != selectedID { selectionChanged() } } }
    private(set) var preview: CGImage?
    private(set) var isLoadingPreview = false
    private(set) var lastError: String?

    @ObservationIgnored private var lastCheckpointContent = 0
    @ObservationIgnored private var lastCheckpointDate = Date()
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var previews = BoundedCache<UUID, CGImage>(limit: 32)

    init(editor: Editor, root: URL = VersionStore.defaultRoot) {
        self.editor = editor
        self.root = root
    }

    var store: VersionStore? {
        guard let editor else { return nil }
        return VersionStores.store(for: editor.document.documentID, root: root)
    }

    var selectedEntry: VersionEntry? { entries.first { $0.id == selectedID } }

    // MARK: Lifecycle

    func start() {
        Self.register(self)
        Self.installGlobalObservers()
        guard ticker == nil else { return }
        lastCheckpointContent = editor?.contentVersion ?? 0
        lastCheckpointDate = Date()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                self?.tick()
            }
        }
        Task { await refresh() }
    }

    func stop() {
        ticker?.cancel()
        ticker = nil
        // Keep whatever was done since the last checkpoint when the window goes away.
        // The task holds the editor: nothing else may, by the time it runs.
        if hasUncheckpointedChanges, let editor {
            Task { _ = await checkpoint(.automatic); withExtendedLifetime(editor) {} }
        }
        previews.removeAll()
    }

    var hasUncheckpointedChanges: Bool { editor.map { $0.contentVersion != lastCheckpointContent } ?? false }

    /// Called every 30 s: takes a checkpoint once `interval` has passed since the last one, if anything changed.
    func tick(now: Date = Date()) {
        guard hasUncheckpointedChanges, now.timeIntervalSince(lastCheckpointDate) >= interval else { return }
        Task { await checkpoint(.automatic, date: now) }
    }

    // MARK: Checkpoints

    /// Stores the document as it is right now. The snapshot is taken synchronously; encoding,
    /// hashing and writing happen on the store's executor.
    @discardableResult
    func checkpoint(_ kind: VersionEntry.Kind, name: String? = nil, date: Date = Date()) async -> VersionEntry? {
        guard let editor, let store else { return nil }
        let snapshot = editor.document
        lastCheckpointContent = editor.contentVersion
        lastCheckpointDate = date
        do {
            let entry = try await store.checkpoint(snapshot, kind: kind, name: name, date: date)
            await refresh()
            return entry
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    func saveNamedVersion(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { await checkpoint(.named, name: trimmed.isEmpty ? Self.defaultName() : trimmed) }
    }

    static func defaultName(_ date: Date = Date()) -> String {
        "Version " + date.formatted(date: .abbreviated, time: .shortened)
    }

    func refresh() async {
        guard let store else { return }
        entries = await store.list()
        if let selectedID, !entries.contains(where: { $0.id == selectedID }) { self.selectedID = nil }
    }

    // MARK: Actions on a version

    func rename(_ id: UUID, to name: String) {
        Task {
            try? await store?.rename(id, to: name)
            await refresh()
        }
    }

    func delete(_ id: UUID) {
        previews[id] = nil
        Task {
            try? await store?.delete(id)
            await refresh()
        }
    }

    /// Replaces the document with a version as one undoable step. The current state is checkpointed first.
    @discardableResult
    func restore(_ id: UUID) async -> Bool {
        guard let editor, let store else { return false }
        await checkpoint(.automatic)
        do {
            let doc = try await store.load(id)
            editor.restoreDocument(doc)
            lastCheckpointContent = editor.contentVersion
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    /// Writes a version to a new file chosen by the user and opens it as its own document.
    func duplicateAsNewDocument(_ id: UUID) async {
        guard let store else { return }
        do {
            var doc = try await store.load(id)
            doc.documentID = UUID()
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.designDocument]
            let base = window?.title ?? "Untitled"
            let stamp = entries.first { $0.id == id }.map { $0.name ?? $0.date.formatted(date: .abbreviated, time: .shortened) } ?? "Version"
            panel.nameFieldStringValue = "\(base) – \(stamp).design"
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let url = panel.url else { return }
            let copy = doc
            try await Task.detached(priority: .userInitiated) { try DesignPackage(copy).wrapper().write(to: url, options: .atomic, originalContentsURL: nil) }.value
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, _ in }
        } catch {
            lastError = error.localizedDescription
        }
    }

    nonisolated static func encode(_ doc: DesignDocument) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(doc)
    }

    // MARK: Preview

    private func selectionChanged() {
        guard let id = selectedID else { preview = nil; isLoadingPreview = false; return }
        if let cached = previews[id] { preview = cached; isLoadingPreview = false; return }
        preview = nil
        isLoadingPreview = true
        Task { [weak self] in
            guard let self, let store = self.store, let doc = try? await store.load(id) else {
                self?.finishPreview(id, nil)
                return
            }
            // Skipping through versions only draws the one it stops on.
            guard self.selectedID == id else { return }
            self.finishPreview(id, await Task.detached(priority: .userInitiated) { Self.renderThumbnail(doc) }.value)
        }
    }

    private func finishPreview(_ id: UUID, _ image: CGImage?) {
        if let image { previews[id] = image }
        guard selectedID == id else { return }
        preview = image
        isLoadingPreview = false
    }

    /// The first page, scaled to fit `maxSide`, drawn by the same renderer as the canvas.
    nonisolated static func renderThumbnail(_ doc: DesignDocument, maxSide: CGFloat = 720) -> CGImage? {
        guard let page = doc.pages.first else { return nil }
        let ids = page.rootIDs.filter { doc.nodes[$0]?.isVisible == true }
        guard let b = Exporter.bounds(ids, in: doc), b.width > 0, b.height > 0 else { return nil }
        let scale = min(2, maxSide / max(b.width, b.height))
        return Exporter.image(ids: ids, document: doc, scale: scale, background: page.background)
    }

    // MARK: Day grouping

    struct DayGroup: Identifiable {
        var day: Date
        var entries: [VersionEntry]
        var id: Date { day }
    }

    var groups: [DayGroup] {
        let cal = Calendar.current
        let byDay = Dictionary(grouping: entries) { cal.startOfDay(for: $0.date) }
        return byDay.keys.sorted(by: >).map { DayGroup(day: $0, entries: byDay[$0]!.sorted { $0.date > $1.date }) }
    }

    // MARK: Global hooks

    private struct Weak { weak var history: VersionHistory? }
    private static var registry: [Weak] = []
    private static var installed = false

    private static func register(_ h: VersionHistory) {
        registry.removeAll { $0.history == nil || $0.history === h }
        registry.append(Weak(history: h))
    }

    static var all: [VersionHistory] { registry.compactMap(\.history) }

    /// The history of the key window's document.
    static var keyWindowHistory: VersionHistory? {
        guard let key = NSApp.keyWindow else { return nil }
        return all.first { $0.window === key }
    }

    /// Observes File ▸ Save (menu or ⌘S) to take a checkpoint, makes resigning active flush
    /// autosave and checkpoints, and asks AppKit to autosave 30 s after a change.
    private static func installGlobalObservers() {
        guard !installed else { return }
        installed = true
        NSDocumentController.shared.autosavingDelay = 30
        let nc = NotificationCenter.default
        nc.addObserver(forName: NSMenu.didSendActionNotification, object: nil, queue: .main) { note in
            guard let item = note.userInfo?["MenuItem"] as? NSMenuItem, let action = item.action,
                  NSStringFromSelector(action) == "saveDocument:" else { return }
            MainActor.assumeIsolated {
                guard let history = keyWindowHistory else { return }
                Task { await history.checkpoint(.save) }
            }
        }
        nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                for document in NSDocumentController.shared.documents where document.isDocumentEdited {
                    document.autosave(withImplicitCancellability: false) { _ in }
                }
                for history in all where history.hasUncheckpointedChanges {
                    Task { await history.checkpoint(.automatic) }
                }
            }
        }
    }
}

// MARK: - Editor integration

extension Editor {
    /// Replaces the whole document with `restored` as a single undo step. The document keeps its
    /// own id, so the restored content stays in the same history.
    func restoreDocument(_ restored: DesignDocument, actionName: String = "Restore Version") {
        var next = restored
        next.documentID = document.documentID
        editingTextID = nil
        editingPathID = nil
        perform(actionName) { $0 = next }
        selection = selection.filter { document.nodes[$0] != nil }
        if document.pageIndex(of: currentPageID) == nil {
            currentPageID = document.pages[0].id
            changed(structure: true)
        }
        fitInitialCamera(force: true)
    }
}
