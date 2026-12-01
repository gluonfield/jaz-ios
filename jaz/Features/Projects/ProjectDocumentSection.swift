import SwiftUI

/// Versioned Markdown viewer and editor for Project Instructions (`AGENTS.md`)
/// and Project Memory (`SHORT_TERM`), enforcing Cloud viewer / member permissions
/// and handling optimistic-concurrency 409 conflicts.
struct ProjectDocumentSection: View {
    @Environment(ProjectStore.self) private var projectStore
    @Environment(ToastStore.self) private var toastStore

    let project: JazProject
    let kind: ProjectDocumentKind

    @State private var text = ""
    @State private var loadedVersion = ""
    @State private var savedText = ""
    @State private var hasLoaded = false
    @State private var saving = false
    @State private var saveError: String?
    @State private var conflictCurrent: ProjectDocument?
    @State private var hasConflict = false

    private var cacheKey: ProjectStore.DocumentKey {
        ProjectStore.DocumentKey(projectID: project.id, kind: kind)
    }

    private var canEdit: Bool {
        projectStore.canEdit(project, document: kind)
    }

    private var isDirty: Bool {
        hasLoaded && text != savedText
    }

    private var isLoading: Bool {
        projectStore.loadingDocuments.contains(cacheKey)
    }

    private var loadError: String? {
        projectStore.documentErrors[cacheKey]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerRow

            if hasConflict {
                conflictBanner
            }

            if let saveError {
                ErrorNotice(
                    message: saveError,
                    action: ErrorNoticeAction(label: "Retry", icon: .rotateCw) {
                        Task { await save() }
                    }
                )
            }

            if let loadError, !hasLoaded {
                ErrorNotice(
                    message: loadError,
                    action: ErrorNoticeAction(label: "Retry", icon: .rotateCw) {
                        Task { await load() }
                    }
                )
            } else if isLoading && !hasLoaded {
                SkeletonRows(count: 4)
                    .padding(.top, 4)
            } else if canEdit {
                ZStack(alignment: .topLeading) {
                    if text.isEmpty {
                        Text(kind.placeholder)
                            .font(JazFont.ui(15))
                            .foregroundStyle(JazTheme.ink3)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 14)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $text)
                        .font(JazFont.ui(15))
                        .foregroundStyle(JazTheme.ink)
                        .scrollContentBackground(.hidden)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .frame(minHeight: 260)
                        .accessibilityLabel(kind.label)
                }
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(JazTheme.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(JazTheme.border, lineWidth: 1)
                )
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    if text.trimmed.isEmpty {
                        Text("Not written yet.")
                            .font(JazFont.ui(14))
                            .foregroundStyle(JazTheme.ink3)
                    } else {
                        Text(text)
                            .font(JazFont.ui(15))
                            .foregroundStyle(JazTheme.ink)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(JazTheme.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(JazTheme.border, lineWidth: 1)
                )
                .accessibilityLabel(kind.label)
            }
        }
        .task(id: cacheKey) {
            await load()
        }
    }

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(kind.description)
                    .font(JazFont.ui(13))
                    .foregroundStyle(JazTheme.ink3)
                if !canEdit {
                    Text(project.isViewer ? "View-only access" : "Only project admins can edit instructions")
                        .font(JazFont.ui(12))
                        .foregroundStyle(JazTheme.ink3)
                }
            }
            Spacer(minLength: 8)
            if canEdit {
                Button {
                    Task { await save() }
                } label: {
                    Text(saving ? "Saving…" : "Save")
                        .font(JazFont.ui(13, weight: .semibold))
                        .foregroundStyle(JazTheme.onPrimary)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 34)
                        .background(Capsule().fill(JazTheme.primary.opacity(isDirty && !saving ? 1 : 0.45)))
                }
                .buttonStyle(PressableButtonStyle())
                .disabled(!isDirty || saving)
            }
        }
    }

    private var conflictBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(kind.label) changed elsewhere while you were editing.")
                .font(JazFont.ui(13, weight: .medium))
                .foregroundStyle(JazTheme.ink)
            HStack(spacing: 8) {
                Button("Use theirs") {
                    Task { await acceptServerVersion() }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Button("Keep mine") {
                    Task { await overwriteWithMine() }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(JazTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(JazTheme.danger.opacity(0.45), lineWidth: 1)
        )
    }

    private func load() async {
        hasConflict = false
        conflictCurrent = nil
        saveError = nil
        if let cached = projectStore.hydrateDocument(projectID: project.id, kind: kind) {
            applyLoaded(cached, overwriteLocalEdits: !hasLoaded || !isDirty)
        }
        if let fresh = await projectStore.loadDocument(projectID: project.id, kind: kind) {
            applyLoaded(fresh, overwriteLocalEdits: !hasLoaded || !isDirty)
        }
    }

    private func applyLoaded(_ doc: ProjectDocument, overwriteLocalEdits: Bool) {
        if !overwriteLocalEdits && hasLoaded {
            return
        }
        hasLoaded = true
        loadedVersion = doc.version
        savedText = doc.bodyMD
        text = doc.bodyMD
    }

    private func save(expectedVersionOverride: String? = nil) async {
        guard canEdit, !saving else { return }
        saving = true
        saveError = nil
        defer { saving = false }
        let versionToSend = expectedVersionOverride ?? loadedVersion
        do {
            let outcome = try await projectStore.saveDocument(
                projectID: project.id,
                kind: kind,
                content: text,
                expectedVersion: versionToSend
            )
            switch outcome {
            case let .saved(saved):
                loadedVersion = saved.version
                savedText = saved.bodyMD
                text = saved.bodyMD
                hasConflict = false
                conflictCurrent = nil
                toastStore.show(kind.savedToast)
            case let .conflict(current):
                conflictCurrent = current
                hasConflict = true
            }
        } catch {
            saveError = error.localizedDescription
        }
    }

    private func acceptServerVersion() async {
        if let conflictCurrent {
            applyLoaded(conflictCurrent, overwriteLocalEdits: true)
            hasConflict = false
            self.conflictCurrent = nil
            return
        }
        hasConflict = false
        if let fresh = await projectStore.loadDocument(projectID: project.id, kind: kind) {
            applyLoaded(fresh, overwriteLocalEdits: true)
        }
    }

    private func overwriteWithMine() async {
        let latestVersion: String
        if let conflictCurrent {
            latestVersion = conflictCurrent.version
        } else if let fresh = await projectStore.loadDocument(projectID: project.id, kind: kind) {
            latestVersion = fresh.version
        } else {
            latestVersion = loadedVersion
        }
        loadedVersion = latestVersion
        await save(expectedVersionOverride: latestVersion)
    }
}
