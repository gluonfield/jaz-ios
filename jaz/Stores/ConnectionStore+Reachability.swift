import Foundation
import Network

extension ConnectionStore {
    /// A saved login opens the cached workspace before any server responds.
    /// Keep that navigation state independent of transport availability.
    var isConnecting: Bool {
        switch status {
        case .checking: true
        case .connected: repository?.client.reachability.waitingForServer == true
        case .disconnected, .failed, .needsToken: false
        }
    }

    /// A path change can precede the next app request by an entire poll
    /// interval. Only the server itself can confirm that it is reachable.
    func monitorNetworkChanges() async {
        guard let repository else { return }
        var first = true
        for await path in NWPathMonitor() {
            guard !Task.isCancelled, self.repository === repository else { return }
            if !first || path.status == .unsatisfied {
                _ = try? await repository.health()
            }
            first = false
        }
    }

    /// A public response can confirm transport recovery without authenticating
    /// the saved session. Keep retrying that verification until it is settled.
    var recoveryID: UUID? {
        if savedConnectionVerification != nil || repository?.client.reachability.waitingForServer == true {
            return operationID
        }
        return nil
    }

    func retryConnection() async {
        guard let operation = recoveryID else { return }
        await finishSavedConnectionVerification()
        // Probe immediately after a live failure to rule out an isolated
        // request error. A launch has just attempted verification.
        var delay = savedConnectionVerification == nil ? 0 : 1
        while !Task.isCancelled, recoveryID == operation {
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, recoveryID == operation else { return }
            if savedConnectionVerification != nil {
                let token = repository?.client.currentToken ?? settings.token(for: baseURL)
                await verifyStored(target: baseURL, token: token, mode: mode, operation: operation)
            } else {
                _ = try? await repository?.health()
            }
            delay = min(15, max(1, delay * 2))
        }
    }
}
