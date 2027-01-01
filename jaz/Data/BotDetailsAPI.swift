import Foundation

extension SessionRepository {
    func botThreads(botID: String, limit: Int) async throws -> BotThreadPage {
        try await client.get(Self.queryPath(
            Self.pathComponentPath(["v1", "bots", botID, "threads"]),
            queryItems: [URLQueryItem(name: "limit", value: String(limit))]
        ))
    }

    func botArtifacts(botID: String, before: String?) async throws -> BotArtifactPage {
        let path = Self.pathComponentPath(["v1", "bots", botID, "artifacts"])
        guard let before else { return try await client.get(path) }
        return try await client.get(Self.queryPath(path, queryItems: [URLQueryItem(name: "before", value: before)]))
    }
}
