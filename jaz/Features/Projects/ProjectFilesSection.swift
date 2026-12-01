import SwiftUI
import UniformTypeIdentifiers

/// Canonical `/v1/spaces/{id}/files` browser shared across Local and Cloud.
/// Supports directory navigation, file preview/share, multi-file upload,
/// folder creation, rename, and delete, with strict read-only enforcement for viewers.
struct ProjectFilesSection: View {
    @Environment(ProjectStore.self) private var projectStore
    @Environment(ToastStore.self) private var toastStore

    let project: JazProject

    @State private var currentDir = ""
    @State private var showFileImporter = false
    @State private var showNewFolderAlert = false
    @State private var newFolderName = ""
    @State private var renamingEntry: ProjectFileEntry?
    @State private var renameInput = ""
    @State private var deletingEntry: ProjectFileEntry?
    @State private var uploadingCount = 0
    @State private var openingPath: String?
    @State private var previewedFile: DownloadedProjectFile?
    @State private var lastPreviewTempURL: URL?
    @State private var actionError: String?

    private var canEdit: Bool {
        projectStore.canEditFiles(in: project)
    }

    private var cacheKey: ProjectStore.FilesKey {
        ProjectStore.FilesKey(projectID: project.id, dirPath: currentDir)
    }

    private var entries: [ProjectFileEntry] {
        projectStore.filesByKey[cacheKey] ?? []
    }

    private var isLoading: Bool {
        projectStore.loadingFiles.contains(cacheKey)
    }

    private var loadError: String? {
        projectStore.fileErrors[cacheKey]
    }

    private var breadcrumbs: [(label: String, path: String)] {
        guard !currentDir.isEmpty else { return [] }
        let parts = currentDir.split(separator: "/").map(String.init)
        var crumbs: [(label: String, path: String)] = [("Files", "")]
        var running = ""
        for part in parts {
            running = running.isEmpty ? part : "\(running)/\(part)"
            crumbs.append((part, running))
        }
        return crumbs
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            actionBar

            if !breadcrumbs.isEmpty {
                breadcrumbBar
            }

            if let actionError {
                ErrorNotice(message: actionError)
            }

            if let loadError, entries.isEmpty {
                ErrorNotice(
                    message: loadError,
                    action: ErrorNoticeAction(label: "Retry", icon: .rotateCw) {
                        Task { _ = await projectStore.loadFiles(projectID: project.id, dirPath: currentDir) }
                    }
                )
            } else if isLoading && entries.isEmpty {
                SkeletonRows(count: 4)
            } else if entries.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "doc")
                        .font(.jazSystem(22, weight: .medium))
                        .foregroundStyle(JazTheme.ink3)
                    Text("No files yet")
                        .font(JazFont.ui(14, weight: .semibold))
                        .foregroundStyle(JazTheme.ink)
                    Text(canEdit
                         ? "Upload documents, notes, or data files for every chat in this project."
                         : "This project has no files yet.")
                        .font(JazFont.ui(12))
                        .foregroundStyle(JazTheme.ink3)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
                .padding(.horizontal, 16)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(JazTheme.surface)
                )
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        fileRow(entry)
                        if index < entries.count - 1 {
                            Divider()
                                .overlay(JazTheme.border.opacity(0.6))
                                .padding(.leading, 44)
                        }
                    }
                }
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(JazTheme.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(JazTheme.border, lineWidth: 1)
                )
            }
        }
        .task(id: cacheKey) {
            _ = await projectStore.loadFiles(projectID: project.id, dirPath: currentDir)
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            handleFileImport(result)
        }
        .alert("New Folder", isPresented: $showNewFolderAlert) {
            TextField("Folder name", text: $newFolderName)
                .autocorrectionDisabled()
            Button("Create") {
                Task { await createFolder() }
            }
            .disabled(newFolderName.trimmed.isEmpty)
            Button("Cancel", role: .cancel) {
                newFolderName = ""
            }
        }
        .alert(
            "Rename",
            isPresented: Binding(
                get: { renamingEntry != nil },
                set: { if !$0 { renamingEntry = nil } }
            ),
            presenting: renamingEntry
        ) { entry in
            TextField("Name", text: $renameInput)
                .autocorrectionDisabled()
            Button("Rename") {
                Task { await rename(entry) }
            }
            .disabled(renameInput.trimmed.isEmpty)
            Button("Cancel", role: .cancel) {
                renamingEntry = nil
            }
        }
        .confirmationDialog(
            "Delete \(deletingEntry?.name ?? "item")?",
            isPresented: Binding(
                get: { deletingEntry != nil },
                set: { if !$0 { deletingEntry = nil } }
            ),
            titleVisibility: .visible,
            presenting: deletingEntry
        ) { entry in
            Button("Delete", role: .destructive) {
                Task { await delete(entry) }
            }
            Button("Cancel", role: .cancel) {
                deletingEntry = nil
            }
        } message: { entry in
            Text(entry.isDirectory
                 ? "This deletes the folder and everything inside it."
                 : "This permanently deletes \(entry.name) from the project.")
        }
        .sheet(item: $previewedFile, onDismiss: cleanupPreviewFile) { file in
            ProjectFilePreviewSheet(file: file)
        }
    }

    private var actionBar: some View {
        HStack(spacing: 8) {
            if !canEdit {
                Text("View-only access")
                    .font(JazFont.ui(12))
                    .foregroundStyle(JazTheme.ink3)
            } else if uploadingCount > 0 {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Uploading \(uploadingCount)…")
                        .font(JazFont.ui(12))
                        .foregroundStyle(JazTheme.ink3)
                }
            }
            Spacer(minLength: 8)
            if canEdit {
                Button {
                    newFolderName = ""
                    showNewFolderAlert = true
                } label: {
                    Label("New folder", systemImage: "folder.badge.plus")
                        .font(JazFont.ui(13, weight: .medium))
                        .foregroundStyle(JazTheme.ink)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 34)
                        .background(Capsule().fill(JazTheme.surface))
                }
                .buttonStyle(PressableButtonStyle())

                Button {
                    showFileImporter = true
                } label: {
                    Label("Upload", systemImage: "arrow.up.doc")
                        .font(JazFont.ui(13, weight: .semibold))
                        .foregroundStyle(JazTheme.onPrimary)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 34)
                        .background(Capsule().fill(JazTheme.primary))
                }
                .buttonStyle(PressableButtonStyle())
            }
        }
    }

    private var breadcrumbBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(Array(breadcrumbs.enumerated()), id: \.offset) { index, crumb in
                    if index > 0 {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(JazTheme.ink3)
                    }
                    Button {
                        currentDir = crumb.path
                    } label: {
                        Text(crumb.label)
                            .font(JazFont.ui(13, weight: index == breadcrumbs.count - 1 ? .semibold : .regular))
                            .foregroundStyle(index == breadcrumbs.count - 1 ? JazTheme.ink : JazTheme.ink2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func fileRow(_ entry: ProjectFileEntry) -> some View {
        HStack(spacing: 12) {
            Button {
                if entry.isDirectory {
                    currentDir = entry.path
                } else {
                    Task { await openFile(entry) }
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: entry.isDirectory ? "folder.fill" : "doc.text")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(entry.isDirectory ? JazTheme.primary : JazTheme.ink3)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.name)
                            .font(JazFont.ui(15, weight: .medium))
                            .foregroundStyle(JazTheme.ink)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(metadataLine(for: entry))
                            .font(JazFont.ui(12))
                            .foregroundStyle(JazTheme.ink3)
                            .monospacedDigit()
                    }
                    Spacer(minLength: 8)
                    if openingPath == entry.path {
                        ProgressView()
                            .controlSize(.small)
                    } else if entry.isDirectory {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(JazTheme.ink3)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if canEdit {
                Menu {
                    if !entry.isDirectory {
                        Button {
                            Task { await openFile(entry) }
                        } label: {
                            Label("View & Share", systemImage: "square.and.arrow.up")
                        }
                    }
                    Button {
                        renameInput = entry.name
                        renamingEntry = entry
                    } label: {
                        Label("Rename", systemImage: "pencil")
                    }
                    Button(role: .destructive) {
                        deletingEntry = entry
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(JazTheme.ink3)
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .padding(.trailing, 6)
                .accessibilityLabel("Actions for \(entry.name)")
            }
        }
        .contextMenu {
            if !entry.isDirectory {
                Button {
                    Task { await openFile(entry) }
                } label: {
                    Label("View & Share", systemImage: "square.and.arrow.up")
                }
            }
            if canEdit {
                Button {
                    renameInput = entry.name
                    renamingEntry = entry
                } label: {
                    Label("Rename", systemImage: "pencil")
                }
                Button(role: .destructive) {
                    deletingEntry = entry
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
        }
    }

    private func metadataLine(for entry: ProjectFileEntry) -> String {
        var parts: [String] = []
        if !entry.isDirectory {
            parts.append(ByteCountFormatter.string(fromByteCount: entry.sizeBytes, countStyle: .file))
        }
        if let updatedAt = entry.updatedAt, !updatedAt.isEmpty {
            let relative = RelativeTime.string(from: updatedAt, suffix: true)
            if !relative.isEmpty {
                parts.append(relative)
            }
        }
        return parts.joined(separator: " · ")
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        guard canEdit else { return }
        switch result {
        case let .failure(error):
            actionError = error.localizedDescription
        case let .success(urls):
            guard !urls.isEmpty else { return }
            Task {
                actionError = nil
                uploadingCount += urls.count
                for url in urls {
                    defer { uploadingCount = max(0, uploadingCount - 1) }
                    do {
                        let data = try await Self.readSecurityScopedFile(url)
                        let contentType = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType
                            ?? "application/octet-stream"
                        _ = try await projectStore.uploadFile(
                            projectID: project.id,
                            dirPath: currentDir,
                            fileName: url.lastPathComponent,
                            data: data,
                            contentType: contentType
                        )
                    } catch {
                        actionError = "Couldn't upload \(url.lastPathComponent): \(error.localizedDescription)"
                    }
                }
                if actionError == nil {
                    toastStore.show(urls.count == 1 ? "Uploaded file" : "Uploaded \(urls.count) files")
                }
            }
        }
    }

    private static func readSecurityScopedFile(_ url: URL) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            return try Data(contentsOf: url)
        }.value
    }

    private func cleanupPreviewFile() {
        if let url = lastPreviewTempURL {
            try? FileManager.default.removeItem(at: url)
            lastPreviewTempURL = nil
        }
    }

    private func createFolder() async {
        let trimmed = newFolderName.trimmed
        guard canEdit, !trimmed.isEmpty else { return }
        actionError = nil
        do {
            _ = try await projectStore.createDirectory(projectID: project.id, dirPath: currentDir, name: trimmed)
            newFolderName = ""
            toastStore.show("Created folder")
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func rename(_ entry: ProjectFileEntry) async {
        let trimmed = renameInput.trimmed
        guard canEdit, !trimmed.isEmpty else { return }
        actionError = nil
        do {
            _ = try await projectStore.renameFile(
                projectID: project.id,
                oldPath: entry.path,
                newName: trimmed,
                dirPath: currentDir
            )
            renamingEntry = nil
            toastStore.show("Renamed to \(trimmed)")
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func delete(_ entry: ProjectFileEntry) async {
        guard canEdit else { return }
        actionError = nil
        do {
            try await projectStore.deleteFile(projectID: project.id, path: entry.path, dirPath: currentDir)
            deletingEntry = nil
            toastStore.show("Deleted \(entry.name)")
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func openFile(_ entry: ProjectFileEntry) async {
        guard openingPath == nil else { return }
        openingPath = entry.path
        actionError = nil
        defer { openingPath = nil }
        do {
            let data = try await projectStore.downloadFile(projectID: project.id, path: entry.path)
            let tempDir = FileManager.default.temporaryDirectory
                .appending(path: "jaz-project-files", directoryHint: .isDirectory)
            try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            let safeName = entry.name.replacingOccurrences(of: "/", with: "_")
            let tempURL = tempDir.appending(path: "\(UUID().uuidString)-\(safeName)")
            try data.write(to: tempURL, options: .atomic)
            cleanupPreviewFile()
            lastPreviewTempURL = tempURL
            previewedFile = DownloadedProjectFile(
                name: entry.name,
                contentType: entry.contentType,
                data: data,
                tempURL: tempURL
            )
        } catch {
            actionError = error.localizedDescription
        }
    }
}

private struct DownloadedProjectFile: Identifiable {
    let id = UUID()
    let name: String
    let contentType: String?
    let data: Data
    let tempURL: URL

    var utf8Text: String? {
        guard data.count <= 2 * 1024 * 1024 else { return nil }
        if let contentType = contentType?.lowercased(),
           contentType.hasPrefix("image/") || contentType == "application/pdf" || contentType.hasPrefix("audio/") || contentType.hasPrefix("video/") {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    var uiImage: UIImage? {
        guard let contentType = contentType?.lowercased(), contentType.hasPrefix("image/") else {
            return nil
        }
        return UIImage(data: data)
    }
}

private struct ProjectFilePreviewSheet: View {
    @Environment(\.dismiss) private var dismiss

    let file: DownloadedProjectFile

    var body: some View {
        NavigationStack {
            Group {
                if let image = file.uiImage {
                    ScrollView([.horizontal, .vertical]) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .padding(16)
                    }
                } else if let text = file.utf8Text {
                    ScrollView {
                        Text(text)
                            .font(JazFont.mono(13))
                            .foregroundStyle(JazTheme.ink)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                    }
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "doc")
                            .font(.jazSystem(32, weight: .medium))
                            .foregroundStyle(JazTheme.ink3)
                        Text(file.name)
                            .font(JazFont.ui(15, weight: .semibold))
                            .foregroundStyle(JazTheme.ink)
                        Text(ByteCountFormatter.string(fromByteCount: Int64(file.data.count), countStyle: .file))
                            .font(JazFont.ui(13))
                            .foregroundStyle(JazTheme.ink3)
                        ShareLink(item: file.tempURL) {
                            Label("Open or Share", systemImage: "square.and.arrow.up")
                                .font(JazFont.ui(14, weight: .semibold))
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(JazTheme.bg.ignoresSafeArea())
            .navigationTitle(file.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    ShareLink(item: file.tempURL) {
                        Image(systemName: "square.and.arrow.up")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
    }
}
