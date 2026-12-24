import AppKit
import UniformTypeIdentifiers

/// Turns a Figma `.fig` file into a new design in ~/Documents/Designer and opens it. A Figma
/// file is a whole document (pages, components, pictures), so it becomes a design of its own
/// rather than artwork pasted into the current one.
@MainActor
enum FigmaImport {
    static var contentType: UTType { UTType(filenameExtension: "fig") ?? .data }

    // Import one document at a time. Each job can hold hundreds of MB of image data.
    private static var tail: Task<Void, Never>?

    /// File ▸ Import Figma File…
    static func chooseAndOpen(into project: URL? = nil) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [contentType]
        panel.allowsMultipleSelection = true
        panel.message = "Choose a Figma file saved with File ▸ Save local copy…"
        panel.prompt = "Import"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { open(url, into: project) }
    }

    /// Converts `url` off the main thread, saves the design next to the others and opens it.
    /// `progress` reports start and finish to whoever asked (an editor shows a notice).
    static func open(_ url: URL, into project: URL? = nil, progress: ((String?) -> Void)? = nil) {
        let key = url.standardizedFileURL
        let library = DesignsLibrary.shared
        guard library.enqueueImport(key) else { return }
        let previous = tail
        tail = Task {
            await previous?.value
            defer {
                if library.imports.isEmpty { tail = nil }
                progress?(nil)
            }
            let name = url.deletingPathExtension().lastPathComponent
            progress?("Importing \(url.lastPathComponent)…")
            do {
                let target = DesignsFolder.freeURL(named: name, in: project)
                library.updateImport(key, phase: .importing, target: target)
                let prepared = try await Task.detached(priority: .userInitiated) {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    var result = try FigmaImporter.load(Data(contentsOf: url, options: .alwaysMapped), name: name)
                    FigmaImporter.finish(&result)
                    await library.updateImport(key, phase: .saving)
                    return try PreparedImport(result, writingTo: target)
                }.value

                // SwiftUI immediately reads the file back. Reuse our model only for the
                // exact bytes just written. Another open or an external edit decodes normally.
                library.updateImport(key, phase: .opening)
                DesignFile.pendingImport = prepared
                defer { DesignFile.pendingImport = nil }
                let editor = try await AgentWorkspace.shared.open(target)
                if let summary = prepared.summary { editor.showNotice(summary, detail: prepared.detail, duration: 10) }
                library.finishImport(key)
                if library.imports.isEmpty {
                    for window in NSApp.windows where window.identifier?.rawValue.hasPrefix(HomeWindow.id) == true { window.close() }
                }
            } catch {
                library.finishImport(key)
                fail(error, file: url)
            }
        }
    }

    private static func fail(_ error: Error, file: URL) {
        let alert = NSAlert()
        alert.messageText = "\(file.lastPathComponent) couldn't be imported"
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }
}

/// Short-lived handoff between the importer and the system document opener.
nonisolated struct PreparedImport: Sendable {
    private let package: DesignPackage
    private let document: DesignDocument
    let summary: String?
    let detail: String?

    init(_ result: FigmaImporter.Result, writingTo target: URL) throws {
        document = result.document
        summary = result.summary
        detail = result.detail
        package = try DesignPackage(document)
        try package.writeNew(to: target)
    }

    var byteCount: Int { package.byteCount }
    func matching(_ file: FileWrapper, cache: DesignPackage.Cache? = nil) -> DesignDocument? {
        guard package.matches(file) else { return nil }
        if let cache { package.seed(cache, document: document) }
        return document
    }
}
