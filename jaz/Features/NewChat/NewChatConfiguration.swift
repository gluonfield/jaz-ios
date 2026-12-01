import Foundation
import Observation

@MainActor
@Observable
final class NewChatConfiguration {
    var selectedAgent = ""
    var selectedProjectPath: String
    var selectedSpaceID: String?
    var selectedModel = ""
    var selectedReasoningEffort = ""
    var worktreeRequested = false
    var executionTarget: CloudExecutionTarget = .cloud
    var selectedEnvironmentID: String? = nil
    var selectedGitRepos: [ProjectGitRepo] = []
    var personalSourcesEnabled = false

    private(set) var settings: AgentSettings?
    private(set) var projects: [Project] = []
    private var initialProjectPath: String
    private var runtimeInitialized = false
    private var projectInitialized = false
    private var appliedPresetProjectID: String?
    private var appliedRepoPresetProjectID: String?
    private var userManuallyPickedModel = false
    private var userManuallyPickedRepos = false

    init(initialProjectPath: String?, initialSpaceID: String? = nil) {
        let path = initialProjectPath?.trimmed ?? ""
        self.initialProjectPath = path
        selectedProjectPath = path
        selectedSpaceID = initialSpaceID?.trimmed.nilIfEmpty
    }

    var enabledAgents: [String] {
        settings?.enabledAgents ?? []
    }

    var hasAgent: Bool {
        !selectedAgent.isEmpty
    }

    var selectedAgentDisplayName: String {
        guard hasAgent else { return "Choose an agent" }
        return settings?.agentDisplayName(for: selectedAgent)
            ?? AgentCatalog.visual(for: selectedAgent).displayName
    }

    var selectedAgentLogoKey: String {
        guard hasAgent else { return "" }
        return settings?.agentLogoKey(for: selectedAgent) ?? selectedAgent
    }

    var selectedProject: Project? {
        projects.first { $0.path == selectedProjectPath }
    }

    var projectLaunchBlocked: Bool {
        !projectInitialized
    }

    var canUseWorktree: Bool {
        selectedProject?.git == true
    }

    var defaultModel: String {
        guard hasAgent else { return "" }
        return settings?.defaultModel(for: selectedAgent) ?? ""
    }

    var effectiveModel: String {
        selectedModel.trimmed.isEmpty ? defaultModel : selectedModel.trimmed
    }

    var availableModels: [ModelCatalogEntry] {
        guard hasAgent else { return [] }
        return settings?.models(for: selectedAgent) ?? []
    }

    var modelLabel: String {
        let value = effectiveModel
        guard !value.isEmpty else { return "Default" }
        return NewChatModelCatalog.model(for: value, models: availableModels)?.label ?? value
    }

    var defaultReasoningEffort: String {
        guard hasAgent else { return "" }
        return settings?.defaultReasoningEffort(for: selectedAgent) ?? ""
    }

    var reasoningAvailability: NewChatReasoningAvailability {
        guard hasAgent, let settings else { return .ready([], defaultEffort: "") }
        return settings.reasoningAvailability(for: selectedAgent, model: effectiveModel)
    }

    var reasoningEffortOptions: [ReasoningEffortOption] {
        reasoningAvailability.options
    }

    private var requestedReasoningEffort: String {
        selectedReasoningEffort.trimmed.isEmpty
            ? defaultReasoningEffort
            : selectedReasoningEffort.trimmed
    }

    var reasoningLaunchBlocked: Bool {
        reasoningAvailability == .pending && !requestedReasoningEffort.isEmpty
    }

    var effectiveReasoningEffort: String {
        switch reasoningAvailability {
        case .pending:
            return requestedReasoningEffort
        case .unavailable:
            return ""
        case .ready(let options, let defaultEffort):
            return NewChatModelCatalog.effectiveReasoningEffort(
                requestedReasoningEffort,
                options: options,
                defaultEffort: defaultEffort
            )
        }
    }

    var reasoningEffortLabel: String {
        let effort = effectiveReasoningEffort
        guard !effort.isEmpty else { return "" }
        return reasoningEffortOptions.first { $0.value == effort }?.label
            ?? NewChatModelCatalog.reasoningLabel(for: effort)
    }

    var reasoningEffortToSend: String {
        switch reasoningAvailability {
        case .pending:
            return requestedReasoningEffort
        case .unavailable:
            return ""
        case .ready(let options, let defaultEffort):
            return reasoningEffortToSend(options: options, defaultEffort: defaultEffort)
        }
    }

    private func reasoningEffortToSend(options: [ReasoningEffortOption], defaultEffort: String) -> String {
        let effort = selectedReasoningEffort.trimmed
        if !effort.isEmpty {
            return NewChatModelCatalog.effectiveReasoningEffort(
                effort,
                options: options,
                defaultEffort: defaultEffort
            )
        }
        return NewChatModelCatalog.inheritedReasoningEffortOverride(
            defaultReasoningEffort,
            options: options,
            defaultEffort: defaultEffort
        ) ?? ""
    }

    func reconcile(
        settings: AgentSettings?,
        projects: [Project]?,
        preferences: AppPreferences
    ) {
        if let settings {
            self.settings = settings
            reconcileAgent(preferences: preferences)
            normalizeReasoningEffort()
        }
        // A missing snapshot preserves a requested or remembered project until
        // the projects endpoint has answered, including an authoritative [].
        if let projects {
            self.projects = projects
            reconcileProject(preferences: preferences)
        }
    }

    func updateInitialProjectPath(
        _ path: String?,
        settings: AgentSettings?,
        projects: [Project]?,
        preferences: AppPreferences
    ) {
        initialProjectPath = path?.trimmed ?? ""
        selectedProjectPath = initialProjectPath
        projectInitialized = false
        reconcile(settings: settings, projects: projects, preferences: preferences)
    }

    func selectAgent(_ agent: String, explicit: Bool, preferences: AppPreferences) {
        let value = agent.trimmed
        if selectedAgent != value {
            selectedAgent = value
            selectedModel = ""
            selectedReasoningEffort = ""
        }
        if explicit {
            userManuallyPickedModel = true
            preferences.explicitAgent = value
        }
    }

    func markCanonicalProjectReady() {
        projectInitialized = true
    }

    func markReposManuallyPicked() {
        userManuallyPickedRepos = true
    }

    func applyProjectExecutionDefaults(
        for project: JazProject?,
        environments: [CloudEnvironment],
        force: Bool = false
    ) {
        if let chosenEnv = selectedEnvironmentID?.trimmed, !chosenEnv.isEmpty,
           chosenEnv != CloudEnvironment.defaultID,
           let env = environments.first(where: { $0.id == chosenEnv }),
           !env.fits(projectVisibility: project?.visibilityKind, projectID: project?.id) {
            selectedEnvironmentID = nil
        }
        guard let project else {
            if !userManuallyPickedRepos && appliedRepoPresetProjectID != nil {
                selectedGitRepos = []
                appliedRepoPresetProjectID = nil
            }
            return
        }
        if executionTarget.isMachine && project.visibilityKind != .private {
            personalSourcesEnabled = true
        }
        guard force || (!userManuallyPickedRepos && appliedRepoPresetProjectID != project.id) else {
            return
        }
        selectedGitRepos = project.effectiveRepos
        appliedRepoPresetProjectID = project.id
    }

    func resolvedEnvironment(
        in environments: [CloudEnvironment],
        project: JazProject?
    ) -> ResolvedThreadEnvironment {
        ResolvedThreadEnvironment.resolve(
            environments: environments,
            chosenID: selectedEnvironmentID,
            project: project
        )
    }

    func gitRepoInputs(
        environments: [CloudEnvironment],
        project: JazProject?
    ) -> [ThreadGitRepoInput]? {
        guard !executionTarget.isMachine else { return nil }
        let resolved = resolvedEnvironment(in: environments, project: project)
        guard resolved.picksRepos else { return nil }
        guard !selectedGitRepos.isEmpty else { return nil }
        return selectedGitRepos.map {
            ThreadGitRepoInput(
                repo: $0.repo,
                baseBranch: $0.baseBranch?.trimmed.nilIfEmpty,
                branch: nil,
                mountDir: $0.mountDir?.trimmed.nilIfEmpty
            )
        }
    }

    /// Applies a canonical project's `default_model` (`"agent/model"`) when the user
    /// selects or enters a project, unless they already picked a custom agent/model.
    func applyProjectDefaultModel(
        for project: JazProject?,
        settings: AgentSettings?,
        preferences: AppPreferences,
        force: Bool = false
    ) {
        guard let project else {
            appliedPresetProjectID = nil
            return
        }
        guard force || (!userManuallyPickedModel && appliedPresetProjectID != project.id) else {
            return
        }
        guard let settings, let parsed = project.parsedDefaultModel else {
            return
        }
        let resolvedAgent: String? = if let direct = settings.matchingAgentKey(for: parsed.agent) {
            direct
        } else {
            settings.enabledAgents.first { agentKey in
                let models = settings.models(for: agentKey)
                return models.contains { $0.value.caseInsensitiveCompare(parsed.model) == .orderedSame }
                    || settings.agentLogoKey(for: agentKey).caseInsensitiveCompare(parsed.agent) == .orderedSame
            }
        }
        guard let resolvedAgent else { return }
        selectAgent(resolvedAgent, explicit: false, preferences: preferences)
        selectedModel = parsed.model
        normalizeReasoningEffort()
        appliedPresetProjectID = project.id
    }

    func selectProject(_ path: String, projects: [Project]) {
        let value = path.trimmed
        guard value.isEmpty || projects.contains(where: { $0.path == value }) else { return }
        self.projects = projects
        selectedProjectPath = value
        projectInitialized = true
        projectSelectionChanged()
    }

    func projectSelectionChanged() {
        if !canUseWorktree {
            worktreeRequested = false
        }
    }

    func normalizeReasoningEffort() {
        switch reasoningAvailability {
        case .pending:
            return
        case .unavailable:
            selectedReasoningEffort = ""
        case .ready(let options, _):
            guard !selectedReasoningEffort.isEmpty,
                  !NewChatModelCatalog.supportedReasoningEffort(
                      selectedReasoningEffort,
                      options: options
                  )
            else { return }
            selectedReasoningEffort = ""
        }
    }

    func persistSelection(preferences: AppPreferences) {
        preferences.lastProjectPath = selectedProject?.path ?? ""
    }

    private func reconcileAgent(preferences: AppPreferences) {
        if !runtimeInitialized {
            let explicit = preferences.explicitAgent
            if let matched = settings?.matchingAgentKey(for: explicit) {
                selectAgent(matched, explicit: false, preferences: preferences)
            } else if let first = enabledAgents.first {
                preferences.explicitAgent = ""
                selectAgent(first, explicit: false, preferences: preferences)
            } else {
                preferences.explicitAgent = ""
                selectAgent("", explicit: false, preferences: preferences)
            }
            runtimeInitialized = true
        } else if !selectedAgent.isEmpty, !enabledAgents.contains(selectedAgent) {
            if let matched = settings?.matchingAgentKey(for: selectedAgent) {
                selectAgent(matched, explicit: false, preferences: preferences)
            } else {
                preferences.explicitAgent = ""
                selectAgent(enabledAgents.first ?? "", explicit: false, preferences: preferences)
            }
        } else if selectedAgent.isEmpty, let first = enabledAgents.first {
            selectAgent(first, explicit: false, preferences: preferences)
        }
    }

    private func reconcileProject(preferences: AppPreferences) {
        if !projectInitialized {
            projectInitialized = true
            let remembered = preferences.lastProjectPath.trimmed
            if !initialProjectPath.isEmpty, projects.contains(where: { $0.path == initialProjectPath }) {
                selectedProjectPath = initialProjectPath
            } else if !remembered.isEmpty, projects.contains(where: { $0.path == remembered }) {
                selectedProjectPath = remembered
            } else if !selectedProjectPath.isEmpty,
                      !projects.contains(where: { $0.path == selectedProjectPath }) {
                selectedProjectPath = ""
            }
        } else if !selectedProjectPath.isEmpty,
                  !projects.contains(where: { $0.path == selectedProjectPath }) {
            selectedProjectPath = ""
        }
        projectSelectionChanged()
    }
}
