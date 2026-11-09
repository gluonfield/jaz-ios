import Foundation

@MainActor
final class LiveVoiceClaudeRelay {
    private struct Response: Decodable {
        var id: String?
        var type: String?
        var data: String?
        var value: LiveVoiceJSON?
        var error: String?
    }

    let id: String
    private let socket: URLSessionWebSocketTask
    private let event: (String) -> Void
    private var reader: Task<Void, Never>?
    private var pending: [String: AsyncThrowingStream<LiveVoiceJSON, Error>.Continuation] = [:]
    private var closed = false

    init(client: APIClient, sessionID: String, id: String, event: @escaping (String) -> Void) async throws {
        self.id = id
        self.event = event
        socket = try await client.webSocketTask("/v1/sessions/\(sessionID)/voice/claude")
        try Task.checkCancellation()
        socket.resume()
        let socket = self.socket
        reader = Task { @MainActor [weak self] in
            do {
                while !Task.isCancelled {
                    let message = try await socket.receive()
                    if let self {
                        try receive(message)
                    } else {
                        return
                    }
                }
            } catch {
                self?.close(error: error, notify: true)
            }
        }
    }

    deinit {
        reader?.cancel()
        socket.cancel(with: .normalClosure, reason: nil)
    }

    private func receive(_ message: URLSessionWebSocketTask.Message) throws {
        let data: Data
        switch message {
        case .string(let text):
            data = Data(text.utf8)
        case .data(let bytes):
            data = bytes
        @unknown default:
            throw APIError.invalidResponse
        }
        let response = try JSONDecoder().decode(Response.self, from: data)
        if response.type == "event" {
            guard let text = response.data else { throw APIError.invalidResponse }
            event(text)
            return
        }
        guard response.type == nil, let id = response.id else { throw APIError.invalidResponse }
        guard let continuation = pending.removeValue(forKey: id) else { return }
        if let error = response.error {
            continuation.finish(throwing: APIError.http(status: 502, message: error))
        } else {
            continuation.yield(response.value ?? .null)
            continuation.finish()
        }
    }

    func request(_ command: [String: Any]) async throws -> LiveVoiceJSON {
        guard !closed else { throw URLError(.networkConnectionLost) }
        let requestID = UUID().uuidString
        let (stream, continuation) = AsyncThrowingStream<LiveVoiceJSON, Error>.makeStream()
        pending[requestID] = continuation
        let timeout = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(35))
                self?.close(error: URLError(.timedOut), notify: true)
            } catch {}
        }
        defer {
            timeout.cancel()
            pending.removeValue(forKey: requestID)?.finish()
        }
        let data = try JSONSerialization.data(withJSONObject: ["id": requestID, "command": command])
        return try await withTaskCancellationHandler {
            try await socket.send(.data(data))
            for try await value in stream {
                return value
            }
            throw CancellationError()
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.pending.removeValue(forKey: requestID)?.finish(throwing: CancellationError())
            }
        }
    }

    func close() {
        close(error: CancellationError(), notify: false)
    }

    private func close(error: Error, notify: Bool) {
        guard !closed else { return }
        closed = true
        reader?.cancel()
        socket.cancel(with: .normalClosure, reason: nil)
        for continuation in pending.values {
            continuation.finish(throwing: error)
        }
        pending.removeAll()
        if notify {
            event("{\"type\":\"jaz_disconnected\"}")
        }
    }
}
