import SwiftUI

/// Native SwiftUI Project detail screen shared by Local and Cloud.
/// Presents Overview (with Live Status Canvas, nested tasks, Coordinator, routines,
/// and artifacts), Chats, Files, Instructions, and Memory. Its name, description and
/// settings are edited in place, each saved alone, with graceful older-server fallback
/// and strict read-only state for Cloud viewers.
struct ProjectDetailView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case overview = "Overview"
        case chats = "Chats"
        case files = "Files"
        case instructions = "Instructions"
        case memory = "Memory"

        var id: String { rawValue }
    }

    @Environment(ConnectionStore.self) private var connection
    @Environment(ProjectStore.self) private var projectStore
    @Environment(SessionStore.self) private var sessionStore
    @Environment(NavigationStore.self) private var navigation
    @Environment(ToastStore.self) private var toastStore
    @Environment(CloudWorkspaceStore.self) private var cloudWorkspace

    let projectID: String

    @State private var selectedTab: Tab = .overview
    @State private var filesDirectory = ""
    @State private var instructions = ProjectDocumentDraft()
    @State private var memory = ProjectDocumentDraft()
    @State private var showAddChatSheet = false
    @State private var showPeople = false
    @State private var showRepos = false
    @State private var deletingProject: JazProject?
    @State private var busyAction = false
    /// Unsaved text, shown until its save settles; nil while the stored value shows.
    @State private var nameDraft: String?
    @State private var descriptionDraft: String?
    @FocusState private var editingDescription: Bool

    private var overviewSupported: Bool {
        !projectStore.isOverviewUnsupported(for: projectID)
    }

    private var availableTabs: [Tab] {
        overviewSupported ? Tab.allCases : Tab.allCases.filter { $0 != .overview }
    }

    private var project: JazProject? {
        projectStore.project(for: projectID)
    }

    private var projectChats: [SessionListItem] {
        let matching = sessionStore.sessions.filter { $0.spaceID == projectID && $0.archived != true }
        return SessionGrouping.groupForDisplay(matching)
    }

    private var unfiledChats: [JazSession] {
        sessionStore.sessions.filter { $0.spaceID != projectID && $0.archived != true && !$0.isSourced }
    }

    private var isViewer: Bool {
        !connection.canWriteWorkspace || (project?.isViewer == true)
    }

    private var canManage: Bool {
        guard let project else { return false }
        return projectStore.canManage(project)
    }

    private var canStartChat: Bool {
        guard let project else { return false }
        return connection.canWriteWorkspace && project.canContribute && !project.archived
    }

    /// Written when a rename from the title menu ends, which the system may report more than once.
    private var title: Binding<String> {
        Binding {
            nameDraft ?? project?.name ?? "Project"
        } set: { next in
            let name = next.trimmed
            guard !name.isEmpty, name != nameDraft ?? project?.name else { return }
            nameDraft = name
            Task {
                await projectStore.saveSetting(ProjectPatchRequest(name: name), of: projectID, reporting: toastStore)
                nameDraft = nil
            }
        }
    }

    var body: some View {
        Group {
            if let project {
                projectContent(project)
            } else if projectStore.loadingDetails.contains(projectID) {
                ScrollView {
                    SkeletonRows(count: 6)
                        .padding(16)
                }
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "folder.badge.questionmark")
                        .font(.jazSystem(26, weight: .medium))
                        .foregroundStyle(JazTheme.ink3)
                    Text("Project not found")
                        .font(JazFont.ui(15, weight: .semibold))
                        .foregroundStyle(JazTheme.ink)
                    if let error = projectStore.detailErrors[projectID] {
                        Text(error)
                            .font(JazFont.ui(13))
                            .foregroundStyle(JazTheme.ink3)
                            .multilineTextAlignment(.center)
                    }
                    Button("Retry") {
                        Task { _ = await projectStore.loadProject(id: projectID) }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(JazTheme.bg.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .modifier(ProjectTitle(name: title, managed: canManage ? project : nil, settings: settingsMenu))
        .toolbar {
            if let project {
                projectToolbar(project)
            }
        }
        .task(id: projectID) {
            if !overviewSupported && selectedTab == .overview {
                selectedTab = .chats
            }
            async let detailTask: JazProject? = projectStore.loadProject(id: projectID)
            if overviewSupported {
                // `GET /v1/spaces/{id}/overview/events` emits a full `snapshot` frame
                // immediately on connect, avoiding a redundant `GET /overview` round-trip.
                async let streamTask: Void = projectStore.observeOverview(projectID: projectID)
                _ = await (detailTask, streamTask)
            } else {
                _ = await detailTask
            }
            if !overviewSupported && selectedTab == .overview {
                selectedTab = .chats
            }
        }
        .onChange(of: overviewSupported) { _, supported in
            if !supported && selectedTab == .overview {
                selectedTab = .chats
            }
        }
        .sheet(isPresented: $showPeople) {
            if let project {
                ProjectPeopleSheet(project: project)
            }
        }
        .sheet(isPresented: $showRepos) {
            if let project {
                ProjectReposSheet(project: project)
            }
        }
        .projectDeleteConfirmation(project: $deletingProject)
        .sheet(isPresented: $showAddChatSheet) {
            FileChatIntoProjectSheet(
                projectName: project?.name ?? "Project",
                chats: unfiledChats
            ) { sessionID in
                Task { await fileChat(sessionID: sessionID) }
            }
        }
    }

    @ToolbarContentBuilder
    private func projectToolbar(_ project: JazProject) -> some ToolbarContent {
        if canStartChat {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    navigation.showNewChat(spaceID: project.id)
                } label: {
                    Image(systemName: "square.and.pencil")
                }
                .accessibilityLabel("Start new chat in \(project.name)")
            }
        }
    }

    private func projectContent(_ project: JazProject) -> some View {
        VStack(spacing: 0) {
            ProjectSections(tabs: availableTabs, selection: $selectedTab)
                .frame(maxWidth: 780)
            Divider()
            sectionContent(project)
                .id(selectedTab)
        }
        .loadsProjectSettingOptions()
    }

    private func sectionContent(_ project: JazProject) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if project.archived {
                    archivedBanner(project)
                } else if project.paused {
                    pausedBanner(project)
                }
                if !project.archived && isViewer {
                    Label("View only", systemImage: "eye")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(JazTheme.ink2)
                }
                if selectedTab == availableTabs.first {
                    projectHeader(project)
                    if !overviewSupported {
                        ProjectResourcesCard(repos: project.effectiveRepos, localFolders: project.effectiveLocalFolders)
                    }
                }

                switch selectedTab {
                case .overview:
                    ProjectOverviewSection(
                        project: project,
                        overview: projectStore.overview(for: projectID),
                        isLoading: projectStore.loadingOverviews.contains(projectID),
                        isLive: projectStore.isOverviewLiveConnected(for: projectID),
                        errorMessage: projectStore.overviewErrors[projectID],
                        onRetry: {
                            Task { _ = await projectStore.loadOverview(projectID: projectID) }
                        }
                    )
                case .chats:
                    chatsTab(project)
                case .files:
                    ProjectFilesSection(project: project, currentDir: $filesDirectory)
                case .instructions:
                    ProjectDocumentSection(project: project, kind: .instructions, draft: instructions)
                case .memory:
                    ProjectDocumentSection(project: project, kind: .memory, draft: memory)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .frame(maxWidth: 780, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .scrollDismissesKeyboard(.interactively)
        .shimmerRefreshable {
            async let detail: JazProject? = projectStore.loadProject(id: projectID)
            async let sessions: Void = sessionStore.refreshSessions()
            _ = await (detail, sessions)
            switch selectedTab {
            case .overview:
                _ = await projectStore.loadOverview(projectID: projectID)
            case .chats:
                break
            case .files:
                _ = await projectStore.loadFiles(projectID: projectID, dirPath: filesDirectory)
            case .instructions:
                _ = await projectStore.loadDocument(projectID: projectID, kind: .instructions)
            case .memory:
                _ = await projectStore.loadDocument(projectID: projectID, kind: .memory)
            }
        }
    }

    private func settingsMenu(_ project: JazProject) -> ProjectSettingsMenu {
        ProjectSettingsMenu(
            project: project,
            onShowPeople: { showPeople = true },
            onShowRepos: { showRepos = true },
            onRequestDelete: { deletingProject = project }
        )
    }

    private func projectHeader(_ project: JazProject) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if canManage {
                TextField(
                    "Add a description",
                    text: Binding {
                        descriptionDraft ?? project.description
                    } set: {
                        descriptionDraft = $0
                    },
                    axis: .vertical
                )
                .font(.body)
                .foregroundStyle(JazTheme.ink)
                .frame(minHeight: 44)
                .accessibilityLabel("Project description")
                .focused($editingDescription)
                .onChange(of: editingDescription) { _, editing in
                    if !editing {
                        saveDescription(of: project)
                    }
                }
                .onDisappear {
                    saveDescription(of: project)
                }
                .toolbar {
                    if editingDescription {
                        ToolbarItemGroup(placement: .keyboard) {
                            Spacer()
                            Button("Done") {
                                editingDescription = false
                            }
                        }
                    }
                }

                Menu {
                    settingsMenu(project)
                } label: {
                    HStack(spacing: 8) {
                        badges(project)
                        Image(systemName: "slider.horizontal.3")
                            .font(.subheadline)
                            .foregroundStyle(JazTheme.ink2)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens project settings")
            } else {
                if !project.description.trimmed.isEmpty {
                    Text(project.description.trimmed)
                        .font(.body)
                        .foregroundStyle(JazTheme.ink)
                }
                badges(project)
            }
        }
    }

    private func saveDescription(of project: JazProject) {
        guard let draft = descriptionDraft?.trimmed else { return }
        guard draft != project.description.trimmed else {
            descriptionDraft = nil
            return
        }
        Task {
            await projectStore.saveSetting(ProjectPatchRequest(description: draft), of: projectID, reporting: toastStore)
            if descriptionDraft?.trimmed == draft {
                descriptionDraft = nil
            }
        }
    }

    private func badges(_ project: JazProject) -> some View {
        FlowLayout(spacing: 14, lineSpacing: 6) {
            if connection.isCloud {
                let access = badge(icon: project.visibilityKind.systemImage, text: project.visibilityKind.label)
                if !canManage && project.visibilityKind == .selected {
                    Button {
                        showPeople = true
                    } label: {
                        access
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(project.visibilityKind.label)
                } else {
                    access
                }
            }
            if let parsed = project.parsedDefaultModel {
                badge(icon: "cpu", text: parsed.model)
            }
            if let environment = cloudWorkspace.environment(for: project.defaultEnvironmentID ?? "") {
                badge(icon: "shippingbox", text: environment.name)
            }
        }
    }

    private func badge(icon: String, text: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.caption)
            Text(text)
                .font(.footnote)
                .lineLimit(2)
        }
        .foregroundStyle(JazTheme.ink2)
    }

    private func pausedBanner(_ project: JazProject) -> some View {
        HStack(spacing: 12) {
            Label("This project is paused.", systemImage: "pause.circle")
                .font(JazFont.ui(13, weight: .medium))
                .foregroundStyle(JazTheme.ink2)
            Spacer(minLength: 8)
            if canManage {
                Button("Resume") {
                    Task { await whileBusy { await projectStore.setPaused(false, of: project, reporting: toastStore) } }
                }
                .font(JazFont.ui(13, weight: .semibold))
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(busyAction)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(JazTheme.surface)
        )
    }

    private func archivedBanner(_ project: JazProject) -> some View {
        HStack(spacing: 12) {
            Label("This project is archived.", systemImage: "archivebox")
                .font(JazFont.ui(13, weight: .medium))
                .foregroundStyle(JazTheme.ink2)
            Spacer(minLength: 8)
            if canManage {
                Button("Unarchive") {
                    Task { await whileBusy { await projectStore.setArchived(false, of: project, reporting: toastStore) } }
                }
                .font(JazFont.ui(13, weight: .semibold))
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(busyAction)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(JazTheme.surface)
        )
    }

    @ViewBuilder
    private func chatsTab(_ project: JazProject) -> some View {
        let chats = projectChats
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Chats")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if canStartChat && !unfiledChats.isEmpty {
                    Button {
                        showAddChatSheet = true
                    } label: {
                        Label("Add existing", systemImage: "folder.badge.plus")
                            .font(.subheadline.weight(.medium))
                            .frame(minHeight: 44)
                    }
                    .accessibilityLabel("Add existing chat")
                }
            }

            if chats.isEmpty {
                ContentUnavailableView {
                    Label("No chats yet", systemImage: "bubble.left.and.bubble.right")
                } description: {
                    if canStartChat { Text("Start a conversation in \(project.name).") }
                } actions: {
                    if canStartChat {
                        Button("New chat") { navigation.showNewChat(spaceID: project.id) }
                            .buttonStyle(.borderedProminent)
                    }
                }
            } else {
                ThreadRowList(items: chats, showsPinIcon: true)
                    .padding(.horizontal, -14)
            }
        }
    }

    private func whileBusy(_ change: () async -> Void) async {
        busyAction = true
        defer { busyAction = false }
        await change()
    }

    private func fileChat(sessionID: String) async {
        if let error = await sessionStore.moveSession(sessionID: sessionID, toSpaceID: projectID) {
            toastStore.show(error, style: .danger)
        } else {
            toastStore.show("Moved chat to \(project?.name ?? "project")")
        }
    }
}

private struct ProjectSections: View {
    typealias Tab = ProjectDetailView.Tab
    let tabs: [Tab]
    @Binding var selection: Tab
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 5) {
                ForEach(tabs) { tab in
                    if tab != tabs.first { Spacer(minLength: 0) }
                    button(tab)
                }
            }
            .padding(.horizontal, 16)

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 20) {
                        ForEach(tabs) { tab in button(tab).id(tab) }
                    }
                    .padding(.horizontal, 20)
                }
                .onChange(of: selection, initial: true) { _, next in
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                        proxy.scrollTo(next, anchor: .center)
                    }
                }
            }
        }
    }

    private func button(_ tab: Tab) -> some View {
        let selected = tab == selection
        return Button {
            selection = tab
        } label: {
            Text(tab.rawValue)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(selected ? JazTheme.ink : JazTheme.ink2)
                .fixedSize()
                .frame(minWidth: 44, minHeight: 46)
                .contentShape(Rectangle())
                .overlay(alignment: .bottom) {
                    if selected { Capsule().fill(JazTheme.ink).frame(height: 2) }
                }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The page's title. Someone who manages the project renames it there and
/// reaches its settings from its menu; anyone else reads a plain title, because
/// a title that can be written always offers Rename.
private struct ProjectTitle: ViewModifier {
    let name: Binding<String>
    let managed: JazProject?
    let settings: (JazProject) -> ProjectSettingsMenu

    func body(content: Content) -> some View {
        if let managed {
            content
                .navigationTitle(name)
                .toolbarTitleMenu {
                    RenameButton()
                    settings(managed)
                }
        } else {
            content.navigationTitle(name.wrappedValue)
        }
    }
}

private struct FileChatIntoProjectSheet: View {
    @Environment(\.dismiss) private var dismiss

    let projectName: String
    let chats: [JazSession]
    let onPick: (String) -> Void

    var body: some View {
        NavigationStack {
            List {
                if chats.isEmpty {
                    Text("No chats available to move.")
                        .font(JazFont.ui(14))
                        .foregroundStyle(JazTheme.ink3)
                        .listRowBackground(JazTheme.surface)
                } else {
                    ForEach(chats) { session in
                        Button {
                            onPick(session.id)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(session.displayTitle)
                                    .font(JazFont.ui(15, weight: .medium))
                                    .foregroundStyle(JazTheme.ink)
                                    .lineLimit(1)
                                Text(RelativeTime.string(from: session.lastAttentionAt, suffix: true))
                                    .font(JazFont.ui(12))
                                    .foregroundStyle(JazTheme.ink3)
                            }
                            .padding(.vertical, 2)
                        }
                        .listRowBackground(JazTheme.surface)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(JazTheme.bg)
            .navigationTitle("Add to \(projectName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}
