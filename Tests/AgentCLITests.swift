import Foundation
import Testing
@testable import DesignerRendering

/// The `designer` command: what its words mean, before anything runs.
@MainActor
struct AgentCLITests {
    private func parse(_ words: String..., files: [String: String] = [:], stdin: String? = nil, environment: [String: String] = [:]) throws -> AgentCLI.Call {
        let request = try AgentCLI.parse(words, folder: "/work", environment: environment) { source in
            switch source {
            case .standardInput: return Data(try #require(stdin).utf8)
            case .file(let path):
                guard let text = files[path] else { throw AgentCLI.Usage("missing \(path)") }
                return Data(text.utf8)
            }
        }
        guard case .call(let call) = request else { throw AgentError("not a call") }
        return call
    }

    @Test func everyToolHasOneCommandAndItsWordsExist() throws {
        #expect(Set(AgentCLI.commands.map(\.tool)) == AgentTools.names)
        #expect(Set(AgentCLI.commands.map(\.name)).count == AgentCLI.commands.count)
        for c in AgentCLI.commands {
            let tool = try #require(AgentTools.definitions.first { $0["name"]?.stringValue == c.tool })
            let known = try #require(tool["inputSchema"]?["properties"]?.objectValue)
            for word in c.words + c.fixed.keys { #expect(known[word] != nil, "\(c.name) \(word)") }
            #expect(AgentCLI.command(c.tool)?.tool == c.tool)
            #expect(try AgentCLI.help(c.name).contains("Usage: designer \(c.name)"))
        }
    }

    @Test func wordsAndFlagsFillArguments() throws {
        #expect(try parse("nodes", "Login", "A1", "B2", "--depth", "2").arguments == ["document": "Login", "ids": ["A1", "B2"], "depth": 2])
        #expect(try parse("get_screenshot", "--doc", "Login", "A1", "--max-size=800").arguments == ["document": "Login", "ids": ["A1"], "maxSize": 800])
        #expect(try parse("find", "Login", "--types", "text,frames", "--all-pages", "Sign in").arguments == ["document": "Login", "types": ["text", "frames"], "allPages": true, "query": "Sign in"])
        #expect(try parse("replace-text", "Login", "--", "-1", "--x").arguments == ["document": "Login", "find": "-1", "replace": "--x"])
        #expect(try parse("run", "Login", "create-component", "A1").arguments["command"] == "create_component")
        #expect(try parse("drafts", "--action", "list", "Login").arguments == ["document": "Login", "action": "list"])
    }

    @Test func onlyOpenShows() throws {
        #expect(try parse("open", "Login").arguments == ["path": "Login", "show": true])
        #expect(try parse("new", "Login").arguments == ["name": "Login", "show": false])
        #expect(try parse("new", "Login", "--show").arguments["show"] == true)
        #expect(try parse("open", "Login", "--no-show").arguments["show"] == false)
    }

    @Test func valuesComeFromFilesAndStandardInput() throws {
        let layer = #"{"type":"frame"}"#
        for call in [try parse("create", "Login", layer), try parse("create", "Login", "[\(layer)]"), try parse("create", "Login", "-", stdin: layer),
                     try parse("create", "Login", "@spec.json", files: ["/work/spec.json": layer]), try parse("create", "Login", "--nodes=@/a/b.json", files: ["/a/b.json": layer]),
                     try parse("create", "Login", "--json", #"{"nodes":[{"type":"frame"}]}"#), try parse("create", "Login", #"{"nodes":[{"type":"frame"}]}"#)] {
            #expect(call.arguments == ["document": "Login", "nodes": [["type": "frame"]]])
        }
        #expect(try parse("brief", "Login", "@@home").arguments["text"] == "@home")
        #expect(throws: AgentCLI.Usage.self) { try parse("create", "-", "-", stdin: "x") }
    }

    @Test func pathsAreFromTheCurrentFolder() throws {
        #expect(try parse("tree", "./a.design").arguments["document"] == "/work/a.design")
        #expect(try parse("tree", "a.design").arguments["document"] == "a.design")
        #expect(try parse("export", "Login", "A1", "--format", "png", "--path", "icons/").arguments["path"] == "/work/icons/")
        #expect(try parse("compare", "Login", "A1", "@shot.png").arguments["src"] == "/work/shot.png")
        #expect(try parse("screenshot", "Login", "-o", "s.png").out == "/work/s.png")
        #expect(try parse("screenshot", "Login", environment: ["DESIGNER_CLI_OUT": "/stage/s.png"]).out == "/stage/s.png")
        #expect(AgentCLI.numbered("/a/s.png", 1).path == "/a/s-2.png")
    }

    @Test func mistakesAreCaughtBeforeAnythingRuns() {
        for words in [["frobnicate"], ["tree", "Login", "--dept", "3"], ["tree", "Login", "--depth", "x"], ["tree", "Login", "--depth", "1.5"], ["tree", "Login", "--depth"],
                      ["tree", "Login", "A", "B"], ["create", "Login"], ["create", "Login", "{nope"], ["export", "Login", "A1", "--format", "gif"], ["find", "Login", "--types", "blob"],
                      ["create", "Login", "--json", #"{"noods":[]}"#], ["create", "Login", "--json", "[]"], ["open"]] {
            #expect(throws: AgentCLI.Usage.self, "\(words)") { try AgentCLI.parse(words, folder: "/work", environment: [:]) { _ in Data() } }
        }
    }

    @Test func helpListsEveryCommandOnce() {
        let listed = AgentCLI.groups.flatMap(\.names) + ["guide"]
        #expect(Set(listed).count == listed.count)
        let left = AgentCLI.commands.filter { !listed.contains($0.name) }.map(\.name)
        #expect(left.sorted() == ["delete-style", "save"])
        for name in listed { #expect(AgentCLI.command(name)?.summary?.isEmpty == false, "\(name)") }
    }

    @Test func nearMissesPointAtTheCommand() {
        #expect(AgentCLI.unknown("add").contains("designer create"))
        #expect(AgentCLI.unknown("screenshots").contains("designer screenshot"))
        #expect(!AgentCLI.unknown("frobnicate").contains("Did you mean"))
        for word in ["add", "edit", "rm", "ls", "render", "lint", "tokens", "docs"] { #expect(AgentCLI.command(word) == nil) }
    }

    /// Agents choose a skill by its description, which has to fit in what they read of it.
    @Test func theSkillIsWellFormed() throws {
        let lines = AgentGuide.skill.split(separator: "\n", omittingEmptySubsequences: false)
        #expect(lines[0] == "---" && lines[1] == "name: designer" && lines[3] == "---")
        let description = try #require(lines[2].hasPrefix("description: ") ? lines[2].dropFirst(13) : nil)
        #expect(description.count <= 1024 && !description.contains(": "))
        #expect(AgentGuide.skill.contains("Installed by `designer setup`"))
        #expect(AgentGuide.skill.contains("designer guide design"))
    }
}
