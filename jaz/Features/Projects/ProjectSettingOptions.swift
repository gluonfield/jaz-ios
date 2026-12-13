import SwiftUI

extension AgentSettings {
    /// Every enabled agent's models as "agent/model" choices for a project's
    /// default, keeping `current` selectable when it is no longer offered.
    func projectDefaultModels(keeping current: String) -> [(value: String, label: String)] {
        var options: [(value: String, label: String)] = []
        var seen: Set<String> = []
        for agentKey in enabledAgents {
            let agentName = agentDisplayName(for: agentKey)
            let models = models(for: agentKey)
            if models.isEmpty {
                let fallback = defaultModel(for: agentKey)
                if !fallback.isEmpty {
                    let wire = "\(agentKey)/\(fallback)"
                    if seen.insert(wire).inserted {
                        options.append((wire, "\(agentName) · \(fallback)"))
                    }
                }
            } else {
                for model in models {
                    let wire = "\(agentKey)/\(model.value)"
                    if seen.insert(wire).inserted {
                        options.append((wire, "\(agentName) · \(model.label)"))
                    }
                }
            }
        }
        if !current.isEmpty, !seen.contains(current) {
            options.insert((current, current), at: 0)
        }
        return options
    }
}

extension BotStore {
    var coordinatorCandidates: [Bot] {
        bots.filter { !$0.isGroup }
    }
}

private struct ProjectSettingOptionsLoader: ViewModifier {
    @Environment(ConnectionStore.self) private var connection
    @Environment(SessionStore.self) private var sessionStore
    @Environment(BotStore.self) private var botStore
    @Environment(CloudWorkspaceStore.self) private var cloudWorkspace

    func body(content: Content) -> some View {
        content.task {
            if sessionStore.agentSettings == nil {
                await sessionStore.loadMetadata()
            }
            if botStore.bots.isEmpty {
                await botStore.refresh()
            }
            if connection.isCloud {
                await cloudWorkspace.refreshExecutionContext()
            }
        }
    }
}

extension View {
    /// Loads what a project's settings choose from: models, bots and Cloud environments.
    func loadsProjectSettingOptions() -> some View {
        modifier(ProjectSettingOptionsLoader())
    }
}
