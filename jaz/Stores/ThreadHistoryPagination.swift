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
              let cursor = sessions.details[id]?.historyCursor else { return }

        let token = UUID()
        errors[id] = nil
        let task = Task {
            defer {
                if loads[id]?.id == token { loads[id] = nil }
            }
            let reactionRevision = sessions.messageReactions.revision
            do {
                let payload = try await repository.sessionMessages(id: id, before: cursor)
                guard !Task.isCancelled, connection.repository === repository,
                      var detail = sessions.details[id], detail.historyCursor == cursor
                else {
                    return
                }
                guard cursor.historyRevision == payload.historyRevision else {
                    await sessions.loadThread(id: id, force: true)
                    return
                }
                detail.prependHistory(payload)
                sessions.messageReactions.acceptSnapshot(payload, through: reactionRevision)
                sessions.setDetail(detail, for: id)
            } catch APIError.http(status: 409, message: _) {
                guard !Task.isCancelled, connection.repository === repository else { return }
                await sessions.loadThread(id: id, force: true)
                guard !Task.isCancelled, connection.repository === repository else { return }
                errors[id] = "The conversation changed. Try loading earlier messages again."
            } catch {
                guard !Task.isCancelled, connection.repository === repository else { return }
                errors[id] = error.localizedDescription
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
