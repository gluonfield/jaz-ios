import Foundation

extension ConnectionStore {
    func rememberShortcutBots(_ bots: [Bot], from repository: any SessionRepository) {
        guard self.repository === repository else { return }
        shortcutBotCache.remember(bots, for: baseURL)
    }

    func cachedShortcutBots() -> [BotEntity] {
        var endpoints = shortcutEndpoints
        if let index = endpoints.firstIndex(where: { $0.url == baseURL }), index != 0 {
            endpoints.insert(endpoints.remove(at: index), at: 0)
        }
        return endpoints.flatMap { endpoint -> [BotEntity] in
            guard let directory = shortcutBotCache.displayDirectory(for: endpoint.url) else { return [] }
            let label = endpoint.mode == .cloud ? "Cloud" : "Local"
            return (directory.entries ?? []).map { entry in
                BotEntity(
                    id: BotEntity.identifier(scope: directory.scope, botID: entry.botID),
                    name: entry.name,
                    workspace: "\(label) · \(endpoint.label)",
                    image: entry.image
                )
            }
        }
    }

    func suggestedShortcutBots() async -> [BotEntity] {
        if repository == nil, status == .checking {
            _ = await restoredRepository()
        }
        let workspaces = shortcutEndpoints
            .filter { shortcutBotCache.needsRefresh($0.url) }
            .compactMap { shortcutWorkspace(for: $0) }
        await withTaskGroup(of: Void.self) { group in
            for workspace in workspaces {
                group.addTask { @MainActor in
                    // A saved workspace can be offline. Keep the last confirmed catalog.
                    _ = try? await self.loadShortcutBots(in: workspace, forWriting: false)
                }
            }
        }
        return cachedShortcutBots()
    }

    func resolveShortcutBot(_ selection: BotEntity?) async throws -> ShortcutBotDestination {
        let workspace: ShortcutBotWorkspace
        if let selection {
            guard let scope = BotEntity.scope(for: selection.id),
                  let endpoint = shortcutEndpoints.first(where: { shortcutBotCache[$0.url]?.scope == scope }),
                  let selected = shortcutWorkspace(for: endpoint)
            else { throw ShortcutBotError.botUnavailable }
            workspace = selected
        } else {
            guard let repository = await restoredRepository(), let endpoint = activeEndpoint else {
                try Task.checkCancellation()
                throw APIError.missingRepository
            }
            workspace = ShortcutBotWorkspace(
                endpoint: endpoint,
                scope: shortcutBotCache.scope(for: endpoint.url),
                repository: repository,
                requiresActiveConnection: true
            )
        }
        let bots = try await loadShortcutBots(in: workspace, forWriting: true)
        let bot: Bot
        if let selection {
            guard let chosen = bots.first(where: {
                BotEntity.identifier(scope: workspace.scope, botID: $0.id) == selection.id
            }) else { throw ShortcutBotError.botUnavailable }
            bot = chosen
        } else {
            guard let primary = BotDirectory.primary(in: bots) else { throw ShortcutBotError.noPrimaryBot }
            bot = primary
        }
        return ShortcutBotDestination(name: bot.name, workspace: workspace, botID: bot.id, isGroup: bot.isGroup)
    }

    private var shortcutEndpoints: [SavedEndpoint] {
        savedEndpoints.filter { endpoint in
            (endpoint.url == baseURL && repository != nil) || hasToken(for: endpoint.url)
        }
    }

    private func shortcutWorkspace(for endpoint: SavedEndpoint) -> ShortcutBotWorkspace? {
        guard let repository = shortcutRepository(for: endpoint) else { return nil }
        return ShortcutBotWorkspace(
            endpoint: endpoint,
            scope: shortcutBotCache.scope(for: endpoint.url),
            repository: repository,
            requiresActiveConnection: false
        )
    }

    private func loadShortcutBots(in workspace: ShortcutBotWorkspace, forWriting: Bool) async throws -> [Bot] {
        try validateShortcutWorkspace(workspace, forWriting: forWriting)
        let bots = try await workspace.repository.listBots()
        try Task.checkCancellation()
        try validateShortcutWorkspace(workspace, forWriting: forWriting)
        shortcutBotCache.remember(bots, for: workspace.endpoint.url)
        return bots
    }

    func validateShortcutWorkspace(_ workspace: ShortcutBotWorkspace, forWriting: Bool) throws {
        let url = workspace.endpoint.url
        let isActive = url == baseURL && repository != nil
        if workspace.requiresActiveConnection && repository !== workspace.repository {
            throw ShortcutBotError.connectionChanged
        }
        guard let endpoint = savedEndpoints.first(where: { $0.url == url }),
              endpoint.mode == workspace.endpoint.mode,
              shortcutBotCache[url]?.scope == workspace.scope,
              isActive || hasToken(for: url)
        else { throw ShortcutBotError.connectionChanged }
        if forWriting && (isActive ? isCloudViewer : endpoint.mode == .cloud && endpoint.userRole == "viewer") {
            throw Self.viewerReadOnlyError
        }
    }
}
