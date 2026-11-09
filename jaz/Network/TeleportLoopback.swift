import Foundation
import Network

@MainActor
final class TeleportLoopback {
    private let listener: NWListener
    private let envelope = TeleportBrowserEnvelope()
    private let state = UUID().uuidString
    private var ready: CheckedContinuation<URL, Error>?
    private(set) var assertion: Data?
    private var connections: [NWConnection] = []
    private var timeout: Task<Void, Never>?

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws -> URL {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                ready = continuation
                listener.stateUpdateHandler = { [weak self] state in
                    Task { @MainActor in self?.changed(state) }
                }
                listener.newConnectionHandler = { [weak self] connection in
                    Task { @MainActor in self?.accept(connection) }
                }
                listener.start(queue: .main)
                timeout = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(180))
                    if !Task.isCancelled { self?.stop() }
                }
            }
        } onCancel: {
            Task { @MainActor in self.stop() }
        }
    }

    func stop() {
        timeout?.cancel()
        timeout = nil
        listener.cancel()
        for connection in connections { connection.cancel() }
        connections.removeAll()
        let pending = ready
        ready = nil
        pending?.resume(throwing: CancellationError())
    }

    func verify(_ callback: URL) throws -> Data {
        let expected = URL(string: "jaz://teleport/callback?state=" + state)!
        guard callback == expected, let assertion else { throw TeleportDirectLogin.Failure.invalidResponse }
        return assertion
    }

    private func changed(_ state: NWListener.State) {
        switch state {
        case .ready:
            guard let port = listener.port else { return }
            let callback = URL(string: "http://127.0.0.1:\(port.rawValue)/callback?secret_key=" + envelope.secret)!
            let pending = ready
            ready = nil
            pending?.resume(returning: callback)
        case .failed(let error):
            let pending = ready
            ready = nil
            pending?.resume(throwing: error)
            stop()
        default: break
        }
    }

    private func accept(_ connection: NWConnection) {
        guard connections.count < 8 else { connection.cancel(); return }
        connections.append(connection)
        connection.start(queue: .main)
        read(connection, buffer: Data())
    }

    private func read(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, complete, error in
            Task { @MainActor in
                guard let self else { connection.cancel(); return }
                var buffer = buffer
                buffer.append(data ?? Data())
                if buffer.count > 65_536 || error != nil { self.close(connection); return }
                if buffer.range(of: Data("\r\n\r\n".utf8)) != nil {
                    self.respond(connection, request: buffer)
                } else if complete { self.close(connection) }
                else { self.read(connection, buffer: buffer) }
            }
        }
    }

    private func respond(_ connection: NWConnection, request: Data) {
        var response = "HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        if assertion == nil, let text = String(data: request, encoding: .utf8),
           let line = text.components(separatedBy: "\r\n").first {
            let parts = line.split(separator: " ")
            if parts.count == 3, parts[0] == "GET", parts[1].hasPrefix("/callback?"),
               let url = URLComponents(string: "http://127.0.0.1" + parts[1]), url.path == "/callback",
               let items = url.queryItems, items.count == 1, items[0].name == "response",
               let value = items[0].value, let assertion = try? envelope.assertion(from: value) {
                self.assertion = assertion
                response = "HTTP/1.1 302 Found\r\nLocation: jaz://teleport/callback?state=\(state)\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            }
        }
        connection.send(content: Data(response.utf8), completion: .contentProcessed { [weak self] _ in
            Task { @MainActor in self?.close(connection) }
        })
    }

    private func close(_ connection: NWConnection) {
        connection.cancel()
        connections.removeAll { $0 === connection }
    }
}
