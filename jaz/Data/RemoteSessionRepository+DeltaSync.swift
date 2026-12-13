import Foundation

/// Wave 2D conditional GET (`If-None-Match` / `304 Not Modified`) and
/// `after_seq` + `history_revision` delta sync for Local Jaz backends.
extension RemoteSessionRepository {
    func sessionMessagesConditional(
        id: String,
        ifNoneMatch: String?
    ) async throws -> APIClient.ConditionalGetResult<SessionMessagesPayload> {
        let path = Self.pathComponentPath(["v1", "sessions", id, "messages"])
        switch try await client.getConditional(path, ifNoneMatch: ifNoneMatch) as APIClient.ConditionalGetResult<SessionMessagesPayload> {
        case let .notModified(etag):
            return .notModified(etag: etag)
        case let .modified(rawPayload, etag):
            return .modified(try await normalizeLocalMessagesPayload(rawPayload, etag: etag), etag: etag)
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
        let path = Self.queryPath(
            Self.pathComponentPath(["v1", "sessions", id, "messages"]),
            queryItems: [
                URLQueryItem(name: "limit", value: "200"),
                URLQueryItem(name: "after_seq", value: String(afterSeq)),
                URLQueryItem(name: "history_revision", value: String(historyRevision)),
            ] + (historyView.map { [URLQueryItem(name: "history_view", value: $0)] } ?? [])
        )
        do {
            switch try await client.getConditional(path, ifNoneMatch: ifNoneMatch) as APIClient.ConditionalGetResult<SessionMessagesPayload> {
            case let .notModified(etag):
                return .notModified(etag: etag)
            case let .modified(rawPayload, etag):
                let payload = try await normalizeLocalMessagesPayload(rawPayload, etag: etag)
                if payload.isFullPageIgnoringAfterSeq(afterSeq, requireWindowMetadata: true) {
                    return .full(payload)
                }
                return .delta(payload)
            }
        } catch let APIError.http(status, _) where status == 409 {
            return .conflict
        } catch let APIError.http(status, _) where [400, 404, 405, 501].contains(status) {
            return .full(try await sessionMessages(id: id))
        }
    }

    private func normalizeLocalMessagesPayload(
        _ raw: SessionMessagesPayload,
        etag: String?
    ) async throws -> SessionMessagesPayload {
        var payload = raw
        payload.etag = etag
        payload.session.apply(try await loadQueue(id: payload.session.id))
        payload.events = SessionEventLogic.hydrateEventLabels(payload)
        payload.messages = payload.messages ?? []
        payload.activity = payload.activity ?? []
        payload.events = payload.events ?? []
        return payload
    }
}
