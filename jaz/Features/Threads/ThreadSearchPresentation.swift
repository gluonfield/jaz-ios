import Foundation

/// Derived thread-search state shared by the main thread list and the
/// all-threads view. Both screens filter the local session list and gate the
/// remote search results behind a *settled* query (the store's query has caught
/// up to what the user typed). Keeping that logic here means the gating rules —
/// the two-character minimum, the "store reflects this query" check, the
/// combined result count — live in exactly one place instead of being copied
/// into both views where they silently drift.
struct ThreadSearchPresentation {
    let query: String
    private let store: ThreadSearchStore

    /// Local session items matching the query (always shown, even before the
    /// remote search settles).
    let filteredItems: [SessionListItem]

    init(query: String, store: ThreadSearchStore, sessionItems: [SessionListItem], projects: [Project]) {
        self.query = query
        self.store = store
        self.filteredItems = SessionGrouping.filterItems(sessionItems, projects: projects, query: query)
    }

    var isActive: Bool {
        !query.trimmed.isEmpty
    }

    /// True once the remote store reflects the current (≥2 char) query, so its
    /// results/flags are safe to surface rather than belonging to a stale query.
    var matchesQuery: Bool {
        let trimmed = query.trimmed
        return trimmed.count >= 2 && store.query == trimmed
    }

    var remoteResults: [ThreadSearchResult] {
        matchesQuery ? store.results : []
    }

    var resultCount: Int {
        filteredItems.count + remoteResults.count
    }

    var stateVisible: Bool {
        guard matchesQuery else { return false }
        return store.isSearching || store.unavailable || store.error != nil || !store.results.isEmpty
    }

    var isSearching: Bool { matchesQuery && store.isSearching }
    var unavailable: Bool { matchesQuery && store.unavailable }
    var error: String? { matchesQuery ? store.error : nil }
}

/// One-based 1–9 keyboard shortcut map for the first visible threads. Shared by
/// both thread lists so the shortcut numbering stays identical.
func threadShortcutMap(for items: [SessionListItem]) -> [String: Int] {
    Dictionary(uniqueKeysWithValues: items.prefix(9).enumerated().map { offset, item in
        (item.session.id, offset + 1)
    })
}
