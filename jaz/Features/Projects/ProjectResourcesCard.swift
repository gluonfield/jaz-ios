import SwiftUI

/// Surfaces project repositories (`default_git_repos`) and owner-private paired-device
/// folders (`local_folders[]`) inside `ProjectOverviewSection` and `ProjectDetailView`.
struct ProjectResourcesCard: View {
    @Environment(CloudWorkspaceStore.self) private var cloudWorkspace

    let repos: [ProjectGitRepo]
    let localFolders: [ProjectLocalFolder]

    var isEmpty: Bool {
        repos.isEmpty && localFolders.isEmpty
    }

    var body: some View {
        if !isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                if !repos.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        sectionHeader(title: "Repositories", badge: nil)
                        ForEach(repos) { repo in
                            repoRow(repo)
                        }
                    }
                }

                if !repos.isEmpty && !localFolders.isEmpty {
                    Divider()
                        .overlay(JazTheme.border)
                }

                if !localFolders.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        sectionHeader(title: "Local Folders", badge: "Only you")
                        ForEach(localFolders) { folder in
                            localFolderRow(folder)
                        }
                    }
                }
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(JazTheme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(JazTheme.border, lineWidth: 1)
            )
        }
    }

    private func sectionHeader(title: String, badge: String?) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(JazFont.ui(12, weight: .semibold))
                .foregroundStyle(JazTheme.ink3)
                .textCase(.uppercase)
            if let badge {
                HStack(spacing: 3) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9, weight: .semibold))
                    Text(badge)
                        .font(JazFont.ui(10, weight: .medium))
                }
                .foregroundStyle(JazTheme.ink3)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Capsule().fill(JazTheme.bg))
            }
            Spacer(minLength: 4)
        }
    }

    private func repoRow(_ repo: ProjectGitRepo) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(JazTheme.ink3)
                .frame(width: 18, height: 18)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                Text(repo.repo)
                    .font(JazFont.ui(14, weight: .medium))
                    .foregroundStyle(JazTheme.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)

                let metadata = repoMetadata(repo)
                if !metadata.isEmpty {
                    Text(metadata)
                        .font(JazFont.mono(11))
                        .foregroundStyle(JazTheme.ink3)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func localFolderRow(_ folder: ProjectLocalFolder) -> some View {
        let machine = cloudWorkspace.machine(for: folder.deviceID)
        let machineName = machine?.label ?? folder.deviceID
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: machine?.platformSymbol ?? "desktopcomputer")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(JazTheme.ink3)
                .frame(width: 18, height: 18)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(folder.displayLabel)
                        .font(JazFont.ui(14, weight: .medium))
                        .foregroundStyle(JazTheme.ink)
                        .lineLimit(1)

                    if folder.isDefault {
                        Text("Default")
                            .font(JazFont.ui(10, weight: .semibold))
                            .foregroundStyle(JazTheme.primary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(JazTheme.bg))
                    }
                }

                Text(folder.path)
                    .font(JazFont.mono(11))
                    .foregroundStyle(JazTheme.ink2)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)

                HStack(spacing: 6) {
                    if let machine {
                        Circle()
                            .fill(machine.online ? JazTheme.ok : JazTheme.ink3)
                            .frame(width: 6, height: 6)
                    }
                    let details = [
                        machineName.trimmed.nilIfEmpty,
                        folder.worktreeBadge,
                        folder.repoSlug?.trimmed.nilIfEmpty
                    ].compactMap { $0 }.joined(separator: " · ")
                    if !details.isEmpty {
                        Text(details)
                            .font(JazFont.ui(11))
                            .foregroundStyle(JazTheme.ink3)
                            .lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func repoMetadata(_ repo: ProjectGitRepo) -> String {
        var parts: [String] = []
        if let branch = repo.baseBranch?.trimmed.nilIfEmpty {
            parts.append(branch)
        }
        if let mount = repo.mountDir?.trimmed.nilIfEmpty,
           mount.caseInsensitiveCompare(repo.shortName) != .orderedSame {
            parts.append("/workspace/\(mount)")
        }
        return parts.joined(separator: " · ")
    }
}
