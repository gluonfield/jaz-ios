import SwiftUI

struct ProjectBrowserSheet: View {
    @Environment(SessionStore.self) private var sessionStore
    @Environment(\.dismiss) private var dismiss

    @Binding var selectedPath: String
    @State private var adding = false
    @State private var browsePath = ""
    @State private var addingPath: String?
    @State private var addError: String?

    private var browseKey: String {
        browsePath.trimmed
    }

    private var browseTaskID: String {
        adding ? "browse:\(browseKey)" : "projects"
    }

    private var currentDirs: FilesystemDirs? {
        sessionStore.filesystemDirs[browseKey]
    }

    private var currentPath: String {
        currentDirs?.path.trimmed.isEmpty == false ? currentDirs?.path ?? "" : browseKey
    }

    private var loadingCurrentPath: Bool {
        sessionStore.loadingFilesystemDirs.contains(browseKey)
    }

    private var currentError: String? {
        sessionStore.filesystemDirErrors[browseKey]
    }

    var body: some View {
        NavigationStack {
            content
                .background(JazTheme.bg)
                .navigationTitle(adding ? "Add project" : "Project")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if adding {
                        ToolbarItem(placement: .topBarLeading) {
                            Button {
                                adding = false
                            } label: {
                                Label("Projects", systemImage: "chevron.left")
                                    .font(.body)
                                    .frame(minHeight: 44)
                            }
                            .accessibilityLabel("Back to projects")
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Close", systemImage: "xmark") {
                            dismiss()
                        }
                        .labelStyle(.iconOnly)
                    }
                }
        }
        .tint(JazTheme.ink)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onAppear {
            browsePath = selectedPath.trimmed
        }
        .task(id: browseTaskID) {
            guard adding else { return }
            await sessionStore.loadFilesystemDirs(path: browseKey)
        }
        .alert("Could not add project", isPresented: Binding(
            get: { addError != nil },
            set: {
                if !$0 {
                    addError = nil
                }
            }
        )) {
            Button("OK", role: .cancel) {
                addError = nil
            }
        } message: {
            Text(addError ?? "")
        }
    }

    @ViewBuilder
    private var content: some View {
        if adding {
            addProjectContent
        } else {
            projectListContent
        }
    }

    private var projectListContent: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                Button {
                    selectedPath = ""
                    dismiss()
                } label: {
                    ProjectBrowserRow(
                        title: "No Project",
                        detail: "",
                        selected: selectedPath.trimmed.isEmpty
                    )
                }
                .buttonStyle(PickerRowButtonStyle(selected: selectedPath.trimmed.isEmpty))

                ForEach(sessionStore.projects) { project in
                    Button {
                        selectedPath = project.path
                        dismiss()
                    } label: {
                        ProjectBrowserRow(
                            title: project.name,
                            detail: project.path,
                            selected: selectedPath == project.path,
                            git: project.git
                        )
                    }
                    .buttonStyle(PickerRowButtonStyle(selected: selectedPath == project.path))
                }

                Button {
                    browsePath = selectedPath.trimmed
                    adding = true
                } label: {
                    ProjectBrowserRow(
                        title: "Add project",
                        detail: "",
                        selected: false,
                        trailingImage: "chevron.right"
                    )
                }
                .buttonStyle(PickerRowButtonStyle())

                if let metadataError = sessionStore.metadataError {
                    Text(metadataError)
                        .font(.subheadline)
                        .foregroundStyle(JazTheme.danger)
                        .padding(.horizontal, 16)
                        .padding(.top, 4)
                }
            }
            .padding(16)
        }
        .shimmerRefreshable {
            await sessionStore.loadMetadata()
        }
    }

    private var addProjectContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                currentFolderHeader

                if let currentError, currentDirs == nil {
                    ErrorNotice(message: currentError)
                } else if loadingCurrentPath, currentDirs == nil {
                    Text("Loading folders")
                        .font(.subheadline)
                        .foregroundStyle(JazTheme.ink3)
                        .liveShimmer()
                        .frame(maxWidth: .infinity, minHeight: 150)
                } else if let currentDirs {
                    if currentDirs.dirs.isEmpty {
                        EmptyProjectBrowserState(systemImage: "folder", title: "No subfolders")
                    } else {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(currentDirs.dirs) { dir in
                                Button {
                                    browsePath = dir.path
                                } label: {
                                    ProjectBrowserRow(
                                        title: dir.name,
                                        detail: dir.path,
                                        selected: false,
                                        git: dir.git,
                                        trailingImage: "chevron.right"
                                    )
                                }
                                .buttonStyle(PickerRowButtonStyle())
                            }
                        }
                    }
                } else {
                    EmptyProjectBrowserState(systemImage: "folder.badge.questionmark", title: "Folder unavailable")
                }

                if let currentError, currentDirs != nil {
                    Text(currentError)
                        .font(.subheadline)
                        .foregroundStyle(JazTheme.danger)
                        .padding(.horizontal, 16)
                }
            }
            .padding(16)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let currentDirs {
                useFolderButton(currentDirs)
                    .padding(16)
                    .background(JazTheme.bg)
            }
        }
    }

    private var currentFolderHeader: some View {
        HStack(spacing: 12) {
            Text(currentPath.isEmpty ? "Home" : currentPath)
                .font(.subheadline)
                .foregroundStyle(JazTheme.ink2)
                .lineLimit(2)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let parent = currentDirs?.parent.trimmed, !parent.isEmpty {
                Button {
                    browsePath = parent
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(JazTheme.ink)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Parent directory")
            }
            Button {
                Task { await sessionStore.loadFilesystemDirs(path: browseKey, force: true) }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(JazTheme.ink)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(loadingCurrentPath)
            .accessibilityLabel("Refresh folder")
        }
        .padding(.leading, 16)
    }

    private func useFolderButton(_ dirs: FilesystemDirs) -> some View {
        Button {
            Task { await useFolder(dirs.path) }
        } label: {
            Text(addingPath == dirs.path ? "Adding…" : "Use this folder")
                .font(.body.weight(.semibold))
                .foregroundStyle(JazTheme.bg)
                .liveShimmer(active: addingPath == dirs.path, color: JazTheme.bg)
                .frame(maxWidth: .infinity, minHeight: 52)
                .padding(.vertical, 4)
                .background(JazTheme.ink, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .opacity(dirs.path.trimmed.isEmpty ? 0.5 : 1)
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(dirs.path.trimmed.isEmpty || addingPath != nil)
    }

    private func useFolder(_ path: String) async {
        let trimmed = path.trimmed
        guard !trimmed.isEmpty, addingPath == nil else { return }
        addingPath = trimmed
        do {
            let project = try await sessionStore.addProject(path: trimmed)
            selectedPath = project.path
            adding = false
            dismiss()
        } catch {
            addError = error.localizedDescription
        }
        addingPath = nil
    }
}

private struct ProjectBrowserRow: View {
    var title: String
    var detail: String
    var selected: Bool
    var git: Bool = false
    var trailingImage: String?

    @ScaledMetric(relativeTo: .body) private var titleSize: CGFloat = 18
    @ScaledMetric(relativeTo: .subheadline) private var detailSize: CGFloat = 14

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.system(size: titleSize, weight: .medium))
                    .foregroundStyle(JazTheme.ink)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if !detail.isEmpty {
                    HStack(spacing: 5) {
                        if git {
                            Image(systemName: "arrow.triangle.branch")
                                .font(.system(size: detailSize - 1, weight: .medium))
                                .accessibilityLabel("Git repository")
                        }
                        Text(detail)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .font(.system(size: detailSize))
                    .foregroundStyle(JazTheme.ink3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let trailingImage {
                Image(systemName: trailingImage)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(JazTheme.ink3)
                    .frame(width: 24)
                    .accessibilityHidden(true)
            } else {
                PickerSelectionMark(selected: selected)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct EmptyProjectBrowserState: View {
    var systemImage: String
    var title: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 28, weight: .regular))
                .accessibilityHidden(true)
            Text(title)
                .font(.body)
        }
        .foregroundStyle(JazTheme.ink3)
        .frame(maxWidth: .infinity, minHeight: 150)
        .padding(16)
    }
}

enum ProjectPathFormatter {
    static func displayName(_ path: String) -> String {
        let parts = path.split { $0 == "/" || $0 == "\\" }
        return parts.last.map(String.init) ?? path
    }
}
