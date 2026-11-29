import Foundation

struct PushRegistrationAPI {
    let client: APIClient
    let mode: ServerMode
    let installationID: String

    private var path: String {
        mode == .cloud ? "/v1/devices/push" : "/v1/mobile/push"
    }

    func configured() async throws -> Bool {
        struct Status: Decodable {
            var configured: Bool
        }
        let status: Status = try await client.get(path)
        return status.configured
    }

    func register(token: String, environment: String) async throws {
        struct Registration: Encodable {
            var token: String
            var environment: String
            var installationID: String

            enum CodingKeys: String, CodingKey {
                case token, environment
                case installationID = "installation_id"
            }
        }
        try await client.send(path, method: mode == .cloud ? "POST" : "PUT", body: Registration(
            token: token, environment: environment, installationID: installationID
        ))
    }

    func unregister() async throws {
        let target = mode == .cloud
            ? CloudSessionRepository.queryPath(path, queryItems: [URLQueryItem(name: "installation_id", value: installationID)])
            : path
        try await client.send(target, method: "DELETE", body: Optional<String>.none)
    }
}
