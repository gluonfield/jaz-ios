import SwiftUI

struct ArchivedThreadsSheet: View {
    @Environment(ConnectionStore.self) private var connection
    @Environment(SessionStore.self) private var sessionStore
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.dismiss) private var dismiss

    @State private var restoringIDs: Set<String> = []
    @State private var actionError: String?
    @State private var archivedSearchQuery = ""
    @State private var transcriptResults: [ThreadSearchResult] = []
    @State private var transcriptSearching = false
    @State private var transcriptUnavailable = false
    @State private var transcriptError: String?
    @State private var transcriptResultsQuery = ""
    @FocusState private var archivedSearchFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if searchVisible {
                    ThreadSearchBar(
                        query: $archivedSearchQuery,
                        focused: $archivedSearchFocused,
                        resultCount: archivedSearchResultCount,
                        totalCount: sessionStore.archivedSessionItems.count,
                        placeholder: "Search archived threads"
                    )
                    .padding(.horizontal, 14)
                    .padding(.top, 12)
                    .padding(.bottom, 10)

                    Divider().overlay(JazTheme.border)
                }

                content
            }
            .background(JazTheme.bg)
            .navigationTitle("Archived Threads")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                        .font(JazFont.ui(14, weight: .medium))
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await sessionStore.loadArchivedSessions() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .disabled(sessionStore.isLoadingArchivedSessions)
                    .accessibilityLabel("Refresh archived threads")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task {
            if sessionStore.archivedSessionItems.isEmpty {
                await sessionStore.loadArchivedSessions()
            }
        }
        .task(id: archivedSearchQuery.trimmed) {
            await searchArchivedTranscripts()
        }
        .alert("Could not restore thread", isPresented: Binding(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } }
        )) {
            Button("OK", role: .cancel) { actionError = nil }
        } message: {
            Text(actionError ?? "")
        }
    }

    @ViewBuilder
    private var content: some View {
        if sessionStore.isLoadingArchivedSessions && sessionStore.archivedSessionItems.isEmpty {
            ScrollView {
                SkeletonRows(count: 6)
                    .padding(14)
            }
        } else if let error = sessionStore.archivedSessionsError,
                  sessionStore.archivedSessionItems.isEmpty {
            archivedError(error)
        } else if sessionStore.archivedSessionItems.isEmpty {
            archivedEmpty
        } else if archivedSearchActive && filteredArchivedItems.isEmpty && !archivedTranscriptStateVisible {
            archivedSearchEmpty
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 5) {
                    if !filteredArchivedItems.isEmpty {
                        ForEach(filteredArchivedItems) { item in
                            ArchivedThreadRow(
                                item: item,
                                restoring: restoringIDs.contains(item.session.id),
                                onOpen: { open(item.session.id) },
                                onRestore: { restore(item.session.id) }
                            )
                        }
                    }

                    if archivedTranscriptStateVisible {
                        ThreadSearchResultsSection(
                            results: archivedTranscriptResults,
                            query: archivedSearchQuery.trimmed,
                            isSearching: transcriptSearching,
                            unavailable: transcriptUnavailable,
                            error: transcriptError,
                            selectedID: nil
                        ) { result in
                            navigation.selectSession(result.threadID, messageSeq: result.messageSeq)
                            dismiss()
                        }
                        .padding(.top, filteredArchivedItems.isEmpty ? 0 : 9)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 14)
            }
            .refreshable {
                await sessionStore.loadArchivedSessions()
            }
        }
    }

    private func archivedError(_ error: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "archivebox")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(JazTheme.danger)
            Text("Could not load archived threads")
                .font(JazFont.ui(14, weight: .semibold))
                .foregroundStyle(JazTheme.ink)
            Text(error)
                .font(JazFont.ui(12))
                .foregroundStyle(JazTheme.ink3)
                .multilineTextAlignment(.center)
            Button("Retry") {
                Task { await sessionStore.loadArchivedSessions() }
            }
            .font(JazFont.ui(13, weight: .semibold))
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var archivedSearchEmpty: some View {
        VStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(JazTheme.ink3)
            Text("No archived matches")
                .font(JazFont.ui(14, weight: .semibold))
                .foregroundStyle(JazTheme.ink)
            Text("Try another title, project, model, or agent.")
                .font(JazFont.ui(12))
                .foregroundStyle(JazTheme.ink3)
                .multilineTextAlignment(.center)
            Button {
                archivedSearchQuery = ""
                archivedSearchFocused = true
            } label: {
                Text("Clear search")
                    .font(JazFont.ui(13, weight: .semibold))
                    .foregroundStyle(JazTheme.primary)
                    .frame(minHeight: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var filteredArchivedItems: [SessionListItem] {
        SessionGrouping.filterItems(
            sessionStore.archivedSessionItems,
            projects: sessionStore.projects,
            query: archivedSearchQuery
        )
    }

    private var archivedTranscriptResults: [ThreadSearchResult] {
        guard archivedSearchMatchesQuery else { return [] }
        let archivedIDs = Set(sessionStore.archivedSessionItems.map(\.session.id))
        let localIDs = Set(filteredArchivedItems.map(\.session.id))
        return transcriptResults.filter { result in
            let archived = result.archived == true || archivedIDs.contains(result.threadID)
            let duplicateLocalThread = result.messageSeq == nil && localIDs.contains(result.threadID)
            return archived && !duplicateLocalThread
        }
    }

    private var archivedTranscriptStateVisible: Bool {
        guard archivedSearchMatchesQuery else { return false }
        return transcriptSearching ||
            transcriptUnavailable ||
            transcriptError != nil ||
            !archivedTranscriptResults.isEmpty
    }

    private var archivedSearchMatchesQuery: Bool {
        let trimmed = archivedSearchQuery.trimmed
        return trimmed.count >= 2 && transcriptResultsQuery == trimmed
    }

    private var archivedSearchActive: Bool {
        !archivedSearchQuery.trimmed.isEmpty
    }

    private var archivedSearchResultCount: Int {
        filteredArchivedItems.count + archivedTranscriptResults.count
    }

    private var searchVisible: Bool {
        archivedSearchActive || !sessionStore.archivedSessionItems.isEmpty
    }

    private var archivedEmpty: some View {
        VStack(spacing: 12) {
            Image(systemName: "archivebox")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(JazTheme.ink3)
            Text("Nothing archived")
                .font(JazFont.ui(14, weight: .semibold))
                .foregroundStyle(JazTheme.ink)
            Text("Archived threads will appear here.")
                .font(JazFont.ui(12))
                .foregroundStyle(JazTheme.ink3)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func restore(_ sessionID: String) {
        guard !restoringIDs.contains(sessionID) else { return }
        restoringIDs.insert(sessionID)
        Task {
            actionError = await sessionStore.unarchive(sessionID: sessionID)
            restoringIDs.remove(sessionID)
        }
    }

    private func open(_ sessionID: String) {
        navigation.selectSession(sessionID)
        dismiss()
    }

    private func searchArchivedTranscripts() async {
        let query = archivedSearchQuery.trimmed
        guard query.count >= 2 else {
            transcriptResults = []
            transcriptResultsQuery = ""
            transcriptSearching = false
            transcriptUnavailable = false
            transcriptError = nil
            return
        }

        transcriptResultsQuery = query
        transcriptSearching = true
        transcriptUnavailable = false
        transcriptError = nil

        do {
            try await Task.sleep(for: .milliseconds(220))
        } catch {
            return
        }
        guard !Task.isCancelled, archivedSearchQuery.trimmed == query else { return }

        guard let repository = connection.repository else {
            transcriptResults = []
            transcriptSearching = false
            transcriptError = APIError.missingRepository.localizedDescription
            return
        }

        do {
            let loaded = try await repository.searchThreads(
                query: query,
                roles: [],
                includeArchived: true,
                limit: 30
            )
            guard !Task.isCancelled, archivedSearchQuery.trimmed == query else { return }
            transcriptResults = loaded
            transcriptSearching = false
        } catch let apiError as APIError {
            guard !Task.isCancelled, archivedSearchQuery.trimmed == query else { return }
            transcriptResults = []
            transcriptSearching = false
            if case let .http(status, _) = apiError, status == 404 {
                transcriptUnavailable = true
                transcriptError = nil
            } else {
                transcriptError = apiError.localizedDescription
            }
        } catch {
            guard !Task.isCancelled, archivedSearchQuery.trimmed == query else { return }
            transcriptResults = []
            transcriptSearching = false
            transcriptError = error.localizedDescription
        }
    }
}

private struct ArchivedThreadRow: View {
    var item: SessionListItem
    var restoring: Bool
    var onOpen: () -> Void
    var onRestore: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            Button(action: onOpen) {
                rowContent
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            .accessibilityLabel("Open archived thread \(item.session.displayTitle)")

            Button(action: onRestore) {
                Image(systemName: restoring ? "clock" : "arrow.uturn.backward")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(JazTheme.primary)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(JazTheme.surface2))
            }
            .disabled(restoring)
            .buttonStyle(PressableButtonStyle())
            .accessibilityLabel("Restore archived thread")
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .frame(minHeight: 40)
        .background(Capsule().fill(JazTheme.surface))
        .overlay(
            Capsule()
                .strokeBorder(JazTheme.borderDim, lineWidth: 0.5)
        )
        .contentShape(Rectangle())
        .contextMenu {
            Button(action: onOpen) {
                Label("Open thread", systemImage: "bubble.left.and.text.bubble.right")
            }
            Button(action: onRestore) {
                Label("Restore thread", systemImage: "arrow.uturn.backward")
            }
            .disabled(restoring)
        }
    }

    private var rowContent: some View {
        HStack(spacing: 8) {
            if item.child {
                Image(systemName: "arrow.turn.down.right")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(JazTheme.ink3)
                    .frame(width: 12)
            }
            StatusDot(status: item.session.status, error: item.session.error)
            if item.session.runtime == "acp" {
                RuntimeBadge(session: item.session)
            }
            Text(item.session.displayTitle)
                .font(JazFont.ui(13))
                .foregroundStyle(JazTheme.ink)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            Text(RelativeTime.string(from: item.session.updatedAt))
                .font(JazFont.mono(10))
                .foregroundStyle(JazTheme.ink3)
                .monospacedDigit()
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }
}
