import Network
import Synchronization
import XCTest
@testable import jaz

@MainActor
final class LiveVoiceRelayTransportTests: XCTestCase {
    func testNativeRelayAuthenticatesExchangesEventsCancelsAndCloses() async throws {
        let event = expectation(description: "Provider event reached native relay")
        let pending = expectation(description: "Cancellable command reached peer")
        let closed = expectation(description: "Native close released the connection")
        let listener = try await makeListener(pending: pending, closed: closed)
        defer { listener.cancel() }
        let port = try XCTUnwrap(listener.port).rawValue
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [VoiceHealthURLProtocol.self]
        let client = APIClient(baseURL: "http://127.0.0.1:\(port)", token: "fixture-device-token", session: URLSession(configuration: configuration))
        let relay = LiveVoiceClaudeRelay(socket: try await client.webSocketTask("/v1/sessions/native-relay/voice/claude"), id: "local-call") { data in
            XCTAssertEqual(data, "{\"type\":\"transcript_interim\",\"text\":\"Hello\"}")
            event.fulfill()
        }
        defer { relay.close() }
        let answer = try await relay.request(["type": "start", "options": ["sdp": "v=0\r\noffer", "context": "Thread: Native"]])
        XCTAssertEqual(answer, .string("v=0\r\nanswer"))
        await fulfillment(of: [event], timeout: 3)
        let acknowledged = try await relay.request(["type": "send", "data": "observation"])
        XCTAssertEqual(acknowledged, .null)
        let waiting = Task { try await relay.request(["type": "send", "data": "hold"]) }
        await fulfillment(of: [pending], timeout: 3)
        waiting.cancel()
        do {
            _ = try await waiting.value
            XCTFail("A cancelled native command must not wait for a reply")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        let stopped = try await relay.request(["type": "close"])
        XCTAssertEqual(stopped, .null)
        relay.close()
        await fulfillment(of: [closed], timeout: 3)
    }

    func testMalformedRelayErrorCannotBecomeSuccessfulNullReply() async throws {
        let disconnected = expectation(description: "Malformed relay closes with a disconnect event")
        let closed = expectation(description: "Malformed relay releases its socket")
        let listener = try await makeListener(closed: closed)
        defer { listener.cancel() }
        let port = try XCTUnwrap(listener.port).rawValue
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [VoiceHealthURLProtocol.self]
        let client = APIClient(baseURL: "http://127.0.0.1:\(port)", token: "fixture-device-token", session: URLSession(configuration: configuration))
        let relay = LiveVoiceClaudeRelay(socket: try await client.webSocketTask("/v1/sessions/native-relay/voice/claude"), id: "bad-reply") { data in
            XCTAssertEqual(data, "{\"type\":\"jaz_disconnected\"}")
            disconnected.fulfill()
        }
        defer { relay.close() }
        do {
            _ = try await relay.request(["type": "send", "data": "malformed"])
            XCTFail("A malformed error must not be accepted as a null success")
        } catch {
            XCTAssertTrue(error is DecodingError)
        }
        await fulfillment(of: [disconnected, closed], timeout: 3)
    }

    func testDroppingRelayReleasesItsReaderAndSocket() async throws {
        let closed = expectation(description: "Releasing the relay closes its socket")
        let listener = try await makeListener(closed: closed)
        defer { listener.cancel() }
        let port = try XCTUnwrap(listener.port).rawValue
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [VoiceHealthURLProtocol.self]
        let client = APIClient(baseURL: "http://127.0.0.1:\(port)", token: "fixture-device-token", session: URLSession(configuration: configuration))
        weak var released: LiveVoiceClaudeRelay?
        do {
            let relay = LiveVoiceClaudeRelay(socket: try await client.webSocketTask("/v1/sessions/native-relay/voice/claude"), id: "released-call") { _ in }
            released = relay
            _ = try await relay.request(["type": "send", "data": "observation"])
        }
        for _ in 0..<30 where released != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(released, "A reader suspended on WebSocket input must not retain the relay")
        await fulfillment(of: [closed], timeout: 3)
    }

    func testClaudeSignalingSkipsRedundantConnectAndHealthPreflightAndHandlesCancellation() async throws {
        let connected = expectation(description: "Claude relay opened directly without /health or /v1/voice/connect")
        let closed = expectation(description: "Claude relay closed cleanly on end")
        let listener = try await makeListener(onConnect: { connected.fulfill() }, closed: closed)
        defer { listener.cancel() }
        let port = try XCTUnwrap(listener.port).rawValue
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [VoiceHealthURLProtocol.self]
        VoiceHealthURLProtocol.beforeHealth = {
            XCTFail("Claude signaling should skip the redundant /health preflight")
        }
        defer { VoiceHealthURLProtocol.beforeHealth = nil }
        let client = APIClient(baseURL: "http://127.0.0.1:\(port)", token: "fixture-device-token", session: URLSession(configuration: configuration))
        let peer = StubVoicePeerTransport()
        peer.autoStartOnAnswer = false
        var events: [LiveVoiceEvent] = []
        let signaling = ClaudeVoiceSignaling(peer: peer, client: client, onEvent: { events.append($0) }, trace: { _, _ in })

        try await signaling.start(sessionID: "native-relay", sdp: "v=0\r\noffer", context: "Thread: Native")
        await fulfillment(of: [connected], timeout: 3)
        XCTAssertEqual(peer.receivedAnswers, ["v=0\r\nanswer"])
        XCTAssertTrue(events.contains(.ready))
        for _ in 0..<50 where !events.contains(where: { if case .transcript = $0 { return true }; return false }) {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(events.contains(.transcript(role: "user", text: "Hello", at: nil, turnBased: false, replace: true, userTurnID: nil)))

        signaling.end()
        await fulfillment(of: [closed], timeout: 3)
    }

    func testDisposingClaudeSignalingDuringStartCancelsPromptly() async throws {
        let closed = expectation(description: "Disposed Claude signaling releases its socket")
        let listener = try await makeListener(closed: closed)
        defer { listener.cancel() }
        let port = try XCTUnwrap(listener.port).rawValue
        let client = APIClient(baseURL: "http://127.0.0.1:\(port)", token: "fixture-device-token")
        let peer = StubVoicePeerTransport()
        peer.autoStartOnAnswer = false
        let signaling = ClaudeVoiceSignaling(peer: peer, client: client, onEvent: { _ in }, trace: { _, _ in })
        try await signaling.start(sessionID: "native-relay", sdp: "v=0\r\noffer", context: "Thread: Native")
        signaling.dispose()
        await fulfillment(of: [closed], timeout: 3)
    }

    private func makeListener(pending: XCTestExpectation? = nil, onConnect: (@Sendable () -> Void)? = nil, closed: XCTestExpectation) async throws -> NWListener {
        let ready = expectation(description: "Loopback voice relay ready")
        let queue = DispatchQueue(label: "voice-relay-fixture")
        let webSocket = NWProtocolWebSocket.Options()
        webSocket.autoReplyPing = true
        webSocket.setClientRequestHandler(queue) { _, headers in
            XCTAssertEqual(headers.first { $0.name.lowercased() == "authorization" }?.value, "Bearer fixture-device-token")
            XCTAssertEqual(headers.first { $0.name.lowercased() == "x-jaz-client-platform" }?.value, "mobile")
            return NWProtocolWebSocket.Response(status: .accept, subprotocol: nil)
        }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        parameters.defaultProtocolStack.applicationProtocols.insert(webSocket, at: 0)
        let listener = try NWListener(using: parameters)
        listener.stateUpdateHandler = { state in
            if case .ready = state {
                ready.fulfill()
            }
        }
        listener.newConnectionHandler = { connection in
            onConnect?()
            connection.start(queue: queue)
            Self.receive(connection, pending: pending, closed: closed)
        }
        listener.start(queue: queue)
        await fulfillment(of: [ready], timeout: 3)
        return listener
    }

    private nonisolated static func receive(_ connection: NWConnection, pending: XCTestExpectation?, closed: XCTestExpectation) {
        connection.receiveMessage { data, context, _, error in
            let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            if error != nil || metadata?.opcode == .close {
                closed.fulfill()
                connection.cancel()
                return
            }
            do {
                let bytes = try XCTUnwrap(data)
                let request = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
                let id = try XCTUnwrap(request["id"] as? String)
                let command = try XCTUnwrap(request["command"] as? [String: Any])
                if command["data"] as? String == "hold" {
                    pending?.fulfill()
                } else if command["data"] as? String == "malformed" {
                    try send(connection, ["id": id, "error": ["message": "wrong error shape"]])
                } else {
                    let value: Any = command["type"] as? String == "start" ? "v=0\r\nanswer" : NSNull()
                    try send(connection, ["id": id, "value": value])
                    if command["type"] as? String == "start" {
                        let options = command["options"] as? [String: String]
                        XCTAssertEqual(options, ["sdp": "v=0\r\noffer", "context": "Thread: Native"])
                        try send(connection, ["type": "event", "data": "{\"type\":\"transcript_interim\",\"text\":\"Hello\"}"])
                    }
                }
                receive(connection, pending: pending, closed: closed)
            } catch {
                XCTFail("Invalid native relay request: \(error)")
                connection.cancel()
            }
        }
    }

    private nonisolated static func send(_ connection: NWConnection, _ value: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: value)
        let context = NWConnection.ContentContext(identifier: "voice-response", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
        connection.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { error in
            XCTAssertNil(error)
        })
    }
}

/// Only the HTTP health preflight is stubbed; WebSocket traffic uses the real loopback listener.
private final class VoiceHealthURLProtocol: StubBackendURLProtocol, @unchecked Sendable {
    @MainActor static var beforeHealth: (() async -> Void)?

    @MainActor override class func response(to request: URLRequest) async throws -> (Int, Data) {
        await beforeHealth?()
        return try await super.response(to: request)
    }

    nonisolated override class func canInit(with request: URLRequest) -> Bool {
        request.url?.scheme == "http" && request.url?.host == "127.0.0.1" && request.url?.path == "/health"
    }
}
