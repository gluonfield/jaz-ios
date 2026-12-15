import Foundation

extension SessionRepository {
    func listSessions() async throws -> [JazSession] {
        try await listThreads(archived: false)
    }

    func listArchivedSessions() async throws -> [JazSession] {
        try await listThreads(archived: true)
    }

    func botSideChats(botID: String) async throws -> [JazSession] {
        try await listThreads(archived: false, parentID: botID)
    }

    private func listThreads(archived: Bool, parentID: String? = nil) async throws -> [JazSession] {
        var query = [
            URLQueryItem(name: "archived", value: String(archived)),
            URLQueryItem(name: "limit", value: "200")
        ]
        if let parentID {
            query.append(URLQueryItem(name: "parent_id", value: parentID))
            query.append(URLQueryItem(name: "source_type", value: "bot_worker"))
        }
        var threads = [JazSession]()
        var cursors = Set<String>()
        var cursor: String?
        repeat {
            let paging = cursor.map { [URLQueryItem(name: "cursor", value: $0)] } ?? []
            let page: ThreadList = try await client.get(Self.queryPath("/v1/threads", queryItems: query + paging))
            for thread in page.threads where thread.runID != nil {
                rememberThreadFiles(thread, messages: [])
            }
            threads.append(contentsOf: page.threads)
            cursor = page.nextCursor?.nilIfEmpty
            if let cursor, !cursors.insert(cursor).inserted { throw APIError.invalidResponse }
        } while cursor != nil
        return threads
    }

    func listFeed() async throws -> [FeedItem] {
        guard capabilities?.feed == true else {
            throw APIError.unsupported("The feed is unavailable on this server.")
        }
        let response: FeedResponse = try await client.get("/v1/feed")
        return response.items ?? []
    }

    func searchSessions(query: String, limit: Int, includeArchived: Bool) async throws -> [ThreadSearchResult] {
        let trimmed = query.trimmed
        guard !trimmed.isEmpty else { return [] }
        if capabilities?.threadSearch == true {
            var queryItems = [URLQueryItem(name: "q", value: trimmed)]
            if limit > 0 {
                queryItems.append(URLQueryItem(name: "limit", value: String(limit)))
            }
            if includeArchived {
                queryItems.append(URLQueryItem(name: "include_archived", value: "true"))
            }
            do {
                let response: ThreadSearchResponse = try await client.get(
                    Self.queryPath("/v1/search/threads", queryItems: queryItems)
                )
                return (response.results ?? []).map { result in
                    var normalized = result
                    if let status = result.threadStatus {
                        normalized.threadStatus = ThreadState.normalize(status)
                    }
                    return normalized
                }
            } catch let error as APIError where Self.isMissingRoute(error) {
                // Older servers may only offer title search through the thread list.
            }
        }
        return try await searchSessionsFallback(needle: trimmed.lowercased(), limit: limit, includeArchived: includeArchived)
    }

    private func searchSessionsFallback(needle: String, limit: Int, includeArchived: Bool) async throws -> [ThreadSearchResult] {
        var candidates = try await listSessions()
        if includeArchived { candidates += try await listArchivedSessions() }
        let threads = candidates.filter {
            ($0.title ?? "").lowercased().contains(needle) || $0.id.lowercased().contains(needle)
        }
        let limited = limit > 0 ? Array(threads.prefix(limit)) : threads
        return limited.map { thread in
            ThreadSearchResult(
                threadID: thread.id,
                threadSlug: thread.slug,
                threadTitle: thread.title,
                threadStatus: thread.status,
                threadRuntime: thread.runtime,
                threadAgent: thread.runtimeRef?.agent,
                spaceID: thread.spaceID,
                parentID: thread.parentID,
                archived: thread.archived,
                messageSeq: nil,
                snippet: nil,
                hitCount: nil,
                updatedAt: thread.updatedAt,
                lastAttentionAt: thread.lastAttentionAt
            )
        }
    }
}
