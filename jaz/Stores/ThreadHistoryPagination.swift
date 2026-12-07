import Foundation
import Observation

@Observable
final class ThreadHistoryPagination {
    private var loads: [String: (id: UUID, task: Task<Void, Never>)] = [:]
    private(set) var errors: [String: String] = [:]

    var loading: Set<String> { Set(loads.keys) }

    func load(id: String, connection: ConnectionStore, sessions: SessionStore) async {
        if let running = loads[id] {
            await running.task.value
            return
        }
        guard connection.supportsPagination, let repository = connection.repository,
              let initialCursor = sessions.details[id]?.historyCursor else { return }

        let token = UUID()
        errors[id] = nil
        let task = Task {
            defer {
                if loads[id]?.id == token { loads[id] = nil }
            }
            var cursor = initialCursor
            for attempt in 0..<2 {
                let reactionRevision = sessions.messageReactions.revision
                do {
                    let payload = try await repository.sessionMessages(id: id, before: cursor)
                    guard !Task.isCancelled, connection.repository === repository,
                          var detail = sessions.details[id], detail.historyCursor == cursor
                    else { return }
                    if cursor.historyRevision == payload.historyRevision {
                        detail.prependHistory(payload)
                        sessions.messageReactions.acceptSnapshot(payload, through: reactionRevision)
                        sessions.setDetail(detail, for: id)
                        return
                    }
                } catch APIError.http(status: 409, message: _) {
                    // The cursor belongs to an older history revision.
                } catch {
                    guard !Task.isCancelled, connection.repository === repository else { return }
                    errors[id] = error.localizedDescription
                    return
                }
                guard !Task.isCancelled, connection.repository === repository else { return }
                if attempt == 0 {
                    if sessions.details[id]?.historyCursor == cursor {
                        await sessions.loadThread(id: id, force: true)
                        guard !Task.isCancelled, connection.repository === repository else { return }
                    }
                    guard let refreshed = sessions.details[id]?.historyCursor else { return }
                    if refreshed != cursor {
                        cursor = refreshed
                        continue
                    }
                }
                errors[id] = "The conversation changed. Try loading earlier messages again."
                return
            }
        }
        loads[id] = (token, task)
        await task.value
    }

    func clear() {
        for load in loads.values { load.task.cancel() }
        loads = [:]
        errors = [:]
    }
}

extension SessionStore {
    func findReplyParent(_ anchor: String, in threadID: String, liveEvents: [SessionEvent] = []) async -> Bool {
        if liveEvents.contains(where: { $0.messageAddress.matches(anchor) }) { return true }
        while !Task.isCancelled, let detail = details[threadID] {
            if detail.messages.contains(where: { $0.messageAddress.matches(anchor) })
                || detail.events.contains(where: { $0.messageAddress.matches(anchor) }) {
                return true
            }
            guard detail.hasEarlier, let cursor = detail.historyCursor else { return false }
            await loadEarlierMessages(id: threadID)
            guard details[threadID]?.historyCursor != cursor else { return false }
        }
        return false
    }
}
