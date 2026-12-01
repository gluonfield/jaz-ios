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

private struct RepoOverviewSection: View {
    var session: JazSession?
    var repo: RepoInfo?
    var loading: Bool
    var error: String?
    var actionBusy: RepoActionKind?
    var actionError: String?
    var actionMessage: String?
    var refresh: () -> Void
    var allowsActions: Bool
    var allowsCloudActions: Bool
    @Binding var selectedRepoSelector: String?
    var runAction: (RepoActionKind) -> Void
    var openURL: (URL) -> Void

    private var activeAttachment: RepoAttachment? {
        guard let repos = repo?.repos, !repos.isEmpty else { return nil }
        if let selectedRepoSelector,
           let matched = repos.first(where: { $0.selector == selectedRepoSelector }) {
            return matched
        }
        return repos.first
    }

    private var activePRNumber: Int? {
        activeAttachment?.prNumber ?? repo?.prNumber
    }

    private var activePRURL: URL? {
        let raw = activeAttachment?.prURL ?? repo?.prURL
        guard let trimmed = raw?.trimmed, !trimmed.isEmpty else { return nil }
        return URL(string: trimmed)
    }

    var body: some View {
        ContextSection(title: "Repository") {
            if repo == nil && (loading || error == nil) {
                SkeletonRows(count: 3)
            } else if let repo, repo.git || repo.worktreeMissing == true {
                VStack(alignment: .leading, spacing: 10) {
                    if repo.worktreeMissing == true {
                        Label("Worktree removed to save space", systemImage: "archivebox")
                            .font(JazFont.ui(13))
                            .foregroundStyle(JazTheme.ink2)
                    } else {
                        if let repos = repo.repos, repos.count > 1 {
                            Picker("Repository", selection: $selectedRepoSelector) {
                                Text(repos[0].repo).tag(nil as String?)
                                ForEach(repos.dropFirst(), id: \.selector) { item in
                                    Text(item.repo).tag(Optional(item.selector))
                                }
                            }
                            .pickerStyle(.menu)
                        }
                        BranchCopyRow(repo: repo)
                        InfoRow(label: "Status", value: repoStatus(repo))
                        InfoRow(label: "Remote", value: repo.remoteURL ?? repo.webURL ?? "")
                    }
                    if allowsActions {
                        RepoActionControls(
                            repo: repo,
                            busy: actionBusy,
                            runAction: runAction,
                            openURL: openURL
                        )
                    } else if allowsCloudActions {
                        CloudRepoActionControls(
                            repo: repo,
                            activeAttachment: activeAttachment,
                            prNumber: activePRNumber,
                            prURL: activePRURL,
                            busy: actionBusy,
                            runAction: runAction,
                            openURL: openURL
                        )
                    } else if let url = repo.webURL.flatMap(URL.init(string:)) {
                        Link(destination: url) {
                            Label("Open repository", systemImage: "safari")
                        }
                    }
                    RepoActionFeedback(error: actionError, message: actionMessage)
                    if let error {
                        Text(error)
                            .font(JazFont.ui(12))
                            .foregroundStyle(JazTheme.danger)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 9) {
                    Text(error ?? (!allowsActions || session?.runtimeRef?.cwd?.isEmpty == false
                         ? "No Git repository detected." : "This thread has no working directory."))
                        .font(JazFont.ui(13))
                        .foregroundStyle(JazTheme.ink2)
                    Button(action: refresh) {
                        Label("Refresh repository", systemImage: "arrow.clockwise")
                            .font(JazFont.ui(12, weight: .semibold))
                            .foregroundStyle(JazTheme.primary)
                            .frame(minHeight: 40)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

private struct CloudRepoActionControls: View {
    var repo: RepoInfo
    var activeAttachment: RepoAttachment?
    var prNumber: Int?
    var prURL: URL?
    var busy: RepoActionKind?
    var runAction: (RepoActionKind) -> Void
    var openURL: (URL) -> Void

    private var activeBranch: String {
        (activeAttachment?.branch ?? repo.branch)?.trimmed ?? ""
    }

    private var webURL: URL? {
        if let full = activeAttachment?.repo.trimmed.nilIfEmpty,
           let base = repo.webURL?.trimmed,
           let host = URL(string: base)?.host,
           let scheme = URL(string: base)?.scheme {
            return URL(string: "\(scheme)://\(host)/\(full)")
        }
        guard let value = repo.webURL?.trimmed, !value.isEmpty else { return nil }
        return URL(string: value)
    }

    private var hasPR: Bool {
        (prNumber ?? 0) > 0 || prURL != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RepoActionButton(
                title: busy == .push ? "Pushing…" : "Push branch",
                systemImage: "arrow.up.to.line",
                busy: busy == .push,
                disabled: busy != nil,
                hint: "Commits pending workspace changes and pushes this branch to GitHub."
            ) {
                runAction(.push)
            }

            RepoActionButton(
                title: busy == .createPullRequest
                    ? (hasPR ? "Updating pull request…" : "Creating pull request…")
                    : (hasPR ? "Update pull request" : "Create pull request"),
                systemImage: "arrow.triangle.pull",
                busy: busy == .createPullRequest,
                disabled: busy != nil || activeBranch.isEmpty,
                hint: activeBranch.isEmpty ? "No branch is checked out yet." : "Creates or updates a GitHub pull request for this branch."
            ) {
                runAction(.createPullRequest)
            }

            if let prURL {
                RepoLinkButton(
                    title: prNumber.map { "Open pull request #\($0)" } ?? "Open pull request",
                    systemImage: "arrow.up.right.square",
                    disabled: busy != nil
                ) {
                    openURL(prURL)
                }
            }

            if let webURL {
                Divider().overlay(JazTheme.border)
                    .padding(.vertical, 2)
                RepoLinkButton(title: "Open repository", systemImage: "safari", disabled: busy != nil) {
                    openURL(webURL)
                }
            }
        }
    }
}

private struct BranchCopyRow: View {
    var repo: RepoInfo

    @State private var copied = false
    @State private var copyToken = UUID()

    private var branchLabel: String {
        let value = repo.branch?.trimmed ?? ""
        return value.isEmpty ? "detached" : value
    }

    private var canCopy: Bool {
        !(repo.branch?.trimmed ?? "").isEmpty
    }

    var body: some View {
        Button {
            guard canCopy else { return }
            UIPasteboard.general.string = branchLabel
            withAnimation(.easeOut(duration: 0.16)) {
                copied = true
            }
            let token = UUID()
            copyToken = token
            Task {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                await MainActor.run {
                    if copyToken == token {
                        withAnimation(.easeOut(duration: 0.16)) {
                            copied = false
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 8) {
                RepoStateDot(repo: repo)
                Text(branchLabel)
                    .font(JazFont.mono(13, weight: .medium))
                    .foregroundStyle(JazTheme.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                if let host = repo.host, !host.isEmpty {
                    Text(host)
                        .font(JazFont.mono(11))
                        .foregroundStyle(JazTheme.ink3)
                        .lineLimit(1)
                }
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.jazSystem(11, weight: .bold))
                    .foregroundStyle(copied ? JazTheme.primary : JazTheme.ink3)
                    .frame(width: 18, height: 18)
                    .contentTransition(.symbolEffect(.replace))
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 40)
            .background(Capsule().fill(JazTheme.bg))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(!canCopy)
        .accessibilityLabel(copied ? "Copied branch name \(branchLabel)" : "Copy branch name \(branchLabel)")
        .onChange(of: branchLabel) { _, _ in
            copied = false
        }
    }
}

private struct RepoActionControls: View {
    var repo: RepoInfo
    var busy: RepoActionKind?
    var runAction: (RepoActionKind) -> Void
    var openURL: (URL) -> Void

    private var branch: String {
        repo.branch?.trimmed ?? ""
    }

    private var webURL: URL? {
        guard let value = repo.webURL, !value.isEmpty else { return nil }
        return URL(string: value)
    }

    private var branchPath: String {
        branch.split(separator: "/").map { String($0).urlPathEscaped }.joined(separator: "/")
    }

    private var onDefaultBranch: Bool {
        !branch.isEmpty && branch == repo.defaultBranch
    }

    private var prDisabled: Bool {
        webURL == nil || branch.isEmpty || onDefaultBranch || (repo.noCommits == true && repo.dirty != true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if repo.worktreeMissing == true {
                RepoActionButton(
                    title: busy == .restore ? "Restoring..." : "Restore worktree",
                    systemImage: "archivebox",
                    busy: busy == .restore,
                    disabled: busy != nil || repo.worktreeRestorable != true,
                    hint: repo.worktreeRestorable == true ? "Restores the saved session branch." : "Saved branch is unavailable."
                ) {
                    runAction(.restore)
                }
            } else {
                actionRows
                externalRows
            }
        }
    }

    @ViewBuilder
    private var actionRows: some View {
        if repo.dirty == true {
            RepoActionButton(
                title: busy == .commit ? "Committing..." : "Commit changes",
                systemImage: "checkmark",
                busy: busy == .commit,
                disabled: busy != nil,
                hint: "Commits everything with the thread title as the default message."
            ) {
                runAction(.commit)
            }
        }

        if repo.dirty != true, repo.needsPush == true {
            RepoActionButton(
                title: busy == .push ? "Pushing..." : "Push branch",
                systemImage: "arrow.up.to.line",
                busy: busy == .push,
                disabled: busy != nil
            ) {
                runAction(.push)
            }
        }

        if repo.isWorktree == true,
           repo.mainBranch?.trimmed.isEmpty == false,
           (repo.behind ?? 0) > 0 {
            RepoActionButton(
                title: busy == .update ? "Updating..." : "Update from \(repo.mainBranch ?? "main")",
                systemImage: "arrow.down.to.line",
                busy: busy == .update,
                disabled: busy != nil,
                hint: "Commits this thread's work, then merges the latest main branch into the worktree."
            ) {
                runAction(.update)
            }
        }

        if repo.isWorktree == true,
           repo.mainBranch?.trimmed.isEmpty == false,
           repo.dirty == true || repo.noCommits != true {
            RepoActionButton(
                title: busy == .merge ? "Handing off..." : "Hand off to \(repo.mainBranch ?? "main")",
                systemImage: "arrow.triangle.merge",
                busy: busy == .merge,
                disabled: busy != nil,
                hint: "Commits this thread's work and merges its branch into the main checkout."
            ) {
                runAction(.merge)
            }
        }

        if webURL != nil {
            RepoActionButton(
                title: busy == .createPullRequest ? "Preparing pull request..." : "Create pull request",
                systemImage: "arrow.triangle.pull",
                busy: busy == .createPullRequest,
                disabled: busy != nil || prDisabled,
                hint: pullRequestHint
            ) {
                runAction(.createPullRequest)
            }
        }
    }

    @ViewBuilder
    private var externalRows: some View {
        if let webURL {
            Divider().overlay(JazTheme.border)
                .padding(.vertical, 2)

            Text("GitHub")
                .font(JazFont.ui(11, weight: .semibold))
                .foregroundStyle(JazTheme.ink3)
                .padding(.horizontal, 2)
            if let pullsURL = URL(string: "\(webURL.absoluteString)/pulls") {
                RepoLinkButton(title: "Pull requests", systemImage: "arrow.triangle.pull", disabled: busy != nil) {
                    openURL(pullsURL)
                }
            }
            if !branch.isEmpty, let branchURL = URL(string: "\(webURL.absoluteString)/tree/\(branchPath)") {
                RepoLinkButton(title: "View branch", systemImage: "arrow.triangle.branch", disabled: busy != nil) {
                    openURL(branchURL)
                }
            }
            RepoLinkButton(title: "Open repository", systemImage: "safari", disabled: busy != nil) {
                openURL(webURL)
            }
        } else if repo.remoteURL?.isEmpty == false {
            Text("No GitHub remote configured.")
                .font(JazFont.ui(12))
                .foregroundStyle(JazTheme.ink3)
                .padding(.horizontal, 2)
            Text(repo.remoteURL ?? "")
                .font(JazFont.mono(11))
                .foregroundStyle(JazTheme.ink3)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 2)
        } else {
            Text("No GitHub remote configured.")
                .font(JazFont.ui(12))
                .foregroundStyle(JazTheme.ink3)
                .padding(.horizontal, 2)
        }
    }

    private var pullRequestHint: String? {
        if branch.isEmpty { return "Detached HEAD; check out a branch first." }
        if onDefaultBranch { return "Already on the default branch." }
        if repo.noCommits == true, repo.dirty != true { return "No changes on this branch yet." }
        if repo.dirty == true { return "Commits, pushes, then opens the pull request page." }
        if repo.hasUpstream != true { return "Pushes the branch, then opens the pull request page." }
        return nil
    }
}

private struct RepoActionButton: View {
    var title: String
    var systemImage: String
    var busy: Bool
    var disabled: Bool
    /// Accepted for API symmetry, but no longer rendered as a caption —
    /// matches the frontend ActionRow, which exposes hints as accessibility
    /// hints only, not body text.
    var hint: String?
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
                    .foregroundStyle(disabled ? JazTheme.ink3 : JazTheme.ink)
                    .liveShimmer(active: busy, color: disabled ? JazTheme.ink3 : JazTheme.ink)
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 4)
            .frame(minHeight: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.5 : 1)
        .accessibilityHint(hint ?? "")
    }
}

private struct RepoLinkButton: View {
    var title: String
    var systemImage: String
    var disabled = false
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
                    .foregroundStyle(disabled ? JazTheme.ink3 : JazTheme.ink)
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 4)
            .frame(minHeight: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.5 : 1)
    }
}

private struct RepoActionFeedback: View {
    var error: String?
    var message: String?

    var body: some View {
        if let error, !error.isEmpty {
            Text(error)
                .font(JazFont.ui(12))
                .foregroundStyle(JazTheme.danger)
                .padding(.horizontal, 2)
        } else if let message, !message.isEmpty {
            Label(message, systemImage: "checkmark.circle.fill")
                .font(JazFont.ui(12))
                .foregroundStyle(JazTheme.ok)
                .padding(.horizontal, 2)
        }
    }
}

private struct ContextSection<Content: View>: View {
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

private struct InfoRow: View {
    var label: String
    var value: String

    var body: some View {
        if !value.trimmed.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(label)
                    .font(JazFont.ui(12))
                    .foregroundStyle(JazTheme.ink3)
                    .frame(width: 72, alignment: .leading)
                Text(value)
                    .font(label == "Directory" || label == "Remote" ? JazFont.mono(12) : JazFont.ui(13))
                    .foregroundStyle(JazTheme.ink2)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
            }
        }
    }
}

private struct RepoStateDot: View {
    var repo: RepoInfo

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .accessibilityLabel(repoStatus(repo))
    }

    private var color: Color {
        if repo.dirty == true { return JazTheme.running }
        if repo.needsPush == true { return JazTheme.primary }
        return JazTheme.ok
    }
}

private func repoStatus(_ repo: RepoInfo) -> String {
    if repo.worktreeMissing == true { return "Worktree missing" }
    if repo.dirty == true { return "Uncommitted changes" }
    if repo.needsPush == true { return "Unpushed commits" }
    return "Working tree clean"
}
