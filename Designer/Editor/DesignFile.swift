import Combine
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let designDocument = UTType(exportedAs: "com.fayazahmed.designer.document")
}

/// The on-disk document. It owns the editor; saving snapshots the editor's document value.
final class DesignFile: ReferenceFileDocument {
    static var readableContentTypes: [UTType] { [.designDocument] }

    let editor: Editor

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
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        let doc = try JSONDecoder().decode(DesignDocument.self, from: data)
        editor = Editor(document: doc)
    }

    func snapshot(contentType: UTType) throws -> DesignDocument {
        editor.document
    }

    func fileWrapper(snapshot: DesignDocument, configuration: WriteConfiguration) throws -> FileWrapper {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return FileWrapper(regularFileWithContents: try encoder.encode(snapshot))
    }
}
