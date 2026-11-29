import SwiftUI

struct RepoChangesView: View {
    @Environment(ConnectionStore.self) private var connection
    let sessionID: String
    let repos: [RepoAttachment]

    @State private var selectedRepo: String?
    @State private var changes: RepoChanges?
    @State private var error: String?

    var body: some View {
        List {
            if repos.count > 1 {
                Picker("Repository", selection: $selectedRepo) {
                    Text("Primary").tag(nil as String?)
                    ForEach(repos, id: \.selector) { repo in
                        Text(repo.repo).tag(Optional(repo.selector))
                    }
                }
            }
            if let error {
                Text(error).foregroundStyle(.secondary)
            } else if let changes {
                if changes.files.isEmpty {
                    Text("No changed files").foregroundStyle(.secondary)
                }
                ForEach(changes.files) { file in
                    NavigationLink {
                        RepoPatchView(sessionID: sessionID, repo: selectedRepo, file: file, base: changes.base)
                    } label: {
                        LabeledContent(file.path, value: "+\(file.added) −\(file.deleted)")
                    }
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Git changes")
        .task(id: selectedRepo) { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        guard let repository = connection.repository else { return }
        let repo = selectedRepo
        error = nil
        changes = nil
        do {
            let summary = try await repository.repoChanges(sessionID: sessionID, repo: repo)
            guard !Task.isCancelled, connection.repository === repository, selectedRepo == repo else { return }
            changes = summary
        } catch {
            guard !Task.isCancelled, connection.repository === repository, selectedRepo == repo else { return }
            self.error = error.localizedDescription
        }
    }
}

private struct RepoPatchView: View {
    @Environment(ConnectionStore.self) private var connection
    let sessionID: String
    let repo: String?
    let file: RepoFileChange
    let base: String?

    @State private var patch: RepoFilePatch?
    @State private var error: String?

    var body: some View {
        Group {
            if let error {
                ContentUnavailableView("Could not load patch", systemImage: "exclamationmark.circle", description: Text(error))
            } else if let patch {
                if patch.available == false {
                    ContentUnavailableView("Patch unavailable", systemImage: "doc.badge.ellipsis")
                } else if patch.binary == true {
                    ContentUnavailableView("Binary file", systemImage: "doc")
                } else if patch.patch.isEmpty {
                    ContentUnavailableView("No textual changes", systemImage: "doc")
                } else {
                    ScrollView([.horizontal, .vertical]) {
                        VStack(alignment: .leading, spacing: 12) {
                            if patch.truncated == true {
                                Text("Patch is truncated").foregroundStyle(.secondary)
                            }
                            Text(patch.patch)
                                .font(.system(.footnote, design: .monospaced))
                                .textSelection(.enabled)
                        }
                        .padding()
                    }
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle(file.path)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard let repository = connection.repository else { return }
            do {
                patch = try await repository.repoFileDiff(sessionID: sessionID, file: file, base: base, repo: repo)
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
        }
    }
}
