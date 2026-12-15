import Foundation

extension SessionRepository {
    nonisolated static func historyPath(_ id: String, _ query: [URLQueryItem] = []) -> String {
        queryPath(threadPath(id, "messages"), queryItems: [URLQueryItem(name: "limit", value: "200")] + query)
    }

    func sessionMessages(id: String) async throws -> SessionMessagesPayload {
        guard case let .modified(page, _) = try await sessionMessagesConditional(id: id, ifNoneMatch: nil) else {
            throw APIError.invalidResponse
        }
        return page
    }

    func sessionMessages(id: String, before cursor: HistoryCursor) async throws -> SessionMessagesPayload {
        guard cursor.hasEarlier, cursor.oldestSeq > 0 else { throw APIError.invalidResponse }
        var page: SessionMessagesPayload = try await client.get(Self.historyPath(id, [
            URLQueryItem(name: "before_seq", value: String(cursor.oldestSeq)),
            URLQueryItem(name: "history_revision", value: String(cursor.historyRevision)),
        ]))
        rememberThreadFiles(page.session, messages: page.messages ?? [])
        page.events = SessionEventLogic.hydrateEventLabels(page)
        return page
    }

    func sessionMessagesConditional(
        id: String,
        ifNoneMatch: String?,
        query: [URLQueryItem] = []
    ) async throws -> APIClient.ConditionalGetResult<SessionMessagesPayload> {
        let result: APIClient.ConditionalGetResult<SessionMessagesPayload> = try await client.getConditional(
            Self.historyPath(id, query), ifNoneMatch: ifNoneMatch
        )
        guard case let .modified(raw, etag) = result else { return result }
        var page = raw
        page.etag = etag
        rememberThreadFiles(page.session, messages: page.messages ?? [])
        page.events = SessionEventLogic.hydrateEventLabels(page)
        page.session = try await withThreadQueue(page.session, embedded: page.queueSnapshot)
        return .modified(page, etag: etag)
    }

    func sessionMessagesDelta(
        id: String,
        afterSeq: Int,
        historyRevision: Int,
        historyView: String?,
        ifNoneMatch: String?
    ) async throws -> SessionMessagesDeltaResult {
        var query = [
            URLQueryItem(name: "after_seq", value: String(afterSeq)),
            URLQueryItem(name: "history_revision", value: String(historyRevision)),
        ]
        if let historyView { query.append(URLQueryItem(name: "history_view", value: historyView)) }
        do {
            switch try await sessionMessagesConditional(id: id, ifNoneMatch: ifNoneMatch, query: query) {
            case let .notModified(etag):
                return .notModified(etag: etag)
            case let .modified(page, _):
                guard page.historyRevision == historyRevision, let cursor = page.replayCursor,
                      cursor >= afterSeq else { return .conflict }
                return .delta(page)
            }
        } catch APIError.http(status: 409, message: _) {
            return .conflict
        }
    }

    nonisolated static func eventsPath(_ id: String, afterSeq: Int?) -> String {
        var query = [URLQueryItem(name: "format", value: "session")]
        if let afterSeq { query.append(URLQueryItem(name: "after_seq", value: String(afterSeq))) }
        return queryPath(threadPath(id, "events"), queryItems: query)
    }

    func streamEvents(sessionID: String, afterSeq: Int?) -> AsyncThrowingStream<SessionEvent, Error> {
        let replay = capabilities?.sseResume == true
            ? SSEReplay<SessionEvent>(afterSeq: afterSeq ?? 0, sequence: { $0.seq }) : nil
        return client.streamGet(Self.eventsPath(sessionID, afterSeq: afterSeq), as: SessionEvent.self, replay: replay)
    }
}
