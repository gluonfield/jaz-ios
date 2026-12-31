import XCTest
@testable import jaz

@MainActor
final class CanonicalCloudThreadsTests: XCTestCase {
    private var transport: URLSession!
    private var defaults: UserDefaults!
    private var suite: String!
    private var endpoint: String!

    override func setUp() async throws {
        suite = "CanonicalCloudThreadsTests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        endpoint = "https://\(UUID().uuidString.lowercased()).canonical.invalid"
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CloudParityURLProtocol.self]
        transport = URLSession(configuration: configuration)
    }

    override func tearDown() async throws {
        BackendSettings(defaults: defaults).setToken(nil, for: endpoint)
        defaults.removePersistentDomain(forName: suite)
        transport.invalidateAndCancel()
        CloudParityURLProtocol.handler = nil
    }

    func testFollowUpsInheritTheThreadAcrossLocalCloudAndPairedMachines() async throws {
        let client = APIClient(baseURL: endpoint, token: "fixture", session: transport)
        let features = ThreadCapabilities(pagination: true, sseResume: true, queueMutations: true)
        for mode in ["local", "cloud", "machine"] {
            let repository: any SessionRepository = mode == "local"
                ? RemoteSessionRepository(client: client, capabilities: features)
                : CloudSessionRepository(client: client, capabilities: features)
            var sends = 0
            CloudParityURLProtocol.handler = { request in
                switch request.url?.path {
                case "/v1/threads/thread/messages":
                    let page = Self.history(sequence: 15, oldest: 12, checkpoint: 20, earlier: true, revision: 1, embedQueue: true)
                    let ref = mode == "machine"
                        ? #"{"type":"acp","agent":"codex","cwd":"/work"}"#
                        : #"{"type":"acp","agent":"codex"}"#
                    let backend = mode == "local" ? "local" : "cloud"
                    return Self.json(page
                        .replacingOccurrences(of: #""backend":"cloud""#, with: #""backend":"\#(backend)""#)
                        .replacingOccurrences(of: #""status":"idle""#, with: #""status":"starting","runtime_ref":\#(ref)"#))
                case "/v1/threads/thread/events":
                    XCTAssertEqual(Self.query(request), ["format": "session", "after_seq": "20"])
                    let live = "data: " + #"{"session_id":"thread","type":"assistant","at":"2026-11-29T01:00:00Z"}"# + "\n\n"
                    return (200, "text/event-stream", Self.frame(20) + live + Self.frame(21))
                case "/v1/threads/thread/turns":
                    sends += 1
                    let body = try Self.body(request)
                    XCTAssertEqual(Set(body.keys), ["client_request_id", "text", "mode"])
                    if body["client_request_id"] as? String == "refused" {
                        XCTAssertEqual(body["mode"] as? String, "steer")
                        return Self.json(#"{"error":"selected machine is offline"}"#, status: 409)
                    }
                    XCTAssertEqual(body["mode"] as? String, "queue")
                    return Self.json(ThreadWireFixture.admission(request: "follow", queued: true), status: 202)
                case "/v1/threads/thread/cancel":
                    return Self.json(#"{"canceled":true,"thread_id":"thread"}"#)
                default:
                    throw URLError(.unsupportedURL)
                }
            }
            let page = try await repository.sessionMessages(id: "thread")
            XCTAssertEqual(page.session.status, "running")
            XCTAssertEqual(page.session.runtimeRef?.cwd, mode == "machine" ? "/work" : nil)
            let cursor = try XCTUnwrap(page.earlierCursor)
            XCTAssertEqual(cursor.serverHead, 40)
            var events: [String] = []
            for try await event in repository.streamEvents(sessionID: "thread", afterSeq: cursor.replayCursor) {
                events.append(event.type)
            }
            XCTAssertEqual(events, ["assistant", "acp_thought"])
            let command = SubmitTurn(text: "next", clientRequestID: "follow", route: .queue)
            let receipt = try await repository.submitTurn(sessionID: "thread", request: command)
            XCTAssertTrue(receipt.queued)
            XCTAssertEqual(receipt.turn.clientRequestID, "follow")
            try await repository.cancelSession(id: "thread")
            if mode == "machine" {
                do {
                    _ = try await repository.submitTurn(sessionID: "thread", request: SubmitTurn(text: "again", clientRequestID: "refused"))
                    XCTFail("Expected an explicit offline refusal")
                } catch let error as APIError {
                    XCTAssertEqual(error, .http(status: 409, message: "selected machine is offline"))
                }
            }
            XCTAssertEqual(sends, mode == "machine" ? 2 : 1)
        }
    }

    func testWarmOpenResumesFromPageAndLoadsEarlierHistoryWithoutMovingTheCheckpoint() async throws {
        var historyRequests: [String?] = []
        var replayHeaders: [String?] = []
        var replayQueries: [String?] = []
        let connection = try await connect(#"{"pagination":true,"sse_resume":true}"#) { request in
            switch request.url?.path {
            case "/v1/threads/thread/messages":
                let query = request.url?.query
                historyRequests.append(query)
                if query == "limit=200&before_seq=12&history_revision=1" {
                    return Self.json(Self.history(sequence: 4, oldest: 1, checkpoint: 11, earlier: false, revision: 1))
                }
                return Self.json(Self.history(sequence: 15, oldest: 12, checkpoint: 20, earlier: true, revision: 1))
            case "/v1/threads/thread/events":
                replayHeaders.append(request.value(forHTTPHeaderField: "Last-Event-ID"))
                replayQueries.append(request.url?.query)
                let frames = if replayHeaders.count == 1 {
                    Self.frame(20) + Self.frame(21) + Self.frame(22).trimmingCharacters(in: .newlines)
                } else {
                    Self.frame(22)
                }
                return (200, "text/event-stream", ": connected\r\n\r\n" + frames)
            default:
                throw URLError(.unsupportedURL)
            }
        }
        let sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
        let streams = StreamCoordinator(connection: connection, sessionStore: sessions, toastStore: ToastStore())
        defer { streams.clear() }

        let loaded = await sessions.loadThread(id: "thread")
        XCTAssertTrue(loaded)
        XCTAssertEqual(sessions.details["thread"]?.serverHead, 40)
        XCTAssertEqual(sessions.details["thread"]?.replayCursor, 20)
        await sessions.loadEarlierMessages(id: "thread")
        XCTAssertEqual(sessions.details["thread"]?.messages.map(\.seq), [4, 15])
        XCTAssertEqual(sessions.details["thread"]?.replayCursor, 20)
        XCTAssertEqual(sessions.details["thread"]?.hasEarlier, false)

        await streams.openThread("thread")
        for _ in 0..<100 where streams.events(for: "thread").last?.seq != 22 {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(historyRequests, ["limit=200", "limit=200&before_seq=12&history_revision=1"])
        XCTAssertEqual(Array(replayHeaders.prefix(2)), ["20", "21"])
        XCTAssertEqual(Array(replayQueries.prefix(2)), ["format=session&after_seq=20", "format=session&after_seq=21"])
        XCTAssertEqual(streams.events(for: "thread").map(\.seq), [21, 22])
    }

    func testIdleCloudThreadDisplaysNumberedPartialAcrossOverlappingCheckpoint() async throws {
        let deltas = ["One ", "result."].enumerated().map { offset, text in
            #"{"seq":\#(21 + offset),"session_id":"thread","type":"acp_message","at":"2026-11-29T01:00:01Z","content":"\#(text)","projection_key":"acp_message:thread:1:finding","projection_op":"append","acp":{"id":"thread","slug":"thread","agent":"codex","session_id":"thread","state":"running","text_run_id":"finding","assistant_phase":"partial_answer"}}"#
        }
        let connection = try await connect(#"{"pagination":true,"sse_resume":true}"#) { request in
            switch request.url?.path {
            case "/v1/threads/thread/messages":
                return Self.json(Self.history(sequence: 15, oldest: 1, checkpoint: 20, earlier: false, revision: 1))
            case "/v1/threads/thread/events":
                let frames = deltas.enumerated().map { offset, json in
                    "id: \(21 + offset)\r\nevent: acp_message\r\ndata: \(json)\r\n\r\n"
                }
                return (200, "text/event-stream", frames.joined())
            default: throw URLError(.unsupportedURL)
            }
        }
        let sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
        let streams = StreamCoordinator(connection: connection, sessionStore: sessions, toastStore: ToastStore())
        defer { streams.clear() }
        _ = await sessions.loadThread(id: "thread")
        var detail = try XCTUnwrap(sessions.details["thread"])
        await streams.openThread("thread")
        for _ in 0..<100 where streams.events(for: "thread").last?.seq != 22 {
            try await Task.sleep(for: .milliseconds(20))
        }
        let live = streams.events(for: "thread")
        let history = try deltas.map { try JSONDecoder().decode(SessionEvent.self, from: Data($0.utf8)) }
        for count in 0...history.count {
            detail.events = Array(history.prefix(count))
            let entry = ChatTimelineCache.buildEntry(
                messages: detail.messages, detail: detail, liveEvents: count == history.count ? [] : live,
                sessionID: "thread", signature: .init(sessionID: "thread", detailRevision: count, liveEventRevision: 2)
            )
            let transcript = ChatTranscript(entry: entry, grouped: true, running: false, sentUsers: [])
            let turn = try XCTUnwrap(entry.timeline.turns.last)
            let answers = transcript.sections(for: turn).compactMap { section -> String? in
                guard case let .item(.event(event, _)) = section else { return nil }
                return event.content
            }
            XCTAssertEqual(answers, ["One result."])
        }
    }

    func testSameCursorRenameInvalidatesCachedHistoryMetadata() async throws {
        var reads = 0
        let connection = try await connect(#"{"pagination":true,"sse_resume":true}"#) { request in
            XCTAssertEqual(request.url?.path, "/v1/threads/thread/messages")
            reads += 1
            let original = Self.history(
                sequence: 15, oldest: 1, checkpoint: 20, earlier: false,
                head: 20, revision: 7, embedQueue: true
            )
            let first = original.replacingOccurrences(
                of: #""messages":"#, with: #""history_view":"7-before","metadata_etag":"\"before\"","messages":"#
            )
            if reads == 1 { return Self.json(first) }
            let renamed = reads > 3
            XCTAssertEqual(Self.query(request)["after_seq"], "20")
            XCTAssertEqual(Self.query(request)["history_revision"], "7")
            XCTAssertEqual(Self.query(request)["history_view"], renamed ? "7-after" : "7-before")
            XCTAssertEqual(request.value(forHTTPHeaderField: "If-None-Match"), renamed ? #""after""# : #""before""#)
            if reads == 2 || renamed { return Self.json("", status: 304) }
            return Self.json(#"""
            {
              "session":{"id":"thread","slug":"thread","title":"Renamed","status":"idle","runtime":"acp","backend":"cloud",
                         "created_at":"2026-12-07T12:00:00Z","updated_at":"2026-12-07T12:01:00Z"},
              "messages":[],"events":[],"queue":[],"pending_steers":[],"allowed_actions":[],"revision":"empty","history_revision":7,"server_head_seq":20,"replay_cursor":20,
              "oldest_seq":0,"has_earlier":false,"latest_event_seq":20,"acp_state":"idle",
              "history_view":"7-after","metadata_etag":"\"after\""
            }
            """#)
        }
        let sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
        for _ in 1...4 {
            let loaded = await sessions.loadThread(id: "thread")
            XCTAssertTrue(loaded)
        }
        XCTAssertEqual(reads, 4)
        XCTAssertEqual(sessions.details["thread"]?.session.title, "Renamed")
        XCTAssertEqual(sessions.details["thread"]?.messages.map(\.seq), [15])
        XCTAssertEqual(sessions.details["thread"]?.replayCursor, 20)
    }

    func testEarlierCloudHistoryRetriesWithTheRefreshedRevision() async throws {
        var queries: [String?] = []
        let connection = try await connect(#"{"pagination":true,"sse_resume":true}"#) { request in
            XCTAssertEqual(request.url?.path, "/v1/threads/thread/messages")
            queries.append(request.url?.query)
            switch request.url?.query {
            case "limit=200" where queries.count == 1:
                return Self.json(Self.history(sequence: 18, oldest: 12, checkpoint: 20, earlier: true, revision: 2, embedQueue: true))
            case "limit=200&before_seq=12&history_revision=2":
                return Self.json(#"{"error":"session history changed"}"#, status: 409)
            case "limit=200":
                return Self.json(Self.history(sequence: 22, oldest: 13, checkpoint: 22, earlier: true, revision: 3, embedQueue: true))
            case "limit=200&before_seq=13&history_revision=3":
                return Self.json(Self.history(sequence: 4, oldest: 1, checkpoint: 12, earlier: false, revision: 3, embedQueue: true))
            default:
                throw URLError(.unsupportedURL)
            }
        }
        let sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
        let loaded = await sessions.loadThread(id: "thread")
        XCTAssertTrue(loaded)
        await sessions.loadEarlierMessages(id: "thread")

        XCTAssertEqual(queries, [
            "limit=200", "limit=200&before_seq=12&history_revision=2",
            "limit=200", "limit=200&before_seq=13&history_revision=3"
        ])
        let detail = try XCTUnwrap(sessions.details["thread"])
        XCTAssertEqual(detail.messages.map(\.seq), [4, 22])
        XCTAssertEqual(detail.historyRevision, 3)
        XCTAssertEqual(detail.replayCursor, 22)
        XCTAssertFalse(detail.hasEarlier)
        XCTAssertNil(sessions.historyErrors["thread"])
    }

    func testCloudDeltaConflictReloadsTheFinalizedReplyWithoutTheDraft() async throws {
        var requests: [String?] = []
        let connection = try await connect(#"{"pagination":true,"sse_resume":true}"#) { request in
            XCTAssertEqual(request.url?.path, "/v1/threads/thread/messages")
            let query = Self.query(request)
            requests.append(query["after_seq"])
            if let after = query["after_seq"] {
                XCTAssertEqual(after, "20")
                XCTAssertEqual(query["history_revision"], "2")
                return Self.json(#"{"error":"session history changed"}"#, status: 409)
            }
            if requests.count > 1 {
                return Self.json(Self.history(
                    sequence: 21, oldest: 21, checkpoint: 22, earlier: false,
                    head: 22, revision: 3, embedQueue: true, role: "assistant"
                ))
            }
            return Self.json(Self.history(
                sequence: 15, oldest: 1, checkpoint: 20, earlier: false,
                head: 20, revision: 2, embedQueue: true
            ).replacingOccurrences(of: #""events":[]"#, with: #"""
            "acp_assistant":"Draft reply",
            "events":[
              {"seq":20,"session_id":"thread","type":"acp_message","content":"Draft reply","at":"2026-11-29T01:00:00Z",
               "projection_key":"acp_text:thread:thread:acp_message:20:20","projection_op":"replace"}
            ]
            """#))
        }
        let sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
        let loaded = await sessions.loadThread(id: "thread")
        XCTAssertTrue(loaded)
        XCTAssertEqual(sessions.details["thread"]?.events.map(\.content), ["Draft reply"])
        XCTAssertNil(sessions.details["thread"]?.ownACPSnapshot()?.assistant)

        let refreshed = await sessions.loadThread(id: "thread")
        XCTAssertTrue(refreshed)
        let detail = try XCTUnwrap(sessions.details["thread"])
        XCTAssertEqual(requests, [nil, "20", nil])
        XCTAssertEqual(detail.messages.map(\.seq), [21])
        XCTAssertTrue(detail.events.isEmpty)
        XCTAssertNil(detail.acpAssistant)
        XCTAssertEqual(detail.replayCursor, 22)
        XCTAssertEqual(detail.historyRevision, 3)
    }

    func testCloudDeltaPreservesEarlierReplyWhenALaterTurnFinalizes() async throws {
        let connection = try await connect(#"{"pagination":true,"sse_resume":true}"#) { request in
            XCTAssertEqual(request.url?.path, "/v1/threads/thread/messages")
            if let after = Self.query(request)["after_seq"] {
                XCTAssertEqual(after, "20")
                return Self.json(Self.history(
                    sequence: 21, oldest: 21, checkpoint: 22, earlier: false,
                    head: 22, revision: 3, embedQueue: true, role: "assistant"
                ))
            }
            return Self.json(Self.history(
                sequence: 15, oldest: 1, checkpoint: 20, earlier: false,
                head: 20, revision: 3, embedQueue: true
            ).replacingOccurrences(of: #""events":[]"#, with: #"""
            "events":[
              {"seq":19,"session_id":"thread","type":"acp_message","content":"Earlier reply","at":"2026-11-29T01:00:00Z",
               "projection_key":"acp_text:thread:thread:acp_message:19:19","projection_op":"replace"}
            ]
            """#))
        }
        let sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
        let loaded = await sessions.loadThread(id: "thread")
        XCTAssertTrue(loaded)
        let refreshed = await sessions.loadThread(id: "thread")
        XCTAssertTrue(refreshed)
        let detail = try XCTUnwrap(sessions.details["thread"])
        XCTAssertEqual(detail.messages.map(\.seq), [15, 21])
        XCTAssertEqual(detail.events.map(\.content), ["Earlier reply"])
        XCTAssertEqual(detail.replayCursor, 22)
    }

    func testSessionReplayCatchesUpThroughDeltasWithoutDroppingAStoredSend() async throws {
        var deltaRequests: [String] = []
        var replayStarted = false
        let connection = try await connect(#"{"pagination":true,"sse_resume":true}"#) { request in
            switch request.url?.path {
            case "/v1/threads/thread/messages":
                let after = Self.query(request)["after_seq"]
                if let after {
                    deltaRequests.append(after)
                }
                if !replayStarted {
                    if after == "20" { return Self.json("", status: 304) }
                    return Self.json(Self.history(sequence: 15, oldest: 1, checkpoint: 20, earlier: false, head: 20, revision: 1, embedQueue: true))
                }
                if after == "20" {
                    return Self.json(Self.history(sequence: 21, oldest: 21, checkpoint: 220, earlier: false, head: 223, revision: 1, embedQueue: true))
                }
                if after == "220" {
                    return Self.json(Self.history(sequence: 223, oldest: 221, checkpoint: 223, earlier: false, head: 223, revision: 1, embedQueue: true))
                }
                // With a large SSE backlog, a latest-page refresh starts
                // beyond the cached window and omits the already sent row.
                return Self.json(Self.history(sequence: 223, oldest: 24, checkpoint: 223, earlier: true, head: 223, revision: 1, embedQueue: true))
            case "/v1/threads/thread/events":
                replayStarted = true
                return (200, "text/event-stream", Self.frame(223, type: "session"))
            default:
                throw URLError(.unsupportedURL)
            }
        }
        let sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
        let streams = StreamCoordinator(connection: connection, sessionStore: sessions, toastStore: ToastStore())
        defer { streams.clear() }
        await sessions.loadThread(id: "thread")
        await sessions.loadThread(id: "thread")
        XCTAssertEqual(sessions.details["thread"]?.messages.map(\.seq), [15], "304 keeps the on-screen message")

        streams.subscribeEvents(for: "thread", afterSeq: 20)
        let caughtUp = await settles(within: .seconds(5)) { sessions.details["thread"]?.replayCursor == 223 }
        XCTAssertTrue(caughtUp)
        XCTAssertEqual(deltaRequests, ["20", "20", "220"])
        XCTAssertEqual(sessions.details["thread"]?.messages.map(\.seq), [15, 21, 223])
    }

    func testQueueAndHistoryScopeRequestIDsToTheActor() async throws {
        let connection = try await connect(#"{"queue_mutations":true}"#) { request in
            XCTAssertEqual(request.url?.path, "/v1/threads/thread/messages")
            func row(_ actor: String, pending: Bool = false) -> String {
                ThreadWireFixture.row(
                    "turn-\(actor)", message: #"{"text":"Same"}"#, request: "shared", pending: pending, actor: actor
                )
            }
            return Self.json(#"""
            {"session":{"id":"thread","slug":"thread","status":"running","runtime":"acp","backend":"cloud",
                        "created_at":"2026-11-29T01:00:00Z","updated_at":"2026-11-29T01:00:00Z"},
             "messages":[{"seq":1,"role":"user","content":"Same","client_message_id":"shared",
                          "actor_user_id":"a","created_at":"2026-11-29T01:00:00Z"}],
             "events":[],"queue":[\#(row("a")),\#(row("b")),\#(row("c"))],
             "pending_steers":[\#(row("b", pending: true))],"allowed_actions":["steer"],"revision":"q1"}
            """#)
        }
        let sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
        let loaded = await sessions.loadThread(id: "thread")
        XCTAssertTrue(loaded, sessions.detailErrors["thread"] ?? "Thread did not load")
        let visible = sessions.visibleQueue(for: "thread")
        XCTAssertEqual(visible.pending.map(\.id), ["turn-b"])
        XCTAssertEqual(visible.queued.map(\.id), ["turn-c"])
    }

    func testBusyBotKeepsEachDirectSendUntilItsOwnStoredCopyArrives() async throws {
        let bot = #"""
        {"id":"thread","slug":"bot","source_type":"bot","status":"running","runtime":"acp",
         "created_at":"2026-11-29T01:00:00Z","updated_at":"2026-11-29T01:00:00Z"}
        """#
        var ids: [String] = []
        var saved = 0
        let connection = try await connect(#"{"queue_mutations":true,"sse_resume":true}"#) { request in
            switch request.url?.path {
            case "/v1/threads/thread/messages":
                let rows = ids.prefix(saved).enumerated().map { index, id in
                    #"{"seq":\#(index + 2),"role":"user","content":"Again","client_message_id":"\#(id)","created_at":"2026-11-29T01:00:00Z"}"#
                }
                return Self.json(#"""
                {"session":\#(bot),"messages":[\#(rows.joined(separator: ","))],"events":[],"replay_cursor":\#(saved + 1)}
                """#)
            case "/v1/threads/thread":
                return Self.json(bot)
            case "/v1/threads/thread/turns":
                XCTAssertEqual(request.httpMethod, "POST")
                let body = try Self.body(request)
                XCTAssertEqual(body["mode"] as? String, "steer")
                XCTAssertEqual(body["text"] as? String, "Again")
                let id = try XCTUnwrap(body["client_request_id"] as? String)
                ids.append(id)
                return Self.json(ThreadWireFixture.admission("active", request: "opening"))
            case "/v1/threads/thread/events":
                saved = 2
                return (200, "text/event-stream", Self.frame(3, type: "session"))
            case "/v1/threads":
                return Self.json(#"{"threads":[]}"#)
            default:
                XCTFail("Unexpected bot request \(request.url?.path ?? "")")
                throw URLError(.unsupportedURL)
            }
        }
        let sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
        let streams = StreamCoordinator(connection: connection, sessionStore: sessions, toastStore: ToastStore())
        defer { streams.clear() }
        await sessions.loadThread(id: "thread")
        let refreshed = await sessions.refreshSession(id: "thread")
        XCTAssertTrue(refreshed)
        let first = streams.sendMessage(sessionID: "thread", text: "Again", planRequested: false)
        let second = streams.sendMessage(sessionID: "thread", text: "Again", planRequested: false)
        let pending = streams.sends(for: "thread").map(\.sendID)
        _ = await first.value
        _ = await second.value
        XCTAssertEqual(ids, pending.map(\.uuidString))
        XCTAssertEqual(Set(ids).count, 2)
        XCTAssertEqual(streams.sends(for: "thread").map(\.delivery), [.accepted, .accepted])

        func log() -> [String] {
            BotChatBuilder.build(
                messages: sessions.details["thread"]?.messages ?? [], events: [],
                sends: streams.sends(for: "thread"), sentIdentities: streams.sentIdentities(for: "thread")
            ).entries.map(\.id)
        }
        let shown = log()
        XCTAssertEqual(shown.count, 2)
        saved = 1
        await sessions.loadThread(id: "thread")
        XCTAssertEqual(log(), shown)
        XCTAssertEqual(streams.sends(for: "thread").map(\.sendID), Array(pending.suffix(1)))
        streams.subscribeEvents(for: "thread", afterSeq: 2)
        for _ in 0..<100 where !streams.sends(for: "thread").isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(streams.sends(for: "thread").isEmpty)
        XCTAssertEqual(log(), shown)
    }

    func testSwarmUpdateRefreshesTheBoardWithoutEnteringTranscript() async throws {
        let connection = try await connect(#"{"sse_resume":true,"swarm":true}"#) { request in
            switch request.url?.path {
            case "/v1/threads/thread/events":
                return (200, "text/event-stream", Self.frame(21, type: "swarm_updated"))
            case "/v1/threads/thread/swarm":
                XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Bearer ") == true)
                return Self.json(#"{"thread_id":"thread","title":"Review","head_seq":0,"members":[],"messages":[]}"#)
            default:
                throw URLError(.unsupportedURL)
            }
        }
        let sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
        let streams = StreamCoordinator(connection: connection, sessionStore: sessions, toastStore: ToastStore())
        defer { streams.clear() }
        XCTAssertTrue(connection.supportsSwarm)
        streams.subscribeEvents(for: "thread", afterSeq: 20)
        for _ in 0..<50 {
            if streams.swarmRevisions["thread", default: 0] > 0 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertGreaterThan(streams.swarmRevisions["thread", default: 0], 0)
        XCTAssertTrue(streams.events(for: "thread").isEmpty)
        let api = try XCTUnwrap(connection.repository?.swarmAPI)
        let overview = try await api.overview(sessionID: "thread")
        XCTAssertEqual(overview?.title, "Review")
    }

    func testSwarmPaginationTreatsRevokedAccessAsUnavailable() async throws {
        let connection = try await connect(#"{"swarm":true}"#) { request in
            XCTAssertEqual(request.url?.path, "/v1/threads/thread/swarm")
            XCTAssertEqual(request.url?.query, "before_seq=24")
            XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Bearer ") == true)
            return Self.json(#"{"error":"forbidden"}"#, status: 403)
        }
        let api = try XCTUnwrap(connection.repository?.swarmAPI)
        let overview = try await api.overview(sessionID: "thread", before: 24)
        XCTAssertNil(overview)
    }

    func testColdRecoveryAndQueueRefreshRetryUseTheLastAppliedCheckpoint() async throws {
        var historyReads = 0
        var checkpoints: [String?] = []
        var queueReadFailed = false
        let connection = try await connect(#"{"pagination":true,"sse_resume":true,"queue_mutations":true}"#) { request in
            switch request.url?.path {
            case "/v1/threads/thread/messages":
                historyReads += 1
                if historyReads == 1 {
                    return Self.json(#"{"error":"history temporarily unavailable"}"#, status: 503)
                }
                let sequence = checkpoints.isEmpty ? 20 : 22
                return Self.json(Self.history(sequence: sequence, oldest: 1, checkpoint: sequence, earlier: false))
            case "/v1/threads/thread/queue":
                if checkpoints.count == 1, !queueReadFailed {
                    queueReadFailed = true
                    return Self.json(#"{"error":"queue temporarily unavailable"}"#, status: 503)
                }
                return Self.json(Self.queue(["one"], firstText: checkpoints.isEmpty ? "Before" : "Edited"))
            case "/v1/threads/thread":
                return Self.json(Self.thread)
            case "/v1/threads/thread/events":
                XCTAssertGreaterThan(historyReads, 1, "The first SSE request needs a successful history snapshot")
                checkpoints.append(request.value(forHTTPHeaderField: "Last-Event-ID"))
                return (200, "text/event-stream", Self.frame(21, type: "queue_updated") + Self.frame(22, type: "session"))
            default:
                throw URLError(.unsupportedURL)
            }
        }
        let sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
        let streams = StreamCoordinator(connection: connection, sessionStore: sessions, toastStore: ToastStore())
        defer { streams.clear() }

        await streams.openThread("thread")
        for _ in 0..<150 where sessions.details["thread"]?.replayCursor != 22 {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(queueReadFailed)
        XCTAssertEqual(Array(checkpoints.prefix(2)), ["20", "20"])
        XCTAssertEqual(sessions.details["thread"]?.replayCursor, 22)
        XCTAssertEqual(sessions.queuedMessages(for: "thread").first?.text, "Edited")
    }

    func testQueueShowsServerOrderAndSendsEveryOperationIncludingAcceptedSteer() async throws {
        var queued = ["one", "two"]
        var firstText = "Original"
        var mutations: [String] = []
        var steerPending = false
        var failNextQueueRead = false
        let reply = MessageReply(id: "m3", role: .assistant, text: "The first result")
        let connection = try await connect(#"{"queue_mutations":true,"sse_resume":true}"#) { request in
            switch (request.httpMethod, request.url?.path) {
            case ("POST", "/v1/threads/thread/turns"):
                let body = try Self.body(request)
                XCTAssertEqual(body["client_request_id"] as? String, "send-three")
                XCTAssertEqual(body["mode"] as? String, "queue")
                XCTAssertEqual(body["text"] as? String, "Third")
                XCTAssertEqual(body["contexts"] as? [[String: String]], [
                    ["type": "reply", "id": "m3", "role": "assistant", "text": "The first result"]
                ])
                queued.append("three")
                failNextQueueRead = true
                return Self.json(ThreadWireFixture.admission("three", request: "send-three", queued: true), status: 202)
            case ("GET", "/v1/threads/thread"):
                return Self.json(Self.thread)
            case ("GET", "/v1/threads/thread/queue"):
                if failNextQueueRead {
                    failNextQueueRead = false
                    return Self.json(#"{"error":"queue temporarily unavailable"}"#, status: 503)
                }
                return Self.json(Self.queue(queued, firstText: firstText, pending: steerPending))
            case ("POST", "/v1/threads/thread/queue"):
                let body = try Self.body(request)
                let op = try XCTUnwrap(body["op"] as? String)
                mutations.append(op)
                switch op {
                case "edit":
                    XCTAssertEqual(body["id"] as? String, "one")
                    firstText = try XCTUnwrap((body["message"] as? [String: String])?["text"])
                case "reorder":
                    let ids = try XCTUnwrap(body["ids"] as? [String])
                    guard Set(ids) == Set(queued) else {
                        // Cloud reorders every turn it lists.
                        return Self.json(#"{"error":"conflict"}"#, status: 409)
                    }
                    queued = ids
                case "delete":
                    let id = try XCTUnwrap(body["id"] as? String)
                    queued.removeAll { $0 == id }
                case "steer":
                    XCTAssertEqual(body["id"] as? String, "one")
                    steerPending = true
                    queued.removeAll { $0 == "one" }
                    return Self.json(Self.queue(queued, firstText: firstText, pending: true), status: 202)
                default:
                    XCTFail("Unexpected mutation \(op)")
                }
                return Self.json(Self.queue(queued, firstText: firstText, pending: steerPending))
            default:
                throw URLError(.unsupportedURL)
            }
        }
        let repo = try XCTUnwrap(connection.repository)
        let sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
        sessions.applySessionUpdate(try await repo.session(id: "thread"))
        XCTAssertEqual(sessions.queuedMessages(for: "thread").map(\.id), ["one", "two"])

        let edit = await sessions.editQueuedPrompt(sessionID: "thread", id: "one", text: "Edited")
        XCTAssertNil(edit)
        XCTAssertEqual(sessions.queuedMessages(for: "thread").first?.text, "Edited")
        let request = SubmitTurn(text: "Third", clientRequestID: "send-three", reply: reply, route: .queue)
        let waiting = try await sessions.admitTurn(sessionID: "thread", request: request, repository: repo)
        XCTAssertTrue(waiting, "A follow-up read can fail after the write has been accepted")
        XCTAssertEqual(sessions.queuedMessages(for: "thread").map(\.id), ["one", "two", "three"])
        let reorder = await sessions.reorderQueuedPrompts(sessionID: "thread", ids: ["two", "one", "three"])
        XCTAssertNil(reorder)
        XCTAssertEqual(sessions.queuedMessages(for: "thread").map(\.id), ["two", "one", "three"])
        let steer = await sessions.steerQueuedPrompt(sessionID: "thread", id: "one")
        XCTAssertNil(steer)
        XCTAssertTrue(steerPending)
        XCTAssertEqual(sessions.queuedMessages(for: "thread").map(\.id), ["two", "three"])
        XCTAssertEqual(sessions.sessions.first { $0.id == "thread" }?.pendingSteers?.first?.text, "Edited")
        await sessions.refreshSession(id: "thread")
        XCTAssertEqual(sessions.queuedMessages(for: "thread").map(\.id), ["two", "three"], "A refresh before the turn takes it keeps it out of the queue")
        let reorderAround = await sessions.reorderQueuedPrompts(sessionID: "thread", ids: ["three", "two"])
        XCTAssertNil(reorderAround)
        XCTAssertEqual(queued, ["three", "two"], "A pending steer is absent from a reorder")
        XCTAssertEqual(sessions.queuedMessages(for: "thread").map(\.id), ["three", "two"])
        let delete = await sessions.deleteQueuedPrompt(sessionID: "thread", id: "two")
        XCTAssertNil(delete)
        XCTAssertEqual(sessions.queuedMessages(for: "thread").map(\.id), ["three"], "The queue Cloud returns still keeps the steered turn out")
        steerPending = false
        await sessions.refreshSession(id: "thread")
        XCTAssertEqual(sessions.queuedMessages(for: "thread").map(\.id), ["three"])
        XCTAssertEqual(sessions.sessions.first { $0.id == "thread" }?.pendingSteers, [])
        XCTAssertEqual(mutations, ["edit", "reorder", "steer", "reorder", "delete"])
    }

    func testOpeningTurnRetryReusesTheEntireRequestAndDoesNotSendAnotherTurn() async throws {
        var posted: [NSDictionary] = []
        var profile = "original-profile"
        let connection = try await connect(#"{"create_with_initial_message":true}"#) { request in
            if request.url?.path == "/v1/models" {
                return Self.json(#"{"models":[{"profile_id":"\#(profile)","agent":"codex","provider":"openai","models":["fixture-model"]}]}"#)
            }
            // The created thread is loaded so it opens showing its first message.
            if request.httpMethod == "GET", request.url?.path == "/v1/threads/created/messages" {
                return Self.json(#"""
                {"session":{"id":"created","slug":"created","status":"running","runtime":"acp","backend":"cloud",
                "created_at":"2026-11-29T01:00:00Z","updated_at":"2026-11-29T01:00:00Z"},
                "messages":[],"events":[],"queue":[],"pending_steers":[],"allowed_actions":[],"revision":"empty","has_earlier":false,"acp_state":"starting"}
                """#)
            }
            guard request.httpMethod == "POST", request.url?.path == "/v1/threads" else {
                XCTFail("Unexpected follow-up request")
                throw URLError(.unsupportedURL)
            }
            let body = try Self.body(request)
            posted.append(body as NSDictionary)
            XCTAssertEqual(body["idempotency_key"] as? String, body["client_message_id"] as? String)
            return posted.count == 1
                ? Self.json(#"{"error":"dispatch retry"}"#, status: 503)
                : Self.json(#"{"id":"created","status":"running","opening_turn_id":"turn","created_at":"2026-11-29T01:00:00Z","updated_at":"2026-11-29T01:00:00Z"}"#)
        }
        let store = SessionStore(connection: connection, cache: InMemoryThreadCache())
        let repo = try XCTUnwrap(connection.repository)
        _ = try await repo.agentSettings()
        let message = "Open with a photo"
        let data = Data([0x89, 0x50, 0x4E, 0x47])
        let launch = NewChatLaunch(submission: NewChatSubmission(
            agent: "codex", project: nil, worktree: false, model: "fixture-model",
            reasoningEffort: "", prompt: message, mentionTokens: [:],
            attachments: [AttachmentUpload(name: "test.png", mimeType: "image/png", size: data.count, data: data)],
            planRequested: true, intent: .message(message)
        ), route: nil)
        let failure = await launch.perform(store: store)
        XCTAssertEqual(failure, "dispatch retry")
        profile = "replacement-profile"
        _ = try await repo.agentSettings()
        let result = await launch.perform(store: store)
        XCTAssertNil(result)
        XCTAssertEqual(launch.sessionID, "created")
        XCTAssertEqual(store.initialTurn(for: "created")?.user, message, "The created thread opens showing its first message")
        XCTAssertNotNil(store.details["created"], "The thread is loaded before it opens")
        let duplicate = await launch.perform(store: store)
        XCTAssertNil(duplicate)
        XCTAssertEqual(posted.count, 2)
        XCTAssertEqual(posted.first, posted.last)
        XCTAssertEqual(posted.first?["model_profile_id"] as? String, "original-profile")
        XCTAssertNotNil(posted.first?["idempotency_key"] as? String)
        XCTAssertNil(posted.first?["title"])
        let opening = try XCTUnwrap(posted.first?["initial_message"] as? [String: Any])
        XCTAssertEqual(opening["text"] as? String, message)
        XCTAssertEqual(opening["plan_requested"] as? Bool, true)
        XCTAssertNil(opening["client_request_id"], "Thread creation uses the outer client_message_id")
        let images = try XCTUnwrap(opening["images"] as? [[String: String]])
        XCTAssertEqual(images, [["media_type": "image/png", "base64": data.base64EncodedString()]])
    }

    func testCloudCreationOmitsPromptFromTitleWhenSendingASeparateTurn() async throws {
        let message = "Inspect the first release"
        var posts: [String] = []
        let connection = try await connect(#"{"create_with_initial_message":false}"#) { request in
            switch (request.httpMethod, request.url?.path) {
            case ("POST", "/v1/threads"):
                posts.append("thread")
                let body = try Self.body(request)
                XCTAssertNil(body["title"])
                XCTAssertNil(body["initial_message"])
                return Self.json(#"{"id":"thread","title":"","status":"idle","turn_epoch":0,"created_at":"2026-11-29T01:00:00Z","updated_at":"2026-11-29T01:00:00Z"}"#, status: 201)
            case ("POST", "/v1/threads/thread/turns"):
                posts.append("turn")
                let body = try Self.body(request)
                XCTAssertEqual(body["text"] as? String, message)
                return Self.json(ThreadWireFixture.admission("first", queued: true), status: 202)
            case ("GET", "/v1/threads/thread"):
                return Self.json(Self.thread)
            case ("GET", "/v1/threads/thread/messages"):
                return Self.json(Self.history(sequence: 1, oldest: 1, checkpoint: 1, earlier: false, embedQueue: true))
            default:
                XCTFail("Unexpected request \(request.httpMethod ?? "") \(request.url?.path ?? "")")
                throw URLError(.unsupportedURL)
            }
        }
        let store = SessionStore(connection: connection, cache: InMemoryThreadCache())
        let launch = NewChatLaunch(submission: NewChatSubmission(
            agent: "codex", project: nil, worktree: nil, model: "fixture-model", reasoningEffort: "",
            prompt: message, mentionTokens: [:], attachments: [], planRequested: false, intent: .message(message)
        ), route: nil)
        let failure = await launch.perform(store: store)
        XCTAssertNil(failure)
        XCTAssertEqual(posts, ["thread", "turn"])
    }

    func testCanonicalGitPreservesRepoSelectorRenameAndUnavailablePatch() async throws {
        let connection = try await connect(#"{"git_diff":true}"#) { request in
            switch request.url?.path {
            case "/v1/threads/thread/repo":
                return Self.json(#"{"sandbox_warm":false,"repos":[{"repo":"org/example","mount_dir":"app","branch":"work","head_sha":"abcdef0","dirty":true}]}"#)
            case "/v1/threads/thread/repo/changes":
                XCTAssertEqual(Self.query(request)["repo"], "app")
                return Self.json(#"{"base":"abcdef0","files":[{"path":"new file.swift","old_path":"old+file.swift","status":"renamed","added":3,"deleted":1}],"total_added":3,"total_deleted":1}"#)
            case "/v1/threads/thread/repo/diff":
                XCTAssertEqual(Self.query(request), [
                    "repo": "app", "path": "new file.swift", "old_path": "old+file.swift", "base": "abcdef0",
                ])
                return Self.json(#"{"path":"new file.swift","patch":"","available":false}"#)
            default:
                throw URLError(.unsupportedURL)
            }
        }
        let repo = try XCTUnwrap(connection.repository as? CloudSessionRepository)
        let info = try await repo.repoInfo(sessionID: "thread")
        XCTAssertTrue(info.git)
        XCTAssertEqual(info.repos?.first?.headSHA, "abcdef0")
        let selector = try XCTUnwrap(info.repos?.first?.selector)
        let changes = try await repo.repoChanges(sessionID: "thread", repo: selector)
        XCTAssertEqual(changes.totalAdded, 3)
        let file = try XCTUnwrap(changes.files.first)
        let patch = try await repo.repoFileDiff(sessionID: "thread", file: file, base: changes.base, repo: selector)
        XCTAssertEqual(patch.available, false)
    }

    func testPushRegistrationUsesCloudMethodsAndInstallationID() async throws {
        var calls: [String] = []
        let connection = try await connect(#"{"push":true}"#) { request in
            guard request.url?.path == "/v1/devices/push", let method = request.httpMethod else {
                throw URLError(.unsupportedURL)
            }
            calls.append(method)
            switch method {
            case "GET":
                return Self.json(#"{"configured":true}"#)
            case "POST":
                let body = try Self.body(request)
                XCTAssertEqual(body["installation_id"] as? String, "installation")
                XCTAssertEqual(body["environment"] as? String, "development")
                XCTAssertEqual(body["token"] as? String, String(repeating: "ab", count: 32))
            case "DELETE":
                XCTAssertNotNil(Self.query(request)["installation_id"]?.nilIfEmpty)
            default:
                XCTFail("Unexpected push method \(method)")
            }
            return Self.json("", status: 204)
        }
        let sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
        let system = SystemIntegrationStore(
            connection: connection, navigation: NavigationStore(), sessions: sessions,
            bots: BotStore(connection: connection, sessions: sessions, toasts: ToastStore()),
            preferences: AppPreferences(defaults: defaults), defaults: defaults
        )
        system.notificationsEnabled = false
        XCTAssertTrue(system.supportsPush)
        await system.activate()
        XCTAssertTrue(system.serverConfigured)

        let repo = try XCTUnwrap(connection.repository as? CloudSessionRepository)
        let api = PushRegistrationAPI(client: repo.client, mode: .cloud, installationID: "installation")
        try await api.register(token: String(repeating: "ab", count: 32), environment: "development")
        try await api.unregister()
        XCTAssertEqual(calls, ["DELETE", "GET", "POST", "DELETE"])
    }

    func testMissingOptionalCapabilitiesSendNoRequests() async throws {
        let connection = try await connect("{}") { _ in
            XCTFail("Unavailable feature attempted an HTTP request")
            throw URLError(.unsupportedURL)
        }
        XCTAssertFalse(connection.supportsFeed)
        XCTAssertFalse(connection.supportsGitChanges)
        XCTAssertFalse(connection.supportsQueueControls)
        XCTAssertFalse(connection.supportsSSECheckpoint)
        let repo = try XCTUnwrap(connection.repository)
        do {
            _ = try await repo.listFeed()
            XCTFail("Unavailable feed returned an empty inbox")
        } catch APIError.unsupported { }
        do {
            _ = try await repo.repoInfo(sessionID: "thread")
            XCTFail("Unavailable Git returned a fake status")
        } catch APIError.unsupported { }
        do {
            _ = try await repo.mutateQueue(sessionID: "thread", mutation: .delete(id: "one"))
            XCTFail("Unavailable queue edit reported success")
        } catch APIError.unsupported { }
    }

    private func connect(
        _ features: String,
        handler: @escaping (URLRequest) async throws -> (Int, String, String)
    ) async throws -> ConnectionStore {
        CloudParityURLProtocol.handler = { request in
            switch request.url?.path {
            case "/.well-known/jaz-server":
                return Self.json(#"{"mode":"cloud","auth":"bearer","capabilities":\#(features)}"#)
            case "/v1/auth/me":
                return Self.json(#"{"role":"member"}"#)
            default:
                return try await handler(request)
            }
        }
        let connection = ConnectionStore(settings: BackendSettings(defaults: defaults), session: transport)
        let error = await connection.connect(rawURL: endpoint, bearerToken: "fixture")
        XCTAssertNil(error)
        XCTAssertTrue(connection.isCloud)
        return connection
    }

    private static let thread = #"{"id":"thread","status":"running","latest_event_seq":40,"created_at":"2026-11-29T01:00:00Z","updated_at":"2026-11-29T01:00:00Z"}"#

    private static func json(_ data: String, status: Int = 200) -> (Int, String, String) {
        (status, "application/json", data)
    }

    private static func body(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: request.bodyData()) as? [String: Any])
    }

    private static func query(_ request: URLRequest) -> [String: String] {
        let items = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        return Dictionary(uniqueKeysWithValues: items.compactMap { item in item.value.map { (item.name, $0) } })
    }

    private static func history(
        sequence: Int, oldest: Int, checkpoint: Int, earlier: Bool,
        head: Int = 40, revision: Int = 0, embedQueue: Bool = false, role: String = "user"
    ) -> String {
        #"""
        {"session":{"id":"thread","slug":"thread","status":"idle","runtime":"acp","backend":"cloud",
        "created_at":"2026-11-29T01:00:00Z","updated_at":"2026-11-29T01:00:00Z"},
        "messages":[{"seq":\#(sequence),"role":"\#(role)","content":"Message","created_at":"2026-11-29T01:00:00Z"}],
        "events":[],"has_earlier":\#(earlier),"oldest_seq":\#(oldest),"server_head_seq":\#(head),
        "replay_cursor":\#(checkpoint),"last_seq":\#(checkpoint),"latest_event_seq":\#(checkpoint),
        "history_revision":\#(revision),"acp_state":"idle"\#(embedQueue ? #","queue":[],"pending_steers":[],"allowed_actions":[],"revision":"empty""# : "")}
        """#
    }

    private static func frame(_ sequence: Int, type: String = "acp_thought") -> String {
        "id: \(sequence)\r\nevent: \(type)\r\n"
            + #"data: {"seq":\#(sequence),"session_id":"thread","type":"\#(type)","at":"2026-11-29T01:00:00Z"}"#
            + "\r\n\r\n"
    }

    private static func queue(_ ids: [String], firstText: String, pending: Bool = false) -> String {
        let items = ids.map { id in
            let text = id == "one" ? firstText : id
            return ThreadWireFixture.row(id, message: #"{"text":"\#(text)"}"#)
        }
        let steer = ThreadWireFixture.row("one", message: #"{"text":"\#(firstText)"}"#, pending: true)
        return ThreadWireFixture.queue(items, pending: pending ? [steer] : [])
    }
}
