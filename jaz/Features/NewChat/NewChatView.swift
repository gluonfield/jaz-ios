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

    private let initialProjectPath: String?

    @State private var prompt = ""
    @State private var selectedAgent = ""
    @State private var selectedProjectPath: String
    @State private var selectedModel = ""
    @State private var selectedReasoningEffort = ""
    @State private var worktreeRequested = false
    @State private var runtimeInitialized = false
    @State private var projectInitialized = false
    @State private var planRequested = false
    @State private var sending = false
    @State private var startingVoice = false
    @State private var attachments: [AttachmentUpload] = []
    @State private var importingFiles = false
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
        _selectedProjectPath = State(initialValue: initialProjectPath?.trimmed ?? "")
    }

    private var enabledAgents: [String] {
        sessionStore.agentSettings?.enabledAgents ?? []
    }

    private var hasAgent: Bool {
        !selectedAgent.isEmpty
    }

    private var selectedProject: Project? {
        sessionStore.projects.first { $0.path == selectedProjectPath }
    }

    private var canUseWorktree: Bool {
        selectedProject?.git == true
    }

    private var defaultModel: String {
        guard let settings = sessionStore.agentSettings, hasAgent else { return "" }
        return settings.acp[selectedAgent]?.model?.trimmed ?? ""
    }

    private var effectiveModel: String {
        selectedModel.trimmed.isEmpty ? defaultModel : selectedModel.trimmed
    }

    private var modelSuggestions: [ModelSuggestion] {
        guard hasAgent else { return [] }
        return NewChatModelCatalog.acp(agent: selectedAgent, defaultModel: defaultModel)
    }

    private var modelLabel: String {
        let value = effectiveModel
        guard !value.isEmpty else { return "Default" }
        return modelSuggestions.first { $0.value == value }?.label ?? value
    }

    private var defaultReasoningEffort: String {
        guard let settings = sessionStore.agentSettings, hasAgent else { return "" }
        return settings.acp[selectedAgent]?.reasoningEffort?.trimmed ?? ""
    }

    private var effectiveReasoningEffort: String {
        selectedReasoningEffort.trimmed.isEmpty ? defaultReasoningEffort : selectedReasoningEffort.trimmed
    }

    private var reasoningEffortOptions: [ReasoningEffortOption] {
        guard hasAgent else { return [] }
        return sessionStore.agentSettings?.acpOptions?[selectedAgent]?.reasoningEfforts
            ?? NewChatModelCatalog.reasoningEfforts
    }

    private var reasoningEffortLabel: String {
        let value = effectiveReasoningEffort
        guard !value.isEmpty else { return "Default" }
        return reasoningEffortOptions.first { $0.value == value }?.label
            ?? NewChatModelCatalog.reasoningLabel(for: value)
    }

    var body: some View {
        emptyTranscript
            .background(JazTheme.bg.ignoresSafeArea())
            .navigationTitle("New chat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        navigation.showQuickSwitcher()
                    } label: {
                        Image(systemName: "command")
                    }
                    .keyboardShortcut("k", modifiers: .command)
                    .accessibilityLabel("Open quick switcher")
                }
            }
            .safeAreaBar(edge: .bottom, spacing: 0) {
                composerDock
            }
        .sheet(isPresented: $projectBrowserPresented) {
            ProjectBrowserSheet(selectedPath: $selectedProjectPath)
        }
        .sheet(isPresented: $agentPickerPresented) {
            AgentPickerSheet(agents: enabledAgents, selection: $selectedAgent)
        }
        .sheet(isPresented: $modelPickerPresented) {
            ModelPickerSheet(
                agent: selectedAgent,
                selectedModel: $selectedModel,
                selectedReasoningEffort: $selectedReasoningEffort,
                defaultModel: defaultModel,
                suggestions: modelSuggestions,
                reasoningOptions: reasoningEffortOptions
            )
        }
        .onAppear {
            restorePromptDraft()
        }
        .task {
            await sessionStore.loadMetadata()
            applyDefaults()
        }
        .onChange(of: sessionStore.agentSettings?.enabledAgents ?? []) { _, _ in applyDefaults() }
        .onChange(of: sessionStore.projects) { _, _ in applyDefaults() }
        .onChange(of: selectedAgent) { _, _ in
            selectedModel = ""
            selectedReasoningEffort = ""
        }
        .onChange(of: selectedProjectPath) { _, _ in
            if !canUseWorktree { worktreeRequested = false }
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
            selectedProjectPath = path?.trimmed ?? ""
            projectInitialized = false
            applyDefaults()
        }
        .task(id: normalizedFileRoot) {
            guard let normalizedFileRoot else { return }
            await workspaceFiles.load(root: normalizedFileRoot)
        }
        .task {
            await skillCatalog.load()
        }
    }

    private var emptyTranscript: some View {
        VStack(spacing: 16) {
            Spacer()
            VStack(spacing: 10) {
                Image(systemName: hasAgent ? AgentCatalog.visual(for: selectedAgent).symbol : "sparkles")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(JazTheme.ink)
                    .frame(width: 64, height: 64)
                    .background(Circle().fill(JazTheme.surface))
                    .overlay(Circle().strokeBorder(JazTheme.border, lineWidth: 0.5))
                Text(welcomeTitle)
                    .font(JazFont.ui(20, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                Text(welcomeSubtitle)
                    .font(JazFont.ui(13))
                    .foregroundStyle(JazTheme.ink3)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
            if let metadataError = sessionStore.metadataError {
                Text(metadataError)
                    .font(JazFont.ui(12))
                    .foregroundStyle(JazTheme.danger)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var welcomeTitle: String {
        if !hasAgent { return "New thread" }
        return "Chatting with \(AgentCatalog.visual(for: selectedAgent).displayName)"
    }

    private var welcomeSubtitle: String {
        if enabledAgents.isEmpty {
            return "No agents configured on this server yet."
        }
        if !hasAgent { return "Pick an agent below to begin." }
        if let project = selectedProject { return "Workspace · \(project.name)" }
        let path = selectedProjectPath.trimmed
        if !path.isEmpty { return "Workspace · \(ProjectPathFormatter.displayName(path))" }
        return "Type a message to start the thread."
    }

    private var composerDock: some View {
        VStack(spacing: 8) {
            DraftAttachmentChips(attachments: attachments, onRemove: removeAttachment)
            MentionTokenChips(tokens: visibleMentionTokens, onRemove: removeMention)
            mentionSuggestions

            composerCard

            if let error {
                ErrorNotice(message: error)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(
            LinearGradient(
                colors: [JazTheme.bg.opacity(0), JazTheme.bg.opacity(0.85), JazTheme.bg],
                startPoint: .top,
                endPoint: .bottom
            )
            .allowsHitTesting(false)
        )
        .fileImporter(
            isPresented: $importingFiles,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            handleImport(result)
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

    private var optionsMenuButton: some View {
        Menu {
            Button {
                importingFiles = true
            } label: {
                Label("Attach file", systemImage: "paperclip")
            }
            Toggle(isOn: $planRequested) {
                Label("Plan mode", systemImage: "list.bullet.clipboard")
            }
            if canUseWorktree {
                Toggle(isOn: $worktreeRequested) {
                    Label("Worktree", systemImage: "arrow.triangle.branch")
                }
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(JazTheme.ink)
                .frame(width: 28, height: 28)
                .background(Circle().fill(JazTheme.surface2))
        }
        .menuStyle(.button)
        .accessibilityLabel("Composer options")
    }

    private var composerCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(
                hasAgent ? "Message your assistant…" : "Pick an agent to begin",
                text: $prompt,
                axis: .vertical
            )
            .font(.system(size: 16))
            .foregroundStyle(JazTheme.ink)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .focused($promptFocused)
            .lineLimit(1...8)
            .padding(.top, 2)
            .disabled(!hasAgent)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    optionsMenuButton

                    if planRequested {
                        PlanBadge()
                    }
                    if worktreeRequested {
                        WorktreeBadge()
                    }

                    AgentPillButton(agent: selectedAgent) { agentPickerPresented = true }
                    ProjectPillButton(project: selectedProject, fallbackPath: selectedProjectPath) {
                        projectBrowserPresented = true
                    }
                    ModelPillButton(label: modelLabel, effort: reasoningEffortLabel) {
                        modelPickerPresented = true
                    }
                }
                .padding(.horizontal, 1)
            }

            HStack(spacing: 6) {
                Spacer(minLength: 0)

                Button {
                    Task { await send() }
                } label: {
                    if sending {
                        ProgressView()
                            .controlSize(.small)
                            .tint(JazTheme.onPrimary)
                            .frame(width: 32, height: 32)
                            .background(Circle().fill(JazTheme.primary))
                    } else {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(canSend ? JazTheme.onPrimary : JazTheme.ink3)
                            .frame(width: 32, height: 32)
                            .background(Circle().fill(canSend ? JazTheme.primary : JazTheme.surface2))
                    }
                }
                .buttonStyle(PressableButtonStyle())
                .disabled(!canSend)
                .keyboardShortcut(.return, modifiers: .command)
                .accessibilityLabel("Send message")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(JazTheme.surface2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(JazTheme.border, lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.18), radius: 14, y: 4)
        .jazAttachmentDropTarget(dropTargeted && !isStarting)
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
        !isStarting && !prompt.trimmed.isEmpty && hasAgent && enabledAgents.contains(selectedAgent)
    }

    private var isStarting: Bool {
        sending || startingVoice
    }

    private var normalizedFileRoot: String? {
        let root = selectedProjectPath.trimmed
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

    private func applyDefaults() {
        if sessionStore.agentSettings != nil {
            if !runtimeInitialized {
                let remembered = preferences.lastAgent
                if enabledAgents.contains(remembered) {
                    selectedAgent = remembered
                } else if let first = enabledAgents.first {
                    selectedAgent = first
                } else {
                    selectedAgent = ""
                }
                runtimeInitialized = true
            } else if !selectedAgent.isEmpty, !enabledAgents.contains(selectedAgent) {
                selectedAgent = enabledAgents.first ?? ""
            } else if selectedAgent.isEmpty, let first = enabledAgents.first {
                selectedAgent = first
            }
        }
        if !projectInitialized {
            projectInitialized = true
            let preferred = initialProjectPath?.trimmed ?? ""
            let remembered = preferences.lastProjectPath.trimmed
            if !preferred.isEmpty, sessionStore.projects.contains(where: { $0.path == preferred }) {
                selectedProjectPath = preferred
            } else if !remembered.isEmpty, sessionStore.projects.contains(where: { $0.path == remembered }) {
                selectedProjectPath = remembered
            } else if !selectedProjectPath.isEmpty,
                      !sessionStore.projects.contains(where: { $0.path == selectedProjectPath }) {
                selectedProjectPath = ""
            }
        } else if !selectedProjectPath.isEmpty,
                  !sessionStore.projects.contains(where: { $0.path == selectedProjectPath }) {
            selectedProjectPath = ""
        }
        if !canUseWorktree {
            worktreeRequested = false
        }
    }

    private func send() async {
        let text = MentionCodec.expandMentions(
            in: prompt.trimmed,
            insertedTokens: mentionTokens,
            fileIndex: currentFileIndex,
            skills: skillCatalog.skills
        )
        guard !text.isEmpty else { return }
        let wantsPlan = planRequested
        let outgoingAttachments = attachments
        sending = true
        error = nil
        do {
            let session = try await createConfiguredSession(title: text)
            persistSelection()
            prompt = ""
            attachments = []
            mentionTokens = [:]
            clearPromptDraft()
            planRequested = false
            navigation.selectSession(
                session.id,
                pendingMessage: PendingThreadMessage(
                    text: text,
                    planRequested: wantsPlan,
                    attachments: outgoingAttachments
                )
            )
        } catch {
            self.error = error.localizedDescription
        }
        sending = false
    }

    private func startVoice() async {
        guard hasAgent else { return }
        startingVoice = true
        error = nil
        do {
            let session = try await createConfiguredSession()
            persistSelection()
            prompt = ""
            attachments = []
            mentionTokens = [:]
            clearPromptDraft()
            planRequested = false
            navigation.selectSession(session.id, voice: true)
        } catch {
            self.error = error.localizedDescription
        }
        startingVoice = false
    }

    private func createConfiguredSession(title: String? = nil) async throws -> JazSession {
        try await sessionStore.createSession(
            agent: selectedAgent,
            project: selectedProject,
            title: title,
            worktree: canUseWorktree && worktreeRequested,
            modelProvider: nil,
            model: selectedModel,
            reasoningEffort: selectedReasoningEffort
        )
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
        skillCatalog.skills.compactMap { skill -> ComposerMentionSuggestion? in
            guard let match = FuzzyMatcher.match(query: trigger.query, candidate: skill.name) else { return nil }
            let token = InlineMentionToken(
                display: "$\(skill.name)",
                expansion: MentionCodec.encode(sigil: "$", name: skill.name, target: skill.path)
            )
            return ComposerMentionSuggestion(
                kind: .skill,
                label: skill.name,
                detail: skill.description,
                badge: nil,
                match: match,
                token: token
            )
        }
        .sorted { lhs, rhs in
            if lhs.match.score != rhs.match.score {
                return lhs.match.score > rhs.match.score
            }
            return lhs.label.localizedStandardCompare(rhs.label) == .orderedAscending
        }
        .prefix(20)
        .map { $0 }
    }

    private func fileSuggestions(for trigger: ActiveMentionTrigger) -> [ComposerMentionSuggestion] {
        guard let index = currentFileIndex, !index.root.isEmpty else { return [] }
        return index.entries.compactMap { entry -> ComposerMentionSuggestion? in
            guard let match = FuzzyMatcher.match(query: trigger.query, candidate: entry.path) else { return nil }
            let target = index.root.hasSuffix("/") ? "\(index.root)\(entry.path)" : "\(index.root)/\(entry.path)"
            let token = InlineMentionToken(
                display: "@\(entry.path)",
                expansion: MentionCodec.encode(sigil: "@", name: entry.path, target: target)
            )
            return ComposerMentionSuggestion(
                kind: entry.dir ? .directory : .file,
                label: entry.path,
                detail: nil,
                badge: entry.dir ? "dir" : nil,
                match: match,
                token: token
            )
        }
        .sorted { lhs, rhs in
            if lhs.match.score != rhs.match.score {
                return lhs.match.score > rhs.match.score
            }
            if lhs.kind != rhs.kind {
                return lhs.kind == .directory
            }
            let lhsDepth = lhs.label.filter { $0 == "/" }.count
            let rhsDepth = rhs.label.filter { $0 == "/" }.count
            if lhsDepth != rhsDepth {
                return lhsDepth < rhsDepth
            }
            if lhs.label.count != rhs.label.count {
                return lhs.label.count < rhs.label.count
            }
            return lhs.label.localizedStandardCompare(rhs.label) == .orderedAscending
        }
        .prefix(20)
        .map { $0 }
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

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !isStarting else { return false }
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

    private func persistSelection() {
        preferences.lastAgent = selectedAgent
        preferences.lastProjectPath = selectedProject?.path ?? ""
    }
}

struct ModelSuggestion: Identifiable, Hashable {
    var value: String
    var label: String
    var description: String?

    var id: String { value }
}

private enum NewChatModelCatalog {
    static let reasoningEfforts: [ReasoningEffortOption] = [
        ReasoningEffortOption(value: "", label: "Default"),
        ReasoningEffortOption(value: "minimal", label: "Minimal"),
        ReasoningEffortOption(value: "low", label: "Low"),
        ReasoningEffortOption(value: "medium", label: "Medium"),
        ReasoningEffortOption(value: "high", label: "High"),
        ReasoningEffortOption(value: "xhigh", label: "Extra high"),
    ]

    static func native(providerID: String, defaultModel: String) -> [ModelSuggestion] {
        let base: [ModelSuggestion]
        switch providerID {
        case "openrouter":
            base = [
                ModelSuggestion(value: "openai/gpt-5.5", label: "GPT-5.5", description: "OpenRouter"),
                ModelSuggestion(value: "openai/gpt-5.4-mini", label: "GPT-5.4 Mini", description: "OpenRouter"),
                ModelSuggestion(value: "openai/gpt-5.3-codex-spark", label: "GPT-5.3 Codex Spark", description: "OpenRouter"),
            ]
        default:
            base = [
                ModelSuggestion(value: "gpt-5.5", label: "GPT-5.5", description: "Most capable"),
                ModelSuggestion(value: "gpt-5.4-mini", label: "GPT-5.4 Mini", description: "Fast"),
                ModelSuggestion(value: "gpt-5.3-codex-spark", label: "GPT-5.3 Codex Spark", description: "Coding"),
            ]
        }
        return withDefault(defaultModel, base)
    }

    static func acp(agent: String, defaultModel: String) -> [ModelSuggestion] {
        let base: [ModelSuggestion]
        switch agent {
        case "claude":
            base = [
                ModelSuggestion(value: "default", label: "Default (Opus 4.8)", description: "1M context"),
                ModelSuggestion(value: "claude-fable-5[1m]", label: "Fable 5", description: "1M context"),
                ModelSuggestion(value: "sonnet", label: "Sonnet 4.6", description: "Efficient"),
                ModelSuggestion(value: "sonnet[1m]", label: "Sonnet 4.6 (1M)", description: "1M context"),
                ModelSuggestion(value: "haiku", label: "Haiku 4.5", description: "Fastest"),
            ]
        case "codex":
            base = [
                ModelSuggestion(value: "gpt-5.5", label: "GPT-5.5", description: "Most capable"),
                ModelSuggestion(value: "gpt-5.3-codex-spark", label: "GPT-5.3 Codex Spark", description: "Coding"),
                ModelSuggestion(value: "gpt-5.4", label: "GPT-5.4", description: "Strong"),
                ModelSuggestion(value: "gpt-5.4-mini", label: "GPT-5.4 Mini", description: "Fast"),
            ]
        case "grok":
            base = [
                ModelSuggestion(value: "grok-build", label: "Grok Build", description: "Coding"),
                ModelSuggestion(value: "grok-composer-2.5-fast", label: "Composer 2.5", description: "Fast"),
            ]
        case "opencode":
            // Mirrors `OPENCODE_MODELS` in jaz/frontend/.../lib/models.ts
            base = [
                ModelSuggestion(value: "openrouter/openai/gpt-5.4-mini", label: "GPT-5.4 Mini", description: "via OpenRouter · fast"),
                ModelSuggestion(value: "openrouter/openai/gpt-5.5", label: "GPT-5.5", description: "via OpenRouter · most capable"),
                ModelSuggestion(value: "openai/gpt-5.4-mini", label: "GPT-5.4 Mini", description: "via OpenAI · direct"),
                ModelSuggestion(value: "openai/gpt-5.5", label: "GPT-5.5", description: "via OpenAI · direct"),
            ]
        default:
            base = []
        }
        return withDefault(defaultModel, base)
    }

    static func reasoningLabel(for value: String) -> String {
        reasoningEfforts.first { $0.value == value }?.label
            ?? value.replacingOccurrences(of: "_", with: " ").capitalized
    }

    private static func withDefault(_ defaultModel: String, _ suggestions: [ModelSuggestion]) -> [ModelSuggestion] {
        let defaultModel = defaultModel.trimmed
        guard !defaultModel.isEmpty else { return deduped(suggestions) }
        let defaultSuggestion = ModelSuggestion(value: defaultModel, label: readableModelName(defaultModel), description: nil)
        return deduped([defaultSuggestion] + suggestions)
    }

    private static func deduped(_ suggestions: [ModelSuggestion]) -> [ModelSuggestion] {
        var seen: Set<String> = []
        return suggestions.filter { suggestion in
            guard !seen.contains(suggestion.value) else { return false }
            seen.insert(suggestion.value)
            return true
        }
    }

    private static func readableModelName(_ value: String) -> String {
        value
            .split(separator: "/")
            .last
            .map(String.init)?
            .replacingOccurrences(of: "-", with: " ")
            .capitalized ?? value
    }
}

// MARK: - Agent iconography
//
// Mirrors the frontend's `AgentLogo` (jaz/frontend/.../components/acp/AgentLogo.tsx),
// which only ships brand SVGs for these four agents and renders them in
// `currentColor` — i.e. monochrome ink, no per-agent tint. SF Symbols here are
// approximations until the real brand SVGs are ported as image assets.

struct AgentVisual {
    let symbol: String
    let displayName: String
}

enum AgentCatalog {
    static let supportedAgents = ["claude", "codex", "grok", "opencode"]

    static func visual(for agent: String) -> AgentVisual {
        let key = canonical(agent)
        return AgentVisual(
            symbol: symbol(for: key),
            displayName: displayName(for: key, raw: agent)
        )
    }

    /// Frontend maps "openai" → "codex", "xai" → "grok", "claude-code" → "claude".
    private static func canonical(_ agent: String) -> String {
        switch agent.lowercased() {
        case "claude-code", "anthropic": return "claude"
        case "openai": return "codex"
        case "xai": return "grok"
        default: return agent.lowercased()
        }
    }

    private static func displayName(for key: String, raw: String) -> String {
        switch key {
        case "claude": return "Claude"
        case "codex": return "Codex"
        case "grok": return "Grok"
        case "opencode": return "OpenCode"
        default: return raw
        }
    }

    private static func symbol(for key: String) -> String {
        switch key {
        case "claude": return "sparkles"
        case "codex": return "circle.dotted"
        case "grok": return "xmark"
        case "opencode": return "square.stack"
        default: return "cpu"
        }
    }
}

// MARK: - Composer pills

struct AgentPillButton: View {
    let agent: String
    let onTap: () -> Void

    var body: some View {
        let visual = AgentCatalog.visual(for: agent)
        Button(action: onTap) {
            HStack(spacing: 6) {
                Image(systemName: agent.isEmpty ? "cpu" : visual.symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(agent.isEmpty ? JazTheme.ink3 : JazTheme.ink)
                Text(agent.isEmpty ? "Agent" : visual.displayName)
                    .font(JazFont.ui(12, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(JazTheme.ink3)
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(Capsule().fill(JazTheme.surface2))
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityLabel(agent.isEmpty ? "Choose agent" : "Agent: \(visual.displayName)")
    }
}

struct ModelPillButton: View {
    let label: String
    let effort: String
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 5) {
                Image(systemName: "cube")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(JazTheme.primary)
                Text(label)
                    .font(JazFont.ui(12, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                    .lineLimit(1)
                if !effort.isEmpty, effort != "Default" {
                    Text("·")
                        .font(JazFont.ui(11))
                        .foregroundStyle(JazTheme.ink3)
                    Text(effort)
                        .font(JazFont.ui(11, weight: .medium))
                        .foregroundStyle(JazTheme.ink3)
                        .lineLimit(1)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(JazTheme.ink3)
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(Capsule().fill(JazTheme.surface2))
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityLabel("Model: \(label)")
    }
}

struct ProjectPillButton: View {
    let project: Project?
    let fallbackPath: String
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 6) {
                Image(systemName: project == nil ? "folder" : "folder.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(JazTheme.accent)
                Text(label)
                    .font(JazFont.ui(12, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(JazTheme.ink3)
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(Capsule().fill(JazTheme.surface2))
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityLabel(fallbackPath.isEmpty ? "Project: default" : "Project: \(fallbackPath)")
    }

    private var label: String {
        if let project { return project.name }
        let trimmed = fallbackPath.trimmed
        return trimmed.isEmpty ? "Default" : ProjectPathFormatter.displayName(trimmed)
    }
}

struct PlanBadge: View {
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "list.bullet.clipboard")
                .font(.system(size: 9, weight: .semibold))
            Text("Plan")
                .font(JazFont.ui(11, weight: .semibold))
        }
        .foregroundStyle(JazTheme.onPrimary)
        .padding(.horizontal, 9)
        .frame(height: 24)
        .background(Capsule().fill(JazTheme.primary))
        .transition(.scale.combined(with: .opacity))
    }
}

struct WorktreeBadge: View {
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 9, weight: .semibold))
            Text("Worktree")
                .font(JazFont.ui(11, weight: .semibold))
        }
        .foregroundStyle(JazTheme.accent)
        .padding(.horizontal, 9)
        .frame(height: 24)
        .background(Capsule().fill(JazTheme.accentSoft))
        .transition(.scale.combined(with: .opacity))
    }
}

struct TogglePillButton: View {
    let title: String
    let systemImage: String
    @Binding var isOn: Bool

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(JazFont.ui(12, weight: .semibold))
            }
            .foregroundStyle(isOn ? JazTheme.onPrimary : JazTheme.ink2)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(Capsule().fill(isOn ? JazTheme.primary : JazTheme.surface2))
        }
        .buttonStyle(PressableButtonStyle())
    }
}

// MARK: - Agent picker sheet

struct AgentPickerSheet: View {
    let agents: [String]
    @Binding var selection: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 6) {
                    if agents.isEmpty {
                        emptyState
                    } else {
                        ForEach(agents, id: \.self) { agent in
                            Button {
                                selection = agent
                                dismiss()
                            } label: {
                                AgentPickerRow(agent: agent, selected: agent == selection)
                            }
                            .buttonStyle(PressableButtonStyle())
                        }
                    }
                }
                .padding(16)
            }
            .background(JazTheme.bg.ignoresSafeArea())
            .navigationTitle("Choose agent")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .font(JazFont.ui(14, weight: .medium))
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 22))
                .foregroundStyle(JazTheme.warning)
            Text("No agents available")
                .font(JazFont.ui(15, weight: .semibold))
                .foregroundStyle(JazTheme.ink)
            Text("Configure an ACP agent on your Jaz server to start chatting.")
                .font(JazFont.ui(12))
                .foregroundStyle(JazTheme.ink3)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }
}

private struct AgentPickerRow: View {
    let agent: String
    let selected: Bool

    var body: some View {
        let visual = AgentCatalog.visual(for: agent)
        HStack(spacing: 12) {
            Image(systemName: visual.symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(JazTheme.ink)
                .frame(width: 40, height: 40)
                .background(Circle().fill(JazTheme.surface2))
            VStack(alignment: .leading, spacing: 2) {
                Text(visual.displayName)
                    .font(JazFont.ui(15, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                Text(agent)
                    .font(JazFont.mono(11))
                    .foregroundStyle(JazTheme.ink3)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if selected {
                Image(systemName: "checkmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(JazTheme.onPrimary)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(JazTheme.primary))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(selected ? JazTheme.primarySoft.opacity(0.4) : JazTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(selected ? JazTheme.primary.opacity(0.4) : JazTheme.border, lineWidth: 0.5)
        )
    }
}

// MARK: - Model picker sheet

struct ModelPickerSheet: View {
    let agent: String
    @Binding var selectedModel: String
    @Binding var selectedReasoningEffort: String
    let defaultModel: String
    let suggestions: [ModelSuggestion]
    let reasoningOptions: [ReasoningEffortOption]
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private var filtered: [ModelSuggestion] {
        let q = query.trimmed.lowercased()
        guard !q.isEmpty else { return suggestions }
        return suggestions.filter {
            $0.label.lowercased().contains(q)
                || $0.value.lowercased().contains(q)
                || ($0.description?.lowercased().contains(q) ?? false)
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !reasoningOptions.isEmpty {
                    reasoningSection
                }
                searchField
                modelList
            }
            .background(JazTheme.bg.ignoresSafeArea())
            .navigationTitle(navTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .font(JazFont.ui(14, weight: .medium))
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var navTitle: String {
        agent.isEmpty ? "Model" : "\(AgentCatalog.visual(for: agent).displayName) · Model"
    }

    private var reasoningSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Reasoning effort")
                .font(JazFont.ui(11, weight: .semibold))
                .foregroundStyle(JazTheme.ink3)
                .textCase(.uppercase)
                .padding(.horizontal, 16)
                .padding(.top, 14)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(reasoningOptions, id: \.value) { option in
                        let isSelected = (option.value == selectedReasoningEffort)
                            || (selectedReasoningEffort.isEmpty && option.value == "")
                        Button {
                            selectedReasoningEffort = option.value
                        } label: {
                            Text(option.label)
                                .font(JazFont.ui(12, weight: .semibold))
                                .foregroundStyle(isSelected ? JazTheme.onPrimary : JazTheme.ink2)
                                .padding(.horizontal, 12)
                                .frame(height: 30)
                                .background(Capsule().fill(isSelected ? JazTheme.primary : JazTheme.surface2))
                        }
                        .buttonStyle(PressableButtonStyle())
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        .padding(.bottom, 12)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(JazTheme.ink3)
            TextField("Search models", text: $query)
                .font(JazFont.ui(14))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .focused($searchFocused)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(JazTheme.ink3)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
        .background(Capsule().fill(JazTheme.surface))
        .overlay(Capsule().strokeBorder(JazTheme.border, lineWidth: 0.5))
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private var modelList: some View {
        if filtered.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "cube.transparent")
                    .font(.system(size: 22))
                    .foregroundStyle(JazTheme.ink3)
                Text(query.isEmpty ? "No models available" : "No matches")
                    .font(JazFont.ui(14, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                Text(query.isEmpty
                    ? "This agent has no preset models — type a model id manually after closing this sheet."
                    : "No models match \"\(query)\"")
                    .font(JazFont.ui(12))
                    .foregroundStyle(JazTheme.ink3)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.vertical, 40)
        } else {
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(filtered) { suggestion in
                        Button {
                            selectedModel = suggestion.value == defaultModel ? "" : suggestion.value
                            dismiss()
                        } label: {
                            ModelPickerRow(
                                suggestion: suggestion,
                                selected: selectedModel == suggestion.value
                                    || (selectedModel.isEmpty && suggestion.value == defaultModel)
                            )
                        }
                        .buttonStyle(PressableButtonStyle())
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
        }
    }
}

private struct ModelPickerRow: View {
    let suggestion: ModelSuggestion
    let selected: Bool

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(suggestion.label)
                    .font(JazFont.ui(14, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(suggestion.value)
                        .font(JazFont.mono(10))
                        .foregroundStyle(JazTheme.ink3)
                        .lineLimit(1)
                    if let description = suggestion.description, !description.isEmpty {
                        Text("·")
                            .font(JazFont.ui(10))
                            .foregroundStyle(JazTheme.ink3)
                        Text(description)
                            .font(JazFont.ui(10))
                            .foregroundStyle(JazTheme.ink3)
                            .lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 4)
            if selected {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(JazTheme.onPrimary)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(JazTheme.primary))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(selected ? JazTheme.primarySoft.opacity(0.35) : Color.clear)
        )
    }
}

private struct ProjectBrowserSheet: View {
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
                .navigationTitle(adding ? "Add Project" : "Project")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        if adding {
                            Button("Projects") { adding = false }
                                .font(JazFont.ui(14, weight: .medium))
                        } else {
                            Button("Done") { dismiss() }
                                .font(JazFont.ui(14, weight: .medium))
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        if adding {
                            Button {
                                Task { await sessionStore.loadFilesystemDirs(path: browseKey, force: true) }
                            } label: {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 14, weight: .semibold))
                            }
                            .disabled(loadingCurrentPath)
                            .accessibilityLabel("Refresh folder")
                        }
                    }
                }
        }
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
            set: { if !$0 { addError = nil } }
        )) {
            Button("OK", role: .cancel) { addError = nil }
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
            LazyVStack(alignment: .leading, spacing: 8) {
                Button {
                    selectedPath = ""
                    dismiss()
                } label: {
                    ProjectBrowserRow(
                        title: "Default directory",
                        detail: "Backend workspace",
                        systemImage: "folder",
                        selected: selectedPath.trimmed.isEmpty
                    )
                }
                .buttonStyle(.plain)

                if !sessionStore.projects.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(sessionStore.projects) { project in
                            Button {
                                selectedPath = project.path
                                dismiss()
                            } label: {
                                ProjectBrowserRow(
                                    title: project.name,
                                    detail: project.path,
                                    systemImage: "folder",
                                    selected: selectedPath == project.path,
                                    git: project.git
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Button {
                    browsePath = selectedPath.trimmed
                    adding = true
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(JazTheme.primary)
                            .frame(width: 40, height: 40)
                            .background(Circle().fill(JazTheme.primarySoft))
                        Text("Add new project")
                            .font(JazFont.ui(13, weight: .semibold))
                            .foregroundStyle(JazTheme.ink)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(JazTheme.ink3)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 50)
                    .background(
                        RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                            .fill(JazTheme.surface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                            .strokeBorder(JazTheme.border, lineWidth: 0.5)
                    )
                }
                .buttonStyle(PressableButtonStyle())

                if let metadataError = sessionStore.metadataError {
                    Text(metadataError)
                        .font(JazFont.ui(12))
                        .foregroundStyle(JazTheme.danger)
                        .padding(.horizontal, 4)
                        .padding(.top, 4)
                }
            }
            .padding(14)
        }
        .refreshable {
            await sessionStore.loadMetadata()
        }
    }

    private var addProjectContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                currentFolderHeader

                if let currentError, currentDirs == nil {
                    ErrorNotice(message: currentError)
                }

                if loadingCurrentPath, currentDirs == nil {
                    VStack(spacing: 10) {
                        ProgressView()
                            .tint(JazTheme.primary)
                        Text("Loading folders")
                            .font(JazFont.ui(12, weight: .medium))
                            .foregroundStyle(JazTheme.ink3)
                    }
                    .frame(maxWidth: .infinity, minHeight: 150)
                } else if let currentDirs {
                    if !currentDirs.dirs.isEmpty {
                        LazyVStack(alignment: .leading, spacing: 5) {
                            ForEach(currentDirs.dirs) { dir in
                                Button {
                                    browsePath = dir.path
                                } label: {
                                    ProjectBrowserRow(
                                        title: dir.name,
                                        detail: dir.path,
                                        systemImage: "folder",
                                        selected: false,
                                        git: dir.git,
                                        trailingImage: "chevron.right"
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    } else {
                        EmptyProjectBrowserState(
                            systemImage: "folder",
                            title: "No subfolders",
                            detail: "This folder can still be used as a project."
                        )
                    }

                    projectBrowserFooter(currentDirs)
                } else {
                    EmptyProjectBrowserState(
                        systemImage: "folder.badge.questionmark",
                        title: "Folder unavailable",
                        detail: "Refresh to try reading this location again."
                    )
                }

                if let currentError, currentDirs != nil {
                    Text(currentError)
                        .font(JazFont.ui(12))
                        .foregroundStyle(JazTheme.danger)
                        .padding(.horizontal, 4)
                }
            }
            .padding(14)
        }
    }

    private var currentFolderHeader: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Current folder")
                    .font(JazFont.ui(11, weight: .semibold))
                    .foregroundStyle(JazTheme.ink3)
                Text(currentPath.isEmpty ? "Home" : currentPath)
                    .font(JazFont.mono(12, weight: .medium))
                    .foregroundStyle(JazTheme.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if let parent = currentDirs?.parent.trimmed, !parent.isEmpty {
                Button {
                    browsePath = parent
                } label: {
                    Image(systemName: "arrow.up.left")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(JazTheme.ink2)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(JazTheme.surface2))
                }
                .buttonStyle(PressableButtonStyle())
                .accessibilityLabel("Parent directory")
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .fill(JazTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .strokeBorder(JazTheme.border, lineWidth: 0.5)
        )
    }

    private func projectBrowserFooter(_ dirs: FilesystemDirs) -> some View {
        VStack(spacing: 8) {
            Button {
                Task { await useFolder(dirs.path) }
            } label: {
                HStack(spacing: 8) {
                    if addingPath == dirs.path {
                        ProgressView()
                            .controlSize(.small)
                            .tint(JazTheme.onPrimary)
                    } else {
                        Image(systemName: "checkmark")
                            .font(.system(size: 13, weight: .bold))
                    }
                    Text(addingPath == dirs.path ? "Adding" : "Use this folder")
                }
                .font(JazFont.ui(13, weight: .semibold))
                .foregroundStyle(JazTheme.onPrimary)
                .frame(maxWidth: .infinity)
                .frame(height: 42)
                .background(Capsule().fill(dirs.path.trimmed.isEmpty ? JazTheme.surface3 : JazTheme.primary))
            }
            .buttonStyle(PressableButtonStyle())
            .disabled(dirs.path.trimmed.isEmpty || addingPath != nil)

            Button {
                adding = false
            } label: {
                Label("Back to projects", systemImage: "arrow.left")
                    .font(JazFont.ui(13, weight: .medium))
                    .foregroundStyle(JazTheme.ink2)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 40)
                    .background(Capsule().fill(JazTheme.surface))
            }
            .buttonStyle(PressableButtonStyle())
        }
        .padding(.top, 4)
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
    var systemImage: String
    var selected: Bool
    var git: Bool = false
    var trailingImage: String?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(selected ? JazTheme.primary : JazTheme.ink3)
                .frame(width: 40, height: 40)
                .background(Circle().fill(selected ? JazTheme.primarySoft : JazTheme.surface2))

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(JazFont.ui(13, weight: .semibold))
                    .foregroundStyle(JazTheme.ink)
                    .lineLimit(1)
                Text(detail)
                    .font(JazFont.mono(11))
                    .foregroundStyle(JazTheme.ink3)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if git {
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(JazTheme.ink3)
            }
            if selected {
                Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(JazTheme.primary)
            } else if let trailingImage {
                Image(systemName: trailingImage)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(JazTheme.ink3)
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 52)
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .fill(selected ? JazTheme.primarySoft : JazTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .strokeBorder(selected ? JazTheme.primary.opacity(0.38) : JazTheme.border, lineWidth: 0.5)
        )
        .contentShape(RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous))
    }
}

private struct EmptyProjectBrowserState: View {
    var systemImage: String
    var title: String
    var detail: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(JazTheme.ink3)
            Text(title)
                .font(JazFont.ui(14, weight: .semibold))
                .foregroundStyle(JazTheme.ink)
            Text(detail)
                .font(JazFont.ui(12))
                .foregroundStyle(JazTheme.ink3)
                .multilineTextAlignment(.center)
        }
        .padding(18)
        .frame(maxWidth: .infinity)
    }
}

private enum ProjectPathFormatter {
    static func displayName(_ path: String) -> String {
        let parts = path.split { $0 == "/" || $0 == "\\" }
        return parts.last.map(String.init) ?? path
    }
}

struct ErrorNotice: View {
    var message: String
    var context: String? = nil
    var findHighlight: TextFindHighlight? = nil
    @State private var copied = false
    @State private var copyToken = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Circle()
                    .fill(JazTheme.danger)
                    .frame(width: 7, height: 7)
                Text("Error")
                    .font(JazFont.ui(12, weight: .semibold))
                    .foregroundStyle(JazTheme.danger)
                if let context, !context.trimmed.isEmpty {
                    Text(context)
                        .font(JazFont.mono(11))
                        .foregroundStyle(JazTheme.ink3)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                Button {
                    copyError()
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(copied ? JazTheme.ok : JazTheme.ink3)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(JazTheme.surface2))
                }
                .buttonStyle(PressableButtonStyle())
                .accessibilityLabel(copied ? "Copied error" : "Copy error")
                .accessibilityHint("Copies the diagnostic message")
            }

            Text(renderedMessage)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .fill(JazTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: JazTheme.radiusControl, style: .continuous)
                .strokeBorder(JazTheme.danger.opacity(0.28), lineWidth: 0.75)
        )
    }

    private var copyPayload: String {
        let trimmedContext = context?.trimmed ?? ""
        guard !trimmedContext.isEmpty else { return message }
        return "\(trimmedContext)\n\(message)"
    }

    private var renderedMessage: AttributedString {
        var attributed = AttributedString(message)
        attributed.font = JazFont.ui(13)
        attributed.foregroundColor = JazTheme.ink
        TextFindHighlighter.apply(to: &attributed, highlight: findHighlight)
        return attributed
    }

    private func copyError() {
        UIPasteboard.general.string = copyPayload
        copied = true
        let token = UUID()
        copyToken = token
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if copyToken == token {
                copied = false
            }
        }
    }
}
