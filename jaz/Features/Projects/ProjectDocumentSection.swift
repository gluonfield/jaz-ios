import SwiftUI

/// Lives on the project page so changing sections never discards a draft or its version.
@Observable
final class ProjectDocumentDraft {
    var text = ""
    var saved: ProjectDocument?
    var saving = false
    var saveError: String?
    enum Conflict {
        case reload
        case current(ProjectDocument)
    }
    var conflict: Conflict?

    var isDirty: Bool { saved.map { $0.bodyMD != text } ?? false }

    func replace(with document: ProjectDocument) {
        saved = document
        text = document.bodyMD
        conflict = nil
        saveError = nil
    }

    func refresh(from document: ProjectDocument?) {
        guard let document, !isDirty, !saving, conflict == nil else { return }
        replace(with: document)
    }

    func finishSave(_ document: ProjectDocument, submitted: String) {
        if text == submitted { text = document.bodyMD }
        saved = document
        conflict = nil
        saveError = nil
    }
}

struct ProjectDocumentSection: View {
    @Environment(ProjectStore.self) private var projectStore
    @Environment(ToastStore.self) private var toastStore

    let project: JazProject
    let kind: ProjectDocumentKind
    @Bindable var draft: ProjectDocumentDraft
    @FocusState private var editing: Bool

    private var cacheKey: ProjectStore.DocumentKey {
        ProjectStore.DocumentKey(projectID: project.id, kind: kind)
    }

    private var canEdit: Bool {
        projectStore.canEdit(project, document: kind) && projectStore.documentsByKey[cacheKey]?.readOnly != true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if draft.conflict != nil && canEdit {
                conflictBanner
            }
            if let error = draft.saveError, canEdit {
                ErrorNotice(message: error, action: ErrorNoticeAction(label: "Retry", icon: .rotateCw) {
                    Task { await save(draft.conflict == nil ? .normal : .keepMine) }
                })
            }
            if let document = draft.saved {
                if canEdit {
                    editor
                } else {
                    Text(document.bodyMD.trimmed.isEmpty ? "Not written yet." : document.bodyMD)
                        .font(.body)
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if let error = projectStore.documentErrors[cacheKey] {
                ErrorNotice(message: error, action: ErrorNoticeAction(label: "Retry", icon: .rotateCw) {
                    Task { await load() }
                })
            } else {
                SkeletonRows(count: 4)
            }
        }
        .task(id: cacheKey) { await load() }
        .onChange(of: projectStore.documentsByKey[cacheKey]) { _, document in
            draft.refresh(from: document)
        }
        .toolbar {
            if editing {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { editing = false }
                }
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(kind.label)
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if canEdit {
                    Button(draft.saving ? "Saving…" : "Save") {
                        Task { await save() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!draft.isDirty || draft.saving || draft.conflict != nil)
                    .frame(minHeight: 44)
                }
            }
            Text(kind.description)
                .font(.subheadline)
                .foregroundStyle(JazTheme.ink2)
            if !canEdit && !project.isViewer {
                Text(kind == .instructions ? "Only project admins can edit instructions." : "Read only")
                    .font(.footnote)
                    .foregroundStyle(JazTheme.ink2)
            }
        }
    }

    private var editor: some View {
        ZStack(alignment: .topLeading) {
            if draft.text.isEmpty {
                Text(kind.placeholder)
                    .foregroundStyle(JazTheme.ink2)
                    .padding(15)
                    .allowsHitTesting(false)
            }
            TextEditor(text: $draft.text)
                .focused($editing)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(minHeight: 340)
                .accessibilityLabel(kind.label)
        }
        .font(.body)
        .lineSpacing(4)
        .foregroundStyle(JazTheme.ink)
        .background(JazTheme.surface, in: .rect(cornerRadius: 14))
        .overlay {
            if editing { RoundedRectangle(cornerRadius: 14).strokeBorder(JazTheme.ink2, lineWidth: 1) }
        }
    }

    private var conflictBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(kind.label) changed elsewhere while you were editing.")
                .font(.subheadline.weight(.medium))
            HStack {
                Button("Use theirs") { Task { await save(.useTheirs) } }
                    .buttonStyle(.bordered)
                Button("Keep mine") { Task { await save(.keepMine) } }
                    .buttonStyle(.borderedProminent)
            }
            .disabled(draft.saving)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(JazTheme.dangerSoft, in: .rect(cornerRadius: 14))
    }

    private func load() async {
        draft.refresh(from: projectStore.hydrateDocument(projectID: project.id, kind: kind))
        draft.refresh(from: await projectStore.loadDocument(projectID: project.id, kind: kind))
    }

    private enum SaveChoice { case normal, keepMine, useTheirs }

    private func save(_ choice: SaveChoice = .normal) async {
        guard canEdit, !draft.saving, let baseline = draft.saved else { return }
        guard (choice == .normal) == (draft.conflict == nil) else { return }
        let submitted = draft.text
        draft.saving = true
        draft.saveError = nil
        defer { draft.saving = false }
        var version = baseline.version
        if let conflict = draft.conflict {
            let current: ProjectDocument
            switch conflict {
            case let .current(document):
                current = document
            case .reload:
                let fresh = await projectStore.loadDocument(projectID: project.id, kind: kind)
                guard let fresh, projectStore.documentErrors[cacheKey] == nil else {
                    toastStore.show(projectStore.documentErrors[cacheKey] ?? "Couldn’t load the latest version.", style: .danger)
                    return
                }
                current = fresh
            }
            guard draft.text == submitted, canEdit else { return }
            if choice == .useTheirs {
                draft.replace(with: current)
                return
            }
            version = current.version
        }
        do {
            let outcome = try await projectStore.saveDocument(
                projectID: project.id, kind: kind, content: submitted,
                expectedVersion: version
            )
            switch outcome {
            case let .saved(saved):
                draft.finishSave(saved, submitted: submitted)
                toastStore.show(kind.savedToast)
            case let .conflict(current):
                draft.conflict = current.map(ProjectDocumentDraft.Conflict.current) ?? .reload
            }
        } catch {
            draft.saveError = error.localizedDescription
        }
    }
}
