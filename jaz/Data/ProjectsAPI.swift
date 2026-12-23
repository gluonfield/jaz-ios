import Foundation

/// Unified Projects HTTP client matching the canonical `/v1/spaces` contract
/// served identically by both Local Jaz (Wave 1+) and Jaz Cloud.
struct ProjectsAPI {
    nonisolated struct StartFolder: Decodable, Sendable {
        let path: String
        let defaultWorktree: Bool?

        enum CodingKeys: String, CodingKey {
            case path
            case defaultWorktree = "default_worktree"
        }
    }

    let client: APIClient

    func list(archived: Bool = false) async throws -> [JazProject] {
        let path = archived
            ? RemoteSessionRepository.queryPath("/v1/spaces", queryItems: [URLQueryItem(name: "archived", value: "true")])
            : "/v1/spaces"
        let response: CloudSpacesResponse = try await client.get(path)
        return response.spaces ?? []
    }

    func get(id: String) async throws -> JazProject {
        try await client.get(Self.spacePath(id))
    }

    /// Local Jaz includes a worktree default only for a Git starting folder.
    func startFolder(projectID: String) async throws -> StartFolder? {
        try await client.get(Self.spacePath(projectID, "start-folder"))
    }

    func create(_ request: ProjectCreateRequest) async throws -> JazProject {
        try await client.post("/v1/spaces", body: request)
    }

    func update(id: String, patch: ProjectPatchRequest) async throws -> JazProject {
        try await client.patch(Self.spacePath(id), body: patch)
    }

    func delete(id: String) async throws {
        try await client.send(Self.spacePath(id), method: "DELETE", body: Optional<EmptyBody>.none)
    }

    // MARK: - Project Documents (Instructions & Memory)

    func document(projectID: String, kind: ProjectDocumentKind) async throws -> ProjectDocument {
        let path = Self.documentPath(projectID: projectID, kind: kind)
        do {
            return try await client.get(path)
        } catch let APIError.http(status, _) where status == 404 {
            return .empty
        }
    }

    func saveDocument(
        projectID: String,
        kind: ProjectDocumentKind,
        content: String,
        expectedVersion: String
    ) async throws -> ProjectDocumentSaveOutcome {
        let path = Self.documentPath(projectID: projectID, kind: kind)
        let bodyData: Data
        switch kind {
        case .instructions:
            bodyData = try JSONEncoder().encode(InstructionSaveBody(bodyMD: content, expectedVersion: expectedVersion))
        case .memory:
            bodyData = try JSONEncoder().encode(MemorySaveBody(content: content, expectedVersion: expectedVersion))
        }
        let result = try await client.exchangeRaw(path, method: "PUT", body: bodyData, contentType: "application/json")
        if result.statusCode == 409 {
            let conflict = try? JSONDecoder().decode(DocumentConflictResponse.self, from: result.data)
            return .conflict(current: conflict?.current)
        }
        guard (200..<300).contains(result.statusCode) else {
            throw APIError.http(status: result.statusCode, message: result.errorMessage)
        }
        do {
            return .saved(try JSONDecoder().decode(ProjectDocument.self, from: result.data))
        } catch {
            throw APIError.unreadable(error)
        }
    }

    // MARK: - Canonical Project Files

    func listFiles(projectID: String, path: String = "") async throws -> [ProjectFileEntry] {
        let requestPath = RemoteSessionRepository.queryPath(
            Self.spacePath(projectID, "files"),
            queryItems: [URLQueryItem(name: "path", value: path)]
        )
        let response: ProjectFilesResponse = try await client.get(requestPath)
        return ProjectFileEntry.sorted(response.entries ?? [])
    }

    /// Cloud mounts project files at /project, separately from the run's /workspace.
    func fileMentionIndex(projectID: String) async throws -> WorkspaceFileIndex {
        let limit = 5_000
        let batchSize = 8
        var directories = [""]
        var cursor = 0
        var entries: [WorkspaceFileEntry] = []
        while cursor < directories.count, entries.count < limit {
            try Task.checkCancellation()
            let end = min(directories.count, cursor + batchSize)
            let batch = Array(directories[cursor..<end])
            cursor = end
            let pages = try await withThrowingTaskGroup(of: (Int, [ProjectFileEntry]).self) { group in
                for (position, path) in batch.enumerated() {
                    group.addTask {
                        do {
                            return (position, try await listFiles(projectID: projectID, path: path))
                        } catch APIError.http(404, _) where !path.isEmpty {
                            // A directory can be removed while its parent is being indexed.
                            return (position, [])
                        }
                    }
                }
                var pages = Array(repeating: [ProjectFileEntry](), count: batch.count)
                for try await (position, children) in group {
                    pages[position] = children
                }
                return pages
            }
            for child in pages.joined() {
                if entries.count == limit {
                    return WorkspaceFileIndex(root: "/project", entries: entries, truncated: true)
                }
                entries.append(WorkspaceFileEntry(path: child.path, dir: child.isDirectory))
                if child.isDirectory { directories.append(child.path) }
            }
        }
        return WorkspaceFileIndex(root: "/project", entries: entries, truncated: cursor < directories.count)
    }

    func downloadFile(projectID: String, path: String) async throws -> Data {
        let requestPath = RemoteSessionRepository.queryPath(
            Self.spacePath(projectID, "files", "content"),
            queryItems: [URLQueryItem(name: "path", value: path)]
        )
        return try await client.getData(requestPath, accept: "*/*")
    }

    func uploadFile(projectID: String, path: String, data: Data, contentType: String) async throws -> ProjectFileEntry {
        let requestPath = RemoteSessionRepository.queryPath(
            Self.spacePath(projectID, "files", "content"),
            queryItems: [URLQueryItem(name: "path", value: path)]
        )
        let resolvedType = contentType.trimmed.isEmpty ? "application/octet-stream" : contentType.trimmed
        return try await client.putUpload(requestPath, data: data, contentType: resolvedType)
    }

    func createDirectory(projectID: String, path: String) async throws -> ProjectFileEntry {
        try await client.post(
            Self.spacePath(projectID, "files", "mkdir"),
            body: MkdirBody(path: path, parents: false)
        )
    }

    func renameFile(projectID: String, oldPath: String, newPath: String) async throws -> ProjectFileEntry {
        try await client.post(
            Self.spacePath(projectID, "files", "rename"),
            body: RenameFileBody(oldPath: oldPath, newPath: newPath)
        )
    }

    func deleteFile(projectID: String, path: String) async throws {
        let requestPath = RemoteSessionRepository.queryPath(
            Self.spacePath(projectID, "files"),
            queryItems: [
                URLQueryItem(name: "path", value: path),
                URLQueryItem(name: "recursive", value: "1"),
            ]
        )
        try await client.send(requestPath, method: "DELETE", body: Optional<EmptyBody>.none)
    }

    // MARK: - Members (Cloud)

    func listOrgMembers() async throws -> [CloudOrgMember] {
        let response: CloudOrgMembersResponse = try await client.get("/v1/members")
        return response.members ?? []
    }

    // MARK: - Path Builders

    static func spacePath(_ id: String, _ rest: String...) -> String {
        RemoteSessionRepository.pathComponentPath(["v1", "spaces", id] + rest)
    }

    private static func documentPath(projectID: String, kind: ProjectDocumentKind) -> String {
        switch kind {
        case .instructions:
            return RemoteSessionRepository.pathComponentPath(["v1", "instructions", "space", projectID, "agents"])
        case .memory:
            return RemoteSessionRepository.queryPath(
                "/v1/memory/pages/SHORT_TERM",
                queryItems: [
                    URLQueryItem(name: "scope", value: "space"),
                    URLQueryItem(name: "scope_id", value: projectID),
                ]
            )
        }
    }

    private struct InstructionSaveBody: Encodable {
        let bodyMD: String
        let expectedVersion: String

        enum CodingKeys: String, CodingKey {
            case bodyMD = "body_md"
            case expectedVersion = "expected_version"
        }
    }

    private struct MemorySaveBody: Encodable {
        let content: String
        let expectedVersion: String

        enum CodingKeys: String, CodingKey {
            case content
            case expectedVersion = "expected_version"
        }
    }

    private struct DocumentConflictResponse: Decodable {
        let error: String?
        let current: ProjectDocument?
    }

    private struct MkdirBody: Encodable {
        let path: String
        let parents: Bool
    }

    private struct RenameFileBody: Encodable {
        let oldPath: String
        let newPath: String

        enum CodingKeys: String, CodingKey {
            case oldPath = "old_path"
            case newPath = "new_path"
        }
    }
}
