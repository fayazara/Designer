import AppKit
import CryptoKit
import Darwin
import Foundation

/// Agent work on designs that aren't open in a window. Each call reads the file, runs the same
/// tool the app runs, saves the result and lets go, so nothing has to be open and nothing stays
/// behind. The command line and the MCP relay do this in their own process when Designer isn't
/// running; the app does it for designs it hasn't got open. Whenever Designer runs, it is the
/// only one to touch the files, so its windows and an agent never save over each other.
@MainActor
enum AgentHeadless {
    /// This process has no windows (`designer …` or `--mcp`), so every design is a file.
    static var isAlone = false
    /// The design this process opened or made last, which calls that name none are about.
    static var current: URL?
    /// Locks and undo history. Tests point it at a temporary folder.
    static var support = URL.applicationSupportDirectory.appending(path: "Designer", directoryHint: .isDirectory)
    static var lockTimeout = 30.0

    // MARK: Which design

    /// The file a call is about, or nil when it is about an open window.
    static func file(for reference: String?) throws -> URL? {
        guard let reference, !reference.isEmpty else {
            guard isAlone else { return nil }
            if let current { return current }
            throw AgentError("Designer isn't open, so say which design: pass \"document\" with a name or path from list_documents, or make one with create_document.")
        }
        if !isAlone, AgentWorkspace.shared.find(reference) != nil { return nil }
        if let url = try locate(reference) { return url }
        guard isAlone else { return nil }
        throw AgentError("No design \"\(reference)\". list_documents lists them; a path works too.")
    }

    /// A design by path, name or id.
    static func locate(_ reference: String) throws -> URL? {
        let path = AgentFiles.expand(reference)
        if path.hasPrefix("/") {
            return FileManager.default.fileExists(atPath: path) ? URL(fileURLWithPath: path).standardizedFileURL : nil
        }
        let files = DesignsFolder.files().map(\.url)
        let named = files.filter {
            $0.lastPathComponent.caseInsensitiveCompare(reference) == .orderedSame
                || $0.deletingPathExtension().lastPathComponent.caseInsensitiveCompare(reference) == .orderedSame
        }
        if named.count > 1 {
            throw AgentError("Several designs are called \"\(reference)\". Give the path: \(named.map(\.path).joined(separator: ", ")).")
        }
        if let only = named.first { return only }
        guard let id = UUID(uuidString: reference) else { return nil }
        return files.first { DesignPackage.documentID(at: $0) == id }
    }

    // MARK: Making and showing

    /// Makes an empty design in the designs folder.
    static func create(named name: String?) throws -> URL {
        let clean = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let base = clean.lowercased().hasSuffix(".design") ? String(clean.dropLast(7)) : clean
        guard !base.hasPrefix(".") else { throw AgentError("A design's name can't start with a dot.") }
        try FileManager.default.createDirectory(at: DesignsFolder.url, withIntermediateDirectories: true)
        // Another process may take the name between looking and writing; then the next one is free.
        for attempt in 0..<5 {
            let url = DesignsFolder.freeURL(named: base)
            do { try DesignPackage(DesignDocument()).writeNew(to: url) } catch {
                if attempt < 4, FileManager.default.fileExists(atPath: url.path) { continue }
                throw AgentError("Couldn't make \(url.path): \(error.localizedDescription)")
            }
            return url.standardizedFileURL
        }
        throw AgentError("Couldn't find a free name for \"\(base)\".")
    }

    static func describe(_ url: URL) async throws -> JSONValue {
        try await locked(url) {
            let file = try OpenFile(url)
            defer { file.close() }
            return AgentHandlers.describe(file.editor, front: nil)
        }
    }

    /// Opens a design in the app, starting it if needed: the only thing agents do that can.
    static func show(_ url: URL) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.addsToRecentItems = false
        do {
            _ = try await NSWorkspace.shared.open([url], withApplicationAt: Bundle.main.bundleURL, configuration: configuration)
        } catch {
            throw AgentError("Couldn't open \(url.lastPathComponent) in Designer: \(error.localizedDescription)")
        }
        // From here on the app has the file; don't answer before it can be reached.
        let path = url.resolvingSymlinksInPath().path
        for _ in 0..<75 {
            let isThere = await Task.detached {
                guard let fd = AgentSocket.connect(),
                      let reply = AgentCLI.ask(fd, ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "list_documents", "arguments": [:]]]),
                      let text = reply["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue,
                      let list = try? JSONValue.decoder.decode(JSONValue.self, from: Data(text.utf8)) else { return false }
                return list["open"]?.arrayValue?.contains { $0["path"]?.stringValue.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } == path } == true
            }.value
            if isThere { return }
            try await Task.sleep(for: .milliseconds(200))
        }
    }

    // MARK: Calls

    static func call(_ name: String, _ args: AgentArguments, at url: URL, as agent: AgentParticipant) async throws -> [JSONValue] {
        if let reason = needsWindow(name, args) {
            throw AgentError("\(reason) This design isn't open in Designer. If the user wants to work on it together, show it to them with open_document {path, show: true}.")
        }
        return try await locked(url) {
            let file = try OpenFile(url)
            defer { file.close() }
            let editor = file.editor, before = editor.document
            if name == "undo" || name == "redo" {
                let journal = Journal(before.documentID)
                let (text, commit) = try await journal.step(editor, agent: agent.name, steps: args.int("steps", default: 1), redo: name == "redo")
                try save(file, before: before)
                try commit()
                return [.text(text)]
            }
            var reply = try await AgentTools.call(name, args, on: editor, as: agent)
            guard !editor.document.hasSameContent(as: before) else { return reply }
            try save(file, before: before)
            do {
                try await Journal(before.documentID).record(from: before, to: editor.document, name: editor.lastActionName ?? name, agent: agent.name)
            } catch {
                reply.append(.text("Saved, but this step can't be undone: \(error.localizedDescription)"))
            }
            return reply
        }
    }

    private static func save(_ file: OpenFile, before: DesignDocument) throws {
        guard !file.editor.document.hasSameContent(as: before) else { return }
        // A window that opened meanwhile holds the old contents and would save over these.
        if isAlone ? AgentSocket.isAnswered : AgentWorkspace.shared.holds(file.url) {
            throw AgentError("This design was just opened in Designer. Nothing was changed; make the same call again.")
        }
        try file.save()
    }

    /// Why a call makes no sense without a window, if it doesn't.
    private static func needsWindow(_ name: String, _ args: AgentArguments) -> String? {
        switch name {
        case "wait_for_user": "There is nobody to wait for."
        case "get_changes": "Changes are only followed while a design is open."
        case "drafts": "The user reviews drafts in Designer."
        case "select_nodes": "There is no window to select in."
        case "manage_pages" where args.optionalString("action") == "select": "There is no window to turn to a page; pass page to the tools instead."
        case "run_command" where AgentCommands.viewing.contains(args.optionalString("command") ?? ""): "That command is about a window."
        default: nil
        }
    }

    // MARK: Files

    /// A design read into an editor of its own.
    private final class OpenFile {
        let url: URL
        let editor: Editor
        private let isLegacy: Bool
        // The editor holds it weakly; a window owns it otherwise.
        private let undo = UndoManager()

        init(_ url: URL) throws {
            // Not the caller's: see DesignPackage.contents(of:).
            let url = URL(fileURLWithPath: url.path)
            self.url = url
            do {
                let wrapper = try DesignPackage.contents(of: url)
                isLegacy = wrapper.isRegularFile
                editor = Editor(document: try DesignPackage.read(wrapper))
            } catch {
                throw AgentError("Couldn't read \(url.path): \(error.localizedDescription) Designer can read ~/Documents/Designer and ~/Downloads.")
            }
            undo.groupsByEvent = false
            editor.undoManager = undo
            undo.beginUndoGrouping()
            VersionStores.forget(editor.document.documentID)
            AgentWorkspace.shared.filed(editor, at: url)
        }

        func close() { AgentWorkspace.shared.filed(editor, at: nil) }

        /// Replaces the file in one step: whatever happens, it is the old design or the new one.
        func save() throws {
            let manager = FileManager.default
            do {
                let staging = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
                defer { try? manager.removeItem(at: staging) }
                let temporary = staging.appending(path: url.lastPathComponent)
                if isLegacy {
                    try VersionHistory.encode(editor.document).write(to: temporary)
                } else {
                    try DesignPackage(editor.document).wrapper().write(to: temporary, options: [], originalContentsURL: nil)
                }
                var failure: NSError?, result = Result<Void, any Error>.success(())
                NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &failure) { target in
                    result = Result { _ = try manager.replaceItemAt(target, withItemAt: temporary) }
                }
                if let failure { throw failure }
                try result.get()
            } catch {
                throw AgentError("Couldn't save \(url.path): \(error.localizedDescription) Nothing was changed.")
            }
        }
    }

    /// One call at a time per design, across processes. The system drops the lock if one dies.
    static func locked<T>(_ url: URL, _ body: () async throws -> T) async throws -> T {
        let folder = support.appending(path: "Locks", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let key = SHA256.hash(data: Data(url.resolvingSymlinksInPath().path.lowercased().utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        let fd = open(folder.appending(path: key).path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw AgentError("Couldn't lock \(url.lastPathComponent) (error \(errno)). Nothing was changed.") }
        defer { close(fd) }
        let deadline = Date().addingTimeInterval(lockTimeout)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            guard Date() < deadline else { throw AgentError("Another command has been working on \(url.lastPathComponent) for a while. Nothing was changed; try again.") }
            try await Task.sleep(for: .milliseconds(25))
        }
        return try await body()
    }

    // MARK: Undo

    /// The steps agents took in one design without a window. An open document keeps its undo
    /// stack in memory; here every call is over once it answers, so the stack is on disk.
    /// Like in the app, an agent undoes its own steps and what others did since stays.
    struct Journal {
        private struct Step: Codable { var agent, name: String; var from, to: UUID }
        private struct Steps: Codable { var done: [Step] = [], undone: [Step] = [] }
        /// Documents kept. Consecutive steps share one.
        private static let limit = 40

        private let folder: URL
        private let store: VersionStore

        @MainActor init(_ document: UUID) {
            folder = AgentHeadless.support.appending(path: "AgentUndo", directoryHint: .isDirectory).appending(path: document.uuidString, directoryHint: .isDirectory)
            store = VersionStore(directory: folder, automaticLimit: Self.limit)
        }

        private var url: URL { folder.appending(path: "steps.json") }

        private func read() -> Steps { (try? JSONDecoder().decode(Steps.self, from: Data(contentsOf: url))) ?? Steps() }

        private func write(_ steps: Steps) throws { try JSONEncoder().encode(steps).write(to: url, options: .atomic) }

        private func keep(_ document: DesignDocument) async throws -> UUID {
            // The store orders by date, in whole seconds, and calls can come faster than that.
            let newest = await store.list().first
            let date = max(Date(), newest?.date.addingTimeInterval(1) ?? .distantPast)
            if let new = try await store.checkpoint(document, kind: .automatic, date: date) { return new.id }
            guard let newest else { throw VersionStoreError.missingVersion }
            return newest.id
        }

        func record(from: DesignDocument, to: DesignDocument, name: String, agent: String) async throws {
            let step = Step(agent: agent, name: name, from: try await keep(from), to: try await keep(to))
            let kept = Set(await store.list().map(\.id))
            var steps = read()
            steps.undone.removeAll { $0.agent == agent }
            steps.done.append(step)
            steps.done.removeAll { !kept.contains($0.from) || !kept.contains($0.to) }
            steps.undone.removeAll { !kept.contains($0.from) || !kept.contains($0.to) }
            try write(steps)
        }

        /// Takes steps back in `editor`. The journal follows with the returned closure, once the
        /// file is saved.
        @MainActor
        func step(_ editor: Editor, agent: String, steps count: Int, redo: Bool) async throws -> (String, () throws -> Void) {
            var steps = read(), names: [String] = [], kept: [String] = []
            for _ in 0..<max(1, count) {
                guard let i = (redo ? steps.undone : steps.done).lastIndex(where: { $0.agent == agent }) else { break }
                let step = redo ? steps.undone[i] : steps.done[i]
                do {
                    let from = try await store.load(redo ? step.from : step.to), to = try await store.load(redo ? step.to : step.from)
                    let merged = try AgentMerge.apply(from: from, to: to, onto: editor.document)
                    editor.perform("Agent: \(redo ? "Redo" : "Undo")", landing: true) { $0 = merged.document }
                    kept += merged.kept
                } catch {
                    if names.isEmpty { throw error }
                    kept.append("\(step.name): \(error.localizedDescription)")
                    break
                }
                names.append(step.name)
                if redo { steps.undone.remove(at: i); steps.done.append(step) } else { steps.done.remove(at: i); steps.undone.append(step) }
            }
            guard !names.isEmpty else { return ("Nothing of yours to \(redo ? "redo" : "undo") in this design.", {}) }
            var text = "\(redo ? "Redid" : "Undid"): \(names.joined(separator: ", "))."
            if !kept.isEmpty { text += " Changed since, so left as they are: \(kept.joined(separator: "; "))." }
            return (text, { try write(steps) })
        }
    }
}

extension VersionStores {
    /// Reads the history again next time: another process may have added to it.
    static func forget(_ documentID: UUID) { drop(VersionStore.directory(forDocumentID: documentID)) }
}
