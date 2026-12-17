import Foundation

struct PluginSignIn: Decodable {
    let auth_url: URL?
    let qr: PluginQR?
}

struct PluginQR: Decodable, Identifiable {
    let session_id: String
    let status: String
    let code: String?
    let error: String?
    let instructions: [String]?

    var id: String { session_id }
}

extension SessionRepository {
    func installPlugin(_ plugin: Plugin) async throws {
        var body = ["plugin_id": plugin.id]
        body["source_id"] = plugin.source?.id
        let result: InstalledPlugins = try await client.post("/v1/plugins/install", body: body)
        guard result.plugins.contains(where: { $0.id == plugin.id }) else {
            throw APIError.unsupported("The plugin was not installed.")
        }
    }

    func enablePlugin(_ id: String) async throws {
        let path = Self.pathComponentPath(["v1", "plugins", id, "enabled"])
        try await client.send(path, method: "PUT", body: ["enabled": true])
    }

    func connectPlugin(_ id: String) async throws -> PluginSignIn {
        let path = id == "github" && self is CloudSessionRepository
            ? "/v1/github/oauth/start"
            : Self.pathComponentPath(["v1", "plugins", id, "connect"])
        return try await client.post(path)
    }
}
