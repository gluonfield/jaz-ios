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
    private(set) var repository: (any SessionRepository)?
    private(set) var pendingConnectOrigin: String?
    private var operationID = UUID()

    var savedEndpoints: [SavedEndpoint] {
        settings.savedEndpoints
    }

    var activeEndpoint: SavedEndpoint? {
        guard !baseURL.isEmpty else { return nil }
        return settings.endpoint(for: baseURL)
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
            baseURL = saved
            let token = settings.token(for: saved)
            guard !token.isEmpty else { return }
            // The saved credential opens the app at once; verification runs
            // beside the first requests instead of in front of them.
            repository = RemoteSessionRepository(client: APIClient(baseURL: saved, token: token, session: session))
            status = .connected
            let operation = operationID
            let mode = settings.endpoint(for: saved)?.mode
            Task { await verifyStored(target: saved, token: token, mode: mode, operation: operation) }
        }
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

        let existingMode = settings.endpoint(for: target)?.mode
        let stored = settings.token(for: target)
        if explicitToken == nil, !stored.isEmpty {
            let outcome = await verify(target: target, token: stored, mode: existingMode)
            guard isCurrent(operation) else { return nil }
            switch outcome {
            case let .success(verifiedMode):
                activate(
                    target: target,
                    token: stored,
                    mode: verifiedMode ?? existingMode ?? .local,
                    label: resolvedLabel
                )
                return nil
            case let .failure(message, invalidToken):
                guard invalidToken else {
                    status = .failed(message)
                    return message
                }
                settings.setToken(nil, for: target)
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
                mode: discovery.mode,
                label: resolvedLabel,
                retainTokenOnTransientFailure: false,
                operation: operation
            )
        case .none:
            activate(target: target, token: "", mode: discovery.mode, label: resolvedLabel)
            return nil
        }
    }

    @discardableResult
    func signOut() -> Task<Void, Never> {
        let current = baseURL
        let token = current.isEmpty ? "" : settings.token(for: current)
        invalidateOperation()
        settings.clearBaseURL()
        repository = nil
        baseURL = ""
        status = .disconnected
        guard !current.isEmpty else {
            return Task {}
        }
        let logoutTask = revokeRemoteSession(target: current, token: token)
        TeleportAuthentication.shared.clear(for: current)
        settings.setToken(nil, for: current)
        return logoutTask
    }

    @discardableResult
    func signOut(url: String) -> Task<Void, Never> {
        let normalized = BackendSettings.normalizeBaseURL(url)
        if normalized == baseURL {
            return signOut()
        }
        let token = settings.token(for: normalized)
        let logoutTask = revokeRemoteSession(target: normalized, token: token)
        TeleportAuthentication.shared.clear(for: normalized)
        settings.setToken(nil, for: normalized)
        if settings.storedBaseURL() == normalized {
            settings.clearBaseURL()
        }
        return logoutTask
    }

    func removeEndpoint(url: String) {
        let normalized = BackendSettings.normalizeBaseURL(url)
        let isActive = normalized == baseURL
        TeleportAuthentication.shared.clear(for: normalized)
        settings.removeEndpoint(url: normalized)
        if isActive {
            invalidateOperation()
            repository = nil
            baseURL = ""
            status = .disconnected
        }
    }

    // MARK: - OIDC & verification

    private func revokeRemoteSession(target: String, token: String) -> Task<Void, Never> {
        guard !token.isEmpty, BackendSettings.isSecureConnection(target) else {
            return Task {}
        }
        let injectedSession = session
        let client = APIClient(baseURL: target, token: token, session: injectedSession, timeoutSeconds: 5)
        guard let request = try? client.makeRequest(path: "/v1/auth/logout", method: "POST") else {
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
        dataTask.resume()
        return Task {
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
            case let .token(fragmentToken):
                token = fragmentToken
            }
            return await verifyAndActivate(
                target: target,
                token: token,
                mode: discovery.mode,
                label: label,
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
        mode: ServerMode,
        label: String?,
        retainTokenOnTransientFailure: Bool,
        operation: UUID
    ) async -> String? {
        let outcome = await verify(target: target, token: token, mode: mode)
        guard isCurrent(operation) else { return nil }
        switch outcome {
        case let .success(verifiedMode):
            activate(target: target, token: token, mode: verifiedMode ?? mode, label: label)
            return nil
        case let .failure(message, invalidToken):
            if retainTokenOnTransientFailure && !invalidToken {
                settings.setToken(token, for: target)
                settings.setBaseURL(target)
                settings.upsertEndpoint(url: target, label: label, mode: mode)
            }
            status = .failed(message)
            return message
        }
    }

    private func activate(target: String, token: String, mode: ServerMode, label: String?) {
        settings.setToken(token.isEmpty ? nil : token, for: target)
        settings.setBaseURL(target)
        settings.upsertEndpoint(url: target, label: label, mode: mode, lastConnectedAt: Date())
        repository = RemoteSessionRepository(client: APIClient(baseURL: target, token: token, session: session))
        baseURL = target
        status = .connected
    }

    /// Only the server rejecting the credential closes the app. While it is
    /// unreachable the app stays on what it last showed, and its requests
    /// retry on their own.
    private func verifyStored(target: String, token: String, mode: ServerMode?, operation: UUID) async {
        let outcome = await verify(target: target, token: token, mode: mode)
        guard isCurrent(operation) else { return }
        switch outcome {
        case let .success(verifiedMode):
            if let verifiedMode, settings.endpoint(for: target)?.mode != verifiedMode {
                settings.upsertEndpoint(url: target, mode: verifiedMode)
            }
        case let .failure(message, invalidToken):
            guard invalidToken else { return }
            settings.setToken(nil, for: target)
            repository = nil
            status = .failed(message)
        }
    }

    private enum VerifyOutcome {
        case success(ServerMode?)
        case failure(String, invalidToken: Bool = false)
    }

    private func verify(target: String, token: String, mode: ServerMode?) async -> VerifyOutcome {
        switch mode {
        case .cloud:
            return await verifyCloud(target: target, token: token)
        case .local:
            return await verifyLocal(target: target, token: token, fallbackToCloudOn404: false)
        case nil:
            return await verifyLocal(target: target, token: token, fallbackToCloudOn404: true)
        }
    }

    private func verifyCloud(target: String, token: String) async -> VerifyOutcome {
        guard !token.trimmed.isEmpty else {
            return .failure("Sign in to Jaz Cloud to continue.", invalidToken: true)
        }
        let client = APIClient(baseURL: target, token: token, session: session, timeoutSeconds: 10)
        do {
            _ = try await client.getData("/v1/auth/me", accept: "application/json")
            return .success(.cloud)
        } catch let error as APIError {
            if case let .http(status, _) = error {
                if status == 401 || status == 403 {
                    return .failure(error.localizedDescription, invalidToken: true)
                }
                if status == 404 {
                    return await verifyCloudHealthzAndAuthCheck(client: client)
                }
            }
            return .failure(error.localizedDescription)
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    private func verifyCloudHealthzAndAuthCheck(client: APIClient) async -> VerifyOutcome {
        do {
            _ = try await client.getData("/healthz", accept: "application/json")
            let check: AuthCheckResponse = try await client.get("/v1/auth/check")
            guard check.ok else {
                return .failure("Authentication check failed.", invalidToken: true)
            }
            return .success(.cloud)
        } catch let error as APIError {
            if case let .http(status, _) = error, status == 401 || status == 403 {
                return .failure(error.localizedDescription, invalidToken: true)
            }
            return .failure(error.localizedDescription)
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    private func verifyLocal(target: String, token: String, fallbackToCloudOn404: Bool) async -> VerifyOutcome {
        let probe = RemoteSessionRepository(client: APIClient(
            baseURL: target,
            token: token,
            session: session,
            timeoutSeconds: 10
        ))
        do {
            let health = try await probe.health()
            guard health.ok else { return .failure("Server at \(target) is unhealthy") }
            guard health.authRequired != false else { return .success(.local) }
        } catch let error as APIError {
            if fallbackToCloudOn404, case .http(status: 404, _) = error {
                return await verifyCloud(target: target, token: token)
            }
            // A failed health request says nothing about whether the saved token is valid.
            return .failure(error.localizedDescription)
        } catch {
            return .failure(error.localizedDescription)
        }
        guard !token.trimmed.isEmpty else {
            return .failure("Enter the access token for this Jaz server.", invalidToken: true)
        }
        do {
            _ = try await probe.authCheck()
            return .success(.local)
        } catch let error as APIError {
            if case let .http(status, _) = error, status == 401 || status == 403 {
                return .failure(error.localizedDescription, invalidToken: true)
            }
            return .failure(error.localizedDescription)
        } catch {
            return .failure(error.localizedDescription)
        }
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
        operationID = UUID()
    }
}
