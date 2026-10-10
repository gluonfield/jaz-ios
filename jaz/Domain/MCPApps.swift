import Foundation

/// An MCP App a person opens directly, as OpenAI's MCP extensions declare on
/// its tool: a sidebar app, a thread tab, or a viewer for files with the given
/// extensions. Mirrors the desktop's `MCPEntrypoint`.
struct MCPEntrypoint: Codable, Hashable, Identifiable, Sendable {
    var serverID: String
    var tool: String
    var type: String
    var title: String
    var icon: String?

    var id: String { "\(serverID)/\(tool)" }
    var isSidebarApp: Bool { type == "global" }

    enum CodingKeys: String, CodingKey {
        case serverID = "server_id"
        case tool
        case type
        case title
        case icon
    }
}

struct MCPEntrypointsResponse: Decodable, Sendable {
    var entrypoints: [MCPEntrypoint]?
}

struct MCPAppResourceResponse: Decodable, Sendable {
    var html: String
}

/// A sidebar app opened at an app-relative path.
struct MCPAppDeepLink: Hashable, Sendable {
    var tool: String
    var path: String

    /// Reads OpenAI's MCP extensions deep link to a sidebar app:
    /// `{codex|chatgpt}://plugins/{pluginId}/app/{toolName}?path=…`.
    init?(_ url: URL) {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "codex" || scheme == "chatgpt",
              url.host?.lowercased() == "plugins",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }
        let parts = components.path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4, parts[0].isEmpty, !parts[1].isEmpty, parts[2] == "app", !parts[3].isEmpty else { return nil }
        let path = components.queryItems?.first { $0.name == "path" }?.value ?? "/"
        guard path.hasPrefix("/") else { return nil }
        tool = parts[3]
        self.path = path
    }
}
