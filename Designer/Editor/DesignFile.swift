import Combine
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let designDocument = UTType(exportedAs: "com.fayazahmed.designer.package", conformingTo: .package)
    static let legacyDesignDocument = UTType(exportedAs: "com.fayazahmed.designer.document")
}

/// The on-disk document. It owns the editor; saving snapshots the editor's document value.
final class DesignFile: ReferenceFileDocument {
    static var readableContentTypes: [UTType] { [.designDocument, .legacyDesignDocument] }

    static var pendingImport: PreparedImport?
    let editor: Editor
    private let sceneCache = DesignPackage.Cache()
    // A file and a package share the same extension. Keep the physical format
    // even on autosaves where AppKit supplies no previous wrapper.
    private var openedAsLegacy = false

    init() {
        #if DEBUG
        if let demo = ProcessInfo.processInfo.environment["DESIGNER_DEMO"] {
            let doc = DemoContent.make(stress: Int(demo) ?? 0)
            editor = Editor(document: doc)
            if let out = ProcessInfo.processInfo.environment["DESIGNER_EXPORT"] {
                let ids = doc.pages[0].rootIDs
                try? Exporter.data(ids: ids, document: doc, format: .png, scale: 1)?.write(to: URL(fileURLWithPath: out + ".png"))
                try? Exporter.data(ids: ids, document: doc, format: .svg, scale: 1)?.write(to: URL(fileURLWithPath: out + ".svg"))
                try? Exporter.data(ids: ids, document: doc, format: .pdf, scale: 1)?.write(to: URL(fileURLWithPath: out + ".pdf"))
            }
            if let name = ProcessInfo.processInfo.environment["DESIGNER_SELECT"],
               let node = doc.nodes.values.first(where: { $0.name == name }) {
                editor.selection = [node.id]
                // DESIGNER_EDIT=1 also opens vector edit mode on it (for screenshots).
                if ProcessInfo.processInfo.environment["DESIGNER_EDIT"] == "1", node.isPathBased {
                    editor.editingPathID = node.id
                    editor.selectedPathPoint = 1
                }
            }
            return
        }
        #endif
        editor = Editor()
    }

    init(configuration: ReadConfiguration) throws {
        openedAsLegacy = configuration.file.isRegularFile
        let doc = try Self.pendingImport?.matching(configuration.file, cache: sceneCache)
            ?? DesignPackage.read(configuration.file, cache: sceneCache)
        editor = Editor(document: doc)
    }

    func snapshot(contentType: UTType) throws -> DesignDocument {
        editor.document
    }

    func fileWrapper(snapshot: DesignDocument, configuration: WriteConfiguration) throws -> FileWrapper {
        if !openedAsLegacy {
            return try DesignPackage(snapshot, cache: sceneCache).wrapper(reusing: configuration.existingFile)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return FileWrapper(regularFileWithContents: try encoder.encode(snapshot))
    }
}

extension Editor {
    func savePackageCopy() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.designDocument]
        panel.nameFieldStringValue = "Design Copy.design"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var copy = document
        copy.documentID = UUID()
        Task { [copy] in
            do {
                try await Task.detached(priority: .userInitiated) {
                    try DesignPackage(copy).writeNew(to: url)
                }.value
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch { NSApp.presentError(error) }
        }
    }
}
