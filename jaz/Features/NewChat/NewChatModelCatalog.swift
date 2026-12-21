import Foundation

enum NewChatReasoningAvailability: Equatable, Sendable {
    case ready([ReasoningEffortOption], defaultEffort: String)
    case pending
    case unavailable

    var options: [ReasoningEffortOption] {
        guard case .ready(let options, _) = self else { return [] }
        return options
    }
}

enum NewChatModelCatalog {
    private static let reasoningLabels: [String: String] = [
        "": "Default",
        "none": "None",
        "minimal": "Minimal",
        "low": "Low",
        "medium": "Medium",
        "high": "High",
        "xhigh": "Extra high",
        "max": "Max",
        "ultracode": "Ultracode",
        "persistent": "Persistent",
    ]

    static func models(_ catalog: [ModelCatalogEntry], defaultModel: String) -> [ModelCatalogEntry] {
        let models = deduped(catalog)
        let defaultModel = defaultModel.trimmed
        guard !defaultModel.isEmpty,
              let defaultIndex = models.firstIndex(where: { matches($0, value: defaultModel) })
        else { return models }

        var ordered = models
        let defaultEntry = ordered.remove(at: defaultIndex)
        return [defaultEntry] + ordered
    }

    static func reasoningLabel(for value: String) -> String {
        reasoningLabels[value] ?? value.replacingOccurrences(of: "_", with: " ").capitalized
    }

    static func reasoningAvailability(
        agentOptions: [ReasoningEffortOption],
        model: String,
        models: [ModelCatalogEntry]
    ) -> NewChatReasoningAvailability {
        guard let model = NewChatModelCatalog.model(for: model, models: models) else {
            return .ready(dedupedReasoning(agentOptions), defaultEffort: "")
        }
        switch model.reasoning.status {
        case .pending:
            return .pending
        case .unavailable:
            return .unavailable
        case .ready:
            break
        }
        if model.reasoning.automatic == true {
            return .ready([ReasoningEffortOption(value: "none", label: "Automatic")], defaultEffort: "none")
        }
        let values = model.reasoning.efforts ?? []
        if values.isEmpty {
            return .ready([ReasoningEffortOption(value: "none", label: "None")], defaultEffort: "none")
        }
        let options = values
            .map { ReasoningEffortOption(value: $0, label: reasoningLabel(for: $0)) }
        return .ready(dedupedReasoning(options), defaultEffort: model.reasoning.defaultEffort?.trimmed ?? "")
    }

    static func supportedReasoningEffort(_ value: String, options: [ReasoningEffortOption]) -> Bool {
        let effort = value.trimmed
        return effort.isEmpty || options.contains { $0.value == effort }
    }

    static func effectiveReasoningEffort(
        _ value: String,
        options: [ReasoningEffortOption],
        defaultEffort: String
    ) -> String {
        let effort = value.trimmed
        if !effort.isEmpty, supportedReasoningEffort(effort, options: options) {
            return effort
        }
        return options.first { $0.value == defaultEffort }?.value ?? ""
    }

    static func inheritedReasoningEffortOverride(
        _ inherited: String,
        options: [ReasoningEffortOption],
        defaultEffort: String
    ) -> String? {
        let effort = inherited.trimmed
        if effort.isEmpty || supportedReasoningEffort(effort, options: options) {
            return nil
        }
        let fallback = effectiveReasoningEffort("", options: options, defaultEffort: defaultEffort)
        return fallback.isEmpty ? "none" : fallback
    }

    static func model(for model: String, models: [ModelCatalogEntry]) -> ModelCatalogEntry? {
        let value = model.trimmed
        guard !value.isEmpty else { return nil }
        return models.first { matches($0, value: value) }
    }

    /// The level an id such as Antigravity's `neon-xhigh` names, read as Desktop's
    /// `modelReasoningSelection` does: `<model>-<level>` for one of the model's levels.
    static func namedReasoningEffort(for model: String, models: [ModelCatalogEntry]) -> String {
        let value = model.trimmed
        guard let entry = self.model(for: value, models: models) else { return "" }
        return entry.reasoning.efforts?.first { value == "\(entry.value)-\($0)" } ?? ""
    }

    private static func matches(_ model: ModelCatalogEntry, value: String) -> Bool {
        model.value == value || model.aliases?.contains(value) == true
    }

    private static func deduped(_ models: [ModelCatalogEntry]) -> [ModelCatalogEntry] {
        var seen: Set<String> = []
        return models.filter { model in
            guard !seen.contains(model.value) else { return false }
            seen.insert(model.value)
            return true
        }
    }

    private static func dedupedReasoning(_ options: [ReasoningEffortOption]) -> [ReasoningEffortOption] {
        var seen: Set<String> = []
        return options.filter { option in
            guard !option.value.isEmpty, !seen.contains(option.value) else { return false }
            seen.insert(option.value)
            return true
        }
    }
}

extension AgentSettings {
    func agentDisplayName(for agent: String) -> String {
        acp[agent]?.displayName?.trimmed.nilIfEmpty ?? AgentCatalog.visual(for: agent).displayName
    }

    func agentLogoKey(for agent: String) -> String {
        acp[agent]?.logoAgent?.trimmed.nilIfEmpty ?? agent
    }

    func canonicalAgent(for selection: String) -> String {
        AgentCatalog.canonical(agentLogoKey(for: selection))
    }

    /// Resolves an agent key or canonical agent name (e.g. `"claude"` vs Cloud `"acp:claude"`)
    /// to an enabled agent entry in this settings snapshot.
    func matchingAgentKey(for agent: String) -> String? {
        let trimmed = agent.trimmed
        guard !trimmed.isEmpty else { return nil }
        if enabledAgents.contains(trimmed) {
            return trimmed
        }
        let target = AgentCatalog.canonical(trimmed)
        return enabledAgents.first { canonicalAgent(for: $0) == target }
    }

    func defaultModel(for agent: String) -> String {
        acp[agent]?.model?.trimmed ?? ""
    }

    func defaultReasoningEffort(for agent: String) -> String {
        acp[agent]?.reasoningEffort?.trimmed ?? ""
    }

    /// The agent's models, with its configured default listed.
    func models(for agent: String) -> [ModelCatalogEntry] {
        NewChatModelCatalog.models(acpOptions?[agent]?.models ?? [], defaultModel: defaultModel(for: agent))
    }

    /// Lists `agent`'s models as the agent's own list answered.
    mutating func setModels(_ models: [ModelCatalogEntry], for agent: String) {
        var options = acpOptions ?? [:]
        options[agent, default: ACPOptions()].models = models
        acpOptions = options
    }

    func reasoningAvailability(for agent: String, model: String) -> NewChatReasoningAvailability {
        // Until the agent's models are listed, its levels are unknown rather than none.
        guard acpOptions?[agent]?.models != nil else { return .pending }
        return NewChatModelCatalog.reasoningAvailability(
            agentOptions: acpOptions?[agent]?.reasoningEfforts ?? [],
            model: model,
            models: models(for: agent)
        )
    }
}
