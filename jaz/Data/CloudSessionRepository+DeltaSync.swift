import Foundation

/// Wave 2D conditional GET (`If-None-Match` / `304 Not Modified`), `after_seq` +
/// `history_revision` delta sync, and embedded queue hydration for Jaz Cloud.
extension CloudSessionRepository {
    func sessionMessagesConditional(
        id: String,
        ifNoneMatch: String?
    ) async throws -> APIClient.ConditionalGetResult<SessionMessagesPayload> {
        let path = capabilities?.pagination == true ? historyPath(id: id) : Self.threadPath(id, "messages")
        do {
            switch try await client.getConditional(path, ifNoneMatch: ifNoneMatch) as APIClient.ConditionalGetResult<SessionMessagesPayload> {
            case let .notModified(etag):
                return .notModified(etag: etag)
            case let .modified(rawPayload, etag):
                let finalized = try await finalizeMessagesPayload(rawPayload, threadID: id, etag: etag)
                return .modified(finalized, etag: etag)
            }
        } catch let error as APIError where capabilities?.pagination != true && Self.isMissingRoute(error) {
            var legacy = try await legacySessionMessages(id: id)
            recordPayloadState(legacy, threadID: id)
            show(try await loadQueue(id: id), in: &legacy.session)
            return .modified(legacy, etag: nil)
        }
    }

    func sessionMessagesDelta(
        id: String,
        afterSeq: Int,
        historyRevision: Int,
        ifNoneMatch: String?
    ) async throws -> SessionMessagesDeltaResult {
        guard afterSeq >= 0, historyRevision > 0 else {
            return .full(try await sessionMessages(id: id))
        }
        let path = deltaHistoryPath(id: id, afterSeq: afterSeq, historyRevision: historyRevision)
        do {
            switch try await client.getConditional(path, ifNoneMatch: ifNoneMatch) as APIClient.ConditionalGetResult<SessionMessagesPayload> {
            case let .notModified(etag):
                return .notModified(etag: etag)
            case let .modified(rawPayload, etag):
                let finalized = try await finalizeMessagesPayload(rawPayload, threadID: id, etag: etag)
                if Self.looksLikeFullPageIgnoringAfterSeq(finalized, requestedAfterSeq: afterSeq) {
                    return .full(finalized)
                }
                return .delta(finalized)
            }
        } catch let APIError.http(status, _) where status == 409 {
            return .conflict
        } catch let error as APIError where Self.isFallbackDeltaError(error) {
            return .full(try await sessionMessages(id: id))
        }
    }

    private func deltaHistoryPath(id: String, afterSeq: Int, historyRevision: Int) -> String {
        Self.queryPath(
            Self.threadPath(id, "messages"),
            queryItems: [
                URLQueryItem(name: "limit", value: "200"),
                URLQueryItem(name: "after_seq", value: String(afterSeq)),
                URLQueryItem(name: "history_revision", value: String(historyRevision)),
            ]
        )
    }

    private func finalizeMessagesPayload(
        _ raw: SessionMessagesPayload,
        threadID: String,
        etag: String?
    ) async throws -> SessionMessagesPayload {
        var payload = CloudEventMapper.normalizeMessagesPayload(raw)
        payload.etag = etag
        recordPayloadState(payload, threadID: threadID)
        // Modern Cloud servers embed `queue` in `/v1/threads/{id}/messages`,
        // eliminating the separate `GET /v1/threads/{id}/queue` round-trip.
        if let embeddedQueue = payload.queue {
            let prompts = embeddedQueue.compactMap(\.prompt)
            show(prompts, in: &payload.session)
        } else {
            show(try await loadQueue(id: threadID), in: &payload.session)
        }
        return payload
    }

    private static func looksLikeFullPageIgnoringAfterSeq(
        _ payload: SessionMessagesPayload,
        requestedAfterSeq: Int
    ) -> Bool {
        guard requestedAfterSeq > 0 else { return false }
        let hasItems = !(payload.messages ?? []).isEmpty || !(payload.events ?? []).isEmpty
        guard hasItems else { return false }
        if let oldest = payload.oldestSeq, oldest > 0, oldest <= requestedAfterSeq {
            return true
        }
        if let minMsg = payload.messages?.map(\.seq).min(), minMsg <= requestedAfterSeq {
            return true
        }
        return false
    }

    private static func isFallbackDeltaError(_ error: APIError) -> Bool {
        guard case let .http(status, _) = error else { return false }
        return [400, 404, 405, 501].contains(status)
    }
}
