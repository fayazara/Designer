import AppKit
import Observation
import SwiftUI

/// The frames last worked on in each design, for picking up where you left off. Only a few are
/// kept, each with a picture drawn while its design was open, so Home seldom has to open a
/// design to show them.
@MainActor @Observable
final class RecentFrames {
    static let shared = RecentFrames()

    nonisolated struct Entry: Codable, Identifiable, Equatable, Sendable {
        var frame: UUID
        var name: String
        var page: String
        var path: String
        var edited: Date
        /// Names the picture's file; a new one for every drawing.
        var picture: UUID?

        var id: String { "\(frame.uuidString)|\(path)" }
    }

    /// For one design, and in all.
    static let perDesign = 4, limit = 600

    private(set) var entries: [Entry] = []
    @ObservationIgnored let folder: URL
    @ObservationIgnored private let turns = Turns()
    @ObservationIgnored private let memory = PictureMemory()

    init(folder: URL? = nil) {
        self.folder = folder ?? LibraryStore.defaultRoot.deletingLastPathComponent().appending(path: "RecentFrames", directoryHint: .isDirectory)
        if let data = try? Data(contentsOf: index), let saved = try? JSONDecoder().decode([Entry].self, from: data) { entries = saved }
        // Pictures from before they had the shape of their frame; they are drawn again when asked for.
        Task.detached(priority: .background) { [folder = self.folder] in
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasSuffix(".png") {
                try? FileManager.default.removeItem(at: folder.appending(path: name))
            }
        }
    }

    private var index: URL { folder.appending(path: "index.json") }
    private func file(_ picture: UUID) -> URL { folder.appending(path: "\(picture.uuidString).heic") }

    // MARK: Recording

    func record(_ entry: Entry, image: CGImage?) {
        var entry = entry
        if let image {
            let picture = UUID()
            entry.picture = picture
            memory.set(image, picture.uuidString, .large, version: picture)
            let file = file(picture)
            Task.detached(priority: .utility) { DesignPicture.write(image, to: file) }
        }
        update { list in
            list.removeAll { $0.id == entry.id }
            list.append(entry)
        }
    }

    /// A design was renamed or moved.
    func moved(from old: URL, to new: URL) {
        update { list in for i in list.indices where list[i].path == old.path { list[i].path = new.path } }
    }

    func forget(_ url: URL) {
        update { list in list.removeAll { $0.path == url.path } }
    }

    /// The frame is no longer in its design.
    func forget(frame: UUID, in url: URL) {
        update { list in list.removeAll { $0.frame == frame && $0.path == url.path } }
    }

    /// Lets go of frames that were deleted from a design.
    func keep(only isThere: (UUID) -> Bool, in url: URL) {
        update { list in list.removeAll { $0.path == url.path && !isThere($0.frame) } }
    }

    private func update(_ change: (inout [Entry]) -> Void) {
        var list = entries
        change(&list)
        list.sort { $0.edited > $1.edited }
        var count: [String: Int] = [:]
        list = Array(list.filter { count[$0.path, default: 0] += 1; return count[$0.path]! <= Self.perDesign }.prefix(Self.limit))
        guard list != entries else { return }
        let kept = Set(list.compactMap(\.picture))
        let stale = entries.compactMap(\.picture).filter { !kept.contains($0) }.map(file)
        entries = list
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(list).write(to: index, options: .atomic)
        for url in stale { try? FileManager.default.removeItem(at: url) }
    }

    // MARK: Showing

    /// The frames last worked on in each design, newest first. A design moved in the Finder is
    /// found again by its name, if only one has it.
    func byDesign(_ items: [DesignsLibrary.Item]) -> [URL: [Entry]] {
        let byPath = Dictionary(items.map { ($0.url.path, $0.url) }, uniquingKeysWith: { a, _ in a })
        let byName = Dictionary(grouping: items, by: \.url.lastPathComponent)
        var found: [URL: [Entry]] = [:]
        for entry in entries {
            if let url = byPath[entry.path] { found[url, default: []].append(entry) }
            else if let same = byName[(entry.path as NSString).lastPathComponent], same.count == 1 { found[same[0].url, default: []].append(entry) }
        }
        return found
    }

    func cached(_ entry: Entry, _ size: DesignPicture.Size) -> CGImage? { entry.picture.flatMap { memory.last($0.uuidString, size) } }

    func image(_ entry: Entry, of item: DesignsLibrary.Item, _ size: DesignPicture.Size) async -> CGImage? {
        if let picture = entry.picture {
            if let hit = cached(entry, size) { return hit }
            let file = file(picture)
            if let image = await Task.detached(priority: .userInitiated, operation: { DesignPicture.read(file, size) }).value {
                memory.set(image, picture.uuidString, size, version: picture)
                return image
            }
            // Drawn a moment ago and still being written.
            if let large = cached(entry, .large) { return large }
        }
        // The app ended before it could be drawn, so this once the design has to be opened.
        await turns.next()
        defer { turns.done() }
        if Task.isCancelled { return nil }
        let url = item.url
        let drawn = await Task.detached(priority: .utility) { () -> (CGImage?, isGone: Bool) in
            guard let doc = try? DesignPackage.read(at: url) else { return (nil, false) }
            guard doc.nodes.contains(entry.frame), let page = doc.pageIndex(containing: entry.frame) else { return (nil, true) }
            return (DesignPicture.frame(entry.frame, on: doc.pages[page], in: doc), false)
        }.value
        // It may have been edited, and recorded again, while this was going on.
        guard entries.contains(entry) else { return drawn.0 }
        if drawn.isGone { update { $0.removeAll { $0.id == entry.id } } }
        if let image = drawn.0 { record(entry, image: image) }
        return drawn.0
    }
}

/// Notices which top-level frames change in one window, by comparing the document with how it
/// was a few seconds ago, and has them drawn once the work pauses.
@MainActor
final class FrameTracker {
    private let editor: Editor
    private let store: RecentFrames
    private var seen: DesignDocument
    private var seenVersion: Int
    /// Edited, but not recorded yet.
    private var touched: [UUID: Date] = [:]
    /// Something changed since the last record; perhaps a frame is gone.
    private var isStale = false
    private weak var file: NSDocument?
    private var url: URL?
    private var ticker: Task<Void, Never>?

    /// The most frames one stretch of work adds: a change to a shared component touches hundreds.
    static let most = 4

    init(_ editor: Editor, store: RecentFrames? = nil) {
        self.editor = editor
        self.store = store ?? .shared
        seen = editor.document
        seenVersion = editor.contentVersion
    }

    func start() {
        guard ticker == nil else { return }
        Self.active[ObjectIdentifier(self)] = self
        Self.recordOnQuit()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4))
                self?.tick()
            }
        }
    }

    func stop() {
        ticker?.cancel()
        ticker = nil
        Self.active[ObjectIdentifier(self)] = nil
        look()
        record()
    }

    private func tick() {
        if look() || editor.isInGesture { return }
        record()
    }

    /// Finds what changed since the last look. False when nothing did.
    @discardableResult
    func look(now: Date = Date()) -> Bool {
        guard editor.contentVersion != seenVersion else { return false }
        let old = seen, new = editor.document
        seen = new
        seenVersion = editor.contentVersion
        isStale = true
        for id in Self.frames(changedFrom: old, to: new) { touched[id] = now }
        return true
    }

    /// Top-level frames in which something changed. Copies that only follow their component don't count.
    static func frames(changedFrom old: DesignDocument, to new: DesignDocument) -> Set<UUID> {
        let ids = new.nodes.changes(since: old.nodes)
        let changed = Set(ids)
        var frames: Set<UUID> = []
        for id in ids {
            // For a deleted layer, the frame it was in.
            let doc = new.nodes.contains(id) ? new : old
            if let n = doc.nodes[id], n.isInstanceLayer, let source = n.sourceID, changed.contains(source) { continue }
            var top = id
            while let parent = doc.nodes.parent(of: top) { top = parent }
            if new.nodes.kind(of: top) == .frame, new.nodes.isVisible(top) == true { frames.insert(top) }
        }
        return frames
    }

    /// Draws what was touched and puts it in the list. Waits while the design has no file yet.
    func record(drawing: Bool = true) {
        guard isStale || !touched.isEmpty else { return }
        file = AgentWorkspace.shared.nsDocument(of: editor) ?? file
        url = file?.fileURL ?? url
        guard let url = url?.standardizedFileURL else { return }
        let doc = editor.document, here = editor.currentPageID
        isStale = false
        store.keep(only: { doc.nodes.contains($0) }, in: url)
        var tops = Set<UUID>()
        for var id in editor.selection {
            while let parent = doc.nodes.parent(of: id) { id = parent }
            tops.insert(id)
        }
        let found = touched.compactMap { id, date -> (id: UUID, page: Page, date: Date)? in
            guard doc.nodes.contains(id), let i = doc.pageIndex(containing: id) else { return nil }
            return (id, doc.pages[i], date)
        }
        touched = [:]
        // What the user is on comes first when there are too many.
        func rank(_ f: (id: UUID, page: Page, date: Date)) -> Int { tops.contains(f.id) ? 0 : f.page.id == here ? 1 : 2 }
        let picked = found.sorted { (rank($0), $1.date) < (rank($1), $0.date) }.prefix(Self.most)
        for (i, f) in picked.enumerated() {
            // Kept in that order: the dates are otherwise often the same.
            let entry = RecentFrames.Entry(frame: f.id, name: doc.nodes[f.id]?.name ?? "Frame", page: f.page.name,
                                           path: url.path, edited: f.date.addingTimeInterval(-Double(i) / 1000), picture: nil)
            guard drawing else { store.record(entry, image: nil); continue }
            Task { [store] in
                let image = await Task.detached(priority: .utility) { DesignPicture.frame(f.id, on: f.page, in: doc) }.value
                store.record(entry, image: image)
            }
        }
    }

    // MARK: Quitting

    private static var active: [ObjectIdentifier: FrameTracker] = [:]
    private static var isWatchingQuit = false

    /// There is no time left to draw when the app ends. Home does it the next time it shows.
    private static func recordOnQuit() {
        guard !isWatchingQuit else { return }
        isWatchingQuit = true
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                for tracker in active.values {
                    tracker.look()
                    tracker.record(drawing: false)
                }
            }
        }
    }
}

extension View {
    /// Notes the frames edited in this window for Home.
    func recentFramesSupport(_ editor: Editor) -> some View { modifier(RecentFramesModifier(editor: editor)) }
}

private struct RecentFramesModifier: ViewModifier {
    let editor: Editor
    @State private var tracker: FrameTracker?

    func body(content: Content) -> some View {
        content
            .onAppear {
                if tracker == nil { tracker = FrameTracker(editor) }
                tracker?.start()
            }
            .onDisappear {
                tracker?.stop()
                tracker = nil
            }
    }
}
