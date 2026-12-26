import Foundation
import Observation

/// Each client tracks only its own server. Requests from a previous workspace
/// or a shortcut cannot change the active workspace's indicator.
@MainActor
@Observable
final class ServerReachability {
    private(set) var waitingForServer = false
    @ObservationIgnored private var lastReply: ContinuousClock.Instant?

    var hasReceivedReply: Bool { lastReply != nil }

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
        guard let error = error as? URLError, [
            .timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost,
            .cannotFindHost, .dnsLookupFailed, .secureConnectionFailed, .dataNotAllowed
        ].contains(error.code) else { return }
        lostConnection(since: started)
    }

    func received(_ response: URLResponse, since started: ContinuousClock.Instant) {
        guard let http = response as? HTTPURLResponse else { return }
        switch http.statusCode {
        case 200..<300, 304: receivedReply()
        case 502, 503, 504: lostConnection(since: started)
        default: break
        }
    }

    /// Observe the transport before decoding. An unsupported endpoint, rejected
    /// credential or malformed payload is not a lost connection.
    func observe<Body>(
        _ send: () async throws -> (Body, URLResponse)
    ) async rethrows -> (Body, URLResponse) {
        let started = ContinuousClock.now
        do {
            let result = try await send()
            received(result.1, since: started)
            return result
        } catch {
            failed(error, since: started)
            throw error
        }
    }
}
