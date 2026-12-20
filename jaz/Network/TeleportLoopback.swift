import Foundation

@MainActor
final class TeleportLoopback {
    private lazy var server = LoopbackServer { [weak self] target in
        self?.respond(to: target) ?? .badRequest
    }
    private let envelope = TeleportBrowserEnvelope()
    private let state = UUID().uuidString
    private(set) var assertion: Data?
    private var timeout: Task<Void, Never>?

    func start() async throws -> URL {
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(180))
            if !Task.isCancelled { self?.stop() }
        }
        let port = try await server.start()
        return URL(string: "http://127.0.0.1:\(port)/callback?secret_key=" + envelope.secret)!
    }

    func stop() {
        timeout?.cancel()
        timeout = nil
        server.stop()
    }

    func verify(_ callback: URL) throws -> Data {
        let expected = URL(string: "jaz://teleport/callback?state=" + state)!
        guard callback == expected, let assertion else { throw TeleportDirectLogin.Failure.invalidResponse }
        return assertion
    }

    private func respond(to target: String) -> LoopbackServer.Response {
        guard assertion == nil, target.hasPrefix("/callback?"),
              let items = URLComponents(string: target)?.queryItems, items.count == 1, items[0].name == "response",
              let value = items[0].value, let assertion = try? envelope.assertion(from: value)
        else { return .badRequest }
        self.assertion = assertion
        return .init(status: 302, headers: ["Location": "jaz://teleport/callback?state=\(state)"])
    }
}
