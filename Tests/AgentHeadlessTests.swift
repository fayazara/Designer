import AppKit
import Foundation
import Testing
@testable import DesignerRendering

/// Tools on designs that are only files.
@MainActor @Suite(.serialized)
final class AgentHeadlessTests {
    private let folder: URL
    private let url: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "headless-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        AgentHeadless.support = folder.appending(path: "Support")
        url = folder.appending(path: "Login.design")
        try DesignPackage(DesignDocument()).writeNew(to: url)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    private func agent(_ name: String = "tester") -> AgentParticipant {
        let a = AgentParticipant()
        a.introduce(["name": .string(name)])
        return a
    }

    /// Every call is a new agent and a new editor, as with the command line.
    @discardableResult
    private func call(_ name: String, _ args: [String: JSONValue] = [:], at path: URL? = nil, by who: String = "tester") async throws -> String {
        var args = args
        args["document"] = .string((path ?? url).path)
        return try await AgentTools.call(name, AgentArguments(.object(args)), as: agent(who)).compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
    }

    private func names(_ path: URL? = nil) throws -> Set<String> { Set(try DesignPackage.read(at: path ?? url).nodes.values.map(\.name)) }
    private func layer(_ name: String) -> [String: JSONValue] { ["nodes": [["type": "rectangle", "name": .string(name), "width": 10, "height": 10]]] }

    @Test func aCallReadsChangesAndSaves() async throws {
        let id = try DesignPackage.read(at: url).documentID
        try await call("create_nodes", layer("Box"))
        #expect(try names() == ["Box"])
        #expect(try DesignPackage.read(at: url).documentID == id && DesignPackage.documentID(at: url) == id)
        #expect(try await call("get_tree").contains("Box"))
        let info = try await call("get_document")
        #expect(info.contains("\"title\":\"Login\"") && info.contains(url.lastPathComponent))
        #expect(AgentWorkspace.shared.find(url.path) == nil)
        #expect(try await AgentTools.call("get_screenshot", AgentArguments(["document": .string(url.path)]), as: agent()).contains { $0["type"]?.stringValue == "image" })
    }

    @Test func readingLeavesTheFileAlone() async throws {
        try await call("create_nodes", layer("Box"))
        let before = try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int
        for tool in ["get_tree", "get_document", "get_styles", "check_design", "save_document"] { try await call(tool) }
        #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int == before)
    }

    @Test func anErrorChangesNothing() async throws {
        try await call("create_nodes", layer("Box"))
        await #expect(throws: AgentError.self) { try await self.call("create_nodes", ["nodes": [["type": "rectangle", "name": "Good"], ["type": "nonsense"]]]) }
        #expect(try names() == ["Box"])
    }

    @Test func undoOutlivesTheProcessAndIsYourOwn() async throws {
        for n in ["A", "B", "C"] { try await call("create_nodes", layer(n)) }
        try await call("create_nodes", layer("Other"), by: "someone")
        #expect(try await call("undo", ["steps": 2]).hasPrefix("Undid"))
        #expect(try names() == ["A", "Other"])
        try await call("redo")
        #expect(try names() == ["A", "B", "Other"])
        // The user worked on it in the app meanwhile.
        var doc = try DesignPackage.read(at: url)
        doc.brief = "Mine"
        try DesignPackage(doc).wrapper().write(to: url, options: .atomic, originalContentsURL: nil)
        try await call("undo")
        #expect(try names() == ["A", "Other"])
        #expect(try DesignPackage.read(at: url).brief == "Mine")
        try await call("create_nodes", layer("D"))
        #expect(try await call("redo").contains("Nothing"))
        #expect(try await call("undo", by: "nobody").contains("Nothing"))
    }

    @Test func callsAtTheSameTimeAllLand() async throws {
        let jobs = (0..<12).map { i in Task { try await self.call("create_nodes", self.layer("N\(i)")) } }
        for j in jobs { _ = try await j.value }
        #expect(try names().count == 12)
    }

    @Test func aLockedDesignIsRefusedNotBroken() async throws {
        AgentHeadless.lockTimeout = 0.1
        defer { AgentHeadless.lockTimeout = 30 }
        try await AgentHeadless.locked(url) {
            await #expect(throws: AgentError.self) { try await self.call("create_nodes", self.layer("X")) }
        }
        try await call("create_nodes", layer("X"))
        #expect(try names() == ["X"])
    }

    @Test func legacyFilesStayLegacy() async throws {
        let old = folder.appending(path: "Old.design")
        try VersionHistory.encode(DesignDocument()).write(to: old)
        try await call("create_nodes", layer("Box"), at: old)
        #expect(try FileWrapper(url: old).isRegularFile)
        #expect(try names(old) == ["Box"])
        #expect(DesignPackage.documentID(at: old) != nil)
    }

    @Test func whatNeedsAWindowSaysSo() async throws {
        for (tool, args) in [("wait_for_user", [:]), ("get_changes", [:]), ("select_nodes", ["ids": ["A"]]), ("drafts", ["action": "start"]), ("run_command", ["command": "zoom_to_fit"])] as [(String, [String: JSONValue])] {
            let error = await #expect(throws: AgentError.self) { try await self.call(tool, args) }
            #expect(error?.message.contains("isn't open") == true, "\(tool)")
        }
        let broken = folder.appending(path: "Broken.design")
        try Data("nope".utf8).write(to: broken)
        await #expect(throws: AgentError.self) { try await self.call("get_tree", at: broken) }
        #expect(try Data(contentsOf: broken) == Data("nope".utf8))
    }

    /// The command line connects to the app anew for every call.
    @Test func aPassingAgentIsOneAgent() async throws {
        let editor = Editor(document: DesignDocument()), undo = UndoManager()
        editor.undoManager = undo
        func pass(_ tool: String, _ args: JSONValue = [:]) async throws -> String {
            let a = AgentParticipant()
            a.introduce(["name": "claude-code", AgentParticipant.passingKey: true])
            defer { a.leave([editor]) }
            return try await AgentTools.call(tool, AgentArguments(args), on: editor, as: a).compactMap { $0["text"]?.stringValue }.joined(separator: "\n")
        }
        _ = try await pass("create_nodes", .object(layer("Box")))
        editor.perform("Rename") { d in for id in Array(d.nodes.keys) { d.nodes[id]?.name = "Renamed" } }
        #expect(try await pass("get_changes").contains("Renamed"))
        #expect(try await !pass("get_changes").contains("Renamed"))
        _ = try await pass("drafts", ["action": "start", "name": "Idea"])
        _ = try await pass("create_nodes", .object(layer("Drafted")))
        #expect(editor.document.nodes.count == 1 && editor.drafts.first?.editor.document.nodes.count == 2)
    }
}
