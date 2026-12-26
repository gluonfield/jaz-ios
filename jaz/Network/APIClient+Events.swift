import Foundation

extension APIClient {
    /// Opening a stream is a request. Losing an open stream is a new failure,
    /// even if another request succeeded during the time it was open.
    func eventStream<Event>(
        _ path: String,
        afterSeq: Int? = nil,
        read: @escaping @Sendable (URLSession.AsyncBytes, AsyncThrowingStream<Event, Error>.Continuation) async throws -> Void
    ) -> AsyncThrowingStream<Event, Error> {
        AsyncThrowingStream { continuation in
            let task = Task.detached(priority: .userInitiated) {
                let bytes: URLSession.AsyncBytes
                do {
                    bytes = try await self.openEventStream(path, afterSeq: afterSeq)
                } catch {
                    continuation.finish(throwing: Task.isCancelled ? nil : error)
                    return
                }
                do {
                    try await read(bytes, continuation)
                    continuation.finish()
                } catch {
                    await self.reachability.failed(error)
                    continuation.finish(throwing: Task.isCancelled ? nil : error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func streamGet<T: Decodable>(
        _ path: String,
        as type: T.Type,
        replay: SSEReplay<T>? = nil
    ) -> AsyncThrowingStream<T, Error> {
        eventStream(path, afterSeq: replay?.afterSeq) { bytes, continuation in
            let decoder = JSONDecoder()
            guard let replay else {
                for try await line in bytes.lines {
                    if Task.isCancelled { return }
                    guard let payload = sseDataPayload(from: line),
                          let event = try? decoder.decode(T.self, from: Data(payload.utf8))
                    else { continue }
                    continuation.yield(event)
                }
                return
            }

            var frame = SSEFrame()
            var lastSequence = replay.afterSeq
            for try await byte in bytes {
                if Task.isCancelled { return }
                guard let message = try frame.consume(byte) else { continue }
                if let id = message.id, id <= lastSequence { continue }
                let event = try decoder.decode(T.self, from: Data(message.data.utf8))
                guard (replay.sequence(event) ?? 0) == (message.id ?? 0) else { throw APIError.invalidResponse }
                continuation.yield(event)
                if let id = message.id { lastSequence = id }
            }
        }
    }
}
