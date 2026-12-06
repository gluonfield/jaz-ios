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

    private let settings: BackendSettings
    private let session: URLSession?
    private let browserAuth: any BrowserAuthenticating
    private(set) var status: Status = .disconnected
    private(set) var baseURL: String = ""
    private(set) var mode: ServerMode = .local
    private(set) var cloudProfile: CloudProfile?
    private(set) var capabilities: HealthResponse.Capabilities?
    private(set) var repository: (any SessionRepository)?
    private(set) var pendingConnectOrigin: String?
    private var operationID = UUID()
    private var savedConnectionVerification: Task<Void, Never>?
    private var activeRefreshTasks: [String: Task<SessionRefreshOutcome, Never>] = [:]
    private var credentialGenerations: [String: UInt64] = [:]
    private var pendingKeychainRestoreTarget: String?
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
            let liveToken = (repository as? CloudSessionRepository)?.client.currentToken ?? settings.token(for: baseURL)
            if ServerDiscovery.isTokenNearExpiry(liveToken), settings.hasRefreshToken(for: baseURL) {
                _ = await refreshCloudSession(
                    for: baseURL,
                    failedToken: liveToken,
                    operation: operationID,
                    updateActiveSessionOnUnauthorized: true
                )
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

    private func applyCapabilities(_ latest: HealthResponse.Capabilities?, for target: String, mode: ServerMode) {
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

    // MARK: - OIDC & verification

    private func revokeRemoteSession(
        target: String,
        token: String,
        refreshToken: String = "",
        after cleanup: Task<Void, Never>? = nil
    ) -> Task<Void, Never> {
        let trimmedRefresh = refreshToken.trimmed
        guard (!token.isEmpty || !trimmedRefresh.isEmpty), BackendSettings.isSecureConnection(target) else {
            return Task {}
        }
        let injectedSession = session
        let client = APIClient(baseURL: target, token: token, session: injectedSession, timeoutSeconds: 5)
        let body = trimmedRefresh.isEmpty ? nil : (try? JSONEncoder().encode(AuthLogoutRequest(refreshToken: trimmedRefresh)))
        guard let request = try? client.makeRequest(path: "/v1/auth/logout", method: "POST", body: body) else {
            if injectedSession == nil {
                client.session.finishTasksAndInvalidate()
                client.streamingSession.finishTasksAndInvalidate()
            }
            return Task {}
        }
        if injectedSession == nil {
            client.streamingSession.finishTasksAndInvalidate()
        }
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        let dataTask = client.session.dataTask(with: request) { _, _, _ in
            if injectedSession == nil {
                client.session.finishTasksAndInvalidate()
            }
            continuation.finish()
        }
        return Task {
            await cleanup?.value
            dataTask.resume()
            for await _ in stream {}
        }
    }

    private func authenticateOIDC(
        target: String,
        discovery: ServerDiscovery,
        label: String?,
        operation: UUID
    ) async -> String? {
        do {
            let state = try ServerDiscovery.generateOIDCState()
            let codeVerifier = try ServerDiscovery.generateOIDCState()
            let codeChallenge = ServerDiscovery.pkceS256Challenge(for: codeVerifier)
            let startURL = try discovery.oidcStartURL(
                baseURL: target,
                state: state,
                codeChallenge: codeChallenge
            )
            let callbackURL = try await browserAuth.authenticate(
                startURL,
                callbackURLScheme: ServerDiscovery.oidcCallbackScheme
            )
            guard isCurrent(operation) else { return nil }
            let credential = try ServerDiscovery.extractOIDCCredential(from: callbackURL, expectedState: state)
            let token: String
            var exchangedRefreshToken: String?
            var exchangedTicket: AuthResourceTicket?
            switch credential {
            case let .code(code):
                let exchanged = try await ServerDiscovery.exchangeOIDCCode(
                    code,
                    at: target,
                    codeVerifier: codeVerifier,
                    session: session
                )
                guard isCurrent(operation) else { return nil }
                token = exchanged.token.trimmed
                exchangedRefreshToken = exchanged.refreshToken?.trimmed.nilIfEmpty
                exchangedTicket = exchanged.resourceTicket
            case let .token(fragmentToken):
                token = fragmentToken
            }
            return await verifyAndActivate(
                target: target,
                token: token,
                refreshToken: exchangedRefreshToken,
                mode: discovery.mode,
                label: label,
                capabilities: discovery.capabilities,
                resourceTicket: exchangedTicket,
                retainTokenOnTransientFailure: true,
                operation: operation
            )
        } catch {
            guard isCurrent(operation) else { return nil }
            if Self.isUserCancellation(error) {
                status = .disconnected
                return nil
            }
            let message = error.localizedDescription
            status = .failed(message)
            return message
        }
    }

    private func verifyAndActivate(
        target: String,
        token: String,
        refreshToken: String?,
        mode: ServerMode,
        label: String?,
        capabilities: HealthResponse.Capabilities?,
        resourceTicket: AuthResourceTicket?,
        retainTokenOnTransientFailure: Bool,
        operation: UUID
    ) async -> String? {
        // Cloud discovery varies by Authorization (per-actor voice availability),
        // so refresh it once the OIDC token is established.
        let outcome = await verify(target: target, token: token, mode: mode, fetchCapabilities: mode == .cloud)
        guard isCurrent(operation) else { return nil }
        switch outcome {
        case let .success(verifiedMode, profile, verifiedCapabilities, effectiveToken):
            let resolvedMode = verifiedMode ?? mode
            let effectiveRefresh = resolvedMode == .cloud
                ? (refreshToken?.trimmed.nilIfEmpty ?? settings.refreshToken(for: target).nilIfEmpty)
                : nil
            activate(
                target: target,
                token: effectiveToken,
                refreshToken: effectiveRefresh,
                mode: resolvedMode,
                label: label,
                profile: profile,
                capabilities: verifiedCapabilities ?? capabilities,
                resourceTicket: profile?.resourceTicket ?? resourceTicket
            )
            return nil
        case let .failure(message, invalidToken):
            if retainTokenOnTransientFailure && !invalidToken {
                settings.setCredentials(token: token, refreshToken: refreshToken, for: target)
                settings.setBaseURL(target)
                settings.upsertEndpoint(url: target, label: label, mode: mode)
            }
            status = .failed(message)
            return message
        }
    }

    private func activate(
        target: String,
        token: String,
        refreshToken: String?,
        mode: ServerMode,
        label: String?,
        profile: CloudProfile?,
        capabilities: HealthResponse.Capabilities?,
        resourceTicket: AuthResourceTicket?
    ) {
        let previousScope = cacheScopeKey
        let orgName = profile?.orgName?.trimmed.nilIfEmpty
        let userEmail = profile?.email?.trimmed.nilIfEmpty
        let userRole = profile?.role?.trimmed.lowercased().nilIfEmpty
        let orgID = profile?.orgID?.trimmed.nilIfEmpty
        let userID = profile?.userID?.trimmed.nilIfEmpty
        let existingLabel = settings.endpoint(for: target)?.label.trimmed.nilIfEmpty
        let resolvedLabel = label?.trimmed.nilIfEmpty ?? existingLabel ?? orgName

        if !token.isEmpty || settings.hasToken(for: target) || refreshToken != nil || settings.hasRefreshToken(for: target) {
            settings.setCredentials(
                token: token.isEmpty ? nil : token,
                refreshToken: mode == .cloud ? refreshToken?.trimmed.nilIfEmpty : nil,
                for: target
            )
        }
        pendingKeychainRestoreTarget = nil
        settings.setBaseURL(target)
        settings.upsertEndpoint(
            url: target,
            label: resolvedLabel,
            mode: mode,
            lastConnectedAt: Date(),
            orgName: mode == .cloud ? orgName : nil,
            userEmail: mode == .cloud ? userEmail : nil,
            userRole: mode == .cloud ? userRole : nil,
            orgID: mode == .cloud ? orgID : nil,
            userID: mode == .cloud ? userID : nil,
            capabilities: capabilities
        )
        self.mode = mode
        self.cloudProfile = mode == .cloud ? profile : nil
        applyCapabilities(capabilities, for: target, mode: mode)
        repository = makeRepository(baseURL: target, token: token, mode: mode, resourceTicket: resourceTicket)
        baseURL = target
        status = .connected
        if cacheScopeKey != previousScope {
            onScopeChange?()
        }
    }

    private func makeRepository(
        baseURL: String,
        token: String,
        mode: ServerMode,
        resourceTicket: AuthResourceTicket?,
        timeoutSeconds: TimeInterval = 30
    ) -> any SessionRepository {
        let operation = operationID
        let normalizedTarget = BackendSettings.normalizeBaseURL(baseURL)
        let refresher: SessionTokenRefresher?
        if mode == .cloud {
            refresher = { [weak self] failedToken in
                guard let self else { return .unavailable }
                return await self.refreshCloudSession(
                    for: normalizedTarget,
                    failedToken: failedToken,
                    operation: operation,
                    updateActiveSessionOnUnauthorized: true
                )
            }
        } else {
            refresher = nil
        }
        let client = APIClient(
            baseURL: baseURL,
            token: token,
            session: session,
            timeoutSeconds: timeoutSeconds,
            sessionRefresher: refresher
        )
        switch mode {
        case .cloud:
            return CloudSessionRepository(client: client, initialTicket: resourceTicket, capabilities: capabilities)
        case .local:
            return RemoteSessionRepository(client: client)
        }
    }

    /// Single-flight Cloud refresh per origin so concurrent 401 responses never
    /// replay a rotated refresh token and trip server-side family revocation.
    func refreshCloudSession(
        for target: String,
        failedToken: String?,
        operation: UUID? = nil,
        updateActiveSessionOnUnauthorized: Bool = true
    ) async -> SessionRefreshOutcome {
        let normalized = BackendSettings.normalizeBaseURL(target)
        guard !normalized.isEmpty, BackendSettings.isSecureConnection(normalized) else {
            return .unavailable
        }
        if let failedToken, !failedToken.isEmpty {
            let stored = settings.token(for: normalized)
            if !stored.isEmpty && stored != failedToken {
                if normalized == baseURL, operation.map({ isCurrent($0) }) ?? true {
                    (repository as? CloudSessionRepository)?.client.updateToken(stored)
                }
                return .refreshed(stored)
            }
        }
        if let existingTask = activeRefreshTasks[normalized] {
            return await existingTask.value
        }
        let refreshToken = settings.refreshToken(for: normalized)
        guard !refreshToken.isEmpty else {
            return .unavailable
        }
        let expectedGeneration = credentialGenerations[normalized, default: 0]
        let session = self.session
        let task = Task<SessionRefreshOutcome, Never> { @MainActor [weak self] in
            guard let self else { return .unavailable }
            defer { self.activeRefreshTasks.removeValue(forKey: normalized) }
            do {
                let refreshed = try await ServerDiscovery.refreshCloudSession(
                    refreshToken: refreshToken,
                    at: normalized,
                    session: session
                )
                guard !Task.isCancelled,
                      self.credentialGenerations[normalized, default: 0] == expectedGeneration
                else {
                    return .unavailable
                }
                let newToken = refreshed.token.trimmed
                let nextRefresh = refreshed.refreshToken?.trimmed.nilIfEmpty ?? refreshToken
                self.settings.setCredentials(token: newToken, refreshToken: nextRefresh, for: normalized)
                if normalized == self.baseURL, operation.map({ self.isCurrent($0) }) ?? true {
                    if let cloudRepo = self.repository as? CloudSessionRepository {
                        cloudRepo.client.updateToken(newToken)
                        cloudRepo.updateResourceTicket(refreshed.resourceTicket)
                    }
                    if let user = refreshed.user {
                        var updated = user.cloudProfile(resourceTicket: refreshed.resourceTicket)
                        if updated.orgName == nil {
                            updated.orgName = self.cloudProfile?.orgName ?? self.settings.endpoint(for: normalized)?.orgName
                        }
                        self.cloudProfile = updated
                    }
                }
                return .refreshed(newToken)
            } catch let error as APIError {
                guard !Task.isCancelled,
                      self.credentialGenerations[normalized, default: 0] == expectedGeneration
                else {
                    return .unavailable
                }
                if case let .http(status, _) = error, status == 401 || status == 403 {
                    let message = error.localizedDescription
                    self.settings.setCredentials(token: nil, refreshToken: nil, for: normalized)
                    if updateActiveSessionOnUnauthorized,
                       normalized == self.baseURL,
                       operation.map({ self.isCurrent($0) }) ?? true {
                        self.repository = nil
                        self.cloudProfile = nil
                        self.capabilities = nil
                        self.status = .failed(message)
                    }
                    return .unauthorized(message)
                }
                return .transientError(error.localizedDescription)
            } catch {
                return .transientError(error.localizedDescription)
            }
        }
        activeRefreshTasks[normalized] = task
        return await task.value
    }

    private func invalidateRefresh(for target: String) {
        let normalized = BackendSettings.normalizeBaseURL(target)
        guard !normalized.isEmpty else { return }
        credentialGenerations[normalized, default: 0] &+= 1
        activeRefreshTasks.removeValue(forKey: normalized)?.cancel()
    }

    /// Only the server rejecting the credential closes the app. While it is
    /// unreachable the app stays on what it last showed, and its requests
    /// retry on their own.
    private func verifyStored(target: String, token: String, mode: ServerMode?, operation: UUID) async {
        guard isCurrent(operation) else { return }
        let outcome = await verify(target: target, token: token, mode: mode)
        guard isCurrent(operation) else { return }
        switch outcome {
        case let .success(verifiedMode, profile, verifiedCapabilities, effectiveToken):
            let previousScope = cacheScopeKey
            let resolvedMode = verifiedMode ?? mode ?? .local
            if let verifiedCapabilities {
                applyCapabilities(verifiedCapabilities, for: target, mode: resolvedMode)
            }
            if resolvedMode == .cloud {
                if let profile {
                    cloudProfile = profile
                }
                if self.mode != .cloud || !(repository is CloudSessionRepository) {
                    self.mode = .cloud
                    repository = makeRepository(
                        baseURL: target,
                        token: effectiveToken,
                        mode: .cloud,
                        resourceTicket: profile?.resourceTicket
                    )
                    status = .connected
                } else {
                    (repository as? CloudSessionRepository)?.client.updateToken(effectiveToken)
                    cloudRepository?.updateResourceTicket(profile?.resourceTicket)
                    (repository as? CloudSessionRepository)?.updateCapabilities(capabilities)
                    status = .connected
                }
            } else if repository == nil {
                repository = makeRepository(baseURL: target, token: effectiveToken, mode: .local, resourceTicket: nil)
                status = .connected
            }
            let current = settings.endpoint(for: target)
            let orgName = profile?.orgName?.trimmed.nilIfEmpty
            let userEmail = profile?.email?.trimmed.nilIfEmpty
            let userRole = profile?.role?.trimmed.lowercased().nilIfEmpty
            let orgID = profile?.orgID?.trimmed.nilIfEmpty
            let userID = profile?.userID?.trimmed.nilIfEmpty
            if current?.mode != resolvedMode ||
                (verifiedCapabilities != nil && current?.capabilities != verifiedCapabilities) ||
                (resolvedMode == .cloud && (
                    (orgName != nil && current?.orgName != orgName) ||
                    (userEmail != nil && current?.userEmail != userEmail) ||
                    (userRole != nil && current?.userRole != userRole) ||
                    (orgID != nil && current?.orgID != orgID) ||
                    (userID != nil && current?.userID != userID)
                )) {
                settings.upsertEndpoint(
                    url: target,
                    mode: resolvedMode,
                    orgName: resolvedMode == .cloud ? orgName : nil,
                    userEmail: resolvedMode == .cloud ? userEmail : nil,
                    userRole: resolvedMode == .cloud ? userRole : nil,
                    orgID: resolvedMode == .cloud ? orgID : nil,
                    userID: resolvedMode == .cloud ? userID : nil,
                    capabilities: verifiedCapabilities
                )
            }
            if cacheScopeKey != previousScope {
                onScopeChange?()
            }
        case let .failure(message, invalidToken):
            guard invalidToken || repository == nil else { return }
            if invalidToken {
                settings.setCredentials(token: nil, refreshToken: nil, for: target)
            }
            repository = nil
            cloudProfile = nil
            capabilities = nil
            status = .failed(message)
        }
    }

    private enum VerifyOutcome {
        case success(ServerMode?, profile: CloudProfile?, capabilities: HealthResponse.Capabilities?, token: String)
        case failure(String, invalidToken: Bool = false)
    }

    /// A caller that has just read the server's discovery passes its
    /// capabilities to `activate` and skips reading them again here.
    private func verify(
        target: String, token: String, mode: ServerMode?, fetchCapabilities: Bool = true
    ) async -> VerifyOutcome {
        switch mode {
        case .cloud:
            return await verifyCloud(target: target, token: token, fetchCapabilities: fetchCapabilities)
        case .local:
            return await verifyLocal(
                target: target, token: token, fetchCapabilities: fetchCapabilities, fallbackToCloudOn404: false
            )
        case nil:
            return await verifyLocal(
                target: target, token: token, fetchCapabilities: fetchCapabilities, fallbackToCloudOn404: true
            )
        }
    }

    private func verifyCloud(
        target: String,
        token: String,
        fetchCapabilities: Bool = true,
        allowRefresh: Bool = true
    ) async -> VerifyOutcome {
        let trimmedToken = token.trimmed
        if trimmedToken.isEmpty {
            if allowRefresh, settings.hasRefreshToken(for: target) {
                return await refreshAndVerifyCloud(
                    target: target,
                    failedToken: nil,
                    fetchCapabilities: fetchCapabilities,
                    fallbackError: "Sign in to Jaz Cloud to continue."
                )
            }
            return .failure("Sign in to Jaz Cloud to continue.", invalidToken: true)
        }
        let client = APIClient(baseURL: target, token: trimmedToken, session: session, timeoutSeconds: 10)
        do {
            let data = try await client.getData("/v1/auth/me", accept: "application/json")
            let profile = try? JSONDecoder().decode(CloudProfile.self, from: data)
            let capabilities = fetchCapabilities ? await discoveredCapabilities(target, mode: .cloud, token: trimmedToken) : nil
            return .success(.cloud, profile: profile, capabilities: capabilities, token: trimmedToken)
        } catch let error as APIError {
            if case let .http(status, _) = error {
                if status == 401 {
                    if allowRefresh, settings.hasRefreshToken(for: target) {
                        return await refreshAndVerifyCloud(
                            target: target,
                            failedToken: trimmedToken,
                            fetchCapabilities: fetchCapabilities,
                            fallbackError: error.localizedDescription
                        )
                    }
                    return .failure(error.localizedDescription, invalidToken: true)
                }
                if status == 403 {
                    return .failure(error.localizedDescription, invalidToken: true)
                }
                if status == 404 {
                    return await verifyCloudHealthzAndAuthCheck(
                        client: client,
                        target: target,
                        token: trimmedToken,
                        fetchCapabilities: fetchCapabilities,
                        allowRefresh: allowRefresh
                    )
                }
            }
            return .failure(error.localizedDescription)
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    private func refreshAndVerifyCloud(
        target: String,
        failedToken: String?,
        fetchCapabilities: Bool,
        fallbackError: String
    ) async -> VerifyOutcome {
        switch await refreshCloudSession(
            for: target,
            failedToken: failedToken,
            operation: nil,
            updateActiveSessionOnUnauthorized: false
        ) {
        case let .refreshed(newToken):
            return await verifyCloud(
                target: target,
                token: newToken,
                fetchCapabilities: fetchCapabilities,
                allowRefresh: false
            )
        case let .unauthorized(message):
            return .failure(message, invalidToken: true)
        case let .transientError(message):
            return .failure(message, invalidToken: false)
        case .unavailable:
            return .failure(fallbackError, invalidToken: true)
        }
    }

    /// What the server says it can do. Local and Cloud both list it in
    /// discovery; a Local server's `/health` names only a part of it.
    private func discoveredCapabilities(
        _ target: String,
        mode: ServerMode,
        token: String = ""
    ) async -> HealthResponse.Capabilities? {
        let client = APIClient(baseURL: target, token: token, session: session, timeoutSeconds: 10)
        guard let discovery: ServerDiscovery = try? await client.get("/.well-known/jaz-server"),
              discovery.ok,
              discovery.mode == mode else { return nil }
        return discovery.capabilities
    }

    private func verifyCloudHealthzAndAuthCheck(
        client: APIClient,
        target: String,
        token: String,
        fetchCapabilities: Bool,
        allowRefresh: Bool
    ) async -> VerifyOutcome {
        do {
            _ = try await client.getData("/healthz", accept: "application/json")
            let check: AuthCheckResponse = try await client.get("/v1/auth/check")
            guard check.ok else {
                return .failure("Authentication check failed.", invalidToken: true)
            }
            return .success(.cloud, profile: nil, capabilities: nil, token: token)
        } catch let error as APIError {
            if case let .http(status, _) = error {
                if status == 401, allowRefresh, settings.hasRefreshToken(for: target) {
                    return await refreshAndVerifyCloud(
                        target: target,
                        failedToken: token,
                        fetchCapabilities: fetchCapabilities,
                        fallbackError: error.localizedDescription
                    )
                }
                if status == 401 || status == 403 {
                    return .failure(error.localizedDescription, invalidToken: true)
                }
            }
            return .failure(error.localizedDescription)
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    private func verifyLocal(
        target: String, token: String, fetchCapabilities: Bool, fallbackToCloudOn404: Bool
    ) async -> VerifyOutcome {
        let probe = RemoteSessionRepository(client: APIClient(
            baseURL: target,
            token: token,
            session: session,
            timeoutSeconds: 10
        ))
        // Read beside health, so a launch still waits on one round trip.
        async let discovered = fetchCapabilities ? discoveredCapabilities(target, mode: .local) : nil
        let health: HealthResponse
        do {
            health = try await probe.health()
            guard health.ok else { return .failure("Server at \(target) is unhealthy") }
        } catch let error as APIError {
            if fallbackToCloudOn404, case .http(status: 404, _) = error {
                return await verifyCloud(target: target, token: token, fetchCapabilities: fetchCapabilities)
            }
            // A failed health request says nothing about whether the saved token is valid.
            return .failure(error.localizedDescription)
        } catch {
            return .failure(error.localizedDescription)
        }
        if health.authRequired != false {
            guard !token.trimmed.isEmpty else {
                return .failure("Enter the access token for this Jaz server.", invalidToken: true)
            }
            do {
                _ = try await probe.authCheck()
            } catch let error as APIError {
                if case let .http(status, _) = error, status == 401 || status == 403 {
                    return .failure(error.localizedDescription, invalidToken: true)
                }
                return .failure(error.localizedDescription)
            } catch {
                return .failure(error.localizedDescription)
            }
        }
        // A server from before discovery only has what its health lists.
        let capabilities = fetchCapabilities ? await discovered ?? health.capabilities : nil
        return .success(.local, profile: nil, capabilities: capabilities, token: token)
    }

    private static func isUserCancellation(_ error: Error) -> Bool {
        if error is CancellationError {
            return true
        }
        if let authError = error as? ASWebAuthenticationSessionError,
           authError.code == .canceledLogin {
            return true
        }
        return false
    }

    private func isCurrent(_ operation: UUID) -> Bool {
        operationID == operation && !Task.isCancelled
    }

    private func invalidateOperation() {
        TeleportAuthentication.shared.cancel(for: baseURL)
        savedConnectionVerification?.cancel()
        savedConnectionVerification = nil
        operationID = UUID()
    }
}
