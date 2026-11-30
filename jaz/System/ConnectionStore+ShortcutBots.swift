import Foundation

extension ConnectionStore {
    func rememberShortcutBots(_ bots: [Bot], from repository: any SessionRepository) {
        guard self.repository === repository, let endpoint = activeEndpoint,
              let credential = shortcutCredential(for: endpoint)
        else { return }
        shortcutBotCache.remember(bots, for: endpoint.url, anonymous: credential.isEmpty)
    }

    func cachedShortcutBots() -> [BotEntity] {
        var endpoints = shortcutEndpoints
        if let index = endpoints.firstIndex(where: { $0.url == baseURL }), index != 0 {
            endpoints.insert(endpoints.remove(at: index), at: 0)
        }
        return endpoints.flatMap { endpoint -> [BotEntity] in
            guard let directory = shortcutBotCache.displayDirectory(for: endpoint.url) else { return [] }
            let label = endpoint.mode == .cloud ? "Cloud" : "Local"
            return directory.entries.map { entry in
                BotEntity(
                    id: ShortcutBotID(scope: directory.scope, botID: entry.botID).identifier,
                    name: entry.name,
                    workspace: "\(label) · \(endpoint.label)",
                    image: entry.image
                )
            }
        }
    }

    /// The bot's face as the Shortcuts picker draws it.
    func shortcutBotAvatars(for destination: ShortcutBotDestination) -> [BotAvatar] {
        shortcutBotCache[destination.workspace.url]?
            .entries.first { $0.botID == destination.botID }?.avatars ?? []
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
                    // Keep cached choices if a saved workspace is offline.
                    _ = try? await self.loadShortcutBots(in: workspace, forCatalog: true)
                }
            }
        }
        return cachedShortcutBots()
    }

    func resolveShortcutBot(_ selection: BotEntity?, preferCache: Bool = false) async throws -> ShortcutBotDestination {
        let workspace: ShortcutBotWorkspace
        let botID: String?
        if let selection {
            guard let id = ShortcutBotID(selection.id),
                  let endpoint = shortcutEndpoints.first(where: { shortcutBotCache[$0.url]?.scope == id.scope })
            else { throw ShortcutBotError.botUnavailable }
            workspace = ShortcutBotWorkspace(url: endpoint.url, scope: id.scope, activeRevision: nil)
            botID = id.botID
        } else {
            guard let restored = await restoredRepository(), let endpoint = activeEndpoint else {
                try Task.checkCancellation()
                throw APIError.missingRepository
            }
            guard repository === restored,
                  let current = shortcutWorkspace(for: endpoint, activeRevision: connectionRevision)
            else { throw ShortcutBotError.connectionChanged }
            workspace = current
            botID = nil
        }

        if preferCache, let cached = try cachedDestination(in: workspace, botID: botID) {
            return cached
        }

        let bots = try await loadShortcutBots(in: workspace, forCatalog: false)
        let bot: Bot
        if let botID {
            guard let pinned = bots.first(where: { $0.id == botID }) else { throw ShortcutBotError.botUnavailable }
            bot = pinned
        } else {
            guard let primary = BotDirectory.primary(in: bots) else { throw ShortcutBotError.noPrimaryBot }
            bot = primary
        }
        return ShortcutBotDestination(name: bot.name, workspace: workspace, botID: bot.id, isGroup: bot.isGroup)
    }

    private func cachedDestination(in workspace: ShortcutBotWorkspace, botID: String?) throws -> ShortcutBotDestination? {
        _ = try shortcutAccess(to: workspace, requireWrite: true)
        guard let entries = shortcutBotCache[workspace.url]?.entries, !entries.isEmpty else { return nil }
        let entry: ShortcutBotCache.Entry?
        if let botID {
            entry = entries.first { $0.botID == botID }
        } else {
            entry = entries.first(where: \.isPrimary) ?? entries.first
        }
        guard let entry, let isGroup = entry.isGroup else { return nil }
        return ShortcutBotDestination(name: entry.name, workspace: workspace, botID: entry.botID, isGroup: isGroup)
    }

    func sendShortcutMessage(_ text: String, to destination: ShortcutBotDestination) async throws {
        let message = text.trimmed
        guard !message.isEmpty else { throw ShortcutBotError.emptyMessage }
        try Task.checkCancellation()
        let access = try shortcutAccess(to: destination.workspace, requireWrite: true)
        let repository = shortcutRepository(for: access.endpoint, credential: access.credential, forCatalog: false)
        if destination.isGroup {
            try await repository.postGroupMessage(
                groupID: destination.botID, request: GroupMessageRequest(text: message, attachmentIDs: [])
            )
        } else {
            try await repository.sendBackgroundMessage(sessionID: destination.botID, text: message)
        }
    }

    private var shortcutEndpoints: [SavedEndpoint] {
        savedEndpoints.filter { shortcutCredential(for: $0) != nil }
    }

    private func shortcutWorkspace(for endpoint: SavedEndpoint, activeRevision: UUID? = nil) -> ShortcutBotWorkspace? {
        guard let credential = shortcutCredential(for: endpoint) else { return nil }
        let scope = shortcutBotCache.scope(for: endpoint.url, anonymous: credential.isEmpty)
        return ShortcutBotWorkspace(url: endpoint.url, scope: scope, activeRevision: activeRevision)
    }

    private func loadShortcutBots(in workspace: ShortcutBotWorkspace, forCatalog: Bool) async throws -> [Bot] {
        let access = try shortcutAccess(to: workspace, requireWrite: !forCatalog)
        let repository = shortcutRepository(for: access.endpoint, credential: access.credential, forCatalog: forCatalog)
        let bots = try await repository.listBots()
        try Task.checkCancellation()
        _ = try shortcutAccess(to: workspace, requireWrite: !forCatalog)
        shortcutBotCache.remember(bots, for: workspace.url, anonymous: access.credential.isEmpty)
        return bots
    }

    private func shortcutAccess(
        to workspace: ShortcutBotWorkspace,
        requireWrite: Bool
    ) throws -> (endpoint: SavedEndpoint, credential: String) {
        let isActive = workspace.url == baseURL && repository != nil
        if let revision = workspace.activeRevision, !isActive || revision != connectionRevision {
            throw ShortcutBotError.connectionChanged
        }
        guard let endpoint = savedEndpoints.first(where: { $0.url == workspace.url }),
              let directory = shortcutBotCache[workspace.url],
              directory.scope == workspace.scope,
              let credential = shortcutCredential(for: endpoint),
              directory.isAnonymous == credential.isEmpty
        else { throw ShortcutBotError.connectionChanged }
        let role = isActive ? cloudRole : endpoint.userRole
        if requireWrite, endpoint.mode == .cloud, role == "viewer" {
            throw Self.viewerReadOnlyError
        }
        return (endpoint, credential)
    }
}
