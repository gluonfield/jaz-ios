import XCTest
@testable import jaz

/// Sending through the real stream coordinator over a stubbed backend that
/// holds each send's stream, and on request each reload, until the test lets
/// it go.
@MainActor
final class StreamCoordinatorTests: XCTestCase {
    private struct TimedOut: Error {}

    private var transport: URLSession!
    private var connection: ConnectionStore!
    private var sessions: SessionStore!
    private var streams: StreamCoordinator!
    /// Each send's stream, waiting to be let go, in the order sent.
    private var openStreams: [CheckedContinuation<Void, Never>] = []
    private var holdsReloads = false
    private var heldReloads: [CheckedContinuation<Void, Never>] = []
    private var heldCancels: [CheckedContinuation<Void, Never>] = []
    private var reloads: [String] = []
    /// Each fetch of a thread's own record, and the agent it reports.
    private var records: [String] = []
    private var recordAgent = "claude"
    /// How many "session" events the first event stream carries; later
    /// streams stay open until the test ends.
    private var sessionEvents = 0
    private var heldEventStreams: [CheckedContinuation<Void, Never>] = []

    override func setUp() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        transport = URLSession(configuration: configuration)
        StubBackendURLProtocol.handler = { [unowned self] request in
            try await self.respond(to: request)
        }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "StreamCoordinatorTests.\(UUID().uuidString)"))
        connection = ConnectionStore(settings: BackendSettings(defaults: defaults), identity: DeviceIdentity(), session: transport)
        let error = await connection.connect(rawURL: "https://\(UUID().uuidString.lowercased()).streams.invalid/#/connect?key=test-root")
        XCTAssertNil(error)
        sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
        streams = StreamCoordinator(connection: connection, sessionStore: sessions, toastStore: ToastStore())
    }

    override func tearDown() async throws {
        for waiting in openStreams + heldReloads + heldCancels + heldEventStreams {
            waiting.resume()
        }
        heldEventStreams = []
        openStreams = []
        heldReloads = []
        heldCancels = []
        streams.clear()
        connection.signOut()
        transport.invalidateAndCancel()
        StubBackendURLProtocol.handler = nil
    }

    func testACancelledChatLoadCannotStartAnEventSubscription() async throws {
        holdsReloads = true
        let load = Task {
            await sessions.loadThread(id: "thread-1")
            streams.subscribeEvents(for: "thread-1", afterSeq: nil)
        }
        try await waitUntil { self.heldReloads.count == 1 }
        load.cancel()
        await load.value

        streams.disconnectEvents(for: "thread-1")
        XCTAssertEqual(streams.liveEventRevision(for: "thread-1"), 0,
                       "A cancelled chat load must leave no subscription to disconnect")
    }

    func testAMessageSentWhileTheLastIsStillSendingKeepsItsTurn() async throws {
        let first = streams.sendMessage(sessionID: "thread-1", text: "Check the press line", planRequested: false)
        try await waitUntil { self.openStreams.count == 1 }

        streams.sendMessage(sessionID: "thread-1", text: "And the paint shop", planRequested: false)
        try await waitUntil { self.openStreams.count == 2 }
        await first?.value

        XCTAssertEqual(streams.liveTurn(for: "thread-1")?.user, "And the paint shop", "The first send's ending leaves the second message in place")
        XCTAssertTrue(streams.isStreaming(sessionID: "thread-1"), "The second send is still under way")
        XCTAssertEqual(reloads, ["thread-1"], "The thread reloads, so the first message shows as stored")
    }

    func testAMessageSentWhileTheLastSendReloadsKeepsItsTurn() async throws {
        holdsReloads = true
        let first = streams.sendMessage(sessionID: "thread-1", text: "Is the press line done?", planRequested: false)
        try await waitUntil { self.openStreams.count == 1 }
        openStreams.removeFirst().resume()
        try await waitUntil { self.heldReloads.count == 1 }

        streams.sendMessage(sessionID: "thread-1", text: "Thanks", planRequested: false)
        try await waitUntil { self.openStreams.count == 1 }
        holdsReloads = false
        heldReloads.removeFirst().resume()
        await first?.value

        XCTAssertEqual(streams.liveTurn(for: "thread-1")?.user, "Thanks", "The finished send's reload leaves the newer message in place")
        XCTAssertTrue(streams.isStreaming(sessionID: "thread-1"))
    }

    func testASendInAnotherThreadLeavesItsSendAlone() async throws {
        let first = streams.sendMessage(sessionID: "thread-1", text: "Check the press line", planRequested: false)
        try await waitUntil { self.openStreams.count == 1 }

        streams.sendMessage(sessionID: "thread-2", text: "Book the delivery", planRequested: false)
        try await waitUntil { self.openStreams.count == 2 }
        await first?.value

        XCTAssertTrue(streams.isStreaming(sessionID: "thread-2"), "The other thread's send is still under way")
        XCTAssertEqual(streams.liveTurn(for: "thread-2")?.user, "Book the delivery")
        XCTAssertNil(streams.liveTurn(for: "thread-1"), "The first thread settles on its stored messages")
    }

    func testAMessageSentWhileAStopIsUnderWayFinishesItsSend() async throws {
        streams.sendMessage(sessionID: "thread-1", text: "Check the press line", planRequested: false)
        try await waitUntil { self.openStreams.count == 1 }
        let stopping = Task {
            await streams.cancel(sessionID: "thread-1")
        }
        try await waitUntil { self.heldCancels.count == 1 }

        let next = streams.sendMessage(sessionID: "thread-1", text: "Only the paint shop", planRequested: false)
        try await waitUntil { self.openStreams.count == 2 }
        heldCancels.removeFirst().resume()
        await stopping.value
        XCTAssertEqual(streams.liveTurn(for: "thread-1")?.user, "Only the paint shop", "The stop clears only the turn it stopped")
        openStreams.removeLast().resume()
        await next?.value

        XCTAssertFalse(streams.isStreaming(sessionID: "thread-1"), "Once its stream ends, the send is over")
    }

    /// A run reports usage many times a minute, each as a "session" event.
    /// Those refresh the thread's record alone, one fetch at a time, and
    /// never reload its transcript.
    func testUsageReportsDuringARunRefreshOnlyTheThreadsRecord() async throws {
        sessionEvents = 5
        await sessions.loadThread(id: "thread-1")
        streams.subscribeEvents(for: "thread-1", afterSeq: nil)
        try await waitUntil { self.heldEventStreams.count == 1 && self.records.count == 2 }
        try await waitUntil { self.sessions.details["thread-1"]?.session.usage?.totalTokens == 2000 }

        XCTAssertEqual(records.count, 2, "One fetch, and one more for the reports that arrived during it")
        XCTAssertEqual(reloads.count, 2, "The transcript loads only to open the thread and when its event stream reconnects")
    }

    /// A switched agent brings its own modes and plan, which come with the
    /// transcript, so that record change reloads the thread.
    func testASwitchedAgentReloadsTheThread() async throws {
        sessionEvents = 1
        recordAgent = "codex"
        await sessions.loadThread(id: "thread-1")
        streams.subscribeEvents(for: "thread-1", afterSeq: nil)
        try await waitUntil { self.heldEventStreams.count == 1 && self.records.count == 1 }
        try await waitUntil { self.reloads.count == 3 }
    }

    private func waitUntil(_ condition: @escaping () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !condition() {
            guard ContinuousClock.now < deadline else {
                throw TimedOut()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func respond(to request: URLRequest) async throws -> (Int, Data) {
        let parts = (request.url?.path ?? "").split(separator: "/").map(String.init)
        if request.httpMethod == "GET", parts.count == 3 {
            records.append(parts[2])
            // The record crosses the relay while further reports arrive.
            try await Task.sleep(for: .milliseconds(300))
            return (200, Data(Self.session(parts[2], agent: recordAgent, totalTokens: records.count * 1000).utf8))
        }
        switch (request.httpMethod ?? "GET", parts.count == 4 ? parts[3] : "") {
        case ("GET", "events"):
            guard sessionEvents > 0 else {
                await withCheckedContinuation { stream in
                    heldEventStreams.append(stream)
                }
                return (200, Data())
            }
            let event = #"data: {"session_id":"\#(parts[2])","type":"session","at":"2026-10-19T09:00:01Z"}"#
            let body = Array(repeating: event, count: sessionEvents).joined(separator: "\n\n") + "\n\n"
            sessionEvents = 0
            return (200, Data(body.utf8))
        case ("POST", "messages:stream"):
            await withCheckedContinuation { stream in
                openStreams.append(stream)
            }
            return (200, Data())
        case ("POST", "cancel"):
            await withCheckedContinuation { cancel in
                heldCancels.append(cancel)
            }
            return (200, Data(#"{"ok":true}"#.utf8))
        case ("GET", "messages"):
            reloads.append(parts[2])
            if holdsReloads {
                await withCheckedContinuation { reload in
                    heldReloads.append(reload)
                }
            }
            return (200, Data(Self.thread(parts[2]).utf8))
        default:
            return (200, Data(#"{"sessions":[]}"#.utf8))
        }
    }

    private static func thread(_ id: String) -> String {
        #"{"session":\#(session(id, agent: "claude", totalTokens: 0)),"messages":[],"events":[]}"#
    }

    private static func session(_ id: String, agent: String, totalTokens: Int) -> String {
        #"{"id":"\#(id)","slug":"\#(id)","title":"Press line","status":"running","runtime":"acp","runtime_ref":{"type":"acp","agent":"\#(agent)"},"usage":{"total_tokens":\#(totalTokens)},"created_at":"2026-10-19T09:00:00Z","updated_at":"2026-10-19T09:00:00Z","last_attention_at":"2026-10-19T09:00:00Z"}"#
    }
}
