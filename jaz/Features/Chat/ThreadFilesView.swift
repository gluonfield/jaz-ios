import SwiftUI

struct ThreadFilesView: View {
    @Environment(SessionStore.self) private var sessions
    @Environment(WorkspaceFileStore.self) private var files

    var sessionID: String
    var onOpenFile: (FileReference) -> Void

    @State private var query = ""

    private var root: String {
        let session = sessions.details[sessionID]?.session ?? sessions.sessions.first { $0.id == sessionID }
        return session?.runtimeRef?.cwd?.trimmed ?? ""
    }

    private var entries: [WorkspaceFileEntry] {
        (files.indexes[.workspace(root)]?.entries ?? [])
            .filter { !$0.dir && (query.isEmpty || $0.path.localizedCaseInsensitiveContains(query)) }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    var body: some View {
        Group {
            if root.isEmpty {
                ContentUnavailableView("No workspace", systemImage: "folder", description: Text("This thread has no working directory. Files shared in chat can still be opened directly."))
            } else if let error = files.errors[.workspace(root)] {
                ContentUnavailableView {
                    Label("Couldn’t load files", systemImage: "folder.badge.questionmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try again") { Task { await files.load(.workspace(root), force: true) } }
                }
            } else if files.indexes[.workspace(root)] == nil {
                SkeletonRows(count: 8).padding()
            } else {
                List {
                    ForEach(entries) { entry in
                        Button {
                            let workspace = files.indexes[.workspace(root)]?.root ?? root
                            let path = FileReferenceParser.isAbsoluteFilePath(entry.path)
                                ? entry.path
                                : (workspace as NSString).appendingPathComponent(entry.path)
                            onOpenFile(FileReference(path: path, line: nil))
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text((entry.path as NSString).lastPathComponent)
                                        .foregroundStyle(JazTheme.ink)
                                    let folder = (entry.path as NSString).deletingLastPathComponent
                                    if !folder.isEmpty {
                                        Text(folder)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                }
                                .padding(.vertical, 3)
                            } icon: {
                                Image(systemName: "doc.text")
                            }
                        }
                    }
                    if files.indexes[.workspace(root)]?.truncated == true {
                        Text("Showing part of this workspace. Open other paths directly from chat.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .overlay {
                    if entries.isEmpty {
                        ContentUnavailableView(query.isEmpty ? "No files" : "No matching files", systemImage: "doc.text.magnifyingglass")
                    }
                }
                .searchable(text: $query, prompt: "Find a file")
                .refreshable { await files.load(.workspace(root), force: true) }
            }
        }
        .background(JazTheme.bg)
        .navigationTitle("Files")
        .task(id: root) {
            guard !root.isEmpty else { return }
            await files.load(.workspace(root), force: true)
        }
    }
}
