import SwiftUI
import UIKit

/// Repository summary, multi-repo selector, and Local/Cloud Git actions rendered inside `ThreadOverviewView`.
struct RepoOverviewSection: View {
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

    private func projectedRepo(from base: RepoInfo) -> RepoInfo {
        guard let repos = base.repos, !repos.isEmpty else { return base }
        let active = selectedRepoSelector
            .flatMap { selector in repos.first { $0.selector == selector } }
            ?? repos[0]
        var projected = base
        projected.repo = active.repo
        projected.mountDir = active.mountDir
        if let branch = active.branch?.trimmed.nilIfEmpty {
            projected.branch = branch
        }
        if let baseBranch = active.baseBranch?.trimmed.nilIfEmpty {
            projected.baseBranch = baseBranch
        }
        if let dirty = active.dirty {
            projected.dirty = dirty
        }
        if let ahead = active.ahead {
            projected.ahead = ahead
        }
        if let behind = active.behind {
            projected.behind = behind
        }
        projected.prNumber = active.prNumber ?? (active.selector == repos[0].selector ? base.prNumber : nil)
        projected.prURL = active.prURL ?? (active.selector == repos[0].selector ? base.prURL : nil)
        projected.prState = active.prState ?? (active.selector == repos[0].selector ? base.prState : nil)
        projected.checksStatus = active.checksStatus ?? (active.selector == repos[0].selector ? base.checksStatus : nil)
        if let baseWeb = base.webURL?.trimmed,
           let parsed = URL(string: baseWeb),
           let scheme = parsed.scheme,
           let host = parsed.host,
           !active.repo.trimmed.isEmpty {
            projected.webURL = "\(scheme)://\(host)/\(active.repo.trimmed)"
        }
        return projected
    }

    var body: some View {
        ContextSection(title: "Repository") {
            if repo == nil && (loading || error == nil) {
                SkeletonRows(count: 3)
            } else if let baseRepo = repo, baseRepo.git || baseRepo.worktreeMissing == true {
                let displayRepo = projectedRepo(from: baseRepo)
                VStack(alignment: .leading, spacing: 10) {
                    if displayRepo.worktreeMissing == true {
                        Label("Worktree removed to save space", systemImage: "archivebox")
                            .font(JazFont.ui(13))
                            .foregroundStyle(JazTheme.ink2)
                    } else {
                        if let repos = baseRepo.repos, repos.count > 1 {
                            Picker("Repository", selection: $selectedRepoSelector) {
                                Text(repos[0].repo).tag(nil as String?)
                                ForEach(repos.dropFirst(), id: \.selector) { item in
                                    Text(item.repo).tag(Optional(item.selector))
                                }
                            }
                            .pickerStyle(.menu)
                        }
                        BranchCopyRow(repo: displayRepo)
                        InfoRow(label: "Status", value: repoStatus(displayRepo))
                        InfoRow(label: "Remote", value: displayRepo.remoteURL ?? displayRepo.webURL ?? "")
                    }
                    if allowsActions {
                        RepoActionControls(
                            repo: displayRepo,
                            busy: actionBusy,
                            runAction: runAction,
                            openURL: openURL
                        )
                    } else if allowsCloudActions {
                        CloudRepoActionControls(
                            repo: displayRepo,
                            busy: actionBusy,
                            runAction: runAction,
                            openURL: openURL
                        )
                    } else if let url = displayRepo.webURL.flatMap(URL.init(string:)) {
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
    var busy: RepoActionKind?
    var runAction: (RepoActionKind) -> Void
    var openURL: (URL) -> Void

    private var activeBranch: String {
        repo.branch?.trimmed ?? ""
    }

    private var webURL: URL? {
        guard let value = repo.webURL?.trimmed, !value.isEmpty else { return nil }
        return URL(string: value)
    }

    private var prURL: URL? {
        guard let value = repo.prURL?.trimmed, !value.isEmpty else { return nil }
        return URL(string: value)
    }

    private var hasPR: Bool {
        (repo.prNumber ?? 0) > 0 || prURL != nil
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
                    title: repo.prNumber.map { "Open pull request #\($0)" } ?? "Open pull request",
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
        if repo.needsPush == true || (repo.ahead ?? 0) > 0 { return JazTheme.primary }
        return JazTheme.ok
    }
}

private func repoStatus(_ repo: RepoInfo) -> String {
    if repo.worktreeMissing == true { return "Worktree missing" }
    if repo.dirty == true { return "Uncommitted changes" }
    if repo.needsPush == true || (repo.ahead ?? 0) > 0 { return "Unpushed commits" }
    return "Working tree clean"
}
