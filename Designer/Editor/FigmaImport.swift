import AppKit
import UniformTypeIdentifiers

/// Turns a Figma `.fig` file into a new design in ~/Documents/Designer and opens it. A Figma
/// file is a whole document (pages, components, pictures), so it becomes a design of its own
/// rather than artwork pasted into the current one.
@MainActor
enum FigmaImport {
    static var contentType: UTType { UTType(filenameExtension: "fig") ?? .data }

    /// Files being converted, so a double drop doesn't import twice.
    private static var running: Set<URL> = []

    /// File ▸ Import Figma File…
    static func chooseAndOpen() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [contentType]
        panel.allowsMultipleSelection = true
        panel.message = "Choose a Figma file saved with File ▸ Save local copy…"
        panel.prompt = "Import"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { open(url) }
    }

    /// Converts `url` off the main thread, saves the design next to the others and opens it.
    /// `progress` reports start and finish to whoever asked (an editor shows a notice).
    static func open(_ url: URL, progress: ((String?) -> Void)? = nil) {
        let key = url.standardizedFileURL
        guard !running.contains(key) else { return }
        running.insert(key)
        let name = url.deletingPathExtension().lastPathComponent
        progress?("Importing \(url.lastPathComponent)…")
        Task {
            let loaded = await Task.detached(priority: .userInitiated) { () -> Result<FigmaImporter.Result, Error> in
                // Mapped, not read: Figma files with many pictures run to hundreds of megabytes.
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else {
                    return .failure(FigFile.ReadError(message: "\(url.lastPathComponent) could not be read."))
                }
                return Result { try FigmaImporter.load(data, name: name) }
            }.value
            running.remove(key)
            progress?(nil)
            switch loaded {
            case .failure(let error):
                fail(error, file: url)
            case .success(var result):
                FigmaImporter.finish(&result)
                do {
                    let target = DesignsFolder.freeURL(named: name)
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.sortedKeys]
                    try encoder.encode(result.document).write(to: target, options: .atomic)
                    let editor = try await AgentWorkspace.shared.open(target)
                    if let summary = result.summary { editor.showNotice(summary, detail: result.detail, duration: 10) }
                    for window in NSApp.windows where window.identifier?.rawValue.hasPrefix(HomeWindow.id) == true { window.close() }
                } catch {
                    fail(error, file: url)
                }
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
