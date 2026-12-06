import Foundation

/// The app library of a server: published apps, the boards that hold them,
/// and what an app's page asks of Jaz while it runs.
protocol AppLibraryRepository: SessionRepository {
    var publishedApps: PublishedAppsAPI { get }
    func listApps() async throws -> [PublishedApp]
    func boardDetail(id: String) async throws -> BoardView
    func createBoard(name: String, visibility: String) async throws -> PublishedApp
    func appContent(_ source: AppContentSource) async throws -> AppContent
}

extension AppLibraryRepository {
    func listApps() async throws -> [PublishedApp] {
        try await publishedApps.list()
    }

    func boardDetail(id: String) async throws -> BoardView {
        try await publishedApps.board(id: id)
    }

    func createBoard(name: String, visibility: String) async throws -> PublishedApp {
        try await publishedApps.createBoard(name: name, visibility: visibility)
    }

    func appContent(_ source: AppContentSource) async throws -> AppContent {
        switch source {
        case let .app(id, contentKey):
            try await publishedApps.content(id: id, contentKey: contentKey)
        case .legacyWidget:
            throw APIError.invalidResponse
        }
    }
}

extension RemoteSessionRepository: AppLibraryRepository {
    var publishedApps: PublishedAppsAPI { PublishedAppsAPI(client: client) }
}

/// The `/v1/apps` routes a local Jaz server and Jaz Cloud share.
struct PublishedAppsAPI {
    let client: APIClient

    func list(kind: AppKind? = nil) async throws -> [PublishedApp] {
        let path = Self.queryPath("/v1/apps", queryItems: kind.map { [URLQueryItem(name: "kind", value: $0.rawValue)] } ?? [])
        let response: PublishedAppList = try await client.get(path)
        return response.apps
    }

    /// The person's apps saved from one thread. An older server answers
    /// with all of them, so the thread is checked here too.
    func list(savedFrom threadID: String) async throws -> [PublishedApp] {
        let response: PublishedAppList = try await client.get(Self.queryPath("/v1/apps", queryItems: [
            URLQueryItem(name: "scope", value: "mine"),
            URLQueryItem(name: "source_thread_id", value: threadID)
        ]))
        return response.apps.filter { $0.sourceThreadID == threadID && $0.status != "deleting" }
    }

    /// Saves an artifact or a document as a private app in one request.
    func save(_ bundle: AppBundleInput) async throws -> PublishedApp {
        let response: PublishedAppResponse = try await client.post("/v1/apps", body: bundle)
        return response.app
    }

    /// Saves a staged draft the person approved, as a private app or as the
    /// update to its target, which keeps the sharing it already has.
    func save(draft: PendingAppDraft) async throws -> PublishedApp {
        struct Request: Encodable {
            var draftID: String
            var bundleSHA256: String

            enum CodingKeys: String, CodingKey {
                case draftID = "draft_id"
                case bundleSHA256 = "bundle_sha256"
            }
        }

        let body = Request(draftID: draft.draftID, bundleSHA256: draft.bundleSHA256)
        let response: PublishedAppResponse = if let target = draft.targetAppID {
            try await client.put(Self.path(target), body: body)
        } else {
            try await client.post("/v1/apps", body: body)
        }
        return response.app
    }

    func app(id: String) async throws -> PublishedApp {
        let response: PublishedAppResponse = try await client.get(Self.path(id))
        return response.app
    }

    func boardLayout(id: String) async throws -> BoardLayout {
        try await client.get(Self.path(id, "board"))
    }

    func board(id: String) async throws -> BoardView {
        async let metadata = app(id: id)
        let layout = try await boardLayout(id: id)
        let app = try await metadata
        guard app.isBoard, app.id == id else { throw APIError.invalidResponse }
        return BoardView(app: app, layout: layout)
    }

    func createBoard(name: String, visibility: String) async throws -> PublishedApp {
        struct Request: Encodable {
            let kind = AppKind.board.rawValue
            var title: String
            var visibility: String
        }

        let response: PublishedAppResponse = try await client.post("/v1/apps", body: Request(title: name, visibility: visibility))
        guard response.app.isBoard else { throw APIError.invalidResponse }
        return response.app
    }

    /// An app's entry file, read with a ticket that stands in for the
    /// person's own credentials.
    enum ContentError: LocalizedError {
        case changed

        var errorDescription: String? { "This app changed. Reload it to see the current content." }
    }

    func content(id: String, contentKey: AppContentSource.BundleKey) async throws -> AppContent {
        let ticket: AppContentTicket = try await client.post(Self.path(id, "ticket"))
        if case let .digest(expected) = contentKey, ticket.bundleSHA256 != expected {
            throw ContentError.changed
        }
        let data = try await client.getData(
            Self.queryPath(
                RemoteSessionRepository.pathComponentPath(["app-content", id]),
                queryItems: [URLQueryItem(name: "ticket", value: ticket.ticket)]
            ),
            includeCredentials: false
        )
        let content = String(decoding: data, as: UTF8.self)
        let fileExtension = (ticket.entryPath as NSString).pathExtension.lowercased()
        return ["md", "markdown"].contains(fileExtension) ? .markdown(content) : .html(content)
    }

    func bridge(appID: String, _ call: AppBridgeCall) async throws -> Data {
        struct StorageWrite: Encodable {
            var scope: String
            var value: String
            var expectedRevision: Int?

            enum CodingKeys: String, CodingKey {
                case scope, value
                case expectedRevision = "expected_revision"
            }
        }

        struct Completion: Encodable {
            var prompt: String
            var system: String?
            var model: String?
            var maxTokens: Int?

            enum CodingKeys: String, CodingKey {
                case prompt, system, model
                case maxTokens = "max_tokens"
            }
        }

        struct ToolCall: Encodable {
            var tool: String
            var arguments: JSONValue
            var alias: String?
        }

        func scoped(_ path: String, _ scope: AppBridgeCall.Scope, prefix: String? = nil) -> String {
            var items = [URLQueryItem(name: "scope", value: scope.rawValue)]
            if let prefix, !prefix.isEmpty {
                items.append(URLQueryItem(name: "prefix", value: prefix))
            }
            return Self.queryPath(path, queryItems: items)
        }

        let encoder = JSONEncoder()
        switch call {
        case let .storageGet(key, scope):
            do {
                return try await client.exchange(scoped(Self.path(appID, "kv", key), scope), method: "GET")
            } catch APIError.http(status: 404, message: _) {
                // A key never written reads as null, as on desktop.
                return Data("null".utf8)
            }
        case let .storageSet(key, value, scope, expectedRevision):
            let body = StorageWrite(scope: scope.rawValue, value: value, expectedRevision: expectedRevision)
            return try await client.exchange(Self.path(appID, "kv", key), method: "PUT", json: try encoder.encode(body))
        case let .storageDelete(key, scope, expectedRevision):
            return try await client.exchange(
                scoped(Self.path(appID, "kv", key), scope),
                method: "DELETE",
                headers: expectedRevision.map { ["If-Match": "\"rev-\($0)\""] } ?? [:]
            )
        case let .storageList(prefix, scope):
            return try await client.exchange(scoped(Self.path(appID, "kv"), scope, prefix: prefix), method: "GET")
        case let .aiComplete(prompt, system, model, maxTokens):
            let body = Completion(prompt: prompt, system: system, model: model, maxTokens: maxTokens)
            return try await client.exchange(Self.path(appID, "ai", "complete"), method: "POST", json: try encoder.encode(body))
        case let .toolCall(tool, arguments, alias):
            let body = ToolCall(tool: tool, arguments: arguments, alias: alias)
            return try await client.exchange(Self.path(appID, "tools", "call"), method: "POST", json: try encoder.encode(body))
        }
    }

    private static func path(_ appID: String, _ rest: String...) -> String {
        RemoteSessionRepository.pathComponentPath(["v1", "apps", appID] + rest)
    }

    /// A query after a path that is already percent-encoded, as `path` returns it.
    private static func queryPath(_ path: String, queryItems: [URLQueryItem]) -> String {
        queryItems.isEmpty ? path : path + RemoteSessionRepository.queryPath("", queryItems: queryItems)
    }
}
