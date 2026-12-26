import Foundation
import Observation

extension URLError {
    nonisolated var isConnectionFailure: Bool {
        switch code {
        case .timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost,
             .cannotFindHost, .dnsLookupFailed, .secureConnectionFailed, .dataNotAllowed:
            true
        default:
            false
        }
    }
}

/// Each client tracks only its own server. Requests from a previous workspace
/// or a shortcut cannot change the active workspace's indicator.
@MainActor
@Observable
final class ServerReachability {
    private(set) var waitingForServer = false
    @ObservationIgnored private var lastReply: ContinuousClock.Instant?

    func beginRestoring() {
        waitingForServer = true
    }

    func receivedReply() {
        guard !Task.isCancelled else { return }
        lastReply = .now
        waitingForServer = false
    }

    /// A slow request can time out after another request has already recovered.
    private func lostConnection(since started: ContinuousClock.Instant) {
        guard !Task.isCancelled else { return }
        if let lastReply, lastReply > started { return }
        waitingForServer = true
    }

    func failed(_ error: Error, since started: ContinuousClock.Instant = .now) {
        guard let error = error as? URLError, error.isConnectionFailure else { return }
        lostConnection(since: started)
    }

    /// Check HTTP once, before the caller decodes the body or interprets a
    /// raw status. A rejected credential or unsupported route is not an outage.
    func observe<Body>(
        _ send: () async throws -> (Body, URLResponse)
    ) async throws -> (Body, HTTPURLResponse) {
        let started = ContinuousClock.now
        do {
            let (body, response) = try await send()
            guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
            switch http.statusCode {
            case 200..<300, 304: receivedReply()
            case 502, 503, 504: lostConnection(since: started)
            default: break
            }
            return (body, http)
        } catch {
            failed(error, since: started)
            throw error
        }
    }
}
