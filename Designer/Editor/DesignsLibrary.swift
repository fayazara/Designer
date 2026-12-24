import AppKit
import Observation

/// The designs and projects in ~/Documents/Designer, for Home: kept in step with the folder,
/// newest first. Pictures of them are made only when a card asks (see `DesignCovers`).
@MainActor @Observable
final class DesignsLibrary {
    static let shared = DesignsLibrary()

    nonisolated struct Item: Identifiable, Hashable, Sendable {
        var url: URL
        var name: String
        var modified: Date
        /// The folder of the project it is in.
        var project: URL?

        var id: URL { url }
        var projectName: String { project?.lastPathComponent ?? "" }
        var key: DesignCovers.Key { .init(path: url.path, modified: modified) }
    }

    /// A folder of designs.
    nonisolated struct Project: Identifiable, Hashable, Sendable {
        let url: URL
        /// Newest first.
        var designs: [Item]

        var id: String { url.path }
        var name: String { url.lastPathComponent }
    }

    struct ImportJob: Identifiable {
        enum Phase: String {
            case queued = "Queued"
            case importing = "Importing…"
            case saving = "Saving…"
            case opening = "Opening…"
        }

        let id: URL
        var target: URL?
        var phase: Phase = .queued
        var name: String { (target ?? id).deletingPathExtension().lastPathComponent }
    }

    private(set) var imports: [ImportJob] = []

    func enqueueImport(_ source: URL) -> Bool {
        guard !imports.contains(where: { $0.id == source }) else { return false }
        imports.append(ImportJob(id: source))
        return true
    }

    func updateImport(_ source: URL, phase: ImportJob.Phase, target: URL? = nil) {
        guard let i = imports.firstIndex(where: { $0.id == source }) else { return }
        if let target { imports[i].target = target }
        imports[i].phase = phase
    }

    func finishImport(_ source: URL) {
        imports.removeAll { $0.id == source }
        if didLoad { reload() }
    }

    private(set) var items: [Item] = []
    private(set) var projects: [Project] = []
    private(set) var didLoad = false
    /// Agents at work, by the path of the design they are changing.
    private(set) var agents: [String: String] = [:]
    /// The design being opened, which can take a moment for a large one.
    private(set) var opening: URL?

    let root: URL
    @ObservationIgnored private let covers: DesignCovers
    @ObservationIgnored private let recents: RecentFrames
    @ObservationIgnored private var watcher: FolderWatcher?
    @ObservationIgnored private var scan: Task<(designs: [DesignsFolder.Found], projects: [URL]), Never>?
    /// Home is on screen. Nothing is read while it isn't: every autosave of an open design
    /// touches the folder.
    @ObservationIgnored private var isShown = false

    init(root: URL = DesignsFolder.url, covers: DesignCovers? = nil, recents: RecentFrames? = nil) {
        self.root = root.standardizedFileURL
        self.covers = covers ?? DesignCovers()
        self.recents = recents ?? .shared
    }

    /// Home went away.
    func pause() { isShown = false }

    /// Home appeared: starts watching the folder. Safe to call more than once.
    func start() {
        isShown = true
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        reload()
        if watcher == nil {
            watcher = FolderWatcher(root) { [weak self] in
                if let self, self.isShown { self.reload() }
            }
        }
    }

    func reload() { Task { await refresh() } }

    /// Reads the folder off the main thread. Of several at once, all wait for the last one started.
    func refresh() async {
        var mine = Task.detached(priority: .userInitiated) { [root] in DesignsFolder.scan(root) }
        scan = mine
        var found = await mine.value
        while let later = scan, later != mine { mine = later; found = await mine.value }
        // The watcher may see a package before its document window opens.
        let pending = Set(imports.compactMap { $0.target?.standardizedFileURL.path })
        let designs = found.designs.filter { !pending.contains($0.url.path) }
            .map { Item(url: $0.url, name: $0.url.deletingPathExtension().lastPathComponent, modified: $0.modified, project: $0.project) }
        let byProject = Dictionary(grouping: designs, by: { $0.project?.path ?? "" })
        let folders = found.projects.map { Project(url: $0, designs: byProject[$0.path] ?? []) }
        if designs != items { items = designs }
        if folders != projects { projects = folders }
        didLoad = true
        covers.discard(except: items.map(\.key))
    }

    /// Looks who is working where, for as long as Home shows.
    func followAgents() async {
        while !Task.isCancelled {
            var working: [String: String] = [:]
            for editor in AgentWorkspace.shared.editors {
                guard let edit = editor.lastAgentEdit, edit.date.timeIntervalSinceNow > -45,
                      let path = AgentWorkspace.shared.nsDocument(of: editor)?.fileURL?.standardizedFileURL.path else { continue }
                working[path] = edit.name
            }
            if working != agents { agents = working }
            try? await Task.sleep(for: .seconds(3))
        }
    }

    // MARK: Covers

    func recentCover(_ item: Item) -> CGImage? { covers.recent(item.url.path) }

    func cover(_ item: Item) async -> CGImage? {
        await covers.cover(item.key) {
            // Only if it is what the file holds.
            guard let document = openDocument(at: item.url), !document.isDocumentEdited else { return nil }
            return AgentWorkspace.shared.editors.first { AgentWorkspace.shared.nsDocument(of: $0) === document }?.document
        }
    }

    // MARK: Opening

    /// Opens a design, at one of its frames if given, and returns its window.
    func open(_ item: Item, frame: UUID? = nil) async -> NSWindow? {
        guard opening == nil else { return nil }
        opening = item.url
        defer { opening = nil }
        do {
            let (document, _) = try await NSDocumentController.shared.openDocument(withContentsOf: item.url, display: true)
            guard let editor = await editor(of: document) else { return nil }
            if let frame, !editor.show(frame) { recents.forget(frame: frame, in: item.url) }
            let window = AgentWorkspace.shared.window(of: editor)
            window?.makeKeyAndOrderFront(nil)
            return window
        } catch {
            NSApp.presentError(error)
            return nil
        }
    }

    /// A new design, in a project and with a first frame if given.
    func newDesign(in project: Project? = nil, with preset: FramePreset? = nil) async {
        do {
            let editor = try await AgentWorkspace.shared.newDocument()
            if let project {
                // The window shows a moment before it knows its document.
                for _ in 0..<50 where AgentWorkspace.shared.nsDocument(of: editor) == nil { try await Task.sleep(for: .milliseconds(20)) }
                if let document = AgentWorkspace.shared.nsDocument(of: editor) { DesignsFolder.setDestination(project.url, for: document) }
            }
            guard let preset else { return }
            await hasSize(editor)
            editor.addFramePreset(preset)
        } catch { NSApp.presentError(error) }
    }

    private func editor(of document: NSDocument) async -> Editor? {
        for _ in 0..<100 {
            if let editor = AgentWorkspace.shared.editors.first(where: { AgentWorkspace.shared.nsDocument(of: $0) === document }) {
                await hasSize(editor)
                return editor
            }
            try? await Task.sleep(for: .milliseconds(30))
        }
        return nil
    }

    /// Placing something in view needs the canvas to be laid out.
    private func hasSize(_ editor: Editor) async {
        for _ in 0..<50 where editor.viewportSize.width <= 0 { try? await Task.sleep(for: .milliseconds(20)) }
    }

    // MARK: Changing designs

    func duplicate(_ item: Item) {
        let target = DesignsFolder.freeURL(named: "\(item.name) copy", in: item.url.deletingLastPathComponent())
        do { try FileManager.default.copyItem(at: item.url, to: target) } catch { NSApp.presentError(error) }
        reload()
    }

    func rename(_ item: Item, to newName: String) {
        guard let name = Self.fileName(newName), name != item.name else { return }
        relocate(item, to: DesignsFolder.freeURL(named: name, in: item.url.deletingLastPathComponent()))
    }

    /// Moves designs into a project, or out of theirs. Returns false if there was nothing to move.
    @discardableResult
    func move(_ urls: [URL], to project: Project?) -> Bool {
        let paths = Set(urls.map(\.standardizedFileURL.path))
        let moving = items.filter { paths.contains($0.url.path) && $0.project?.path != project?.id }
        for item in moving { relocate(item, to: DesignsFolder.freeURL(named: item.name, in: project?.url ?? root)) }
        return !moving.isEmpty
    }

    private func relocate(_ item: Item, to target: URL) {
        if let document = openDocument(at: item.url) {
            // An open design moves with its window, so the title and autosave follow the new name.
            document.move(to: target) { error in
                MainActor.assumeIsolated {
                    if let error { NSApp.presentError(error) } else { self.recents.moved(from: item.url, to: target) }
                    self.reload()
                }
            }
        } else {
            do {
                try FileManager.default.moveItem(at: item.url, to: target)
                recents.moved(from: item.url, to: target)
            } catch { NSApp.presentError(error) }
            reload()
        }
    }

    func moveToTrash(_ item: Item) { trash(item.url) }

    // MARK: Changing projects

    /// Makes the folder for a project and returns it, or nil if that didn't work.
    @discardableResult
    func newProject(named newName: String) -> Project? {
        guard let name = Self.fileName(newName) else { return nil }
        let url = freeFolder(named: name)
        do { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) } catch { NSApp.presentError(error); return nil }
        let project = Project(url: url, designs: [])
        // Shown at once, so what follows can select it or move a design there.
        projects.append(project)
        projects.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        reload()
        return project
    }

    /// Returns the project under its new name.
    @discardableResult
    func rename(_ project: Project, to newName: String) -> Project? {
        guard let name = Self.fileName(newName), name != project.name else { return nil }
        // Changing only the case names the same folder on most disks.
        let target = name.lowercased() == project.name.lowercased() ? root.appending(path: name, directoryHint: .isDirectory) : freeFolder(named: name)
        let open = documents(in: project.url)
        do { try FileManager.default.moveItem(at: project.url, to: target) } catch { NSApp.presentError(error); return nil }
        // Open designs keep saving to where their file is now.
        for (document, rest) in open { document.fileURL = target.appending(path: rest) }
        recents.moved(from: project.url, to: target)
        let renamed = Project(url: target, designs: project.designs.map { item in
            var item = item
            item.url = target.appending(path: String(item.url.path.dropFirst(project.url.path.count + 1)))
            item.project = target
            return item
        })
        let moved = Dictionary(zip(project.designs.map(\.url), renamed.designs), uniquingKeysWith: { a, _ in a })
        items = items.map { moved[$0.url] ?? $0 }
        projects = projects.map { $0.id == project.id ? renamed : $0 }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        reload()
        return renamed
    }

    /// The project and every design in it.
    func moveToTrash(_ project: Project) {
        trash(project.url)
    }

    private func trash(_ url: URL) {
        openDocument(at: url)?.close()
        for (document, _) in documents(in: url) { document.close() }
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            recents.forget(url)
        } catch { NSApp.presentError(error) }
        reload()
    }

    private func freeFolder(named name: String) -> URL {
        var url = root.appending(path: name, directoryHint: .isDirectory), n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = root.appending(path: "\(name) \(n)", directoryHint: .isDirectory)
            n += 1
        }
        return url.standardizedFileURL
    }

    /// A name as typed, fit for a file; nil if there is nothing left of it.
    private static func fileName(_ name: String) -> String? {
        var name = name.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        // A leading dot would hide it.
        while name.hasPrefix(".") { name.removeFirst() }
        return name.isEmpty ? nil : name
    }

    private func openDocument(at url: URL) -> NSDocument? {
        let path = url.standardizedFileURL.path
        return NSDocumentController.shared.documents.first { $0.fileURL?.standardizedFileURL.path == path }
    }

    /// The open designs inside a folder, with their paths from there.
    private func documents(in folder: URL) -> [(NSDocument, String)] {
        let prefix = folder.standardizedFileURL.path + "/"
        return NSDocumentController.shared.documents.compactMap { document in
            guard let path = document.fileURL?.standardizedFileURL.path, path.hasPrefix(prefix) else { return nil }
            return (document, String(path.dropFirst(prefix.count)))
        }
    }
}

extension Editor {
    /// Brings a frame into view without selecting it. False if it isn't in the document any more.
    func show(_ frame: UUID) -> Bool {
        guard document.nodes.contains(frame), let page = document.pageIndex(containing: frame) else { return false }
        fitInitialCamera()
        selectPage(document.pages[page].id)
        if let target = cameraToFit(document.visualBounds(frame), maxZoom: 1) { setCamera(target, animated: false) }
        return true
    }
}
