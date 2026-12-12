import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct NewChatView: View {
    private struct LocalProjectKey: Equatable {
        let projectID: String
        let repositoryID: ObjectIdentifier
    }

    private struct ProjectWorktree {
        let key: LocalProjectKey
        let defaultValue: Bool
        var override: Bool?
    }

    @Environment(AppPreferences.self) private var preferences
    @Environment(ConnectionStore.self) private var connection
    @Environment(ProjectStore.self) private var projectStore
    @Environment(CloudWorkspaceStore.self) private var cloudWorkspace
    @Environment(SessionStore.self) private var sessionStore
    @Environment(NavigationStore.self) private var navigation
    @Environment(WorkspaceFileStore.self) private var workspaceFiles
    @Environment(SkillCatalogStore.self) private var skillCatalog
    @Environment(ToastStore.self) private var toasts
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Environment(BotDictationStore.self) private var botDictation: BotDictationStore?
    @Environment(\.scenePhase) private var scenePhase

    private let sharedPhotos: SharedPhotoDraft
    private let initialProjectPath: String?

    @State private var configuration: NewChatConfiguration
    @State private var projectWorktree: ProjectWorktree?
    @State private var dictation = ComposerDictation()
    @State private var prompt = ""
    @State private var planRequested = false
    @State private var sending = false
    @State private var pendingLaunch: NewChatLaunch?
    @State private var sentMessage: SentFirstMessage?
    @State private var launches = 0
    @State private var attachments: [AttachmentUpload] = []
    @State private var attachmentSource: AttachmentSource?
    @State private var dropTargeted = false
    @State private var canonicalProjectPickerPresented = false
    @State private var cloudExecutionSheetPresented = false
    @State private var agentPickerPresented = false
    @State private var modelPickerPresented = false
    @State private var importError: String?
    @State private var mentionTokens: [String: InlineMentionToken] = [:]
    @State private var dismissedMentionStart: Int?
    @State private var error: String?
    @State private var draftRestored = false
    @FocusState private var promptFocused: Bool

    init(initialProjectPath: String? = nil, sharedPhotos: SharedPhotoDraft) {
        self.sharedPhotos = sharedPhotos
        self.initialProjectPath = initialProjectPath
        _configuration = State(initialValue: NewChatConfiguration(initialProjectPath: initialProjectPath))
    }

    private var usesLegacyFolderPicker: Bool {
        !connection.isCloud && projectStore.isLegacyFallback
    }

    private var selectedCanonicalProject: JazProject? {
        projectStore.project(for: configuration.selectedSpaceID)
    }

    private var selectedProjectIsReadOnly: Bool {
        guard !usesLegacyFolderPicker, let project = selectedCanonicalProject else { return false }
        return project.isViewer || project.archived
    }

    private var localProjectKey: LocalProjectKey? {
        guard !connection.isCloud, !usesLegacyFolderPicker,
              let id = configuration.selectedSpaceID,
              let repository = connection.repository else { return nil }
        return LocalProjectKey(projectID: id, repositoryID: ObjectIdentifier(repository))
    }

    private var activeProjectWorktree: ProjectWorktree? {
        guard projectWorktree?.key == localProjectKey else { return nil }
        return projectWorktree
    }

    private var worktreeBinding: Binding<Bool>? {
        if usesLegacyFolderPicker {
            return configuration.canUseWorktree ? Bindable(configuration).worktreeRequested : nil
        }
        guard let worktree = activeProjectWorktree else { return nil }
        return Binding(
            get: { activeProjectWorktree?.override ?? worktree.defaultValue },
            set: { value in
                guard activeProjectWorktree?.key == worktree.key else { return }
                projectWorktree?.override = value
            }
        )
    }

    var body: some View {
        @Bindable var configuration = configuration
        return content
            .background(JazTheme.bg.ignoresSafeArea())
            .navigationTitle(sentMessage == nil ? "New chat" : "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if sentMessage != nil {
                    ThreadToolbar(
                        canCreateChat: connection.canWriteWorkspace,
                        onNewChat: { navigation.showNewChat() }
                    )
                }
            }
            .sensoryFeedback(.impact(weight: .light), trigger: launches)
        .sheet(isPresented: $canonicalProjectPickerPresented) {
            ProjectPickerSheet(
                mode: .newChat(selectedProjectID: usesLegacyFolderPicker ? configuration.selectedProjectPath.trimmed.nilIfEmpty : configuration.selectedSpaceID) { picked in
                    if usesLegacyFolderPicker {
                        configuration.selectProject(picked?.legacyFolderPath ?? picked?.id ?? "", projects: sessionStore.projects)
                    } else {
                        configuration.selectedSpaceID = picked?.id
                        applySelectedProjectDefaults(for: picked, force: true)
                    }
                }
            )
        }
        .sheet(isPresented: $cloudExecutionSheetPresented) {
            CloudExecutionOptionsSheet(
                configuration: configuration,
                selectedProject: selectedCanonicalProject
            )
        }
        .sheet(isPresented: $agentPickerPresented) {
            AgentPickerSheet(
                agents: configuration.enabledAgents,
                selection: selectedAgentBinding,
                settings: configuration.settings
            )
        }
        .sheet(isPresented: $modelPickerPresented) {
            ModelPickerSheet(configuration: configuration)
        }
        .onAppear {
            restorePromptDraft()
            adoptHandedDraft()
            if let requestedSpace = navigation.takeNewChatSpaceID() {
                configuration.selectedSpaceID = requestedSpace
            } else if connection.isCloud && configuration.selectedSpaceID == nil {
                configuration.selectedSpaceID = cloudWorkspace.selectedSpaceFilter.spaceID
            }
            reconcileConfiguration()
        }
        .onChange(of: navigation.newChatDraft) { _, _ in adoptHandedDraft() }
        .onChange(of: navigation.newChatSpaceID) { _, requested in
            guard requested != nil, let pickedID = navigation.takeNewChatSpaceID() else { return }
            configuration.selectedSpaceID = pickedID
            applySelectedProjectDefaults(for: projectStore.project(for: pickedID), force: true)
        }
        .task {
            async let metadata: Void = sessionStore.loadMetadata()
            async let projectsRefresh: Void = projectStore.refresh()
            if connection.isCloud {
                async let executionRefresh: Void = cloudWorkspace.refreshExecutionContext()
                _ = await (metadata, projectsRefresh, executionRefresh)
            } else {
                _ = await (metadata, projectsRefresh)
            }
            reconcileConfiguration()
        }
        .task(id: localProjectKey) { [key = localProjectKey] in
            await loadProjectWorktree(for: key)
        }
        .onChange(of: cloudWorkspace.environments) { _, _ in
            if connection.isCloud {
                configuration.applyProjectExecutionDefaults(
                    for: selectedCanonicalProject,
                    environments: cloudWorkspace.environments
                )
            }
        }
        .onChange(of: sessionStore.agentSettings) { _, _ in reconcileConfiguration() }
        .onChange(of: sessionStore.projects) { _, _ in reconcileConfiguration() }
        .onChange(of: sessionStore.hasLoadedProjects) { _, _ in reconcileConfiguration() }
        .onChange(of: projectStore.projects) { _, _ in reconcileConfiguration() }
        .onChange(of: projectStore.isLegacyFallback) { _, _ in reconcileConfiguration() }
        .onChange(of: configuration.selectedModel) { _, _ in configuration.normalizeReasoningEffort() }
        .onChange(of: configuration.reasoningEffortOptions) { _, _ in configuration.normalizeReasoningEffort() }
        .onChange(of: configuration.selectedProjectPath) { _, _ in
            configuration.projectSelectionChanged()
            dismissedMentionStart = nil
        }
        .onChange(of: prompt) { _, value in
            pruneMentionTokens(for: value)
            if MentionCodec.activeTrigger(atEndOf: value)?.startOffset != dismissedMentionStart {
                dismissedMentionStart = nil
            }
            persistPromptDraft()
        }
        .onChange(of: initialProjectPath) { _, path in
            configuration.updateInitialProjectPath(
                path,
                settings: sessionStore.agentSettings,
                projects: sessionStore.hasLoadedProjects ? sessionStore.projects : nil,
                preferences: preferences
            )
        }
        .onChange(of: navigation.route) { _, route in
            if pendingLaunch?.owns(route: route) == false {
                abandonLaunch()
            }
        }
        .onDisappear {
            dictation.cancel()
            abandonLaunch()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { dictation.finish() }
        }
        .composerDictationError(dictation)
        .task(id: sharedPhotoBatchToImport) {
            guard let batch = sharedPhotoBatchToImport else { return }
            if let failure = await sharedPhotos.load(batch) { importError = failure }
        }
        .task(id: normalizedFileRoot) {
            guard let normalizedFileRoot else { return }
            await workspaceFiles.load(root: normalizedFileRoot)
        }
        .task {
            await skillCatalog.load()
        }
    }

    @ViewBuilder
    private var content: some View {
        if !connection.canWriteWorkspace {
            emptyTranscript
                .safeAreaBar(edge: .bottom, spacing: 0) {
                    ReadOnlyWorkspaceDock(detail: "Your workspace role is Viewer. You can browse threads and boards, but cannot start new chats.")
                        .padding(.horizontal, 12)
                        .padding(.top, 10)
                        .padding(.bottom, 6)
                }
        } else if let sentMessage {
            NewChatLaunchView(sent: sentMessage)
        } else {
            emptyTranscript
                .safeAreaBar(edge: .bottom, spacing: 0) {
                    composerDock
                }
        }
    }

    private var emptyTranscript: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture { promptFocused = false }
    }

    private var selectionRows: some View {
        let showsProjectControl = usesLegacyFolderPicker || projectStore.supportsCanonicalProjects
        return Group {
            if verticalSizeClass == .compact {
                HStack(spacing: 16) {
                    agentSelectionButton
                        .frame(maxWidth: 180)
                    if showsProjectControl {
                        unifiedProjectSelectionButton
                    }
                    if showsCloudExecutionControl {
                        cloudExecutionSelectionButton
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    agentSelectionButton
                    if showsProjectControl {
                        unifiedProjectSelectionButton
                    }
                    if showsCloudExecutionControl {
                        cloudExecutionSelectionButton
                    }
                }
            }
        }
        .font(.jazSystem(verticalSizeClass == .compact ? 16 : 18))
        .foregroundStyle(JazTheme.ink2)
        .buttonStyle(.plain)
        .padding(.horizontal, 14)
        .padding(.bottom, verticalSizeClass == .compact ? 0 : 8)
    }

    private var unifiedProjectSelectionButton: some View {
        Button {
            canonicalProjectPickerPresented = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "folder")
                    .font(.jazSystem(20))
                    .frame(width: 28, height: 28)
                Text(projectRowLabel)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.down")
                    .font(.jazSystem(10, weight: .semibold))
                    .foregroundStyle(JazTheme.ink3)
                Spacer(minLength: 0)
            }
            .frame(minHeight: verticalSizeClass == .compact ? 44 : 48)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Choose project")
        .accessibilityValue(projectRowLabel)
    }

    private var showsCloudExecutionControl: Bool {
        connection.isCloud && (
            !cloudWorkspace.machines.isEmpty
                || cloudWorkspace.environments.contains { !$0.isDefault && $0.isStartable }
                || !cloudWorkspace.githubRepos.isEmpty
                || cloudWorkspace.githubReposResult.connectRequired
                || configuration.executionTarget.isMachine
                || configuration.selectedEnvironmentID != nil
                || !configuration.selectedGitRepos.isEmpty
        )
    }

    private var cloudExecutionIcon: String {
        if let deviceID = configuration.executionTarget.deviceID {
            return cloudWorkspace.machine(for: deviceID)?.platformSymbol ?? "desktopcomputer"
        }
        return "cloud"
    }

    private var cloudExecutionLabel: String {
        if let deviceID = configuration.executionTarget.deviceID {
            let name = cloudWorkspace.machine(for: deviceID)?.label ?? "My Machine"
            return name
        }
        let resolved = configuration.resolvedEnvironment(
            in: cloudWorkspace.environments,
            project: selectedCanonicalProject
        )
        var parts = ["Cloud"]
        if let env = resolved.environment {
            parts.append(env.name)
        }
        if resolved.picksRepos && !configuration.selectedGitRepos.isEmpty {
            let count = configuration.selectedGitRepos.count
            parts.append(count == 1 ? configuration.selectedGitRepos[0].shortName : "\(count) repos")
        }
        return parts.joined(separator: " · ")
    }

    private var cloudExecutionSelectionButton: some View {
        Button {
            cloudExecutionSheetPresented = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: cloudExecutionIcon)
                    .font(.jazSystem(19))
                    .frame(width: 28, height: 28)
                Text(cloudExecutionLabel)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.down")
                    .font(.jazSystem(10, weight: .semibold))
                    .foregroundStyle(JazTheme.ink3)
                Spacer(minLength: 0)
            }
            .frame(minHeight: verticalSizeClass == .compact ? 44 : 48)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Run options")
        .accessibilityValue(cloudExecutionLabel)
    }

    private var agentSelectionButton: some View {
        Button {
            agentPickerPresented = true
        } label: {
            HStack(spacing: 12) {
                Group {
                    if configuration.hasAgent {
                        AgentLogoView(agent: configuration.selectedAgentLogoKey, size: 24)
                    } else {
                        Image(systemName: "cpu")
                            .font(.jazSystem(21))
                    }
                }
                .frame(width: 28, height: 28)
                Text(configuration.selectedAgentDisplayName)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.jazSystem(10, weight: .semibold))
                    .foregroundStyle(JazTheme.ink3)
                Spacer(minLength: 0)
            }
            .frame(minHeight: verticalSizeClass == .compact ? 44 : 48)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Choose agent")
        .accessibilityValue(configuration.selectedAgentDisplayName)
    }

    private var projectRowLabel: String {
        if usesLegacyFolderPicker {
            if let project = configuration.selectedProject {
                return project.name
            }
            let path = configuration.selectedProjectPath.trimmed
            if path.isEmpty {
                return "No Project"
            }
            return path.split { $0 == "/" || $0 == "\\" }.last.map(String.init) ?? path
        }
        if let project = selectedCanonicalProject {
            return project.name
        }
        return "No Project"
    }

    private var composerDock: some View {
        VStack(spacing: verticalSizeClass == .compact ? 4 : 8) {
            if configuration.reasoningLaunchBlocked {
                Text("Checking reasoning support for this model…")
                    .font(JazFont.ui(12))
                    .foregroundStyle(JazTheme.ink3)
            }
            if let metadataError = sessionStore.metadataError {
                ErrorNotice(
                    message: metadataError,
                    action: ErrorNoticeAction(label: "Retry", icon: .rotateCw) {
                        Task {
                            await sessionStore.loadMetadata()
                            reconcileConfiguration()
                        }
                    }
                )
            }
            selectionRows
            if selectedProjectIsReadOnly {
                ReadOnlyWorkspaceDock(
                    detail: selectedCanonicalProject?.archived == true
                        ? "This project is archived. Unarchive it or pick another project to start a chat."
                        : "View-only access — viewers cannot start new chats in this project."
                )
            }
            MentionTokenChips(tokens: visibleMentionTokens, onRemove: removeMention)
            mentionSuggestions

            if sharedPhotoBatchToImport != nil {
                ProgressView("Adding shared photos…")
                    .font(.footnote)
            }
            composerCard

            if let error {
                ErrorNotice(message: error)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .padding(.bottom, 6)
        .attachmentSources($attachmentSource, failure: $importError) { attachments.append($0) }
    }

    private var composerCard: some View {
        let layout = verticalSizeClass == .compact
            ? AnyLayout(HStackLayout(alignment: .bottom, spacing: 4))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
        return VStack(alignment: .leading, spacing: 6) {
            DraftAttachmentTiles(attachments: draftAttachments, onRemove: removeAttachment)
                .padding([.horizontal, .top], 4)
            layout {
                TextField(
                    configuration.hasAgent ? "Message your assistant…" : "Pick an agent to begin",
                    text: $prompt,
                    axis: .vertical
                )
                .font(.jazSystem(16))
                .foregroundStyle(JazTheme.ink)
                .accessibilityLabel("Message your assistant")
                .textInputAutocapitalization(.sentences)
                .focused($promptFocused)
                .lineLimit(1...(verticalSizeClass == .compact ? 2 : 6))
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, 4)
                .frame(minHeight: 48)
                .disabled(!configuration.hasAgent || dictation.phase != nil)

                HStack(spacing: 4) {
                    Menu {
                        AttachmentSourceButtons(source: $attachmentSource)
                        if !connection.isCloud {
                            Toggle(isOn: $planRequested) {
                                Label("Plan Mode", systemImage: "list.bullet.clipboard")
                            }
                            if let worktreeBinding {
                                Toggle(isOn: worktreeBinding) {
                                    Label("Worktree", systemImage: "arrow.triangle.branch")
                                }
                            }
                            Button("Start voice conversation", systemImage: "waveform") {
                                Task { await startVoice() }
                            }
                            .disabled(!canStartVoice || hasContent || botDictation?.recording != nil)
                        }
                    } label: {
                        Image(systemName: "plus")
                            .font(.jazSystem(25, weight: .regular))
                            .foregroundStyle(planRequested ? JazTheme.primary : JazTheme.ink)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .menuStyle(.button)
                    // The menu opens upwards; keep the list in the order written.
                    .menuOrder(.fixed)
                    .accessibilityLabel("Composer options")
                    .accessibilityValue(planRequested ? "Plan mode on" : "Plan mode off")

                    Button {
                        modelPickerPresented = true
                    } label: {
                        HStack(spacing: 4) {
                            Text(configuration.modelLabel)
                                .font(.jazSystem(14, weight: .medium))
                            if !configuration.reasoningEffortLabel.isEmpty {
                                Text(configuration.reasoningEffortLabel)
                                    .font(.jazSystem(13))
                                    .foregroundStyle(JazTheme.ink3)
                            }
                            Image(systemName: "chevron.down")
                                .font(.jazSystem(9, weight: .semibold))
                                .foregroundStyle(JazTheme.ink3)
                        }
                        .foregroundStyle(JazTheme.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: verticalSizeClass == .compact ? 160 : nil, alignment: .leading)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!configuration.hasAgent)
                    .accessibilityLabel("Choose model and reasoning")
                    .accessibilityValue([configuration.modelLabel, configuration.reasoningEffortLabel]
                        .filter { !$0.isEmpty }.joined(separator: ", "))

                    Spacer(minLength: 0)

                    ComposerRecordButton {
                        promptFocused = false
                        dictation.start { transcript in
                            prompt = ComposerDictation.inserting(transcript, into: prompt)
                        }
                    }
                    .disabled(sending || !configuration.hasAgent || botDictation?.recording != nil)

                    if hasContent {
                        Button {
                            Task { await send() }
                        } label: {
                            Image(systemName: "arrow.up")
                                .font(.jazSystem(21, weight: .bold))
                                .foregroundStyle(JazTheme.bg)
                                .frame(width: 36, height: 36)
                                .background(Circle().fill(JazTheme.ink.opacity(canSend ? 1 : 0.5)))
                                .frame(width: 44, height: 44)
                                .contentShape(Circle())
                        }
                        .buttonStyle(PressableButtonStyle())
                        .disabled(!canSend)
                        .keyboardShortcut(.return, modifiers: .command)
                        .accessibilityLabel("Send message")
                    }
                }
                .accessibilityHidden(dictation.phase != nil)
                .allowsHitTesting(dictation.phase == nil)
                .opacity(dictation.phase == nil ? 1 : 0)
                .overlay {
                    if dictation.phase != nil {
                        ComposerDictationControls(dictation: dictation)
                    }
                }
                .fixedSize(horizontal: verticalSizeClass == .compact, vertical: false)
            }
        }
        .jazInputSurface()
        .jazAttachmentDropTarget(dropTargeted && !sending)
        .onDrop(
            of: AttachmentUploadLoader.droppedFileTypeIdentifiers,
            isTargeted: $dropTargeted,
            perform: handleDrop
        )
    }

    @ViewBuilder
    private var mentionSuggestions: some View {
        if let trigger = activeMentionTrigger {
            MentionSuggestionPanel(
                title: trigger.sigil == "$" ? "Skills" : "Files",
                systemImage: trigger.sigil == "$" ? "sparkles" : "at",
                loading: trigger.sigil == "$" ? skillCatalog.isLoading : fileMentionLoading,
                error: trigger.sigil == "$" ? skillCatalog.error : fileMentionError,
                truncated: trigger.sigil == "@" && currentFileIndex?.truncated == true,
                emptyText: trigger.sigil == "$" ? "No matching skills" : "No matching files",
                suggestions: mentionSuggestionItems,
                onSelect: insertMention,
                onDismiss: {
                    dismissedMentionStart = activeMentionTrigger?.startOffset
                }
            )
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }

    private var draftAttachments: [AttachmentUpload] { sharedPhotos.uploads + attachments }

    private var hasContent: Bool { !prompt.trimmed.isEmpty || !draftAttachments.isEmpty }

    private var sharedPhotoBatchToImport: URL? {
        guard scenePhase == .active, connection.canWriteWorkspace, !sending,
              case .newChat = navigation.route else { return nil }
        return sharedPhotos.nextBatch
    }

    private var canSend: Bool {
        connection.canWriteWorkspace
            && !selectedProjectIsReadOnly
            && !sending
            && dictation.phase == nil
            && sharedPhotoBatchToImport == nil
            && hasContent
            && configuration.hasAgent
            && configuration.enabledAgents.contains(configuration.selectedAgent)
            && !configuration.projectLaunchBlocked
            && !configuration.reasoningLaunchBlocked
    }

    private var canStartVoice: Bool {
        connection.canWriteWorkspace
            && !selectedProjectIsReadOnly
            && !sending
            && dictation.phase == nil
            && sharedPhotoBatchToImport == nil
            && configuration.hasAgent
            && configuration.enabledAgents.contains(configuration.selectedAgent)
            && !configuration.projectLaunchBlocked
            && !configuration.reasoningLaunchBlocked
    }

    private var normalizedFileRoot: String? {
        guard !connection.isCloud else { return nil }
        let root = configuration.selectedProjectPath.trimmed
        return root.isEmpty ? nil : root
    }

    private var currentFileIndex: WorkspaceFileIndex? {
        guard let normalizedFileRoot else { return nil }
        return workspaceFiles.indexes[normalizedFileRoot]
    }

    private var activeMentionTrigger: ActiveMentionTrigger? {
        guard promptFocused else { return nil }
        let allowedSigils: Set<Character> = normalizedFileRoot == nil ? ["$"] : ["@", "$"]
        guard let trigger = MentionCodec.activeTrigger(atEndOf: prompt, allowedSigils: allowedSigils) else {
            return nil
        }
        if trigger.startOffset == dismissedMentionStart { return nil }
        return trigger
    }

    private var fileMentionLoading: Bool {
        guard let normalizedFileRoot else { return false }
        return workspaceFiles.loadingRoots.contains(normalizedFileRoot)
    }

    private var fileMentionError: String? {
        guard let normalizedFileRoot else { return nil }
        return workspaceFiles.errors[normalizedFileRoot]
    }

    private var mentionSuggestionItems: [ComposerMentionSuggestion] {
        guard let trigger = activeMentionTrigger else { return [] }
        switch trigger.sigil {
        case "$":
            return skillSuggestions(for: trigger)
        case "@":
            return fileSuggestions(for: trigger)
        default:
            return []
        }
    }

    private var selectedAgentBinding: Binding<String> {
        Binding(
            get: { configuration.selectedAgent },
            set: {
                configuration.selectAgent(
                    $0,
                    explicit: true,
                    preferences: preferences
                )
            }
        )
    }

    private func reconcileConfiguration() {
        configuration.reconcile(
            settings: sessionStore.agentSettings,
            projects: usesLegacyFolderPicker
                ? (sessionStore.hasLoadedProjects ? sessionStore.projects : nil)
                : nil,
            preferences: preferences
        )
        if !usesLegacyFolderPicker {
            configuration.markCanonicalProjectReady()
            applySelectedProjectDefaults(for: selectedCanonicalProject, force: false)
        }
    }

    private func applySelectedProjectDefaults(for project: JazProject?, force: Bool) {
        configuration.applyProjectDefaultModel(
            for: project,
            settings: sessionStore.agentSettings,
            preferences: preferences,
            force: force
        )
        if connection.isCloud {
            configuration.applyProjectExecutionDefaults(
                for: project,
                environments: cloudWorkspace.environments,
                force: force
            )
        }
    }

    private func loadProjectWorktree(for key: LocalProjectKey?) async {
        guard !Task.isCancelled, key == localProjectKey else { return }
        projectWorktree = nil
        guard let key, let repository = connection.repository else { return }
        guard let folder = try? await repository.projectsAPI.startFolder(projectID: key.projectID),
              let defaultValue = folder.defaultWorktree,
              !Task.isCancelled, key == localProjectKey else { return }
        projectWorktree = ProjectWorktree(key: key, defaultValue: defaultValue)
    }

    private func send() async {
        guard canSend else { return }
        await submit(captureSubmission(voice: false))
    }

    private func startVoice() async {
        guard canStartVoice, !hasContent, botDictation?.recording == nil else { return }
        promptFocused = false
        await submit(captureSubmission(voice: true))
    }

    private func captureSubmission(voice: Bool) -> NewChatSubmission {
        let project = selectedCanonicalProject
        let resolvedEnv = connection.isCloud && !configuration.executionTarget.isMachine
            ? configuration.resolvedEnvironment(in: cloudWorkspace.environments, project: project)
            : nil
        let gitRepos = connection.isCloud
            ? configuration.gitRepoInputs(environments: cloudWorkspace.environments, project: project)
            : nil
        let personalSources: Bool? = if connection.isCloud && configuration.executionTarget.isMachine {
            configuration.personalSourcesEnabled ? true : nil
        } else {
            nil
        }
        // An unset canonical choice lets Local apply the project's current default.
        let worktree = usesLegacyFolderPicker && configuration.canUseWorktree
            ? configuration.worktreeRequested
            : activeProjectWorktree?.override
        return NewChatSubmission(
            agent: configuration.selectedAgent,
            project: usesLegacyFolderPicker ? configuration.selectedProject : nil,
            spaceID: usesLegacyFolderPicker ? nil : configuration.selectedSpaceID,
            environmentID: resolvedEnv?.requestID,
            gitRepos: gitRepos,
            executorTarget: connection.isCloud ? configuration.executionTarget.executorTargetWire : nil,
            deviceGrantID: connection.isCloud ? configuration.executionTarget.deviceGrantID : nil,
            personalSourcesEnabled: personalSources,
            worktree: worktree,
            model: configuration.selectedModel,
            reasoningEffort: configuration.reasoningEffortToSend,
            prompt: prompt,
            mentionTokens: mentionTokens,
            attachments: draftAttachments,
            planRequested: !connection.isCloud && planRequested,
            intent: voice ? .voice : .message(MentionCodec.expandMentions(
                in: prompt.trimmed,
                insertedTokens: mentionTokens,
                fileIndex: currentFileIndex,
                skills: skillCatalog.skills
            ))
        )
    }

    private func submit(_ submission: NewChatSubmission) async {
        let photoIDs = sharedPhotos.reserve(Set(submission.attachments.map(\.id)))
        let launch: NewChatLaunch
        if let pendingLaunch, pendingLaunch.submission == submission,
           pendingLaunch.owns(route: navigation.route) {
            launch = pendingLaunch
        } else {
            pendingLaunch?.abandon()
            launch = NewChatLaunch(submission: submission, route: navigation.route) { [sharedPhotos, toasts] in
                if let failure = sharedPhotos.remove(photoIDs) {
                    toasts.show("Could not clear sent photos from the draft", style: .danger, context: failure)
                }
            }
            pendingLaunch = launch
        }
        sending = true
        error = nil
        defer {
            sharedPhotos.release(photoIDs)
            if pendingLaunch === launch {
                sending = false
            }
        }
        if !submission.voice {
            showLaunchPreview(for: launch)
        }
        let failure = await launch.perform(store: sessionStore)
        guard pendingLaunch === launch, launch.owns(route: navigation.route) else { return }
        if let failure {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                sentMessage = nil
            }
            error = failure
            return
        }
        guard let sessionID = launch.sessionID else { return }
        if submission.voice {
            pendingLaunch = nil
            sending = false
            // Typing or changing settings during submission starts the next draft.
            // Keep that draft visible, including any newly attached files.
            guard captureSubmission(voice: true) == submission else { return }
            configuration.persistSelection(preferences: preferences)
            navigation.selectSession(sessionID, voice: true)
            return
        }
        // The thread takes over in place once the sent message has settled.
        try? await Task.sleep(for: SentMessageMotion.remaining(since: launch.startedAt))
        guard pendingLaunch === launch, launch.owns(route: navigation.route) else { return }
        pendingLaunch = nil
        sending = false
        configuration.persistSelection(preferences: preferences)
        prompt = ""
        attachments = []
        mentionTokens = [:]
        clearPromptDraft()
        planRequested = false
        // Laid out alike, the thread replaces New Chat without the navigation slide.
        withTransaction(\.disablesAnimations, true) {
            navigation.selectSession(sessionID)
        }
    }

    /// The sent message leaves the composer at once, laid out as its thread
    /// will show it, while the thread is created and the message queued.
    private func showLaunchPreview(for launch: NewChatLaunch) {
        guard sentMessage == nil else { return }
        // Resign before the field leaves the view: removing a focused field
        // keeps the keyboard up until New Chat goes, then drops it in a frame.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        launches += 1
        for attachment in launch.submission.attachments {
            TranscriptImageStore.shared.seedUpload(
                attachment,
                as: attachment.id,
                sessionID: NewChatLaunchView.placeholderSessionID
            )
        }
        withAnimation(.easeOut(duration: 0.2)) {
            sentMessage = SentFirstMessage(launch.submission, at: launch.startedAt)
        }
    }

    private func abandonLaunch() {
        pendingLaunch?.abandon()
        pendingLaunch = nil
        sending = false
        sentMessage = nil
    }

    private func restorePromptDraft() {
        guard !draftRestored else { return }
        draftRestored = true
        let draft = preferences.composerDraft(for: AppPreferences.newSessionDraftKey)
        mentionTokens = draft.tokens
        prompt = draft.text
    }

    /// A prompt and files handed over by a plugin's page replace what was
    /// being written; they wait in the composer to be read and sent.
    private func adoptHandedDraft() {
        guard let draft = navigation.takeNewChatDraft() else { return }
        mentionTokens = [:]
        prompt = draft.text
        attachments = draft.attachments
    }

    private func clearPromptDraft() {
        preferences.setDraft(ComposerDraft(text: "", tokens: [:]), for: AppPreferences.newSessionDraftKey)
    }

    private func persistPromptDraft() {
        preferences.setDraft(
            ComposerDraft(text: prompt, tokens: mentionTokens),
            for: AppPreferences.newSessionDraftKey
        )
    }

    private func skillSuggestions(for trigger: ActiveMentionTrigger) -> [ComposerMentionSuggestion] {
        ComposerMentionSuggester.skillSuggestions(skills: skillCatalog.skills, trigger: trigger)
    }

    private func fileSuggestions(for trigger: ActiveMentionTrigger) -> [ComposerMentionSuggestion] {
        ComposerMentionSuggester.fileSuggestions(index: currentFileIndex, trigger: trigger)
    }

    private func insertMention(_ suggestion: ComposerMentionSuggestion) {
        guard let trigger = activeMentionTrigger else { return }
        let next = MentionCodec.insert(suggestion.token, into: prompt, replacing: trigger)
        prompt = next
        mentionTokens[suggestion.token.display] = suggestion.token
        dismissedMentionStart = nil
        persistPromptDraft()
        promptFocused = true
    }

    private func pruneMentionTokens(for value: String) {
        mentionTokens = mentionTokens.filter { display, _ in
            value.contains(display)
        }
    }

    private var visibleMentionTokens: [InlineMentionToken] {
        mentionTokens.values.sorted { lhs, rhs in
            lhs.display.localizedStandardCompare(rhs.display) == .orderedAscending
        }
    }

    private func removeMention(_ token: InlineMentionToken) {
        prompt = MentionCodec.remove(token, from: prompt)
        mentionTokens[token.display] = nil
        persistPromptDraft()
        promptFocused = true
    }

    private func removeAttachment(_ id: AttachmentUpload.ID) {
        attachments.removeAll { $0.id == id }
        if let failure = sharedPhotos.remove([id]) {
            toasts.show("Could not remove the shared photo", style: .danger, context: failure)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !sending else { return false }
        let fileProviders = providers.filter { AttachmentUploadLoader.canLoadDroppedFile(from: $0) }
        guard !fileProviders.isEmpty else { return false }
        Task {
            do {
                let loaded = try await AttachmentUploadLoader.loadDroppedFiles(from: fileProviders)
                attachments.append(contentsOf: loaded)
            } catch {
                importError = error.localizedDescription
            }
        }
        return true
    }

}
