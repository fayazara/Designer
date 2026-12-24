import SwiftUI

/// The agents Designer has a logo for, recognised by what they call themselves.
nonisolated enum AgentBrand: String, CaseIterable {
    case claude, codex, opencode, grok, antigravity, gemini

    init?(_ agent: String) {
        let plain = agent.lowercased().filter(\.isLetter)
        guard let found = Self.allCases.first(where: { plain.contains($0.rawValue) }) else { return nil }
        self = found
    }

    var name: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .opencode: "OpenCode"
        case .grok: "Grok"
        case .antigravity: "Antigravity"
        case .gemini: "Gemini"
        }
    }

    var asset: String { "agent.\(rawValue)" }
}

/// An agent's logo, beside its name; nothing for one we don't know.
struct AgentLogo: View {
    let agent: String?
    var size: CGFloat = 16

    var body: some View {
        if let brand = agent.flatMap({ AgentBrand($0) }) {
            Image(brand.asset).resizable().interpolation(.high).scaledToFit()
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }
}
