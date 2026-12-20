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

    func removePlugin(_ id: String) async throws {
        _ = try await client.exchange(Self.pathComponentPath(["v1", "plugins", id]), method: "DELETE")
    }

    func setPluginEnabled(_ id: String, _ enabled: Bool) async throws {
        let path = Self.pathComponentPath(["v1", "plugins", id, "enabled"])
        try await client.send(path, method: "PUT", body: ["enabled": enabled])
    }

    func savePluginConfig(_ id: String, values: [String: String]) async throws {
        let path = Self.pathComponentPath(["v1", "plugins", id, "config"])
        try await client.send(path, method: "PUT", body: ["values": values])
    }

    /// Has the server look for new and changed plugins in its marketplaces.
    func refreshPluginSources() async throws {
        _ = try await client.exchange("/v1/plugins/sources/refresh", method: "POST")
    }

    func disconnectPluginAccount(_ id: String) async throws {
        _ = try await client.exchange(Self.pathComponentPath(["v1", "plugins", "accounts", id]), method: "DELETE")
    }

    /// Starts a sign-in. `callbackPort` is where the phone listens for the
    /// provider to send its browser back; a server from before it ignores it.
    func connectPlugin(_ id: String, callbackPort: UInt16) async throws -> PluginSignIn {
        let start: PluginConnectionStart = try await client.post(
            Self.pathComponentPath(["v1", "plugins", id, "connect"]), body: ["callback_port": callbackPort]
        )
        if let url = start.authURL, url.scheme == "https", url.host != nil {
            return .oauth(url)
        }
        guard let qr = start.qr, !qr.id.isEmpty else { throw APIError.invalidResponse }
        let path = Self.pathComponentPath(["v1", "plugins", "qr", qr.id])
        return .qr(PluginQRSession(client: client, start: qr, path: path))
    }

    /// Passes the provider's answer, as the browser brought it to the phone,
    /// to the server that asked for it. Its answer is a page for the browser.
    func finishPluginSignIn(_ target: String) async -> LoopbackServer.Response {
        guard URLComponents(string: target)?.path.hasSuffix("/oauth/callback") == true else { return .badRequest }
        do {
            let answer = try await client.exchangeRaw(target, method: "GET")
            if let contentType = answer.contentType, contentType.hasPrefix("text/html") {
                return .init(status: answer.statusCode, headers: ["Content-Type": contentType], body: answer.data)
            }
            return .text(answer.errorMessage, status: answer.statusCode)
        } catch {
            return .text(error.localizedDescription, status: 502)
        }
    }
}

private extension LoopbackServer.Response {
    static func text(_ message: String, status: Int) -> Self {
        .init(status: status, headers: ["Content-Type": "text/plain; charset=utf-8"], body: Data(message.utf8))
    }
}
