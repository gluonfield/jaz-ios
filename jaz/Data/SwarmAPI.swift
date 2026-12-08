import Foundation

struct SwarmAPI {
    let client: APIClient

    func overview(sessionID: String, before: Int? = nil) async throws -> SwarmOverview? {
        let path = path(sessionID)
        var components = URLComponents()
        components.percentEncodedPath = path
        if let before {
            components.queryItems = [URLQueryItem(name: "before_seq", value: String(before))]
        }
        do {
            return try await client.get(components.string ?? path)
        } catch APIError.http(404, _) {
            return nil
        }
    }

    func screenshot(sessionID: String, sequence: Int, index: Int) async throws -> Data {
        try await client.getData("\(path(sessionID))/screenshots/\(sequence)/\(index)", accept: "image/*")
    }

    private func path(_ sessionID: String) -> String {
        CloudSessionRepository.threadPath(sessionID, "swarm")
    }
}
