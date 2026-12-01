import SwiftUI

/// Unified canonical Project picker shared by Local and Cloud for starting a chat
/// or filing/moving an existing chat into a project.
struct ProjectPickerSheet: View {
    enum Mode {
        case newChat(selectedProjectID: String?, onSelect: (JazProject?) -> Void)
        case moveThread(currentProjectID: String?, onSelect: (String?) -> Void)
    }

    @Environment(ConnectionStore.self) private var connection
    @Environment(ProjectStore.self) private var projectStore
    @Environment(\.dismiss) private var dismiss

    let mode: Mode

    @State private var showCreateProject = false

    private var currentSelectionID: String? {
        switch mode {
        case let .newChat(selectedProjectID, _):
            return selectedProjectID?.trimmed.nilIfEmpty
        case let .moveThread(currentProjectID, _):
            return currentProjectID?.trimmed.nilIfEmpty
        }
    }

    private var title: String {
        switch mode {
        case .newChat:
            return "Project"
        case .moveThread:
            return "Move to Project"
        }
    }

    private var noneTitle: String {
        switch mode {
        case .newChat:
            return "No Project"
        case .moveThread:
            return currentSelectionID == nil ? "No Project" : "Remove from Project"
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    Button {
                        choose(nil)
                    } label: {
                        ProjectPickerRow(
                            title: noneTitle,
                            subtitle: "",
                            starred: false,
                            readOnly: false,
                            selected: currentSelectionID == nil
                        )
                    }
                    .buttonStyle(PickerRowButtonStyle(selected: currentSelectionID == nil))

                    ForEach(projectStore.projects) { project in
                        let disabled = project.isViewer || project.archived
                        Button {
                            guard !disabled else { return }
                            choose(project)
                        } label: {
                            ProjectPickerRow(
                                title: project.name,
                                subtitle: rowSubtitle(for: project),
                                starred: project.starred,
                                readOnly: disabled,
                                selected: currentSelectionID == project.id
                            )
                        }
                        .buttonStyle(PickerRowButtonStyle(selected: currentSelectionID == project.id))
                        .disabled(disabled)
                        .opacity(disabled ? 0.55 : 1)
                    }

                    if connection.canWriteWorkspace && projectStore.supportsCanonicalProjects {
                        Button {
                            showCreateProject = true
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "plus.circle")
                                    .font(.system(size: 18, weight: .medium))
                                    .foregroundStyle(JazTheme.primary)
                                Text("New project")
                                    .font(.system(size: 17, weight: .medium))
                                    .foregroundStyle(JazTheme.ink)
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(JazTheme.ink3)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(PickerRowButtonStyle())
                    }

                    if let error = projectStore.error {
                        Text(error)
                            .font(.subheadline)
                            .foregroundStyle(JazTheme.danger)
                            .padding(.horizontal, 16)
                            .padding(.top, 4)
                    }
                }
                .padding(16)
            }
            .shimmerRefreshable {
                await projectStore.refresh()
            }
            .background(JazTheme.bg)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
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
        .task {
            if !projectStore.hasLoadedProjects {
                await projectStore.refresh()
            }
        }
        .sheet(isPresented: $showCreateProject) {
            ProjectEditorSheet(project: nil) { created in
                choose(created)
            }
        }
    }

    private func rowSubtitle(for project: JazProject) -> String {
        if project.isViewer {
            return "View only"
        }
        if !project.description.trimmed.isEmpty {
            return project.description.trimmed
        }
        if connection.isCloud {
            return project.visibilityKind.label
        }
        return ""
    }

    private func choose(_ project: JazProject?) {
        switch mode {
        case let .newChat(_, onSelect):
            onSelect(project)
        case let .moveThread(_, onSelect):
            onSelect(project?.id)
        }
        dismiss()
    }
}

private struct ProjectPickerRow: View {
    var title: String
    var subtitle: String
    var starred: Bool
    var readOnly: Bool
    var selected: Bool

    @ScaledMetric(relativeTo: .body) private var titleSize: CGFloat = 17
    @ScaledMetric(relativeTo: .subheadline) private var detailSize: CGFloat = 13

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if starred {
                        Image(systemName: "star.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(JazTheme.primary)
                            .accessibilityHidden(true)
                    }
                    Text(title)
                        .font(.system(size: titleSize, weight: .medium))
                        .foregroundStyle(JazTheme.ink)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !subtitle.isEmpty {
                    HStack(spacing: 5) {
                        if readOnly {
                            Image(systemName: "eye")
                                .font(.system(size: detailSize - 1, weight: .medium))
                        }
                        Text(subtitle)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .font(.system(size: detailSize))
                    .foregroundStyle(JazTheme.ink3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !readOnly {
                PickerSelectionMark(selected: selected)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
