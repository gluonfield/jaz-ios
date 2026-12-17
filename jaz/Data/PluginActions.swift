import Foundation

enum PluginSignIn {
    case oauth(URL)
    case qr(PluginQRSession)
}

struct PluginQRSession: Identifiable {
    let client: APIClient
    let start: PluginQR
    let path: String

    var id: String { start.id }

    func poll() async throws -> PluginQR {
        try await client.get(path + "/status")
    }

    func submit(_ password: String) async throws -> PluginQR {
        try await client.post(path + "/password", body: ["password": password])
    }

    func close() async {
        _ = try? await client.exchange(path, method: "DELETE")
    }
}

struct PluginQR: Decodable {
    let id: String
    let status: String
    let code: String?
    let error: String?
    let instructions: [String]?

    enum CodingKeys: String, CodingKey {
        case id = "session_id"
        case status, code, error, instructions
    }
}

private struct PluginConnectionStart: Decodable {
    let authURL: URL?
    let qr: PluginQR?

    enum CodingKeys: String, CodingKey {
        case authURL = "auth_url"
        case qr
    }
}

extension SessionRepository {
    func installPlugin(_ plugin: Plugin) async throws {
        var body = ["plugin_id": plugin.id]
        body["source_id"] = plugin.source?.id
        let result: PluginCatalog = try await client.post("/v1/plugins/install", body: body)
        guard result.plugins.contains(where: { $0.id == plugin.id && $0.installed != false }) else {
            throw APIError.unsupported("The plugin was not installed.")
        }
    }

    func enablePlugin(_ id: String) async throws {
        let path = Self.pathComponentPath(["v1", "plugins", id, "enabled"])
        try await client.send(path, method: "PUT", body: ["enabled": true])
    }

    func pluginConnectPath(_ id: String) -> String {
        Self.pathComponentPath(["v1", "plugins", id, "connect"])
    }

    func connectPlugin(_ id: String) async throws -> PluginSignIn {
        let start: PluginConnectionStart = try await client.post(pluginConnectPath(id))
        if let url = start.authURL, url.scheme == "https", url.host != nil {
            return .oauth(url)
        }
        guard let qr = start.qr, !qr.id.isEmpty else { throw APIError.invalidResponse }
        let path = Self.pathComponentPath(["v1", "plugins", "qr", qr.id])
        return .qr(PluginQRSession(client: client, start: qr, path: path))
    }
}
