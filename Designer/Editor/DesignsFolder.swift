import AppKit

/// Every design is a `.design` file in ~/Documents/Designer. A new document gets its file there
/// on its first change, and from then on AppKit autosaves it in place, so a design never lives
/// only in memory and closing a window never asks to save.
///
/// A folder in there is a project: Home shows it as one, and moving a design between projects
/// moves its file, so the Finder and Home always agree.
///
/// The sandbox allows this one folder through a home-relative-path entitlement
/// (Config/Designer.entitlements).
@MainActor
enum DesignsFolder {
    nonisolated static var url: URL {
        URL(fileURLWithPath: AgentFiles.realHome)
            .appending(path: "Documents", directoryHint: .isDirectory)
            .appending(path: "Designer", directoryHint: .isDirectory)
    }

    private static var installed = false
    /// Documents with a save into the folder under way, so a burst of edits files them once.
    private static var filing: Set<ObjectIdentifier> = []
    /// The project a design started in, until its first change gives it a file.
    private static let destinations = NSMapTable<NSDocument, NSURL>.weakToStrongObjects()

    static func setDestination(_ folder: URL, for document: NSDocument) {
        destinations.setObject(folder as NSURL, forKey: document)
    }

    static func install() {
        guard !installed else { return }
        installed = true
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        // The Open and Save panels start in the folder until the user picks another place.
        UserDefaults.standard.register(defaults: ["NSNavLastRootDirectory": url.path])
        // A closed undo group is a finished edit (user or agent); NSDocument marks itself edited
        // on the same notification, so look once that has happened.
        NotificationCenter.default.addObserver(forName: .NSUndoManagerDidCloseUndoGroup, object: nil, queue: .main) { _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { fileUntitledDocuments() } }
        }
    }

    /// Saves each changed, never-saved document into the folder as "Untitled.design", "Untitled 2.design"…
    static func fileUntitledDocuments() {
        for document in NSDocumentController.shared.documents
        where document.fileURL == nil && document.isDocumentEdited && !filing.contains(ObjectIdentifier(document)) {
            guard let type = document.fileType else { continue }
            let id = ObjectIdentifier(document)
            filing.insert(id)
            var folder = destinations.object(forKey: document) as URL? ?? url
            // The project may have been renamed or thrown away in the meantime.
            if !FileManager.default.fileExists(atPath: folder.path) { folder = url }
            let target = freeURL(named: document.displayName, in: folder)
            document.save(to: target, ofType: type, for: .saveOperation) { error in
                MainActor.assumeIsolated {
                    filing.remove(id)
                    if let error { NSLog("Designer: couldn't save a new design to \(target.path): \(error.localizedDescription)") }
                }
            }
        }
    }

    static func reveal() {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// `name.design` in the folder (or one of its projects), numbered when that file already exists.
    static func freeURL(named name: String, in folder: URL? = nil) -> URL {
        let base = name.isEmpty ? "Untitled" : name, folder = folder ?? url
        var candidate = folder.appending(path: "\(base).design")
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appending(path: "\(base) \(n).design")
            n += 1
        }
        return candidate
    }

    // MARK: Contents

    nonisolated struct Found: Sendable {
        var url: URL
        var modified: Date
        /// The project's folder; nil for a design that lies loose.
        var project: URL?
    }

    /// The designs in the folder and its projects, newest first.
    nonisolated static func files() -> [Found] { scan(url).designs }

    /// Every design under `root`, newest first, and the folders that are projects: those with a
    /// design somewhere inside, and empty ones, which are projects waiting for their first. A
    /// folder of exported pictures is neither.
    nonisolated static func scan(_ root: URL) -> (designs: [Found], projects: [URL]) {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isDirectoryKey, .isPackageKey]
        var designs: [Found] = [], projects: [URL] = []

        /// Returns whether the folder holds nothing at all.
        @discardableResult
        func look(in folder: URL, project: URL?, depth: Int) -> Bool {
            let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])) ?? []
            for item in items {
                let item = item.standardizedFileURL
                let values = try? item.resourceValues(forKeys: keys)
                if item.pathExtension.lowercased() == "design" {
                    designs.append(Found(url: item, modified: values?.contentModificationDate ?? .distantPast, project: project))
                } else if values?.isDirectory == true, values?.isPackage != true, depth < 5 {
                    let before = designs.count
                    let isEmpty = look(in: item, project: project ?? item, depth: depth + 1)
                    if project == nil, isEmpty || designs.count > before { projects.append(item) }
                }
            }
            return items.isEmpty
        }
        look(in: root, project: nil, depth: 0)
        designs.sort { $0.modified > $1.modified }
        projects.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        return (designs, projects)
    }
}

/// Reports changes anywhere in a folder, however deep, in bursts.
final class FolderWatcher {
    private var stream: FSEventStreamRef?
    private let changed: () -> Void

    init?(_ folder: URL, changed: @escaping () -> Void) {
        self.changed = changed
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            MainActor.assumeIsolated { Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue().changed() }
        }
        guard let stream = FSEventStreamCreate(nil, callback, &context, [folder.path] as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.4,
                                               FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot)) else { return nil }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        self.stream = stream
    }

    isolated deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
