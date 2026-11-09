import Foundation

@MainActor
final class LiveVoiceClaudeRelay {
    let id: String
    private let socket: URLSessionWebSocketTask
    private let event: (String) -> Void
    private var reader: Task<Void, Never>?
    private var pending: [String: AsyncThrowingStream<LiveVoiceJSON, Error>.Continuation] = [:]
    private var closed = false

    init(client: APIClient, sessionID: String, id: String, event: @escaping (String) -> Void) throws {
        self.id = id
        self.event = event
        socket = try client.webSocketTask("/v1/sessions/\(sessionID)/voice/claude")
        socket.resume()
        reader = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                while !Task.isCancelled {
                    let message = try await socket.receive()
                    let data: Data
                    switch message {
                    case .string(let text):
                        data = Data(text.utf8)
                    case .data(let bytes):
                        data = bytes
                    @unknown default:
                        throw APIError.invalidResponse
                    }
                    guard let response = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                        throw APIError.invalidResponse
                    }
                    if response["type"] as? String == "event", let text = response["data"] as? String {
                        event(text)
                    } else if let id = response["id"] as? String, let continuation = pending.removeValue(forKey: id) {
                        if let error = response["error"] as? String {
                            continuation.finish(throwing: APIError.http(status: 502, message: error))
                        } else {
                            continuation.yield(try LiveVoiceJSON.decode(response["value"] ?? NSNull()))
                            continuation.finish()
                        }
                    }
                }
            } catch {
                close(error: error, notify: true)
            }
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
