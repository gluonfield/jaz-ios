import Foundation
import Observation

@MainActor
@Observable
final class ConnectionStore {
    enum Status: Equatable {
        case unpaired
        case checking
        case connected
        case failed(String)
        case pairingPending(pairingID: String, deviceID: String)
    }

    private let settings: BackendSettings
    private let identity: DeviceIdentity
    private let session: URLSession?
    private(set) var status: Status = .unpaired
    private(set) var baseURL: String = ""
    private(set) var repository: (any SessionRepository)?
    private var operationID = UUID()
    private var pollTask: Task<Void, Never>?

    init(settings: BackendSettings, identity: DeviceIdentity, session: URLSession? = nil) {
        self.settings = settings
        self.identity = identity
        self.session = session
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
            Task { await verifyStored(target: saved, token: token, operation: operation) }
        }
    }

    /// Returns a user-facing error, or nil after connection, pending approval, or cancellation.
    @discardableResult
    func connect(rawURL: String) async -> String? {
        let parsed = BackendSettings.parseConnectURL(rawURL)
        let target = BackendSettings.normalizeBaseURL(parsed.url)
        guard !target.isEmpty else { return "Enter a server URL" }
        guard BackendSettings.isSecureConnection(target) else { return "Remote connections require HTTPS" }

        invalidateOperation()
        TeleportAuthentication.shared.allowLogin(for: target)
        let operation = operationID
        status = .checking
        baseURL = target
        repository = nil

        let stored = settings.token(for: target)
        if !stored.isEmpty {
            let outcome = await verify(target: target, token: stored)
            guard isCurrent(operation) else { return nil }
            switch outcome {
            case let .success(authKind):
                await activateVerifiedToken(target: target, token: stored, authKind: authKind, operation: operation)
                return nil
            case let .failure(message, invalidToken):
                guard invalidToken else {
                    status = .failed(message)
                    return message
                }
                settings.setToken(nil, for: target)
            }
        }

        let rootKey = parsed.key.isEmpty ? nil : parsed.key
        do {
            let outcome = try await authService().register(baseURL: target, rootKey: rootKey)
            guard isCurrent(operation) else { return nil }
            switch outcome {
            case let .approved(token, _):
                return await activateToken(target: target, token: token, operation: operation)
            case let .pending(pairingID, secret, deviceID):
                status = .pairingPending(pairingID: pairingID, deviceID: deviceID)
                startPolling(target: target, pairingID: pairingID, secret: secret, operation: operation)
                return nil
            }
        } catch {
            guard isCurrent(operation) else { return nil }
            let message = error.localizedDescription
            status = .failed(message)
            return message
        }
    }

    func cancelPairing() {
        signOut()
    }

    func signOut() {
        invalidateOperation()
        TeleportAuthentication.shared.clear(for: baseURL)
        if !baseURL.isEmpty {
            settings.setToken(nil, for: baseURL)
        }
        settings.clearBaseURL()
        repository = nil
        baseURL = ""
        status = .unpaired
    }

    // MARK: - Verification and activation

    private func activateToken(target: String, token: String, operation: UUID) async -> String? {
        let outcome = await verify(target: target, token: token)
        guard isCurrent(operation) else { return nil }
        switch outcome {
        case let .failure(message, invalidToken):
            if !invalidToken {
                // Approval already issued a durable device credential. Retain it
                // so a temporary outage does not force another approval.
                settings.setToken(token, for: target)
                settings.setBaseURL(target)
            }
            status = .failed(message)
            return message
        case let .success(authKind):
            await activateVerifiedToken(target: target, token: token, authKind: authKind, operation: operation)
            return nil
        }
    }

    private func activateVerifiedToken(target: String, token: String, authKind: String?, operation: UUID) async {
        guard isCurrent(operation) else { return }
        settings.setToken(token, for: target)
        settings.setBaseURL(target)
        repository = RemoteSessionRepository(client: APIClient(baseURL: target, token: token, session: session))
        baseURL = target
        status = .connected
        if authKind == "root" {
            await migrateRootKeyToDeviceToken(target: target, rootKey: token, operation: operation)
        }
    }

    private func migrateRootKeyToDeviceToken(target: String, rootKey: String, operation: UUID) async {
        do {
            let outcome = try await authService().register(baseURL: target, rootKey: rootKey)
            guard isCurrent(operation) else { return }
            if case let .approved(token, _) = outcome {
                settings.setToken(token, for: target)
                repository = RemoteSessionRepository(client: APIClient(baseURL: target, token: token, session: session))
            }
        } catch {
            // Migration is best-effort; keep the currently verified credential.
        }
    }

    /// Only the server rejecting the credential closes the app. While it is
    /// unreachable the app stays on what it last showed, and its requests
    /// retry on their own.
    private func verifyStored(target: String, token: String, operation: UUID) async {
        let outcome = await verify(target: target, token: token)
        guard isCurrent(operation) else { return }
        switch outcome {
        case let .failure(message, invalidToken):
            guard invalidToken else { return }
            settings.setToken(nil, for: target)
            repository = nil
            status = .failed(message)
        case let .success(authKind):
            if authKind == "root" {
                await migrateRootKeyToDeviceToken(target: target, rootKey: token, operation: operation)
            }
        }
    }

    private enum VerifyOutcome {
        case success(authKind: String?)
        case failure(String, invalidToken: Bool = false)
    }

    private func verify(target: String, token: String) async -> VerifyOutcome {
        let probe = RemoteSessionRepository(client: APIClient(
            baseURL: target,
            token: token,
            session: session,
            timeoutSeconds: 10
        ))
        do {
            let health = try await probe.health()
            guard health.ok else { return .failure("Server at \(target) is unhealthy") }
            guard health.authRequired == true else { return .success(authKind: nil) }
        } catch {
            // A failed health request says nothing about whether the saved token is valid.
            return .failure(error.localizedDescription)
        }
        guard !token.trimmed.isEmpty else {
            return .failure("Pair this device with the Jaz server to continue.", invalidToken: true)
        }
        do {
            let check = try await probe.authCheck()
            return .success(authKind: check.authKind)
        } catch let error as APIError {
            if case let .http(status, _) = error, status == 401 || status == 403 {
                return .failure(error.localizedDescription, invalidToken: true)
            }
            return .failure(error.localizedDescription)
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    // MARK: - Pairing poll loop

    private func startPolling(target: String, pairingID: String, secret: String, operation: UUID) {
        let service = authService()
        pollTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            while !Task.isCancelled {
                guard let self, self.isCurrent(operation) else { return }
                do {
                    let outcome = try await service.pollPairing(baseURL: target, pairingID: pairingID, secret: secret)
                    guard self.isCurrent(operation) else { return }
                    switch outcome {
                    case .pending:
                        try? await Task.sleep(for: .seconds(2))
                    case .expired:
                        self.pollTask = nil
                        self.status = .failed("Pairing request expired. Scan a fresh QR code from your other Jaz device.")
                        return
                    case .rejected:
                        self.pollTask = nil
                        self.status = .failed("Pairing request declined. Start a new request to try again.")
                        return
                    case let .approved(token):
                        _ = await self.activateToken(target: target, token: token, operation: operation)
                        if self.isCurrent(operation) {
                            self.pollTask = nil
                        }
                        return
                    }
                } catch {
                    guard self.isCurrent(operation) else { return }
                    if case let DeviceAuthError.http(status, message) = error,
                       [400, 401, 403, 404].contains(status) {
                        self.pollTask = nil
                        self.status = .failed(message)
                        return
                    }
                    try? await Task.sleep(for: .seconds(3))
                }
            }
        }
    }

    private func authService() -> DeviceAuthService {
        DeviceAuthService(identityHeaders: identity.registrationHeaders(), session: session)
    }

    private func isCurrent(_ operation: UUID) -> Bool {
        operationID == operation && !Task.isCancelled
    }

    private func invalidateOperation() {
        TeleportAuthentication.shared.cancel(for: baseURL)
        operationID = UUID()
        pollTask?.cancel()
        pollTask = nil
    }
}
