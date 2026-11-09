import Network
import XCTest
@testable import jaz

@MainActor
final class LiveVoiceRelayTransportTests: XCTestCase {
    func testNativeRelayAuthenticatesExchangesEventsCancelsAndCloses() async throws {
        let ready = expectation(description: "Loopback voice relay ready")
        let authenticated = expectation(description: "Device credentials reached WebSocket handshake")
        let event = expectation(description: "Provider event reached native relay")
        let pending = expectation(description: "Cancellable command reached peer")
        let closed = expectation(description: "Native close released the connection")
        let queue = DispatchQueue(label: "voice-relay-fixture")
        let webSocket = NWProtocolWebSocket.Options()
        webSocket.autoReplyPing = true
        webSocket.setClientRequestHandler(queue) { _, headers in
            XCTAssertEqual(headers.first { $0.name.lowercased() == "authorization" }?.value, "Bearer fixture-device-token")
            XCTAssertEqual(headers.first { $0.name.lowercased() == "x-jaz-client-platform" }?.value, "mobile")
            authenticated.fulfill()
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
            connection.start(queue: queue)
            Self.receive(connection, pending: pending, closed: closed)
        }
        listener.start(queue: queue)
        defer { listener.cancel() }
        await fulfillment(of: [ready], timeout: 3)
        let port = try XCTUnwrap(listener.port).rawValue
        let client = APIClient(baseURL: "http://127.0.0.1:\(port)", token: "fixture-device-token")
        let relay = try LiveVoiceClaudeRelay(client: client, sessionID: "native-relay", id: "local-call") { data in
            XCTAssertEqual(data, "{\"type\":\"transcript_interim\",\"text\":\"Hello\"}")
            event.fulfill()
        }
        defer { relay.close() }
        let answer = try await relay.request(["type": "start", "options": ["sdp": "v=0\r\noffer", "context": "Thread: Native"]])
        XCTAssertEqual(answer, .string("v=0\r\nanswer"))
        await fulfillment(of: [authenticated, event], timeout: 3)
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

    private nonisolated static func receive(_ connection: NWConnection, pending: XCTestExpectation, closed: XCTestExpectation) {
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
                    pending.fulfill()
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
