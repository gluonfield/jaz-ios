import Foundation

/// Wave 2D Project Overview HTTP + SSE endpoints (`GET /v1/spaces/{id}/overview` and
/// `GET /v1/spaces/{id}/overview/events`), with transparent older-server fallback.
extension ProjectsAPI {
    static func isMissingOverviewRoute(_ error: Error) -> Bool {
        guard case let APIError.http(status, _) = error else {
            return false
        }
        return [404, 405, 501].contains(status)
    }

    /// Fetches the canonical Project Overview, returning `nil` when talking to an
    /// older server that does not expose `/v1/spaces/{id}/overview`.
    func overview(projectID: String) async throws -> ProjectOverview? {
        do {
            return try await client.get(Self.spacePath(projectID, "overview"))
        } catch where Self.isMissingOverviewRoute(error) {
            return nil
        }
    }

    /// Streams live named SSE events (`snapshot`, `project`, `status_canvas`, `coordinator`,
    /// `thread_updated`, `thread_removed`, `routines`, `artifacts`, `files`, `counts`, `closed`)
    /// from `GET /v1/spaces/{id}/overview/events`.
    func streamOverviewEvents(projectID: String) -> AsyncThrowingStream<ProjectOverviewSSEEvent, Error> {
        let path = Self.spacePath(projectID, "overview", "events")
        let client = self.client
        let request: URLRequest
        do {
            request = try client.makeRequest(path: path, method: "GET", body: nil, accept: "text/event-stream")
        } catch {
            return AsyncThrowingStream { continuation in
                continuation.finish(throwing: error)
            }
        }

        return AsyncThrowingStream { continuation in
            let task = Task.detached(priority: .userInitiated) {
                let decoder = JSONDecoder()
                do {
                    let (bytes, response) = try await client.eventStream(for: request)
                    guard let http = response as? HTTPURLResponse else {
                        throw APIError.invalidResponse
                    }
                    guard (200..<300).contains(http.statusCode) else {
                        var detail = "\(http.statusCode) \(HTTPURLResponse.localizedString(forStatusCode: http.statusCode))"
                        for try await line in bytes.lines {
                            if let payload = sseDataPayload(from: line), !payload.isEmpty {
                                detail = payload
                                break
                            }
                            if !line.isEmpty {
                                detail = line
                                break
                            }
                        }
                        throw APIError.http(status: http.statusCode, message: detail)
                    }

                    var parser = NamedSSEParser()
                    for try await byte in bytes {
                        if Task.isCancelled {
                            break
                        }
                        if let frame = parser.consume(byte),
                           let event = ProjectOverviewSSEEvent.decode(
                               eventName: frame.event,
                               data: Data(frame.data.utf8),
                               using: decoder
                           ) {
                            continuation.yield(event)
                        }
                    }
                    if !Task.isCancelled,
                       let trailing = parser.finish(),
                       let event = ProjectOverviewSSEEvent.decode(
                           eventName: trailing.event,
                           data: Data(trailing.data.utf8),
                           using: decoder
                       ) {
                        continuation.yield(event)
                    }
                    continuation.finish()
                } catch {
                    if Task.isCancelled {
                        continuation.finish()
                    } else {
                        await client.reachability.failed(error)
                        continuation.finish(throwing: error)
                    }
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }
}

/// Incremental WHATWG EventSource frame parser preserving `event:` names and multi-line `data:` blocks.
nonisolated struct NamedSSEParser: Sendable {
    struct Frame: Equatable, Sendable {
        var event: String
        var id: String?
        var data: String
    }

    private var lineBuffer: [UInt8] = []
    private var eventName = ""
    private var eventID: String?
    private var dataLines: [String] = []

    mutating func consume(_ byte: UInt8) -> Frame? {
        if byte == 0x0A {
            if lineBuffer.last == 0x0D {
                lineBuffer.removeLast()
            }
            let line = String(decoding: lineBuffer, as: UTF8.self)
            lineBuffer.removeAll(keepingCapacity: true)
            return processLine(line)
        }
        lineBuffer.append(byte)
        return nil
    }

    mutating func finish() -> Frame? {
        if !lineBuffer.isEmpty {
            if lineBuffer.last == 0x0D {
                lineBuffer.removeLast()
            }
            let line = String(decoding: lineBuffer, as: UTF8.self)
            lineBuffer.removeAll(keepingCapacity: false)
            if let frame = processLine(line) {
                return frame
            }
        }
        return flushFrame()
    }

    private mutating func processLine(_ line: String) -> Frame? {
        if line.isEmpty {
            return flushFrame()
        }
        if line.hasPrefix(":") {
            return nil
        }
        let field: String
        var value: String
        if let colon = line.firstIndex(of: ":") {
            field = String(line[..<colon])
            value = String(line[line.index(after: colon)...])
            if value.hasPrefix(" ") {
                value.removeFirst()
            }
        } else {
            field = line
            value = ""
        }
        switch field {
        case "event":
            eventName = value
        case "id":
            eventID = value
        case "data":
            dataLines.append(value)
        default:
            break
        }
        return nil
    }

    private mutating func flushFrame() -> Frame? {
        defer {
            eventName = ""
            eventID = nil
            dataLines.removeAll(keepingCapacity: true)
        }
        guard !dataLines.isEmpty else {
            return nil
        }
        let resolvedEvent = eventName.isEmpty ? "message" : eventName
        return Frame(event: resolvedEvent, id: eventID, data: dataLines.joined(separator: "\n"))
    }
}
