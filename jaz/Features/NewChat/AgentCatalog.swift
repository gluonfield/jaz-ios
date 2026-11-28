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

    nonisolated static func canonical(_ agent: String) -> String {
        let trimmed = agent.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let key = trimmed.hasPrefix("acp:") ? String(trimmed.dropFirst(4)) : trimmed
        return canonicalHint(key) ?? key
    }

    /// Infers a canonical agent identifier from an ordered list of hints
    /// (runtime agent, profile ID, provider, model), defaulting to `"codex"`.
    nonisolated static func infer(hints: [String?], fallback: String = "codex") -> String {
        for hint in hints {
            if let resolved = canonicalHint(hint) {
                return resolved
            }
        }
        return fallback
    }

    nonisolated static func canonicalHint(_ raw: String?) -> String? {
        guard var value = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !value.isEmpty
        else { return nil }
        if value.hasPrefix("acp:") {
            value = String(value.dropFirst(4))
        }
        if value.contains("claude") || value.contains("anthropic") || value.contains("bedrock") {
            return "claude"
        }
        if value.contains("antigravity") || value.contains("gemini") || value.contains("vertex") || value.contains("google") {
            return "antigravity"
        }
        if value.contains("grok") || value.contains("xai") {
            return "grok"
        }
        if value.contains("opencode") {
            return "opencode"
        }
        if value.contains("codex")
            || value.contains("openai")
            || value.contains("gpt")
            || value.hasPrefix("o1")
            || value.hasPrefix("o3")
            || value.hasPrefix("o4") {
            return "codex"
        }
        return nil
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
