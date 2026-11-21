import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct NewChatView: View {
    @Environment(AppPreferences.self) private var preferences
    @Environment(SessionStore.self) private var sessionStore
    @Environment(NavigationStore.self) private var navigation
    @Environment(WorkspaceFileStore.self) private var workspaceFiles
    @Environment(SkillCatalogStore.self) private var skillCatalog
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let initialProjectPath: String?

    @State private var configuration: NewChatConfiguration
    @State private var prompt = ""
    @State private var planRequested = false
    @State private var sending = false
    @State private var pendingLaunch: NewChatLaunch?
    @State private var sentMessage: SentFirstMessage?
    @State private var launches = 0
    @State private var attachments: [AttachmentUpload] = []
    @State private var importingFiles = false
    @State private var pickingPhotos = false
    @State private var takingPicture = false
    @State private var selectedPhotos: [PhotosPickerItem] = []
    @State private var dropTargeted = false
    @State private var projectBrowserPresented = false
    @State private var agentPickerPresented = false
    @State private var modelPickerPresented = false
    @State private var importError: String?
    @State private var mentionTokens: [String: InlineMentionToken] = [:]
    @State private var dismissedMentionStart: Int?
    @State private var error: String?
    @State private var draftRestored = false
    @FocusState private var promptFocused: Bool

    init(initialProjectPath: String? = nil) {
        self.initialProjectPath = initialProjectPath
        _configuration = State(initialValue: NewChatConfiguration(initialProjectPath: initialProjectPath))
    }

    var body: some View {
        @Bindable var configuration = configuration
        return content
            .background(JazTheme.bg.ignoresSafeArea())
            .navigationTitle(sentMessage == nil ? "New chat" : "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if sentMessage != nil {
                    ThreadToolbar(onNewChat: { navigation.showNewChat() })
                }
            }
            .sensoryFeedback(.impact(weight: .light), trigger: launches)
        .sheet(isPresented: $projectBrowserPresented) {
            ProjectBrowserSheet(selectedPath: selectedProjectBinding)
        }
        .sheet(isPresented: $agentPickerPresented) {
            AgentPickerSheet(agents: configuration.enabledAgents, selection: selectedAgentBinding)
        }
        .sheet(isPresented: $modelPickerPresented) {
            ModelPickerSheet(configuration: configuration)
        }
        .onAppear {
            restorePromptDraft()
            reconcileConfiguration()
        }
        .task {
            await sessionStore.loadMetadata()
            reconcileConfiguration()
        }
        .onChange(of: sessionStore.agentSettings) { _, _ in reconcileConfiguration() }
        .onChange(of: sessionStore.projects) { _, _ in reconcileConfiguration() }
        .onChange(of: sessionStore.hasLoadedProjects) { _, _ in reconcileConfiguration() }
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
            abandonLaunch()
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
        if let sentMessage {
            NewChatLaunchView(sent: sentMessage)
        } else {
            emptyTranscript
                .jazScrollEdgeFade(top: 60)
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
        Group {
            if verticalSizeClass == .compact {
                HStack(spacing: 16) {
                    agentSelectionButton
                        .frame(maxWidth: 180)
                    projectSelectionButton
                }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    agentSelectionButton
                    projectSelectionButton
                }
            }
        }
        .font(.jazSystem(verticalSizeClass == .compact ? 16 : 18))
        .foregroundStyle(JazTheme.ink2)
        .buttonStyle(.plain)
        .padding(.horizontal, 14)
        .padding(.bottom, verticalSizeClass == .compact ? 0 : 8)
    }

    private var agentSelectionButton: some View {
        Button {
            agentPickerPresented = true
        } label: {
            HStack(spacing: 12) {
                Group {
                    if configuration.hasAgent {
                        AgentLogoView(agent: configuration.selectedAgent, size: 24)
                    } else {
                        Image(systemName: "cpu")
                            .font(.jazSystem(21))
                    }
                }
                .frame(width: 28, height: 28)
                Text(configuration.hasAgent ? AgentCatalog.visual(for: configuration.selectedAgent).displayName : "Choose an agent")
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
        .accessibilityValue(configuration.selectedAgent)
    }

    private var projectSelectionButton: some View {
        Button {
            projectBrowserPresented = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "folder")
                    .font(.jazSystem(22))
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

    private var projectRowLabel: String {
        if let project = configuration.selectedProject {
            return project.name
        }
        let path = configuration.selectedProjectPath.trimmed
        return path.isEmpty ? "No Project" : ProjectPathFormatter.displayName(path)
    }

    private var composerDock: some View {
        VStack(spacing: verticalSizeClass == .compact ? 4 : 8) {
            if configuration.reasoningLaunchBlocked {
                Text("Checking reasoning support for this model…")
                    .font(JazFont.ui(12))
                    .foregroundStyle(JazTheme.ink3)
            }
            if let metadataError = sessionStore.metadataError {
                ErrorNotice(message: metadataError)
            }
            selectionRows
            MentionTokenChips(tokens: visibleMentionTokens, onRemove: removeMention)
            mentionSuggestions

            composerCard

            if let error {
                ErrorNotice(message: error)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .padding(.bottom, 6)
        .fileImporter(
            isPresented: $importingFiles,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            handleImport(result)
        }
        .photosPicker(isPresented: $pickingPhotos, selection: $selectedPhotos, matching: .images)
        .onChange(of: selectedPhotos) { _, items in
            handlePhotoSelection(items)
        }
        .sheet(isPresented: $takingPicture) {
            CameraCaptureSheet { picture in
                attachments.append(picture)
            }
        }
        .alert("Could not attach file", isPresented: Binding(
            get: { importError != nil },
            set: { if !$0 { importError = nil } }
        )) {
            Button("OK", role: .cancel) { importError = nil }
        } message: {
            Text(importError ?? "")
        }
    }

    private var composerCard: some View {
        @Bindable var configuration = configuration
        let layout = verticalSizeClass == .compact
            ? AnyLayout(HStackLayout(alignment: .bottom, spacing: 4))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
        return VStack(alignment: .leading, spacing: 6) {
            DraftAttachmentTiles(attachments: attachments, onRemove: removeAttachment)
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
                .disabled(!configuration.hasAgent)

                HStack(spacing: 4) {
                    Menu {
                        Button {
                            takingPicture = true
                        } label: {
                            Label("Camera", systemImage: "camera")
                        }
                        Button {
                            pickingPhotos = true
                        } label: {
                            Label("Photos", systemImage: "photo")
                        }
                        Button {
                            importingFiles = true
                        } label: {
                            Label("Files", systemImage: "folder")
                        }
                        Toggle(isOn: $planRequested) {
                            Label("Plan Mode", systemImage: "list.bullet.clipboard")
                        }
                        if configuration.canUseWorktree {
                            Toggle(isOn: $configuration.worktreeRequested) {
                                Label("Worktree", systemImage: "arrow.triangle.branch")
                            }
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

                    Spacer(minLength: 0)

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
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!configuration.hasAgent)
                    .accessibilityLabel("Choose model and reasoning")
                    .accessibilityValue([configuration.modelLabel, configuration.reasoningEffortLabel]
                        .filter { !$0.isEmpty }.joined(separator: ", "))

                    if prompt.trimmed.isEmpty && attachments.isEmpty {
                        Button {
                            Task { await startVoice() }
                        } label: {
                            Image(systemName: "waveform")
                                .font(.jazSystem(21, weight: .medium))
                                .foregroundStyle(JazTheme.ink)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PressableButtonStyle())
                        .disabled(!canStartVoice)
                        .accessibilityLabel("Start voice conversation")
                    }

                    Button {
                        Task { await send() }
                    } label: {
                        Image(systemName: "arrow.up")
                            .font(.jazSystem(21, weight: .bold))
                            .foregroundStyle(JazTheme.bg)
                            .liveShimmer(active: sending, color: JazTheme.bg)
                            .frame(width: 36, height: 36)
                            .background(Circle().fill(JazTheme.ink.opacity(canSend || sending ? 1 : 0.5)))
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(PressableButtonStyle())
                    .disabled(!canSend)
                    .keyboardShortcut(.return, modifiers: .command)
                    .accessibilityLabel("Send message")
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

    private var canSend: Bool {
        !sending
            && (!prompt.trimmed.isEmpty || !attachments.isEmpty)
            && configuration.hasAgent
            && configuration.enabledAgents.contains(configuration.selectedAgent)
            && !configuration.projectLaunchBlocked
            && !configuration.reasoningLaunchBlocked
    }

    private var canStartVoice: Bool {
        !sending
            && configuration.hasAgent
            && configuration.enabledAgents.contains(configuration.selectedAgent)
            && !configuration.projectLaunchBlocked
            && !configuration.reasoningLaunchBlocked
    }

    private var normalizedFileRoot: String? {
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

    private var selectedProjectBinding: Binding<String> {
        Binding(
            get: { configuration.selectedProjectPath },
            set: { configuration.selectProject($0, projects: sessionStore.projects) }
        )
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
            projects: sessionStore.hasLoadedProjects ? sessionStore.projects : nil,
            preferences: preferences
        )
    }

    private func send() async {
        guard canSend else { return }
        await submit(captureSubmission(voice: false))
    }

    private func startVoice() async {
        guard canStartVoice else { return }
        promptFocused = false
        await submit(captureSubmission(voice: true))
    }

    private func captureSubmission(voice: Bool) -> NewChatSubmission {
        NewChatSubmission(
            agent: configuration.selectedAgent,
            project: configuration.selectedProject,
            worktree: configuration.canUseWorktree && configuration.worktreeRequested,
            model: configuration.selectedModel,
            reasoningEffort: configuration.reasoningEffortToSend,
            prompt: prompt,
            mentionTokens: mentionTokens,
            attachments: attachments,
            planRequested: planRequested,
            intent: voice ? .voice : .message(MentionCodec.expandMentions(
                in: prompt.trimmed,
                insertedTokens: mentionTokens,
                fileIndex: currentFileIndex,
                skills: skillCatalog.skills
            ))
        )
    }

    private func submit(_ submission: NewChatSubmission) async {
        let launch: NewChatLaunch
        if let pendingLaunch, pendingLaunch.submission == submission,
           pendingLaunch.owns(route: navigation.route) {
            launch = pendingLaunch
        } else {
            pendingLaunch?.abandon()
            launch = NewChatLaunch(submission: submission, route: navigation.route)
            pendingLaunch = launch
        }
        sending = true
        error = nil
        defer {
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
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        do {
            let urls = try result.get()
            let loaded = try urls.map { try AttachmentUploadLoader.load(from: $0) }
            attachments.append(contentsOf: loaded)
        } catch {
            importError = error.localizedDescription
        }
    }

    private func handlePhotoSelection(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        Task {
            do {
                let loaded = try await AttachmentUploadLoader.loadPhotos(items)
                attachments.append(contentsOf: loaded)
            } catch {
                importError = error.localizedDescription
            }
            selectedPhotos = []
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
