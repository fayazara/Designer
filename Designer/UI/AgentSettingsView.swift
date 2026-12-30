import AppKit
import SwiftUI

/// Settings ▸ Agents: the switch for the local MCP server and the one-line setup for the agents
/// people use most.
struct AgentSettingsView: View {
    @AppStorage(AgentPreferences.enabledKey) private var isEnabled = true
    @State private var copied: Setup?
    @State private var connections = 0

    private enum Setup: String, CaseIterable, Identifiable {
        case command = "Command line, for every agent"
        case claudeCode = "Claude Code (MCP)"
        case claudeLive = "Claude Code, answering your comments"
        case codex = "Codex (MCP)"
        case json = "Other MCP clients"
        var id: Self { self }
    }

    /// The relay is this very binary run with `--mcp`, so the command is right for whichever copy
    /// of the app is showing it.
    private var executablePath: String {
        Bundle.main.executableURL?.path ?? "/Applications/Designer.app/Contents/MacOS/Designer"
    }

    private func command(for setup: Setup) -> String {
        let quoted = "'\(executablePath.replacingOccurrences(of: "'", with: "'\\''"))'"
        switch setup {
        case .command:
            let script = (Bundle.main.url(forResource: "designer", withExtension: nil)?.path ?? "/Applications/Designer.app/Contents/Resources/designer").replacingOccurrences(of: "'", with: "'\\''")
            return "'\(script)' setup"
        case .claudeCode: return "claude mcp add --scope user designer -- \(quoted) \(AgentSocket.relayArgument)"
        case .claudeLive: return "CLAUDE_CODE_EXPERIMENTAL_MCP_EVENTS=1 claude"
        case .codex: return "codex mcp add designer -- \(quoted) \(AgentSocket.relayArgument)"
        case .json:
            let config: JSONValue = ["mcpServers": ["designer": ["command": .string(executablePath), "args": [.string(AgentSocket.relayArgument)]]]]
            return config.compactString
        }
    }

    var body: some View {
        Form {
            Section {
                Toggle("Allow AI agents", isOn: $isEnabled)
                    .onChange(of: isEnabled) { _, _ in AgentServer.shared.updateForPreference() }
            } footer: {
                Text(isEnabled
                     ? (connections == 0 ? "No agents connected." : "\(connections) agent\(connections == 1 ? "" : "s") connected.")
                     : "Agents can't read or change your documents.")
                    .foregroundStyle(.secondary)
            }

            if isEnabled {
                Section {
                    ForEach(Setup.allCases) { setup in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(setup.rawValue)
                                Spacer()
                                Button(copied == setup ? "Copied" : "Copy") { copy(setup) }
                                    .controlSize(.small)
                            }
                            Text(command(for: setup))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    Text("Connect an agent")
                } footer: {
                    Text("Run a command once in a terminal. The first puts the designer command on your PATH and teaches it to Claude Code, Codex and other agents, so they find it by themselves. MCP does the same work, for agents that can’t run commands. While Designer is open, agents work on your open documents over a private connection on this Mac. While it isn't, they work on the saved files and don't open it unless you ask to see one. Every change can be undone.\n\nStarted the way that answers your comments, Claude Code can subscribe to what you say in Designer, so a comment gets it going even when it has finished. This is a beta feature of Claude Code.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { connections = AgentServer.shared.connectionCount }
        .onReceive(NotificationCenter.default.publisher(for: .agentConnectionsChanged)) { _ in
            connections = AgentServer.shared.connectionCount
        }
    }

    private func copy(_ setup: Setup) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command(for: setup), forType: .string)
        copied = setup
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if copied == setup { copied = nil }
        }
    }
}
