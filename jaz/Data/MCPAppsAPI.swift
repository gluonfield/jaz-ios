import Foundation

/// Shared `/v1/mcp/apps` HTTP client used identically by Local (`RemoteSessionRepository`)
/// and Jaz Cloud (`CloudSessionRepository`), mirroring `PublishedAppsAPI`.
struct MCPAppsAPI {
    private static let queryUnreserved = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))

    let client: APIClient

    func entrypoints() async throws -> [MCPEntrypoint] {
        let response: MCPEntrypointsResponse = try await client.get("/v1/mcp/apps")
        return response.entrypoints ?? []
    }

    func appHTML(serverID: String, tool: String) async throws -> String {
        let encodedTool = tool.addingPercentEncoding(withAllowedCharacters: Self.queryUnreserved) ?? tool
        let path = Self.pathComponentPath(["v1", "mcp", "apps", serverID, "resource"]) + "?tool=" + encodedTool
        let response: MCPAppResourceResponse = try await client.get(path)
        return response.html
    }

    func callTool(serverID: String, request: Data) async throws -> Data {
        try await client.postJSON(
            Self.pathComponentPath(["v1", "mcp", "apps", serverID, "tools", "call"]),
            json: request
        )
    }

    private static func pathComponentPath(_ components: [String]) -> String {
        "/" + components.map {
            $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? $0
        }.joined(separator: "/")
    }
}
