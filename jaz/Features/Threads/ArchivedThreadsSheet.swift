import SwiftUI

struct ArchivedThreadsSheet: View {
    @Environment(ConnectionStore.self) private var connection: ConnectionStore?
    @Environment(SessionStore.self) private var sessionStore
    @Environment(NavigationStore.self) private var navigation
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var restoringIDs: Set<String> = []
    @State private var actionError: String?

    var body: some View {
        NavigationStack {
            content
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
                            .font(.jazSystem(14, weight: .semibold))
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
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 5) {
                    ForEach(sessionStore.archivedSessionItems) { item in
                        ArchivedThreadRow(
                            item: item,
                            canRestore: connection?.canWriteWorkspace ?? true,
                            restoring: restoringIDs.contains(item.session.id),
                            onOpen: { open(item.session.id) },
                            onRestore: { restore(item.session.id) }
                        )
                        .transition(.threadRowMembership)
                    }
                }
                .animation(
                    .threadListMembership(reduceMotion: reduceMotion),
                    value: sessionStore.archivedSessionItems.map(\.id)
                )
                .padding(.horizontal, 12)
                .padding(.vertical, 14)
            }
            .shimmerRefreshable {
                await sessionStore.loadArchivedSessions()
            }
        }
    }

    private func archivedError(_ error: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "archivebox")
                .font(.jazSystem(24, weight: .medium))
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

    private var archivedEmpty: some View {
        VStack(spacing: 12) {
            Image(systemName: "archivebox")
                .font(.jazSystem(24, weight: .medium))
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
}

private struct ArchivedThreadRow: View {
    var item: SessionListItem
    var canRestore = true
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

            if canRestore {
                Button(action: onRestore) {
                    Image(systemName: restoring ? "clock" : "arrow.uturn.backward")
                        .font(.jazSystem(13, weight: .semibold))
                        .foregroundStyle(JazTheme.primary)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(JazTheme.surface2))
                }
                .disabled(restoring)
                .buttonStyle(PressableButtonStyle())
                .accessibilityLabel("Restore archived thread")
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, canRestore ? 4 : 10)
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
            if canRestore {
                Button(action: onRestore) {
                    Label("Restore thread", systemImage: "arrow.uturn.backward")
                }
                .disabled(restoring)
            }
        }
    }

    private var rowContent: some View {
        HStack(spacing: 8) {
            if item.child {
                Image(systemName: "arrow.turn.down.right")
                    .font(.jazSystem(10, weight: .medium))
                    .foregroundStyle(JazTheme.ink3)
                    .frame(width: 12)
            }
            StatusDot(
                status: item.session.status,
                error: item.session.error,
                updatedAt: item.session.updatedAt,
                lastActivityAt: item.session.lastAttentionAt
            )
            if item.session.isACP {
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
