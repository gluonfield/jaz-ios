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
    private(set) var status: Status = .unpaired
    private(set) var baseURL: String = ""
    private(set) var repository: (any SessionRepository)?

    /// In-memory only: the pairing secret returned alongside a pending pairing request.
    /// Never written to disk.
    private var pendingPairingSecret: String?
    private var pollTask: Task<Void, Never>?

    init(settings: BackendSettings, identity: DeviceIdentity) {
        self.settings = settings
        self.identity = identity
#if DEBUG
        if let debugURL = ProcessInfo.processInfo.environment["JAZ_CONNECT_URL"],
           !debugURL.trimmed.isEmpty {
            status = .checking
            Task { await connect(rawURL: debugURL) }
            return
        }
#endif
        if let saved = settings.storedBaseURL(), !saved.isEmpty {
            baseURL = saved
            status = .checking
            Task { await verifyStored() }
        }
    }

    /// Entry point called from `LaunchView`. Returns a user-facing error string, or nil on success
    /// (including the case where we successfully transitioned to `.pairingPending`).
    @discardableResult
    func connect(rawURL: String) async -> String? {
        let parsed = BackendSettings.parseConnectURL(rawURL)
        let target = BackendSettings.normalizeBaseURL(parsed.url)
        guard !target.isEmpty else { return "Enter a server URL" }

        cancelPollingTask()
        status = .checking
        baseURL = target

        // 1) If we already have a stored device token for this base URL, try it.
        let stored = settings.token(for: target)
        if !stored.isEmpty {
            if await activateToken(target: target, token: stored) == nil {
                return nil
            }
            // Stored token is invalid; wipe it and fall through to device-auth registration.
            settings.setToken(nil, for: target)
            status = .checking
        }

        // 2) Run device-auth registration.
        let rootKey = parsed.key.isEmpty ? nil : parsed.key
        let service = DeviceAuthService(identityHeaders: identity.registrationHeaders())
        do {
            let outcome = try await service.register(baseURL: target, rootKey: rootKey)
            switch outcome {
            case let .approved(token, _):
                return await activateToken(target: target, token: token)
            case let .pending(pairingID, secret, deviceID):
                pendingPairingSecret = secret
                status = .pairingPending(pairingID: pairingID, deviceID: deviceID)
                startPolling(target: target, pairingID: pairingID, secret: secret)
                return nil
            }
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            status = .failed(message)
            return message
        }
    }

    func cancelPairing() {
        cancelPollingTask()
        pendingPairingSecret = nil
        if !baseURL.isEmpty {
            settings.setToken(nil, for: baseURL)
        }
        settings.clearBaseURL()
        repository = nil
        baseURL = ""
        status = .unpaired
    }

    func signOut() {
        cancelPollingTask()
        pendingPairingSecret = nil
        if !baseURL.isEmpty {
            settings.setToken(nil, for: baseURL)
        }
        settings.clearBaseURL()
        repository = nil
        baseURL = ""
        status = .unpaired
    }

    // MARK: - Internal flow helpers

    /// Tries the given token against the target. Returns nil on success and a user-facing
    /// error string on failure. Persists the token + base URL on success, transitions
    /// to `.failed` on failure.
    @discardableResult
    private func activateToken(target: String, token: String) async -> String? {
        switch await verify(target: target, token: token) {
        case let .failure(error):
            status = .failed(error)
            return error
        case let .success(authKind):
            let client = APIClient(baseURL: target, token: token)
            let remote = RemoteSessionRepository(client: client)
            settings.setToken(token, for: target)
            settings.setBaseURL(target)
            repository = remote
            baseURL = target
            status = .connected
            // If the server says we authenticated via the root key, silently
            // upgrade to a real device token so we don't lose access when another
            // device pairs in the future.
            if authKind == "root" {
                await migrateRootKeyToDeviceToken(target: target, rootKey: token)
            }
            return nil
        }
    }

    private func migrateRootKeyToDeviceToken(target: String, rootKey: String) async {
        let service = DeviceAuthService(identityHeaders: identity.registrationHeaders())
        do {
            let outcome = try await service.register(baseURL: target, rootKey: rootKey)
            if case let .approved(token, _) = outcome {
                settings.setToken(token, for: target)
                let client = APIClient(baseURL: target, token: token)
                repository = RemoteSessionRepository(client: client)
            }
            // `.pending` would require user approval; leave the root key in place
            // until the user explicitly re-pairs.
        } catch {
            // Migration is best-effort; root key still works until another device joins.
        }
    }

    private func verifyStored() async {
        let target = baseURL
        let token = settings.token(for: target)
        if token.isEmpty {
            status = .unpaired
            return
        }
        switch await verify(target: target, token: token) {
        case let .failure(error):
            // Stored token rejected. Likely revoked or a stale root key on a backend
            // that now requires device auth. Wipe and force re-pair.
            settings.setToken(nil, for: target)
            repository = nil
            status = .failed(error)
        case let .success(authKind):
            let client = APIClient(baseURL: target, token: token)
            repository = RemoteSessionRepository(client: client)
            status = .connected
            if authKind == "root" {
                await migrateRootKeyToDeviceToken(target: target, rootKey: token)
            }
        }
    }

    private enum VerifyOutcome {
        case success(authKind: String?)
        case failure(String)
    }

    /// Fast pre-flight check against a target server. Uses a short timeout and does
    /// not wait for connectivity, so a wrong or unreachable URL fails quickly instead
    /// of hanging the launch screen for minutes.
    private func verify(target: String, token: String) async -> VerifyOutcome {
        let probeClient = APIClient(
            baseURL: target,
            token: token,
            timeoutSeconds: 10,
            waitsForConnectivity: false
        )
        let probe = RemoteSessionRepository(client: probeClient)
        do {
            let health = try await probe.health()
            guard health.ok else { return .failure("Server at \(target) is unhealthy") }
            guard health.authRequired == true else { return .success(authKind: nil) }
            guard !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .failure("Pair this device with the Jaz server to continue.")
            }
            let check = try await probe.authCheck()
            return .success(authKind: check.authKind)
        } catch let error as APIError {
            return .failure(error.localizedDescription)
        } catch {
            return .failure("No Jaz server responded at \(target)")
        }
    }

    // MARK: - Pairing poll loop

    private func startPolling(target: String, pairingID: String, secret: String) {
        cancelPollingTask()
        let service = DeviceAuthService(identityHeaders: identity.registrationHeaders())
        pollTask = Task { @MainActor [weak self] in
            // Small initial delay so the server commits the pairing row before we poll.
            try? await Task.sleep(for: .seconds(1))
            while !Task.isCancelled {
                guard let self else { return }
                // Bail out if the user moved us off this state (cancel/signOut).
                if case .pairingPending = self.status {} else { return }
                do {
                    let outcome = try await service.pollPairing(
                        baseURL: target,
                        pairingID: pairingID,
                        secret: secret
                    )
                    switch outcome {
                    case .pending:
                        try? await Task.sleep(for: .seconds(2))
                        continue
                    case .expired:
                        self.pendingPairingSecret = nil
                        self.pollTask = nil
                        self.status = .failed("Pairing request expired. Scan a fresh QR code from your other Jaz device.")
                        return
                    case let .approved(token):
                        self.pendingPairingSecret = nil
                        self.pollTask = nil
                        _ = await self.activateToken(target: target, token: token)
                        return
                    }
                } catch is CancellationError {
                    return
                } catch {
                    // Transient network failure — back off and try again.
                    try? await Task.sleep(for: .seconds(3))
                    continue
                }
            }
        }
    }

    private func cancelPollingTask() {
        pollTask?.cancel()
        pollTask = nil
    }
}
