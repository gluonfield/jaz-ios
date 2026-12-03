/// The bot identity files served by both Local Jaz and Jaz Cloud.
struct BotFilesAPI {
    let client: APIClient

    func list(botID: String) async throws -> [BotFile] {
        let response: FilesResponse = try await client.get(Self.path(botID: botID))
        return (response.files ?? []).compactMap(\.file)
    }

    /// Saves over the version read; a file changed since answers 409.
    func save(botID: String, file: BotFile, content: String) async throws -> BotFile {
        let response: FileResponse = try await client.put(
            "\(Self.path(botID: botID))/\(file.filename.rawValue)",
            body: SaveRequest(content: content, version: file.version)
        )
        guard let saved = response.file, saved.name == file.name else { throw APIError.invalidResponse }
        return saved
    }

    private static func path(botID: String) -> String {
        RemoteSessionRepository.pathComponentPath(["v1", "bots", botID, "files"])
    }

    private struct FilesResponse: Decodable {
        let files: [FileResponse]?
    }

    private struct FileResponse: Decodable {
        let name: String
        let content: String
        let version: String
        let updatedAt: String?

        enum CodingKeys: String, CodingKey {
            case name
            case content
            case version
            case updatedAt = "updated_at"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decode(String.self, forKey: .name)
            content = try container.decodeIfPresent(String.self, forKey: .content) ?? ""
            version = try container.decodeIfPresent(String.self, forKey: .version) ?? ""
            updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt)
        }

        var file: BotFile? {
            guard let filename = BotFile.Filename(wireName: name) else { return nil }
            return BotFile(filename: filename, content: content, version: version, updatedAt: updatedAt)
        }
    }

    private struct SaveRequest: Encodable {
        let content: String
        let version: String
    }
}
