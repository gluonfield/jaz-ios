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

    /// The root view owns this retry loop only while the server is missing.
    /// A manual login has its own user interaction and must never be replayed.
    func retryConnection() async {
        guard repository != nil || savedConnectionVerification != nil else { return }
        let operation = operationID
        await finishSavedConnectionVerification()
        // Quickly rule out an isolated request failure before showing the pill.
        if isCurrent(operation), isConnecting, let repository, repository.client.reachability.hasReceivedReply {
            _ = try? await repository.health()
        }
        var delay = 1
        while isCurrent(operation), isConnecting {
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch {
                return
            }
            guard isCurrent(operation), isConnecting else { return }
            if let repository, repository.client.reachability.hasReceivedReply {
                _ = try? await repository.health()
            } else {
                // An unfinished restore still needs its auth check, including
                // anonymous Local and Cloud with only a refresh token.
                await verifyStored(target: baseURL, token: settings.token(for: baseURL), mode: mode, operation: operation)
            }
            delay = min(delay * 2, 15)
        }
    }
}
