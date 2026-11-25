import Foundation
import Observation

@MainActor
@Observable
final class FeedStore {
    private let connection: ConnectionStore
    private let sessions: SessionStore

    private(set) var items: [FeedItem] = []
    private(set) var busyIDs: Set<String> = []
    var isLoading = false
    var error: String?

    private var refreshInFlight = false
    private var itemsRevision = 0

    init(connection: ConnectionStore, sessions: SessionStore) {
        self.connection = connection
        self.sessions = sessions
    }

    func reset() {
        items = []
        busyIDs = []
        isLoading = false
        error = nil
        refreshInFlight = false
        itemsRevision = 0
    }

    func refresh() async {
        guard let repository = connection.repository else {
            error = APIError.missingRepository.localizedDescription
            return
        }
        guard !refreshInFlight else { return }
        refreshInFlight = true
        isLoading = true
        error = nil
        defer {
            isLoading = false
            refreshInFlight = false
        }
        do {
            setItems(try await repository.listFeed())
        } catch {
            self.error = error.localizedDescription
        }
    }

    func pollUntilCancelled() async {
        while !Task.isCancelled {
            do {
                try await Task.sleep(for: .seconds(15))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await refreshSilently()
        }
    }

    func markSeen(sessionID: String) async -> String? {
        guard connection.canWriteWorkspace else {
            sessions.setUnread(sessionID: sessionID, unread: false)
            return nil
        }
        guard let repository = connection.repository else {
            return APIError.missingRepository.localizedDescription
        }
        guard !busyIDs.contains(sessionID) else { return nil }

        let removedItem = removeItem(id: sessionID)
        let optimisticRevision = itemsRevision
        let previousUnread = sessions.unreadState(sessionID)

        busyIDs.insert(sessionID)
        sessions.setUnread(sessionID: sessionID, unread: false)
        defer { busyIDs.remove(sessionID) }

        do {
            let session = try await repository.markThreadSeen(id: sessionID)
            sessions.applySessionUpdate(session)
            return nil
        } catch {
            restoreRemovedItem(removedItem, ifCurrentRevisionIs: optimisticRevision)
            if let previousUnread {
                sessions.setUnread(sessionID: sessionID, unread: previousUnread)
            }
            return error.localizedDescription
        }
    }

    func archive(sessionID: String) async -> String? {
        guard !busyIDs.contains(sessionID) else { return nil }

        let removedItem = removeItem(id: sessionID)
        let optimisticRevision = itemsRevision

        busyIDs.insert(sessionID)
        defer { busyIDs.remove(sessionID) }

        if let error = await sessions.archive(sessionID: sessionID) {
            restoreRemovedItem(removedItem, ifCurrentRevisionIs: optimisticRevision)
            return error
        }
        return nil
    }

    private func refreshSilently() async {
        guard let repository = connection.repository else { return }
        guard !refreshInFlight else { return }
        refreshInFlight = true
        defer { refreshInFlight = false }
        do {
            setItems(try await repository.listFeed())
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func setItems(_ newItems: [FeedItem]) {
        items = newItems
        itemsRevision += 1
    }

    private func removeItem(id: String) -> (index: Int, item: FeedItem)? {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        let item = items.remove(at: index)
        itemsRevision += 1
        return (index, item)
    }

    private func restoreRemovedItem(
        _ removedItem: (index: Int, item: FeedItem)?,
        ifCurrentRevisionIs revision: Int
    ) {
        guard let removedItem, itemsRevision == revision else { return }
        items.insert(removedItem.item, at: min(removedItem.index, items.count))
        itemsRevision += 1
    }
}
