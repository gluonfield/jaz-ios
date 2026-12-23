import SwiftUI
import UIKit

struct ThreadOverviewView: View {
    @Environment(ConnectionStore.self) private var connection
    @Environment(SessionStore.self) private var sessionStore
    @Environment(ThreadContextStore.self) private var contextStore
    @Environment(NavigationStore.self) private var navigation
    @Environment(StreamCoordinator.self) private var streams
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var sessionID: String

    @State private var manageBusy = false
    @State private var pinBusy = false
    @State private var manageError: String?
    @State private var selectedRepoSelector: String?

    private var session: JazSession? {
        sessionStore.details[sessionID]?.session ?? sessionStore.sessions.first { $0.id == sessionID }
    }

    private var repoInfo: RepoInfo? {
        contextStore.repoInfo[sessionID]
    }

    private var running: Bool {
        streams.isStreaming(sessionID: sessionID) || session?.status == "running"
    }

    private var progressSurface: PlanSurface? {
        guard let detail = sessionStore.details[sessionID] else { return nil }
        return TimelineBuilder.latestProgressSurface(
            events: detail.events,
            ownSnapshot: detail.ownACPSnapshot,
            childSnapshots: detail.acpChildren,
            liveEvents: streams.events(for: sessionID),
            sessionID: sessionID
        )
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if let progressSurface {
                    ThreadProgressSection(progress: progressSurface, working: running)
                }

                if showRepoSection {
                    RepoOverviewSection(
                        session: session,
                        repo: repoInfo,
                        loading: contextStore.loadingRepo.contains(sessionID),
                        error: contextStore.repoErrors[sessionID],
                        actionBusy: contextStore.repoActionBusy[sessionID],
                        actionError: contextStore.repoActionErrors[sessionID],
                        actionMessage: contextStore.repoActionMessages[sessionID],
                        refresh: {
                            Task { await contextStore.loadRepoContext(sessionID: sessionID, force: true) }
                        },
                        allowsActions: connection.supportsGitActions,
                        allowsCloudActions: connection.supportsCloudGitActions,
                        selectedRepoSelector: $selectedRepoSelector,
                        runAction: runRepoAction,
                        openURL: { openURL($0) }
                    )
                }
                if connection.supportsGitChanges, let repoInfo, repoInfo.git {
                    NavigationLink {
                        RepoChangesView(sessionID: sessionID, repos: repoInfo.repos ?? [])
                    } label: {
                        Label("Git changes", systemImage: "arrow.left.arrow.right")
                    }
                    .buttonStyle(.bordered)
                }

                if let session {
                    ThreadManageSection(
                        session: session,
                        archiveBusy: manageBusy,
                        pinBusy: pinBusy,
                        error: manageError,
                        togglePinned: togglePinCurrentThread,
                        archive: archiveCurrentThread,
                        unarchive: unarchiveCurrentThread
                    )
                }
            }
            .padding(16)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(JazTheme.bg)
        .navigationTitle("Overview")
        .task(id: RepoTaskKey(sessionID: sessionID, changesAvailable: connection.supportsGitChanges)) {
            await contextStore.loadRepoContext(sessionID: sessionID)
        }
        .shimmerRefreshable {
            await contextStore.loadRepoContext(sessionID: sessionID, force: true)
        }
    }

    private struct RepoTaskKey: Hashable {
        var sessionID: String
        var changesAvailable: Bool
    }

    private var showRepoSection: Bool {
        if connection.supportsGitChanges { return true }
        // Mirrors frontend `showGit = Boolean(repo.cwd && (repo.info?.git || repo.info?.worktree_missing))`.
        guard let repo = repoInfo else { return false }
        let hasCwd = session?.runtimeRef?.cwd?.trimmed.isEmpty == false
        return hasCwd && (repo.git || repo.worktreeMissing == true)
    }

    private func runRepoAction(_ action: RepoActionKind) {
        let selector = selectedRepoSelector
        Task {
            let result = await contextStore.runRepoAction(
                action,
                sessionID: sessionID,
                repoSelector: selector
            )
            if result?.moved == true {
                await sessionStore.loadThread(id: sessionID, force: true)
            }
            if let url = result?.externalURL {
                openURL(url)
            }
        }
    }

    private func archiveCurrentThread() {
        guard !manageBusy, !pinBusy else { return }
        manageBusy = true
        manageError = nil
        Task {
            let error = await sessionStore.archive(sessionID: sessionID)
            manageBusy = false
            if let error {
                manageError = error
            } else {
                dismiss()
                navigation.showNewChat()
            }
        }
    }

    private func unarchiveCurrentThread() {
        guard !manageBusy, !pinBusy else { return }
        manageBusy = true
        manageError = nil
        Task {
            let error = await sessionStore.unarchive(sessionID: sessionID)
            manageBusy = false
            if let error {
                manageError = error
            }
        }
    }

    private func togglePinCurrentThread() {
        guard !manageBusy, !pinBusy, let session else { return }
        pinBusy = true
        manageError = nil
        Task {
            let error = await sessionStore.setPinned(sessionID: sessionID, pinned: !(session.pinned == true))
            pinBusy = false
            if let error {
                manageError = error
            }
        }
    }
}

struct ThreadPlanButton: View {
    let plan: PlanSurface
    let working: Bool
    @State private var showingSteps = false

    private var summary: String {
        let entries = plan.entries
        if let current = entries.first(where: { SessionEventLogic.planStepState($0) == .active }) {
            return current.content
        }
        if entries.allSatisfy({ SessionEventLogic.planStepState($0) == .completed }) {
            return "Plan complete"
        }
        return "Plan · \(entries.count) steps"
    }

    var body: some View {
        Button { showingSteps = true } label: {
            HStack(spacing: 5) {
                Image(systemName: "checklist")
                Text(summary).lineLimit(1).truncationMode(.tail)
                Image(systemName: "chevron.down").font(.caption2)
            }
            .font(JazFont.ui(13, weight: .medium))
            .foregroundStyle(JazTheme.ink)
            .frame(maxWidth: 200, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows all plan steps")
        .sheet(isPresented: $showingSteps) {
            NavigationStack {
                ScrollView {
                    ThreadProgressSection(progress: plan, working: working)
                        .padding()
                }
                .background(JazTheme.bg)
                .navigationTitle("Plan")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showingSteps = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }
}

private struct ThreadProgressSection: View {
    var progress: PlanSurface
    var working: Bool

    @State private var expanded = true

    private var states: [PlanStepState?] {
        progress.entries.map { SessionEventLogic.planStepState($0) }
    }

    private var showsStepState: Bool {
        states.contains { $0 != nil }
    }

    private var completedCount: Int {
        states.filter { $0 == .completed }.count
    }

    var body: some View {
        ContextSection(title: progress.title) {
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    withAnimation(.easeOut(duration: 0.16)) {
                        expanded.toggle()
                    }
                } label: {
                    HStack(spacing: 8) {
                        Text(progressHeader)
                            .font(JazFont.ui(12, weight: .medium))
                            .foregroundStyle(JazTheme.ink2)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        if showsStepState {
                            Text("\(completedCount)/\(progress.entries.count)")
                                .font(JazFont.mono(11, weight: .medium))
                                .foregroundStyle(JazTheme.ink3)
                                .monospacedDigit()
                        }
                        Image(systemName: "chevron.down")
                            .font(.jazSystem(10, weight: .bold))
                            .foregroundStyle(JazTheme.ink3)
                            .rotationEffect(.degrees(expanded ? 0 : -90))
                    }
                    .frame(minHeight: 40)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(expanded ? "Hide progress" : "Show progress")

                if expanded {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(progress.entries.indices, id: \.self) { index in
                            let entry = progress.entries[index]
                            ThreadProgressRow(
                                entry: entry,
                                state: states[index],
                                showsState: showsStepState,
                                strikeCompleted: progress.strikeCompleted,
                                working: working
                            )
                        }
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
    }

    private var progressHeader: String {
        if working { return "Current work" }
        return "Latest work"
    }
}

private struct ThreadProgressRow: View {
    var entry: PlanEntry
    var state: PlanStepState?
    var showsState: Bool
    var strikeCompleted: Bool
    var working: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if showsState {
                ThreadProgressIcon(state: state)
                    .padding(.top, 1)
            }
            Text(entry.content)
                .font(JazFont.ui(13))
                .foregroundStyle(rowColor)
                .strikethrough(strikeCompleted && state == .completed)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .liveShimmer(active: working && state == .active, color: rowColor)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .fill(state == .active ? JazTheme.primarySoft.opacity(0.8) : JazTheme.bg)
        )
    }

    private var rowColor: Color {
        state == .completed ? JazTheme.ink3 : JazTheme.ink2
    }
}

private struct ThreadProgressIcon: View {
    var state: PlanStepState?

    var body: some View {
        switch state {
        case .active:
            Circle()
                .strokeBorder(JazTheme.running, lineWidth: 1.4)
                .frame(width: 12, height: 12)
                .frame(width: 16, height: 16)
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .font(.jazSystem(14, weight: .medium))
                .foregroundStyle(JazTheme.ok)
                .frame(width: 16, height: 16)
        case .pending:
            Circle()
                .strokeBorder(JazTheme.ink3, lineWidth: 1)
                .frame(width: 12, height: 12)
                .frame(width: 16, height: 16)
        case nil:
            Circle()
                .fill(JazTheme.ink3)
                .frame(width: 4, height: 4)
                .frame(width: 16, height: 16)
        }
    }
}

private struct ThreadManageSection: View {
    var session: JazSession
    var archiveBusy: Bool
    var pinBusy: Bool
    var error: String?
    var togglePinned: () -> Void
    var archive: () -> Void
    var unarchive: () -> Void

    private var archived: Bool {
        session.archived == true
    }

    private var pinned: Bool {
        session.pinned == true
    }

    private var busy: Bool {
        archiveBusy || pinBusy
    }

    var body: some View {
        ContextSection(title: "Manage") {
            VStack(alignment: .leading, spacing: 6) {
                if !archived {
                    ManageActionButton(
                        title: pinButtonTitle,
                        systemImage: pinSystemImage,
                        tint: pinned ? JazTheme.primary : JazTheme.ink3,
                        working: pinBusy,
                        disabled: busy,
                        action: togglePinned
                    )
                }

                ManageActionButton(
                    title: archiveButtonTitle,
                    systemImage: archiveSystemImage,
                    tint: archived ? JazTheme.primary : JazTheme.ink3,
                    working: archiveBusy,
                    disabled: busy,
                    action: performPrimaryAction
                )

                if let error {
                    Text(error)
                        .font(JazFont.ui(12))
                        .foregroundStyle(JazTheme.danger)
                        .padding(.horizontal, 2)
                }
            }
        }
    }

    private var pinButtonTitle: String {
        if pinBusy {
            return pinned ? "Unpinning..." : "Pinning..."
        }
        return pinned ? "Unpin thread" : "Pin thread"
    }

    private var pinSystemImage: String {
        if pinBusy { return "clock" }
        return pinned ? "pin.slash" : "pin"
    }

    private var archiveButtonTitle: String {
        if archiveBusy {
            return archived ? "Restoring..." : "Archiving..."
        }
        return archived ? "Restore thread" : "Archive thread"
    }

    private var archiveSystemImage: String {
        if archiveBusy { return "clock" }
        return archived ? "arrow.uturn.backward" : "archivebox"
    }

    private func performPrimaryAction() {
        if archived {
            unarchive()
        } else {
            archive()
        }
    }
}

private struct ManageActionButton: View {
    var title: String
    var systemImage: String
    var tint: Color
    var working: Bool
    var disabled: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.jazSystem(13, weight: .medium))
                    .foregroundStyle(JazTheme.ink3)
                    .frame(width: 14)

                Text(title)
                    .font(JazFont.ui(13))
                    .foregroundStyle(JazTheme.ink)
                    .liveShimmer(active: working, color: JazTheme.ink)
                    .lineLimit(1)

                Spacer(minLength: 8)
            }
            .padding(.horizontal, 4)
            .frame(minHeight: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled && !working ? 0.5 : 1)
        .accessibilityLabel(title)
    }
}

struct ContextSection<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.uppercased())
                .font(JazFont.ui(11, weight: .medium))
                .tracking(0.6)
                .foregroundStyle(JazTheme.ink3)
            content
        }
        .padding(12)
        .jazPanelBackground()
    }
}
