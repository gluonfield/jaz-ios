import Foundation
import Observation

@MainActor
@Observable
final class NewChatConfiguration {
    var selectedAgent = ""
    var selectedProjectPath: String
    var selectedModel = ""
    var selectedReasoningEffort = ""
    var worktreeRequested = false

    private(set) var settings: AgentSettings?
    private(set) var projects: [Project] = []
    private var initialProjectPath: String
    private var runtimeInitialized = false
    private var projectInitialized = false

    init(initialProjectPath: String?) {
        let path = initialProjectPath?.trimmed ?? ""
        self.initialProjectPath = path
        selectedProjectPath = path
    }

    var enabledAgents: [String] {
        settings?.enabledAgents ?? []
    }

    var hasAgent: Bool {
        !selectedAgent.isEmpty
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
        return settings?.acp[selectedAgent]?.model?.trimmed ?? ""
    }

    var effectiveModel: String {
        selectedModel.trimmed.isEmpty ? defaultModel : selectedModel.trimmed
    }

    var availableModels: [ModelCatalogEntry] {
        guard hasAgent else { return [] }
        let catalog = settings?.acpOptions?[selectedAgent]?.models ?? []
        return NewChatModelCatalog.models(catalog, defaultModel: defaultModel)
    }

    var modelLabel: String {
        let value = effectiveModel
        guard !value.isEmpty else { return "Default" }
        return NewChatModelCatalog.model(for: value, models: availableModels)?.label ?? value
    }

    var defaultReasoningEffort: String {
        guard hasAgent else { return "" }
        return settings?.acp[selectedAgent]?.reasoningEffort?.trimmed ?? ""
    }

    /// The agent-level effort belongs to its configured default model. Once the
    /// user overrides the model, an empty selection means that model's backend
    /// default—not an effort inherited from a different model.
    private var inheritedReasoningEffort: String {
        selectedModel.trimmed.isEmpty ? defaultReasoningEffort : ""
    }

    var reasoningAvailability: NewChatReasoningAvailability {
        guard hasAgent else { return .ready([]) }
        let agentOptions = settings?.acpOptions?[selectedAgent]?.reasoningEfforts ?? []
        return NewChatModelCatalog.reasoningAvailability(
            agentOptions: agentOptions,
            model: effectiveModel,
            models: availableModels
        )
    }

    var reasoningEffortOptions: [ReasoningEffortOption] {
        reasoningAvailability.options.filter { !$0.value.isEmpty }
    }

    private var requestedReasoningEffort: String {
        selectedReasoningEffort.trimmed.isEmpty
            ? inheritedReasoningEffort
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
        case .ready(let options):
            let effort = NewChatModelCatalog.effectiveReasoningEffort(
                requestedReasoningEffort,
                options: options
            )
            if !effort.isEmpty {
                return effort
            }
            let modelDefault = NewChatModelCatalog.model(for: effectiveModel, models: availableModels)?
                .reasoning.defaultEffort?.trimmed ?? ""
            if !modelDefault.isEmpty, options.contains(where: { $0.value == modelDefault }) {
                return modelDefault
            }
            return reasoningEffortOptions.count == 1 && reasoningEffortOptions[0].value == "none" ? "none" : ""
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
        case .ready(let options):
            return reasoningEffortToSend(options: options)
        }
    }

    private func reasoningEffortToSend(options: [ReasoningEffortOption]) -> String {
        let effort = selectedReasoningEffort.trimmed
        if !effort.isEmpty {
            return NewChatModelCatalog.effectiveReasoningEffort(
                effort,
                options: options
            )
        }
        return NewChatModelCatalog.inheritedReasoningEffortOverride(
            inheritedReasoningEffort,
            options: options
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
            preferences.explicitAgent = value
        }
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
        case .ready(let options):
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
            if enabledAgents.contains(explicit) {
                selectAgent(explicit, explicit: false, preferences: preferences)
            } else if let first = enabledAgents.first {
                preferences.explicitAgent = ""
                selectAgent(first, explicit: false, preferences: preferences)
            } else {
                preferences.explicitAgent = ""
                selectAgent("", explicit: false, preferences: preferences)
            }
            runtimeInitialized = true
        } else if !selectedAgent.isEmpty, !enabledAgents.contains(selectedAgent) {
            preferences.explicitAgent = ""
            selectAgent(enabledAgents.first ?? "", explicit: false, preferences: preferences)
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
