import AuthenticationServices
import Foundation
import Observation

@MainActor
@Observable
final class ConnectionStore {
    enum Status: Equatable {
        case disconnected
        case checking
        case needsToken(baseURL: String)
        case connected
        case failed(String)
    }

    let settings: BackendSettings
    let session: URLSession?
    let browserAuth: any BrowserAuthenticating
    var status: Status = .disconnected
    var baseURL: String = ""
    var mode: ServerMode = .local
    var cloudProfile: CloudProfile?
    var capabilities: HealthResponse.Capabilities?
    var repository: (any SessionRepository)?
    private(set) var pendingConnectOrigin: String?
    var operationID = UUID()
    var savedConnectionVerification: Task<Void, Never>?
    var activeRefreshTasks: [String: Task<SessionRefreshOutcome, Never>] = [:]
    var credentialGenerations: [String: UInt64] = [:]
    var pendingKeychainRestoreTarget: String?
    @ObservationIgnored var onScopeChange: (() -> Void)?

    /// Strictly isolated cache namespace for the current server, workspace, and account.
    var cacheScopeKey: String? {
        guard !baseURL.isEmpty else {
            return nil
        }
        let endpoint = activeEndpoint
        return CacheScopeKey.make(
            mode: mode,
            baseURL: baseURL,
            orgID: cloudProfile?.orgID ?? endpoint?.orgID,
            orgName: cloudProfile?.orgName ?? endpoint?.orgName,
            userID: cloudProfile?.userID ?? endpoint?.userID,
            userEmail: cloudProfile?.email ?? endpoint?.userEmail
        )
    }

    var savedEndpoints: [SavedEndpoint] {
        settings.savedEndpoints
    }

    var cloudEndpoint: SavedEndpoint? {
        settings.cloudEndpoint
    }

    var cloudEndpoints: [SavedEndpoint] { settings.cloudEndpoints }

    var supportsPagination: Bool { !isCloud || capabilities?.pagination == true }
    var supportsSSECheckpoint: Bool { isCloud && capabilities?.sseResume == true }
    var supportsOpeningTurn: Bool { isCloud && capabilities?.createWithInitialMessage == true }
    var supportsQueueControls: Bool { !isCloud || capabilities?.queueMutations == true }
    var supportsGitChanges: Bool { isCloud && capabilities?.gitDiff == true }
    var supportsGitActions: Bool { !isCloud }
    var supportsCloudGitActions: Bool { isCloud && canWriteWorkspace && (capabilities?.gitDiff == true || capabilities?.github == true) }
    var supportsCloudEnvironments: Bool { isCloud && (capabilities?.environments == true || capabilities?.cloudEnvironments == true) }
    var supportsConnectedMachines: Bool { isCloud && (capabilities == nil || capabilities?.connectedMachines == true) }
    var supportsGitHubRepos: Bool { isCloud && (capabilities == nil || capabilities?.github == true) }
    var supportsMessageReplies: Bool { !isCloud || capabilities?.messageReplies == true }
    var supportsMessageReactions: Bool { capabilities?.messageReactions == true }
    var supportsFeed: Bool { !isCloud || capabilities?.feed == true }
    var supportsVoice: Bool { canWriteWorkspace && (!isCloud || capabilities?.voice == true) }
    var supportsServerBotContext: Bool { capabilities?.serverBotContext == true }
    var supportsPluginPages: Bool { true }
    var supportsSwarm: Bool { !isCloud || capabilities?.swarm == true }
    var supportsPluginViews: Bool { !isCloud || capabilities?.threadPluginViews == true }

    var localEndpoints: [SavedEndpoint] {
        settings.localEndpoints
    }

    var activeEndpoint: SavedEndpoint? {
        guard !baseURL.isEmpty else { return nil }
        return settings.endpoint(for: baseURL)
    }

    static let viewerReadOnlyMessage = "Viewer role is read-only."
    static let viewerReadOnlyError = APIError.http(status: 403, message: viewerReadOnlyMessage)

    var isCloud: Bool {
        mode == .cloud
    }

    var cloudRole: String? {
        guard isCloud else { return nil }
        let liveRole = cloudProfile?.role?.trimmed.lowercased().nilIfEmpty
        return liveRole ?? activeEndpoint?.userRole?.trimmed.lowercased().nilIfEmpty
    }

    var isCloudViewer: Bool {
        cloudRole == "viewer"
    }

    var canWriteWorkspace: Bool {
        !isCloudViewer
    }

    var cloudRepository: (any CloudWorkspaceRepository)? {
        repository as? any CloudWorkspaceRepository
    }

    var appLibraryRepository: (any AppLibraryRepository)? {
        repository as? any AppLibraryRepository
    }

    /// Whether the server says it has an app library. A local server does not
    /// say: it answers when its library is first read.
    var declaresAppLibrary: Bool? {
        guard isCloud, let capabilities else { return nil }
        return capabilities.apps == true || capabilities.boards == true
    }

    var supportsSpaces: Bool {
        isCloud && (capabilities == nil || capabilities?.spaces == true)
    }

    var workspaceDisplayName: String {
        if isCloud {
            if let org = cloudProfile?.orgName?.trimmed, !org.isEmpty {
                return org
            }
            if let savedOrg = activeEndpoint?.orgName?.trimmed, !savedOrg.isEmpty {
                return savedOrg
            }
        }
        if let label = activeEndpoint?.label.trimmed, !label.isEmpty {
            return label
        }
        return baseURL.isEmpty ? "Jaz" : BackendSettings.defaultLabel(for: baseURL)
    }

    init(
        settings: BackendSettings,
        session: URLSession? = nil,
        browserAuth: (any BrowserAuthenticating)? = nil
    ) {
        self.settings = settings
        self.session = session
        self.browserAuth = browserAuth ?? SystemBrowserAuthentication()
#if DEBUG
        if let debugURL = ProcessInfo.processInfo.environment["JAZ_CONNECT_URL"],
           !debugURL.trimmed.isEmpty {
            status = .checking
            Task { await connect(rawURL: debugURL) }
            return
        }
#endif
        if let saved = settings.storedBaseURL(), !saved.isEmpty {
            guard BackendSettings.isSecureConnection(saved) else {
                status = .failed("Remote connections require HTTPS")
                return
            }
            restoreSavedConnection(for: saved)
        }
    }

    private func restoreSavedConnection(for saved: String) {
        baseURL = saved
        let tokenRead = settings.tokenReadResult(for: saved)
        let refreshRead = settings.refreshTokenReadResult(for: saved)
        let token = tokenRead.value ?? ""
        let refreshToken = refreshRead.value ?? ""
        let savedEndpoint = settings.endpoint(for: saved)
        let savedMode = savedEndpoint?.mode
        mode = savedMode ?? .local
        capabilities = savedEndpoint?.capabilities
        if token.isEmpty {
            if mode == .cloud {
                if !refreshToken.isEmpty {
                    pendingKeychainRestoreTarget = nil
                    status = .checking
                } else if case .unavailable = tokenRead {
                    pendingKeychainRestoreTarget = saved
                    return
                } else if case .unavailable = refreshRead {
                    pendingKeychainRestoreTarget = saved
                    return
                } else {
                    pendingKeychainRestoreTarget = nil
                    return
                }
            } else {
                pendingKeychainRestoreTarget = nil
                status = .checking
            }
        } else {
            pendingKeychainRestoreTarget = nil
            // A saved credential lets the first requests run alongside verification.
            repository = makeRepository(baseURL: saved, token: token, mode: mode, resourceTicket: nil)
            status = .connected
        }
        let operation = operationID
        savedConnectionVerification = Task {
            await verifyStored(target: saved, token: token, mode: savedMode, operation: operation)
        }
    }

    func handleDidBecomeActive() async {
        if let pending = pendingKeychainRestoreTarget,
           status == .disconnected,
           settings.storedBaseURL() == pending {
            restoreSavedConnection(for: pending)
        }
        if status == .connected,
           mode == .cloud,
           !baseURL.isEmpty {
            let target = baseURL
            let operation = operationID
            let liveToken = (repository as? CloudSessionRepository)?.client.currentToken ?? settings.token(for: target)
            if ServerDiscovery.isTokenNearExpiry(liveToken), settings.hasRefreshToken(for: target) {
                if case let .unauthorized(message) = await refreshCloudSession(for: target, failedToken: liveToken) {
                    handleActiveSessionUnauthorized(message, for: target, operation: operation)
                    return
                }
            }
        }
        await refreshCapabilities()
    }

    func finishSavedConnectionVerification() async {
        await savedConnectionVerification?.value
    }

    func resolveCloudCapabilities() async {
        if isCloud && capabilities == nil {
            await finishSavedConnectionVerification()
        }
    }

    /// A server gains abilities when it is updated while the app stays open,
    /// and a launch that could not reach it has none to go on.
    func refreshCapabilities() async {
        await finishSavedConnectionVerification()
        let operation = operationID
        let token = mode == .cloud ? settings.token(for: baseURL) : ""
        guard status == .connected, repository != nil,
              let latest = await discoveredCapabilities(baseURL, mode: mode, token: token),
              isCurrent(operation), latest != capabilities else { return }
        applyCapabilities(latest, for: baseURL, mode: mode)
    }

    func restoredRepository() async -> (any SessionRepository)? {
        let operation = operationID
        if repository == nil {
            await finishSavedConnectionVerification()
        }
        guard isCurrent(operation) else { return nil }
        return repository
    }

    var cachedPrimaryVoiceBot: VoiceBot? {
        guard !baseURL.isEmpty else { return nil }
        return settings.cachedPrimaryVoiceBot(for: baseURL)
    }

    var cachedVoiceSettings: LiveVoiceSettings? {
        guard supportsVoice, !baseURL.isEmpty else { return nil }
        return settings.cachedVoiceSettings(for: baseURL)
    }

    func rememberVoiceSettings(_ value: LiveVoiceSettings?, from repository: any SessionRepository) {
        guard self.repository === repository, !baseURL.isEmpty else { return }
        settings.rememberVoiceSettings(value, for: baseURL)
    }

    /// Resolves Cloud capabilities if still unknown, then returns the voice backend for `repository`.
    func resolveLiveVoiceBackend(for repository: any SessionRepository) async -> Result<LiveVoiceBackend, LiveVoiceError>? {
        if repository is CloudSessionRepository {
            await resolveCloudCapabilities()
            if capabilities == nil {
                await refreshCapabilities()
            }
        }
        guard !Task.isCancelled, self.repository === repository else { return nil }
        return liveVoiceBackend(for: repository)
    }

    func liveVoiceBackend(for repository: any SessionRepository) -> Result<LiveVoiceBackend, LiveVoiceError> {
        if let local = repository as? RemoteSessionRepository {
            return .success(LiveVoiceBackend(client: local.client, endpoints: .local))
        }
        if let cloud = repository as? CloudSessionRepository {
            guard canWriteWorkspace else {
                return .failure(LiveVoiceError(Self.viewerReadOnlyMessage))
            }
            let effectiveCapabilities = cloud.capabilities ?? capabilities
            guard effectiveCapabilities?.voice == true else {
                return .failure(LiveVoiceError(
                    "Voice isn’t enabled in this Jaz Cloud workspace. Configure Codex in Settings → Agents or an OpenAI API key in Org Admin → API Keys."
                ))
            }
            return .success(LiveVoiceBackend(
                client: cloud.client,
                endpoints: .cloud(
                    sseResume: effectiveCapabilities?.sseResume == true,
                    serverBotContext: effectiveCapabilities?.serverBotContext == true
                )
            ))
        }
        return .failure(LiveVoiceError("Voice mode is unavailable on this server."))
    }

    func applyCapabilities(_ latest: HealthResponse.Capabilities?, for target: String, mode: ServerMode) {
        capabilities = latest
        (repository as? CloudSessionRepository)?.updateCapabilities(latest)
        if let latest, settings.endpoint(for: target) != nil {
            settings.upsertEndpoint(url: target, mode: mode, capabilities: latest)
        }
        if mode == .cloud && latest?.voice == false {
            settings.rememberVoiceSettings(nil, for: target)
        }
    }

    var shortcutBotCache: ShortcutBotCache { settings.shortcutBotCache }

    var connectionRevision: UUID { operationID }

    /// An empty credential denotes a verified anonymous Local connection.
    func shortcutCredential(for endpoint: SavedEndpoint) -> String? {
        guard BackendSettings.isSecureConnection(endpoint.url) else { return nil }
        let credential = settings.token(for: endpoint.url)
        if !credential.isEmpty { return credential }
        guard endpoint.mode == .local else { return nil }
        let active = baseURL == endpoint.url && mode == .local && repository != nil
        return active || shortcutBotCache[endpoint.url]?.isAnonymous == true ? "" : nil
    }

    func shortcutRepository(for endpoint: SavedEndpoint, credential: String, forCatalog: Bool) -> any SessionRepository {
        if !forCatalog, endpoint.url == baseURL, endpoint.mode == mode, let repository { return repository }
        return makeRepository(
            baseURL: endpoint.url, token: credential, mode: endpoint.mode, resourceTicket: nil, timeoutSeconds: 5
        )
    }

    func rememberPrimaryVoiceBot(_ bot: VoiceBot?, from repository: any SessionRepository) {
        guard self.repository === repository, !baseURL.isEmpty else { return }
        settings.rememberPrimaryVoiceBot(bot, for: baseURL)
    }

    func primaryBotForVoice(from repository: any SessionRepository) async throws -> VoiceBot? {
        guard self.repository === repository else { throw CancellationError() }
        if let cachedPrimaryVoiceBot { return cachedPrimaryVoiceBot }
        let bot = try await repository.primaryBot().map(VoiceBot.init)
        try Task.checkCancellation()
        guard self.repository === repository else { throw CancellationError() }
        rememberPrimaryVoiceBot(bot, from: repository)
        return bot
    }

    func hasToken(for url: String) -> Bool {
        settings.hasToken(for: url)
    }

    func renameEndpoint(url: String, label: String) {
        settings.renameEndpoint(url: url, label: label)
    }

    func queueConnectConfirmation(origin: String) {
        let normalized = BackendSettings.normalizeBaseURL(origin)
        guard !normalized.isEmpty, BackendSettings.isSecureConnection(normalized) else {
            return
        }
        pendingConnectOrigin = normalized
    }

    func takePendingConnect() -> String? {
        let pending = pendingConnectOrigin
        pendingConnectOrigin = nil
        return pending
    }

    func clearPendingConnect() {
        pendingConnectOrigin = nil
    }

    /// Returns a user-facing error, or nil after connection, token prompt, or user cancellation.
    @discardableResult
    func connect(rawURL: String, bearerToken: String? = nil, label: String? = nil) async -> String? {
        let parsed = BackendSettings.parseConnectURL(rawURL)
        let target = BackendSettings.normalizeBaseURL(parsed.url)
        let resolvedLabel = label?.trimmed.isEmpty == false ? label?.trimmed : parsed.label
        guard !target.isEmpty else { return "Enter a server URL" }
        guard BackendSettings.isSecureConnection(target) else { return "Remote connections require HTTPS" }

        let explicitToken = bearerToken?.trimmed.isEmpty == false
            ? bearerToken?.trimmed
            : (parsed.key.isEmpty ? nil : parsed.key)

        invalidateOperation()
        TeleportAuthentication.shared.allowLogin(for: target)
        let operation = operationID
        status = .checking
        baseURL = target
        repository = nil
        capabilities = nil

        let existingMode = settings.endpoint(for: target)?.mode
        let stored = settings.token(for: target)
        let storedRefresh = settings.refreshToken(for: target)
        if explicitToken == nil, (!stored.isEmpty || (existingMode == .cloud && !storedRefresh.isEmpty)) {
            let outcome = await verify(target: target, token: stored, mode: existingMode)
            guard isCurrent(operation) else { return nil }
            switch outcome {
            case let .success(verifiedMode, profile, verifiedCapabilities, effectiveToken):
                activate(
                    target: target,
                    token: effectiveToken,
                    refreshToken: existingMode == .cloud || verifiedMode == .cloud
                        ? settings.refreshToken(for: target).nilIfEmpty
                        : nil,
                    mode: verifiedMode ?? existingMode ?? .local,
                    label: resolvedLabel,
                    profile: profile,
                    capabilities: verifiedCapabilities,
                    resourceTicket: profile?.resourceTicket
                )
                return nil
            case let .failure(message, invalidToken):
                guard invalidToken else {
                    status = .failed(message)
                    return message
                }
                settings.setCredentials(token: nil, refreshToken: nil, for: target)
            }
        }

        let discovery: ServerDiscovery
        do {
            discovery = try await ServerDiscovery.fetch(from: target, session: session)
        } catch {
            guard isCurrent(operation) else { return nil }
            let message = error.localizedDescription
            status = .failed(message)
            return message
        }
        guard isCurrent(operation) else { return nil }

        switch discovery.auth {
        case .oidc:
            return await authenticateOIDC(
                target: target,
                discovery: discovery,
                label: resolvedLabel,
                operation: operation
            )
        case .bearer:
            guard let token = explicitToken else {
                status = .needsToken(baseURL: target)
                return nil
            }
            return await verifyAndActivate(
                target: target,
                token: token,
                refreshToken: nil,
                mode: discovery.mode,
                label: resolvedLabel,
                capabilities: discovery.capabilities,
                resourceTicket: nil,
                retainTokenOnTransientFailure: false,
                operation: operation
            )
        case .none:
            activate(
                target: target,
                token: "",
                refreshToken: nil,
                mode: discovery.mode,
                label: resolvedLabel,
                profile: nil,
                capabilities: discovery.capabilities,
                resourceTicket: nil
            )
            return nil
        }
    }

    @discardableResult
    func signOut(after cleanup: Task<Void, Never>? = nil) -> Task<Void, Never> {
        let current = baseURL
        let wasCloud = mode == .cloud || (!current.isEmpty && settings.endpoint(for: current)?.mode == .cloud)
        let token = current.isEmpty ? "" : settings.token(for: current)
        let refreshToken = current.isEmpty ? "" : settings.refreshToken(for: current)
        invalidateOperation()
        pendingKeychainRestoreTarget = nil
        settings.clearBaseURL()
        repository = nil
        baseURL = ""
        mode = .local
        cloudProfile = nil
        capabilities = nil
        status = .disconnected
        guard !current.isEmpty else {
            return Task {}
        }
        invalidateRefresh(for: current)
        let logoutTask = wasCloud
            ? revokeRemoteSession(target: current, token: token, refreshToken: refreshToken, after: cleanup)
            : Task {
                await cleanup?.value
            }
        TeleportAuthentication.shared.clear(for: current)
        settings.setCredentials(token: nil, refreshToken: nil, for: current)
        return logoutTask
    }

    @discardableResult
    func signOut(url: String) -> Task<Void, Never> {
        let normalized = BackendSettings.normalizeBaseURL(url)
        if normalized == baseURL {
            return signOut()
        }
        let isCloudEndpoint = settings.endpoint(for: normalized)?.mode == .cloud
        let token = settings.token(for: normalized)
        let refreshToken = settings.refreshToken(for: normalized)
        invalidateRefresh(for: normalized)
        let logoutTask = isCloudEndpoint
            ? revokeRemoteSession(target: normalized, token: token, refreshToken: refreshToken)
            : Task {}
        TeleportAuthentication.shared.clear(for: normalized)
        settings.setCredentials(token: nil, refreshToken: nil, for: normalized)
        if settings.storedBaseURL() == normalized {
            settings.clearBaseURL()
        }
        return logoutTask
    }

    func removeEndpoint(url: String) {
        let normalized = BackendSettings.normalizeBaseURL(url)
        let isActive = normalized == baseURL
        invalidateRefresh(for: normalized)
        TeleportAuthentication.shared.clear(for: normalized)
        settings.removeEndpoint(url: normalized)
        if isActive {
            invalidateOperation()
            repository = nil
            baseURL = ""
            mode = .local
            cloudProfile = nil
            capabilities = nil
            status = .disconnected
        }
    }

    func isCurrent(_ operation: UUID) -> Bool {
        operationID == operation && !Task.isCancelled
    }

    func invalidateOperation() {
        TeleportAuthentication.shared.cancel(for: baseURL)
        savedConnectionVerification?.cancel()
        savedConnectionVerification = nil
        operationID = UUID()
    }
}
