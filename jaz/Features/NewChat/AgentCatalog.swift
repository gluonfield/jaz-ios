import SwiftUI

// MARK: - Agent iconography

struct AgentVisual {
    let assetName: String?
    let displayName: String
}

enum AgentCatalog {
    static let fallbackSymbol = "cpu"

    static func visual(for agent: String) -> AgentVisual {
        let key = canonical(agent)
        return AgentVisual(
            assetName: assetName(for: key),
            displayName: displayName(for: key, raw: agent)
        )
    }

    static func canonical(_ agent: String) -> String {
        var key = agent.trimmed.lowercased()
        if key.hasPrefix("acp:") {
            key = String(key.dropFirst(4))
        }
        switch key {
        case "claude-code", "anthropic", "claude_oauth", "bedrock": return "claude"
        case "openai", "codex_oauth", "azure_openai", "openai_compatible": return "codex"
        case "xai": return "grok"
        case "gemini", "vertex", "vertex_gemini", "vertex_interactions", "antigravity_oauth", "google": return "antigravity"
        default: return key
        }
    }

    private static func displayName(for key: String, raw: String) -> String {
        switch key {
        case "claude": return "Claude"
        case "codex": return "Codex"
        case "grok": return "Grok"
        case "opencode": return "OpenCode"
        case "antigravity": return "Antigravity"
        default: return raw
        }
    }

    private static func assetName(for key: String) -> String? {
        switch key {
        case "claude": return "AgentLogo-claude"
        case "codex": return "AgentLogo-codex"
        case "grok": return "AgentLogo-grok"
        case "opencode": return "AgentLogo-opencode"
        case "antigravity": return "AgentLogo-antigravity"
        default: return nil
        }
    }

    // Per-mark optical sizing so the glyphs read at the same visual
    // weight — mirrors `SIZES` in AgentLogo.tsx.
    static func opticalScale(forCanonical key: String) -> CGFloat {
        switch key {
        case "claude": return 1.0
        case "codex": return 17.0 / 18.0
        case "grok": return 16.0 / 18.0
        case "opencode": return 15.0 / 18.0
        case "antigravity": return 16.0 / 18.0
        default: return 16.0 / 18.0
        }
    }
}

struct AgentLogoView: View {
    let agent: String
    var size: CGFloat = 16

    var body: some View {
        let key = AgentCatalog.canonical(agent)
        let scaled = size * AgentCatalog.opticalScale(forCanonical: key)
        if let asset = AgentCatalog.visual(for: agent).assetName {
            Image(asset)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: scaled, height: scaled)
        } else {
            Image(systemName: AgentCatalog.fallbackSymbol)
                .font(.jazSystem(scaled * 0.85, weight: .semibold))
        }
    }
}
