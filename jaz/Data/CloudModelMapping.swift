import Foundation

nonisolated struct CloudModelCatalogIndex: Sendable {
    var profiles: [String: CloudModelProfile] = [:]

    func resolve(_ request: CreateThread) throws -> CreateThread {
        var body = request
        body.runtime = nil
        body.directory = nil
        body.worktree = nil
        body.modelProvider = nil
        let requested = request.modelProfileID ?? request.modelProvider
        guard request.executionMode != "local_acp" else { return body }
        let profile = (requested ?? request.agent).flatMap { profiles[$0] }
        if let profile {
            body.modelProfileID = profile.profileID
            body.agent = profile.agent?.nilIfEmpty
            body.model = request.model ?? profile.defaultModel?.nilIfEmpty
        } else if let requested {
            body.modelProfileID = requested
        } else if let agent = request.agent {
            let matches = profiles.values.filter { $0.agent == agent }
            guard matches.count <= 1 else {
                throw APIError.unsupported("Choose a model profile for this agent.")
            }
            body.modelProfileID = matches.first?.profileID
            body.model = request.model ?? matches.first?.defaultModel?.nilIfEmpty
        }
        return body
    }
}

enum CloudModelMapping {
    struct MappedCloudAgentSettings: Sendable {
        var settings: AgentSettings
        var index: CloudModelCatalogIndex
    }

    static func agentSettings(from profiles: [CloudModelProfile]) -> MappedCloudAgentSettings {
        var acpMap: [String: ACPAgentSettings] = [:]
        var acpOptionsMap: [String: ACPOptions] = [:]
        var orderedAgents: [String] = []
        var index = CloudModelCatalogIndex()

        for profile in profiles {
            let profileID = profile.profileID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !profileID.isEmpty, acpMap[profileID] == nil else { continue }
            index.profiles[profileID] = profile
            orderedAgents.append(profileID)

            let logoAgent = AgentCatalog.infer(hints: [profile.agent, profileID, profile.provider, profile.defaultModel])
            let trimmedDisplayName = profile.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = trimmedDisplayName.isEmpty
                ? AgentCatalog.visual(for: logoAgent).displayName
                : trimmedDisplayName

            let profileDefaultEffort = profile.defaultEffort?.trimmed.nilIfEmpty
            let profileReasoning = ModelReasoningCapabilities(
                status: profile.defaultEffort == nil ? .unavailable : .ready,
                scope: .agent,
                efforts: profileDefaultEffort.map { [$0] } ?? [],
                defaultEffort: profileDefaultEffort
            )
            let profileDefaultModel = profile.defaultModel?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty

            let rawEntries = profile.models ?? []
            let candidates: [CloudModelEntry] = rawEntries.isEmpty
                ? (profileDefaultModel.map { [CloudModelEntry(value: $0)] } ?? [])
                : rawEntries

            var entries: [ModelCatalogEntry] = []
            var seenModels: Set<String> = []
            var profileEfforts: [String] = []
            var seenEfforts: Set<String> = []

            for candidate in candidates {
                let modelValue = candidate.value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !modelValue.isEmpty, seenModels.insert(modelValue).inserted else { continue }
                let reasoning = candidate.reasoning ?? profileReasoning
                for effort in reasoning.efforts ?? [] where seenEfforts.insert(effort).inserted {
                    profileEfforts.append(effort)
                }
                entries.append(ModelCatalogEntry(
                    value: modelValue,
                    label: candidate.label,
                    aliases: candidate.aliases,
                    contextLength: candidate.contextLength,
                    openRouterID: candidate.openRouterID,
                    reasoning: reasoning
                ))
            }

            let effortOptions = profileEfforts.map {
                ReasoningEffortOption(value: $0, label: NewChatModelCatalog.reasoningLabel(for: $0))
            }

            acpMap[profileID] = ACPAgentSettings(
                enabled: true,
                command: nil,
                model: profileDefaultModel,
                reasoningEffort: profileDefaultEffort,
                displayName: displayName,
                logoAgent: logoAgent
            )
            acpOptionsMap[profileID] = ACPOptions(
                reasoningEfforts: effortOptions.isEmpty ? nil : effortOptions,
                models: entries
            )
        }

        let settings = AgentSettings(
            native: nil,
            providers: nil,
            acp: acpMap,
            agents: orderedAgents,
            acpOptions: acpOptionsMap
        )
        return MappedCloudAgentSettings(settings: settings, index: index)
    }
}
