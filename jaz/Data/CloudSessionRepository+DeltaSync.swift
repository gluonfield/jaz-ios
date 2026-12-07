import Foundation

/// Wave 2D conditional GET (`If-None-Match` / `304 Not Modified`), `after_seq` +
/// `history_revision` delta sync, and embedded queue hydration for Jaz Cloud.
extension CloudSessionRepository {
    func sessionMessagesConditional(
        id: String,
        ifNoneMatch: String?
    ) async throws -> APIClient.ConditionalGetResult<SessionMessagesPayload> {
        let path = historyPath(id: id)
        switch try await client.getConditional(path, ifNoneMatch: ifNoneMatch) as APIClient.ConditionalGetResult<SessionMessagesPayload> {
        case let .notModified(etag):
            return .notModified(etag: etag)
        case let .modified(rawPayload, etag):
            let finalized = try await finalizeMessagesPayload(rawPayload, threadID: id, etag: etag)
            return .modified(finalized, etag: etag)
        }
    }

    func sessionMessagesDelta(
        id: String,
        afterSeq: Int,
        historyRevision: Int,
        historyView: String? = nil,
        ifNoneMatch: String?
    ) async throws -> SessionMessagesDeltaResult {
        guard afterSeq >= 0, historyRevision > 0 else {
            return .full(try await sessionMessages(id: id))
        }
        let path = deltaHistoryPath(id: id, afterSeq: afterSeq, historyRevision: historyRevision, historyView: historyView)
        do {
            switch try await client.getConditional(path, ifNoneMatch: ifNoneMatch) as APIClient.ConditionalGetResult<SessionMessagesPayload> {
            case let .notModified(etag):
                return .notModified(etag: etag)
            case let .modified(rawPayload, etag):
                var finalized = try await finalizeMessagesPayload(rawPayload, threadID: id, etag: etag)
                finalized.finalizedReplySequence = finalized.messages?.lazy.filter { $0.role == "assistant" }.map(\.seq).max()
                if finalized.isFullPageIgnoringAfterSeq(afterSeq) {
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

    private func deltaHistoryPath(id: String, afterSeq: Int, historyRevision: Int, historyView: String?) -> String {
        Self.queryPath(
            Self.threadPath(id, "messages"),
            queryItems: [
                URLQueryItem(name: "limit", value: "200"),
                URLQueryItem(name: "after_seq", value: String(afterSeq)),
                URLQueryItem(name: "history_revision", value: String(historyRevision)),
            ] + (historyView.map { [URLQueryItem(name: "history_view", value: $0)] } ?? [])
        )
    }

    private func finalizeMessagesPayload(
        _ raw: SessionMessagesPayload,
        threadID: String,
        etag: String?
    ) async throws -> SessionMessagesPayload {
        var payload = raw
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

    private static func isFallbackDeltaError(_ error: APIError) -> Bool {
        guard case let .http(status, _) = error else { return false }
        return [400, 404, 405, 501].contains(status)
    }
}
