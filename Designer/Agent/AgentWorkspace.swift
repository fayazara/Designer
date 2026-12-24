import AppKit
import SwiftUI

/// The open documents agents can work on. Each document window registers its editor here when
/// it appears; entries go away with their windows.
@MainActor
final class AgentWorkspace {
    static let shared = AgentWorkspace()

    private struct Entry {
        weak var editor: Editor?
        weak var window: NSWindow?
    }

    private var entries: [Entry] = []

    func register(_ editor: Editor, window: NSWindow?) {
        entries.removeAll { $0.editor == nil || $0.editor === editor }
        entries.append(Entry(editor: editor, window: window))
    }

    func unregister(_ editor: Editor) {
        entries.removeAll { $0.editor == nil || $0.editor === editor }
    }

    /// Live documents, front-most window first.
    var editors: [Editor] {
        entries.removeAll { $0.editor == nil }
        let order = NSApp?.orderedWindows ?? []
        func rank(_ e: Entry) -> Int { e.window.flatMap { order.firstIndex(of: $0) } ?? Int.max }
        return entries.sorted { rank($0) < rank($1) }.compactMap(\.editor)
    }

    /// The copy a draft is made on stands for the window it belongs to.
    func window(of editor: Editor) -> NSWindow? {
        let editor = editor.draftHost ?? editor
        return entries.first { $0.editor === editor }?.window
    }

    func nsDocument(of editor: Editor) -> NSDocument? {
        window(of: editor)?.windowController?.document as? NSDocument
    }

    func id(of editor: Editor) -> String { editor.document.documentID.uuidString }

    func title(of editor: Editor) -> String {
        nsDocument(of: editor)?.displayName ?? window(of: editor)?.title ?? "Untitled"
    }

    /// The document a tool call names: its id, file name or path; otherwise the front-most one.
    /// With nothing open, a new document is made so an agent can always start working.
    func resolve(_ reference: String?) async throws -> Editor {
        let all = editors
        if let reference, !reference.isEmpty {
            if let e = all.first(where: { id(of: $0).caseInsensitiveCompare(reference) == .orderedSame }) { return e }
            if let e = all.first(where: { title(of: $0).caseInsensitiveCompare(reference) == .orderedSame }) { return e }
            if let e = all.first(where: { nsDocument(of: $0)?.fileURL?.path == reference }) { return e }
            throw AgentError("No open document \"\(reference)\". Call list_documents for the open ones.")
        }
        if let key = NSApp.keyWindow ?? NSApp.mainWindow, let e = all.first(where: { window(of: $0) === key }) { return e }
        if let first = all.first { return first }
        return try await newDocument()
    }

    /// Opens a new untitled document and waits for its window.
    func newDocument() async throws -> Editor {
        let before = Set(editors.map(ObjectIdentifier.init))
        NSDocumentController.shared.newDocument(nil)
        for _ in 0..<50 {
            if let e = editors.first(where: { !before.contains(ObjectIdentifier($0)) }) { return e }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw AgentError("Designer could not open a new document.")
    }

    /// Opens a .design file and waits for its window.
    func open(_ url: URL) async throws -> Editor {
        if let e = editors.first(where: { nsDocument(of: $0)?.fileURL?.standardizedFileURL == url.standardizedFileURL }) { return e }
        let before = Set(editors.map(ObjectIdentifier.init))
        do {
            _ = try await NSDocumentController.shared.openDocument(withContentsOf: url, display: true)
        } catch {
            throw AgentError("Couldn't open \(url.path): \(error.localizedDescription) Designer can open files in ~/Documents/Designer, ~/Downloads, or ones the user opened before.")
        }
        for _ in 0..<50 {
            if let e = editors.first(where: { !before.contains(ObjectIdentifier($0)) }) { return e }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw AgentError("Opened \(url.lastPathComponent) but its window didn't appear.")
    }
}

/// Registers the window's editor with `AgentWorkspace`, so agents can find the document.
struct AgentWindowRegistrar: NSViewRepresentable {
    let editor: Editor

    func makeNSView(context: Context) -> NSView { Probe(editor: editor) }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class Probe: NSView {
        let editor: Editor
        init(editor: Editor) {
            self.editor = editor
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { AgentWorkspace.shared.register(editor, window: window) } else { AgentWorkspace.shared.unregister(editor) }
        }
    }
}
