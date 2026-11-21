import Foundation

/// Desktop's display names for ACP agents (`agentLabel`).
enum AgentLabel {
    /// Curated names, else the slug title-cased ("local_helper" reads
    /// "Local Helper"); "Agent" when there is none.
    static func name(_ agent: String?) -> String {
        let slug = (agent ?? "").trimmed
        if slug.isEmpty { return "Agent" }
        let key = slug.lowercased()
            .split { $0 == "-" || $0.isWhitespace }
            .joined(separator: "_")
        if let known = knownNames[key] { return known }
        return slug
            .split { $0 == "_" || $0 == "-" || $0.isWhitespace }
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }

    private static let knownNames = [
        "jaz": "Jaz",
        "codex": "Codex",
        "claude": "Claude",
        "kimi": "Kimi",
        "grok": "Grok",
        "opencode": "OpenCode",
        "antigravity": "Antigravity",
        "copilot": "GitHub Copilot"
    ]
}
