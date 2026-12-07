import Foundation

/// Atomic lookup table built from `GET /v1/models` profiles so Cloud thread creation
/// resolves `model_profile_id` consistently across explicit profile IDs, models, and canonical agents.
nonisolated struct CloudModelCatalogIndex: Sendable {
    var profileByModel: [String: String] = [:]
    var profileIDs: Set<String> = []
    var profileByAgent: [String: String] = [:]
    var profileByProvider: [String: String] = [:]
    var defaultModelByProfile: [String: String] = [:]
    var agentByProfile: [String: String] = [:]

    func resolveProfileID(agent: String?, modelProvider: String?, model: String?) -> String? {
        let requestedAgent = agent?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let requestedAgent, !requestedAgent.isEmpty, profileIDs.contains(requestedAgent) {
            return requestedAgent
        }
        let requestedProvider = modelProvider?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let requestedProvider, !requestedProvider.isEmpty, profileIDs.contains(requestedProvider) {
            return requestedProvider
        }
        if let requestedAgent, !requestedAgent.isEmpty {
            let lowered = requestedAgent.lowercased()
            if let mapped = profileByAgent[lowered] {
                return mapped
            }
            let canonical = AgentCatalog.infer(hints: [requestedAgent])
            if let mapped = profileByAgent[canonical] {
                return mapped
            }
            if let mapped = profileByProvider[lowered] {
                return mapped
            }
        }
        let resolvedModel = model?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let resolvedModel, !resolvedModel.isEmpty, let mapped = profileByModel[resolvedModel] {
            return mapped
        }
        if let requestedProvider, !requestedProvider.isEmpty {
            return profileByProvider[requestedProvider.lowercased()] ?? requestedProvider
        }
        return nil
    }

    func defaultModel(forProfileID profileID: String) -> String? {
        defaultModelByProfile[profileID]?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    }

    func canonicalAgent(forProfileID profileID: String) -> String? {
        agentByProfile[profileID]?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    }
}

extension CloudEventMapper {
    private static let legacyDefaultEfforts = ["low", "medium", "high", "xhigh"]

    struct MappedCloudAgentSettings: Sendable {
        var settings: AgentSettings
        var index: CloudModelCatalogIndex
    }

    static func inferAgent(
        runtimeAgent: String? = nil,
        modelProfileID: String? = nil,
        provider: String? = nil,
        model: String? = nil
    ) -> String {
        AgentCatalog.infer(hints: [runtimeAgent, modelProfileID, provider, model])
    }

    static func session(from thread: CloudThread) -> JazSession {
        let normalizedStatus = normalizeThreadStatus(thread.status)
        let title = thread.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let createdAt = (thread.createdAt?.isEmpty == false ? thread.createdAt : nil) ?? thread.updatedAt
        let parsedRef = thread.runtimeRef
        let inferredAgent = inferAgent(
            runtimeAgent: parsedRef?.agent,
            modelProfileID: thread.modelProfileID,
            provider: nil,
            model: thread.model
        )
        return JazSession(
            id: thread.id,
            slug: thread.id,
            title: title.isEmpty ? nil : title,
            parentID: thread.parentThreadID,
            status: normalizedStatus,
            error: thread.error?.trimmed.nilIfEmpty,
            archived: thread.effectiveArchived,
            pinned: thread.effectivePinned,
            unread: thread.effectiveUnread,
            runtime: "acp",
            runtimeRef: RuntimeRef(
                type: parsedRef?.type.trimmed.nilIfEmpty ?? "acp",
                agent: inferredAgent,
                sessionID: parsedRef?.sessionID?.trimmed.nilIfEmpty ?? thread.id,
                cwd: parsedRef?.cwd?.trimmed.nilIfEmpty,
                projectPath: parsedRef?.projectPath?.trimmed.nilIfEmpty
            ),
            modelProvider: thread.modelProfileID?.isEmpty == false ? thread.modelProfileID : nil,
            model: thread.model?.isEmpty == false ? thread.model : nil,
            reasoningEffort: thread.reasoningEffort?.isEmpty == false ? thread.reasoningEffort : nil,
            usage: nil,
            queuedMessages: nil,
            createdAt: createdAt,
            completedAt: nil,
            updatedAt: thread.updatedAt,
            lastAttentionAt: thread.lastAttentionAt?.trimmed.nilIfEmpty ?? thread.updatedAt,
            sourceType: thread.sourceType?.isEmpty == false ? thread.sourceType : nil,
            spaceID: thread.spaceID,
            visibility: thread.visibility,
            runID: thread.runID?.trimmed.nilIfEmpty,
            openingTurnID: thread.openingTurnID
        )
    }

    static func agentSettings(from profiles: [CloudModelProfile]) -> MappedCloudAgentSettings {
        var acpMap: [String: ACPAgentSettings] = [:]
        var acpOptionsMap: [String: ACPOptions] = [:]
        var orderedAgents: [String] = []
        var index = CloudModelCatalogIndex()

        for profile in profiles {
            let profileID = profile.profileID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !profileID.isEmpty, acpMap[profileID] == nil else { continue }
            index.profileIDs.insert(profileID)
            orderedAgents.append(profileID)

            let logoAgent = inferAgent(
                runtimeAgent: profile.agent,
                modelProfileID: profileID,
                provider: profile.provider,
                model: profile.defaultModel
            )
            let canonicalAgent = profile.agent?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? logoAgent
            let providerKey = profile.provider.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            index.agentByProfile[profileID] = canonicalAgent
            if !providerKey.isEmpty, index.profileByProvider[providerKey] == nil {
                index.profileByProvider[providerKey] = profileID
            }
            if index.profileByAgent[canonicalAgent.lowercased()] == nil {
                index.profileByAgent[canonicalAgent.lowercased()] = profileID
            }
            if index.profileByAgent[logoAgent] == nil {
                index.profileByAgent[logoAgent] = profileID
            }

            let trimmedDisplayName = profile.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = trimmedDisplayName.isEmpty
                ? AgentCatalog.visual(for: logoAgent).displayName
                : trimmedDisplayName

            let profileExplicitNoReasoning = profile.defaultEffort != nil
                && (profile.defaultEffort?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true)
            let profileDefaultEffort = profile.defaultEffort?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            let profileDefaultModel = profile.defaultModel?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty

            let rawEntries = profile.models ?? []
            let candidates: [CloudModelEntry] = rawEntries.isEmpty
                ? (profileDefaultModel.map { [CloudModelEntry(value: $0)] } ?? [])
                : rawEntries

            var entries: [ModelCatalogEntry] = []
            var seenModels: Set<String> = []
            var profileEfforts: [String] = []
            var seenEfforts: Set<String> = []
            var hadExplicitReasoning = false

            for candidate in candidates {
                let modelValue = candidate.value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !modelValue.isEmpty, seenModels.insert(modelValue).inserted else { continue }
                if index.profileByModel[modelValue] == nil {
                    index.profileByModel[modelValue] = profileID
                }
                let reasoning: ModelReasoningCapabilities
                if let serverReasoning = candidate.reasoning {
                    hadExplicitReasoning = true
                    reasoning = serverReasoning
                    for effort in serverReasoning.efforts ?? [] where seenEfforts.insert(effort).inserted {
                        profileEfforts.append(effort)
                    }
                } else if profileExplicitNoReasoning {
                    hadExplicitReasoning = true
                    reasoning = ModelReasoningCapabilities(
                        status: .ready,
                        scope: .agent,
                        efforts: [],
                        defaultEffort: nil,
                        mandatory: nil,
                        automatic: nil
                    )
                } else {
                    reasoning = ModelReasoningCapabilities(
                        status: .ready,
                        scope: .agent,
                        efforts: legacyDefaultEfforts,
                        defaultEffort: profileDefaultEffort ?? "high",
                        mandatory: nil,
                        automatic: nil
                    )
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

            let resolvedDefaultModel = profileDefaultModel ?? entries.first?.value
            if let resolvedDefaultModel {
                index.defaultModelByProfile[profileID] = resolvedDefaultModel
            }
            let resolvedDefaultEffort = profileDefaultEffort
                ?? entries.first(where: { $0.value == resolvedDefaultModel })?.reasoning.defaultEffort?.trimmed.nilIfEmpty
                ?? (hadExplicitReasoning ? nil : "high")

            let optionEffortValues = hadExplicitReasoning ? profileEfforts : legacyDefaultEfforts
            let effortOptions = optionEffortValues.map {
                ReasoningEffortOption(value: $0, label: NewChatModelCatalog.reasoningLabel(for: $0))
            }

            acpMap[profileID] = ACPAgentSettings(
                enabled: true,
                command: nil,
                model: resolvedDefaultModel,
                reasoningEffort: resolvedDefaultEffort,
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

    static func normalizeThreadStatus(_ raw: String) -> String {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "queued", "running", "starting":
            "running"
        case "failed", "error":
            "error"
        case "interrupted", "cancelled", "canceled":
            "interrupted"
        default:
            "idle"
        }
    }
}
