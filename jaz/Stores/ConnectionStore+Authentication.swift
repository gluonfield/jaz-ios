import AuthenticationServices
import Foundation

extension ConnectionStore {
    enum VerifyOutcome {
        case success(ServerMode?, profile: CloudProfile?, capabilities: HealthResponse.Capabilities?, token: String)
        case failure(String, invalidToken: Bool = false)
    }

    // MARK: - OIDC & Remote Logout

    func revokeRemoteSession(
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

    func authenticateOIDC(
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

    func verifyAndActivate(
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

    func activate(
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

    func makeRepository(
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
                let outcome = await self.refreshCloudSession(for: normalizedTarget, failedToken: failedToken)
                if case let .unauthorized(message) = outcome {
                    self.handleActiveSessionUnauthorized(message, for: normalizedTarget, operation: operation)
                }
                return outcome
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
            return RemoteSessionRepository(client: client, capabilities: capabilities)
        }
    }

    // MARK: - Single-Flight Cloud Refresh

    /// Single-flight Cloud refresh per origin so concurrent 401 responses never
    /// replay a rotated refresh token and trip server-side family revocation.
    func refreshCloudSession(for target: String, failedToken: String?) async -> SessionRefreshOutcome {
        let normalized = BackendSettings.normalizeBaseURL(target)
        guard !normalized.isEmpty, BackendSettings.isSecureConnection(normalized) else {
            return .unavailable
        }
        if let failedToken, !failedToken.isEmpty {
            let stored = settings.token(for: normalized)
            if !stored.isEmpty && stored != failedToken {
                if normalized == baseURL {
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
                self.settings.rotateCredentials(token: newToken, refreshToken: nextRefresh, for: normalized)
                if normalized == self.baseURL {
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
                    self.settings.setCredentials(token: nil, refreshToken: nil, for: normalized)
                    return .unauthorized(error.localizedDescription)
                }
                return .transientError(error.localizedDescription)
            } catch {
                return .transientError(error.localizedDescription)
            }
        }
        activeRefreshTasks[normalized] = task
        return await task.value
    }

    func handleActiveSessionUnauthorized(_ message: String, for target: String, operation: UUID) {
        let normalized = BackendSettings.normalizeBaseURL(target)
        guard normalized == baseURL, isCurrent(operation) else { return }
        repository = nil
        cloudProfile = nil
        capabilities = nil
        status = .failed(message)
    }

    func invalidateRefresh(for target: String) {
        let normalized = BackendSettings.normalizeBaseURL(target)
        guard !normalized.isEmpty else { return }
        credentialGenerations[normalized, default: 0] &+= 1
        activeRefreshTasks.removeValue(forKey: normalized)?.cancel()
    }

    // MARK: - Verification

    /// Only the server rejecting the credential closes the app. While it is
    /// unreachable the app stays on what it last showed, and its requests
    /// retry on their own.
    func verifyStored(target: String, token: String, mode: ServerMode?, operation: UUID) async {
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
            repository?.client.reachability.receivedReply()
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
            guard invalidToken else { return }
            settings.setCredentials(token: nil, refreshToken: nil, for: target)
            repository = nil
            cloudProfile = nil
            capabilities = nil
            status = .failed(message)
        }
    }

    /// A caller that has just read the server's discovery passes its
    /// capabilities to `activate` and skips reading them again here.
    func verify(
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

    func discoveredCapabilities(
        _ target: String,
        mode: ServerMode,
        token: String = "",
        reachability: ServerReachability? = nil
    ) async -> HealthResponse.Capabilities? {
        let client = APIClient(
            baseURL: target, token: token, session: session, timeoutSeconds: 10, reachability: reachability
        )
        guard let discovery: ServerDiscovery = try? await client.get("/.well-known/jaz-server"),
              discovery.ok,
              discovery.mode == mode else { return nil }
        return discovery.capabilities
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
        switch await refreshCloudSession(for: target, failedToken: failedToken) {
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

    static func isUserCancellation(_ error: Error) -> Bool {
        if error is CancellationError {
            return true
        }
        if let authError = error as? ASWebAuthenticationSessionError,
           authError.code == .canceledLogin {
            return true
        }
        return false
    }
}
