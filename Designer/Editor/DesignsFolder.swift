import AppKit

/// Every design is a `.design` file in ~/Documents/Designer. A new document gets its file there
/// on its first change, and from then on AppKit autosaves it in place, so a design never lives
/// only in memory and closing a window never asks to save.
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
            let target = freeURL(named: document.displayName)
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

    /// `name.design` in the folder, numbered when that file already exists.
    static func freeURL(named name: String) -> URL {
        let base = name.isEmpty ? "Untitled" : name
        var candidate = url.appending(path: "\(base).design")
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = url.appending(path: "\(base) \(n).design")
            n += 1
        }
        return candidate
    }

    /// The designs in the folder, newest first.
    static func files() -> [URL] {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let items = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        func date(_ u: URL) -> Date { (try? u.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast }
        return items.filter { $0.pathExtension == "design" }.sorted { date($0) > date($1) }
    }
}
