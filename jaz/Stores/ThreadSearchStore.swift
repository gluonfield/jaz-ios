import Foundation
import Observation

@MainActor
@Observable
final class ThreadSearchStore {
    private let connection: ConnectionStore

    private(set) var query = ""
    private(set) var results: [ThreadSearchResult] = []
    private(set) var isSearching = false
    private(set) var error: String?
    private(set) var unavailable = false

    @ObservationIgnored private var requestID = UUID()

    init(connection: ConnectionStore) {
        self.connection = connection
    }

    func prepare(query rawQuery: String) {
        let trimmed = rawQuery.trimmed
        guard trimmed.count >= 2 else {
            clear()
            return
        }

        if query != trimmed {
            results = []
        }
        query = trimmed
        isSearching = true
        error = nil
        unavailable = false
        requestID = UUID()
    }

    func clear() {
        requestID = UUID()
        query = ""
        results = []
        isSearching = false
        error = nil
        unavailable = false
    }

    func reset() {
        clear()
    }

    func search(query rawQuery: String, limit: Int = 30) async {
        let trimmed = rawQuery.trimmed
        guard trimmed.count >= 2 else {
            clear()
            return
        }

        let currentID = UUID()
        requestID = currentID
        query = trimmed
        isSearching = true
        error = nil
        unavailable = false

        guard let repository = connection.repository else {
            guard requestID == currentID else { return }
            results = []
            isSearching = false
            error = APIError.missingRepository.localizedDescription
            return
        }

        do {
            let loaded = try await repository.searchThreads(
                query: trimmed,
                roles: [],
                includeArchived: false,
                limit: limit
            )
            guard requestID == currentID else { return }
            results = loaded
            isSearching = false
        } catch let apiError as APIError {
            guard requestID == currentID else { return }
            results = []
            isSearching = false
            if case let .http(status, _) = apiError, status == 404 {
                unavailable = true
                error = nil
            } else {
                error = apiError.localizedDescription
            }
        } catch {
            guard requestID == currentID else { return }
            results = []
            isSearching = false
            self.error = error.localizedDescription
        }
    }
}
