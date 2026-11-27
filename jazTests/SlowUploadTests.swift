import Network
import Synchronization
import XCTest
@testable import jaz

/// File uploads against a real loopback server, where URLSession's own
/// timeouts apply as they do on a phone.
final class SlowUploadTests: XCTestCase {
    /// With a quarter of a second for interactive requests, a whole request
    /// is capped at half a second and an upload may stall for one.
    private let interactiveSeconds = 0.25

    func testAnUploadStillArrivingOutlastsAnInteractiveRequest() async throws {
        // More than the sockets buffer, so the phone is still sending for
        // most of the few seconds the server takes to read it.
        let size = 32 << 20
        let server = try await SlowUploadServer.start(.arrives(bytesPerSecond: 12 << 20), in: self)
        defer { server.stop() }
        let repository = RemoteSessionRepository(client: makeClient(server))
        let photo = AttachmentUpload(name: "photo.jpeg", mimeType: "image/jpeg", size: size, data: Data(count: size))

        let started = Date()
        let stored = try await repository.uploadAttachment(sessionID: "bot", attachment: photo) { _ in }

        XCTAssertEqual(stored.id, "stored")
        // Longer than an upload may stall, so its progress is what kept it.
        XCTAssertGreaterThan(Date().timeIntervalSince(started), interactiveSeconds * 4)
    }

    /// What a tile's ring draws: the share of the file the network has
    /// taken, reported while the rest is still on its way.
    func testAnUploadReportsItsBytesAsTheyLeave() async throws {
        let size = 32 << 20
        let server = try await SlowUploadServer.start(.arrives(bytesPerSecond: 12 << 20), in: self)
        defer { server.stop() }
        let repository = RemoteSessionRepository(client: makeClient(server))
        let photo = AttachmentUpload(name: "photo.jpeg", mimeType: "image/jpeg", size: size, data: Data(count: size))
        let reported = Mutex<[Double]>([])

        _ = try await repository.uploadAttachment(sessionID: "bot", attachment: photo) { fraction in
            reported.withLock { $0.append(fraction) }
        }

        let fractions = reported.withLock { $0 }
        XCTAssertEqual(fractions, fractions.sorted(), "Progress only moves forward")
        XCTAssertGreaterThan(fractions.filter { $0 > 0 && $0 < 1 }.count, 2, "Progress is reported part way, not only at the end")
        XCTAssertEqual(fractions.last, 1)
    }

    func testAnUploadTheServerNeverAnswersStillEnds() async throws {
        let server = try await SlowUploadServer.start(.neverAnswers, in: self)
        defer { server.stop() }
        let repository = RemoteSessionRepository(client: makeClient(server))
        let photo = AttachmentUpload(name: "photo.jpeg", mimeType: "image/jpeg", size: 1024, data: Data(count: 1024))

        do {
            _ = try await repository.uploadAttachment(sessionID: "bot", attachment: photo) { _ in }
            XCTFail("An unanswered upload must not finish")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .timedOut)
        }
    }

    private func makeClient(_ server: SlowUploadServer) -> APIClient {
        APIClient(baseURL: server.baseURL, token: "fixture-device-token", timeoutSeconds: interactiveSeconds)
    }
}

/// An attachment endpoint that takes a body no faster than a set rate.
private nonisolated final class SlowUploadServer: Sendable {
    nonisolated enum Pace: Sendable {
        case arrives(bytesPerSecond: Int)
        case neverAnswers
    }

    private nonisolated struct Upload: Sendable {
        var head = Data()
        var bodyBytes = 0
        var expected: Int?
        var started = DispatchTime.now()

        /// Counts what arrived, and says whether the body is whole.
        mutating func take(_ data: Data) -> Bool {
            if expected == nil {
                head.append(data)
                guard let end = head.range(of: Data("\r\n\r\n".utf8)) else { return false }
                let lines = String(decoding: head[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
                let length = lines.first { $0.lowercased().hasPrefix("content-length:") }?.split(separator: ":").last
                expected = Int(length?.trimmingCharacters(in: .whitespaces) ?? "") ?? 0
                bodyBytes = head.count - end.upperBound
                started = .now()
            } else {
                bodyBytes += data.count
            }
            return bodyBytes >= (expected ?? 0)
        }
    }

    private let listener: NWListener
    private let pace: Pace
    private let queue = DispatchQueue(label: "slow-upload-fixture")

    var baseURL: String { "http://127.0.0.1:\(listener.port?.rawValue ?? 0)" }

    private init(_ pace: Pace) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        self.pace = pace
    }

    @MainActor
    static func start(_ pace: Pace, in test: XCTestCase) async throws -> SlowUploadServer {
        let server = try SlowUploadServer(pace)
        let ready = test.expectation(description: "Loopback upload server ready")
        server.listener.stateUpdateHandler = { state in
            if case .ready = state {
                ready.fulfill()
            }
        }
        server.listener.newConnectionHandler = { connection in
            connection.start(queue: server.queue)
            server.read(connection, Upload())
        }
        server.listener.start(queue: server.queue)
        await test.fulfillment(of: [ready], timeout: 3)
        return server
    }

    func stop() {
        listener.cancel()
    }

    private func read(_ connection: NWConnection, _ upload: Upload) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 << 10) { [self] data, _, _, error in
            guard error == nil, let data, !data.isEmpty else {
                connection.cancel()
                return
            }
            var upload = upload
            let whole = upload.take(data)
            switch pace {
            case .neverAnswers:
                // Reading on keeps the connection open until the phone gives up.
                read(connection, upload)
            case .arrives where whole:
                answer(connection)
            case let .arrives(bytesPerSecond):
                let due = upload.started + .milliseconds(upload.bodyBytes * 1000 / bytesPerSecond)
                queue.asyncAfter(deadline: due) { [self] in
                    read(connection, upload)
                }
            }
        }
    }

    private func answer(_ connection: NWConnection) {
        let body = #"{"id":"stored","name":"photo.jpeg","mime_type":"image/jpeg"}"#
        let response = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
