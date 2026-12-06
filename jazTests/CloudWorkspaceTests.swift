import XCTest
@testable import jaz

@MainActor
final class CloudWorkspaceTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var settings: BackendSettings!
    private var session: URLSession!
    private var targets: [String] = []

    override func setUp() async throws {
        suiteName = "CloudWorkspaceTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        settings = BackendSettings(defaults: defaults)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CloudWorkspaceURLProtocol.self]
        session = URLSession(configuration: config)
    }

    override func tearDown() async throws {
        for target in targets {
            settings.setToken(nil, for: target)
        }
        session.invalidateAndCancel()
        CloudWorkspaceURLProtocol.handler = nil
        CloudWorkspaceURLProtocol.rawHandler = nil
        defaults.removePersistentDomain(forName: suiteName)
    }

    // MARK: - Saved Cloud Workspaces

    func testBackendSettingsPreservesBothCloudEndpointsAndTokens() throws {
        let cloudA = freshTarget()
        let cloudB = freshTarget()
        let localMac = freshTarget()

        settings.setToken("token-a", for: cloudA)
        settings.upsertEndpoint(url: cloudA, label: "Cloud A", mode: .cloud, orgName: "Org A", userEmail: "a@example.invalid")
        settings.setToken("token-local", for: localMac)
        settings.upsertEndpoint(url: localMac, label: "Local Mac", mode: .local)

        XCTAssertEqual(settings.cloudEndpoint?.url, cloudA)
        XCTAssertEqual(settings.cloudEndpoint?.orgName, "Org A")
        XCTAssertEqual(settings.localEndpoints.map(\.url), [localMac])

        settings.setToken("token-b", for: cloudB)
        settings.upsertEndpoint(url: cloudB, label: "Cloud B", mode: .cloud, orgName: "Org B", userEmail: "b@example.invalid")

        XCTAssertEqual(settings.endpoint(for: cloudB)?.orgName, "Org B")
        XCTAssertEqual(settings.endpoint(for: cloudB)?.userEmail, "b@example.invalid")
        XCTAssertEqual(Set(settings.cloudEndpoints.map(\.url)), Set([cloudA, cloudB]))
        XCTAssertEqual(settings.endpoint(for: cloudA)?.orgName, "Org A")
        XCTAssertEqual(settings.token(for: cloudA), "token-a")
        XCTAssertEqual(settings.token(for: cloudB), "token-b")
        XCTAssertEqual(settings.token(for: localMac), "token-local")
    }

    func testBackendSettingsReloadPreservesSavedCloudEndpoints() throws {
        let cloudOld = freshTarget()
        let cloudActive = freshTarget()
        let localMac = freshTarget()

        let seeded = [
            SavedEndpoint(id: cloudOld, url: cloudOld, label: "Old Cloud", mode: .cloud, lastConnectedAt: Date(timeIntervalSince1970: 100)),
            SavedEndpoint(id: cloudActive, url: cloudActive, label: "Active Cloud", mode: .cloud, lastConnectedAt: Date(timeIntervalSince1970: 200)),
            SavedEndpoint(id: localMac, url: localMac, label: "Local Mac", mode: .local, lastConnectedAt: nil)
        ]
        defaults.set(try JSONEncoder().encode(seeded), forKey: "jaz.savedEndpoints")
        defaults.set(cloudActive, forKey: "jaz.backendUrl")
        settings.setToken("old-tok", for: cloudOld)
        settings.setToken("active-tok", for: cloudActive)

        let reloaded = BackendSettings(defaults: defaults)
        XCTAssertEqual(reloaded.cloudEndpoint?.url, cloudActive)
        XCTAssertEqual(Set(reloaded.cloudEndpoints.map(\.url)), Set([cloudOld, cloudActive]))
        XCTAssertEqual(reloaded.localEndpoints.map(\.url), [localMac])
        XCTAssertEqual(reloaded.token(for: cloudOld), "old-tok")
        XCTAssertEqual(reloaded.token(for: cloudActive), "active-tok")
    }

    // MARK: - Cloud Event & Model Projection

    func testCloudEventMapperProjectsRichSSESnapshotAndUserState() throws {
        let threadJSON = #"""
        {
          "id": "thr_01",
          "org_id": "org_01",
          "owner_user_id": "usr_01",
          "space_id": "spc_eng",
          "visibility": "space",
          "title": "Investigate staging latency",
          "status": "idle",
          "model_profile_id": "prof_gpt",
          "model": "gpt-6.1-sol",
          "reasoning_effort": "high",
          "last_seq": 8,
          "user_state": {
            "pinned": true,
            "archived": false,
            "last_read_seq": 5,
            "personal_sources_enabled": true
          },
          "created_at": "2026-11-23T10:00:00Z",
          "updated_at": "2026-11-23T10:05:00Z"
        }
        """#
        let thread = try JSONDecoder().decode(CloudThread.self, from: Data(threadJSON.utf8))
        let session = CloudEventMapper.session(from: thread)
        XCTAssertEqual(session.id, "thr_01")
        XCTAssertEqual(session.spaceID, "spc_eng")
        XCTAssertEqual(session.visibility, "space")
        XCTAssertEqual(session.pinned, true)
        XCTAssertEqual(session.archived, false)
        XCTAssertEqual(session.unread, true)
        XCTAssertEqual(session.model, "gpt-6.1-sol")
        XCTAssertEqual(session.reasoningEffort, "high")
        XCTAssertTrue(session.isACP)

        let sse = """
        id: 1
        event: user_message
        data: {"seq":1,"thread_id":"thr_01","turn_epoch":1,"type":"user_message","payload":{"text":"Check p99"},"created_at":"2026-11-23T10:00:01Z"}

        id: 2
        event: thinking_delta
        data: {"seq":2,"thread_id":"thr_01","turn_epoch":1,"type":"thinking_delta","payload":{"delta":"Checking metrics"},"created_at":"2026-11-23T10:00:02Z"}

        id: 3
        event: tool_call
        data: {"seq":3,"thread_id":"thr_01","turn_epoch":1,"type":"tool_call","payload":{"call_id":"call_1","tool":"commandExecution","title":"kubectl top pods","status":"running","arguments":{"command":"kubectl top pods"}},"created_at":"2026-11-23T10:00:03Z"}

        id: 4
        event: tool_delta
        data: {"seq":4,"thread_id":"thr_01","turn_epoch":1,"type":"tool_delta","payload":{"call_id":"call_1","delta":"api-0 220m 412Mi\\n"},"created_at":"2026-11-23T10:00:04Z"}

        id: 5
        event: tool_result
        data: {"seq":5,"thread_id":"thr_01","turn_epoch":1,"type":"tool_result","payload":{"call_id":"call_1","tool":"commandExecution","status":"completed","output":"api-0 220m 412Mi\\n"},"created_at":"2026-11-23T10:00:05Z"}

        id: 6
        event: assistant_delta
        data: {"seq":6,"thread_id":"thr_01","turn_epoch":1,"type":"assistant_delta","payload":{"delta":"p99 spiked due to "},"created_at":"2026-11-23T10:00:06Z"}

        id: 7
        event: assistant_delta
        data: {"seq":7,"thread_id":"thr_01","turn_epoch":1,"type":"assistant_delta","payload":{"delta":"DB pool saturation."},"created_at":"2026-11-23T10:00:07Z"}

        id: 8
        event: turn_completed
        data: {"seq":8,"thread_id":"thr_01","turn_epoch":1,"type":"turn_completed","payload":{"status":"completed"},"created_at":"2026-11-23T10:00:08Z"}

        """

        let parsed = CloudEventMapper.parseSSEEvents(from: Data(sse.utf8))
        XCTAssertEqual(parsed.count, 8)

        let snapshot = CloudEventMapper.projectSnapshot(thread: thread, events: parsed)
        XCTAssertEqual(snapshot.messages?.count, 1)
        XCTAssertEqual(snapshot.messages?.first?.role, "user")
        XCTAssertEqual(snapshot.messages?.first?.content, "Check p99")
        XCTAssertEqual(snapshot.acpState, "idle")
        XCTAssertEqual(snapshot.latestEventSeq, 8)

        let events = snapshot.events ?? []
        XCTAssertTrue(events.contains(where: { $0.type == "acp_thought" && $0.acp?.thought == "Checking metrics" }))
        let toolEvents = events.filter { $0.type == "acp_tool" }
        XCTAssertEqual(toolEvents.count, 3)
        let completedTool = try XCTUnwrap(toolEvents.last?.acp?.toolCalls?.first)
        XCTAssertEqual(completedTool.id, "call_1")
        XCTAssertEqual(completedTool.status, "completed")
        XCTAssertEqual(completedTool.kind, "execute")
        XCTAssertEqual(completedTool.content?.first?.text, "api-0 220m 412Mi\n")

        let assistantText = events
            .filter { $0.type == "acp_message" }
            .compactMap(\.content)
            .joined()
        XCTAssertEqual(assistantText, "p99 spiked due to DB pool saturation.")
    }

    func testCloudEventMapperProjectsBotThreadRepliesAsRoomMessages() throws {
        let botThread = try JSONDecoder().decode(CloudThread.self, from: Data(#"""
        {
          "id": "bot_main",
          "source_type": "bot",
          "source_id": "bot_main",
          "title": "Chief of Staff",
          "status": "idle",
          "updated_at": "2026-11-23T10:00:00Z"
        }
        """#.utf8))
        let events = try JSONDecoder().decode([CloudSessionEvent].self, from: Data(#"""
        [
          {"seq":1,"thread_id":"bot_main","turn_epoch":1,"type":"user_message","payload":{"text":"Morning brief"},"created_at":"2026-11-23T10:00:01Z"},
          {"seq":2,"thread_id":"bot_main","turn_epoch":1,"type":"assistant_delta","payload":{"delta":"Two meetings "},"created_at":"2026-11-23T10:00:02Z"},
          {"seq":3,"thread_id":"bot_main","turn_epoch":1,"type":"assistant_delta","payload":{"delta":"today."},"created_at":"2026-11-23T10:00:03Z"},
          {"seq":4,"thread_id":"bot_main","turn_epoch":1,"type":"turn_completed","payload":{},"created_at":"2026-11-23T10:00:04Z"}
        ]
        """#.utf8))

        let snapshot = CloudEventMapper.projectSnapshot(thread: botThread, events: events)
        let roomMessages = (snapshot.events ?? []).compactMap(\.roomMessage)
        XCTAssertEqual(roomMessages.count, 1)
        XCTAssertEqual(roomMessages.first?.speaker, "bot")
        XCTAssertEqual(roomMessages.first?.name, "Chief of Staff")
        XCTAssertEqual(roomMessages.first?.text, "Two meetings today.")
    }

    // MARK: - CloudSessionRepository End-to-End API Contracts

    /// A message sent while the bot answers another waits its turn, and the
    /// server records it only when that turn is over. Its reply used to be
    /// taken as finished at the earlier turn's ending, before its own
    /// message existed, so the message left the screen until a later load.
    func testAMessageQueuedBehindARunningTurnFollowsItsOwnReply() async throws {
        let baseURL = freshTarget()
        var turnRequest: [String: Any] = [:]
        CloudWorkspaceURLProtocol.handler = { request in
            switch (request.httpMethod ?? "GET", request.url?.path ?? "") {
            case ("POST", "/v1/threads/bot_main/turns"):
                turnRequest = try XCTUnwrap(JSONSerialization.jsonObject(with: try request.bodyData()) as? [String: Any])
                return (202, "application/json", #"""
                {"turn": {"id": "turn_9", "thread_id": "bot_main", "turn_epoch": 0, "status": "queued"}, "queued": true, "replayed": false}
                """#)
            case ("GET", "/v1/threads/bot_main/events"):
                return (200, "text/event-stream", """
                data: {"seq":11,"thread_id":"bot_main","turn_epoch":3,"type":"assistant_delta","payload":{"delta":"Earlier reply"},"created_at":"2026-11-23T11:06:01Z"}

                data: {"seq":12,"thread_id":"bot_main","turn_epoch":0,"type":"turn_queued","payload":{"turn_id":"turn_9"},"created_at":"2026-11-23T11:06:02Z"}

                data: {"seq":13,"thread_id":"bot_main","turn_epoch":3,"type":"turn_completed","payload":{},"created_at":"2026-11-23T11:06:03Z"}

                data: {"seq":14,"thread_id":"bot_main","turn_epoch":4,"type":"user_message","payload":{"text":"And the paint shop","turn_id":"turn_9"},"created_at":"2026-11-23T11:06:04Z"}

                data: {"seq":15,"thread_id":"bot_main","turn_epoch":4,"type":"assistant_delta","payload":{"delta":"Its own reply"},"created_at":"2026-11-23T11:06:05Z"}

                data: {"seq":16,"thread_id":"bot_main","turn_epoch":4,"type":"turn_completed","payload":{},"created_at":"2026-11-23T11:06:06Z"}

                """)
            default:
                throw URLError(.badURL)
            }
        }
        let repo = CloudSessionRepository(client: APIClient(baseURL: baseURL, token: "cloud-jwt", session: session))

        var streamed: [AgentStreamEvent] = []
        for try await event in repo.streamMessage(
            sessionID: "bot_main",
            request: SendMessageRequest(message: "And the paint shop", attachmentIDs: nil, planRequested: nil, voice: nil, clientRequestID: "send-1")
        ) {
            streamed.append(event)
        }

        XCTAssertEqual(streamed.map(\.type), ["accepted", "delta"], "The earlier turn's ending is not this message's")
        XCTAssertEqual(streamed.last?.delta, "Its own reply")
        XCTAssertEqual(turnRequest["client_request_id"] as? String, "send-1", "A send tried again names itself the same way, so the server records it once")
    }

    func testASendTheServerAlreadyAnsweredHasNoReplyToFollow() throws {
        let finished = try JSONDecoder().decode(CloudTurn.self, from: Data(#"{"id":"turn_9","thread_id":"bot_main","turn_epoch":4,"status":"completed"}"#.utf8))
        XCTAssertTrue(CloudReplyWindow(turn: finished, replayed: true, text: "And the paint shop").isOver)
        XCTAssertFalse(CloudReplyWindow(turn: finished, replayed: false, text: "And the paint shop").isOver)
    }

    func testCloudSessionRepositoryThreadsTurnsCancelSteerAndUserState() async throws {
        let baseURL = freshTarget()
        var capturedRequests: [(method: String, path: String, query: String?, body: String?)] = []

        CloudWorkspaceURLProtocol.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer cloud-jwt")
            let method = request.httpMethod ?? "GET"
            let path = try XCTUnwrap(request.url?.path)
            let query = request.url?.query
            let body = try? String(decoding: request.bodyData(), as: UTF8.self)
            capturedRequests.append((method, path, query, body))

            switch (method, path) {
            case ("GET", "/v1/models"):
                return (200, "application/json", #"""
                {
                  "models": [
                    {
                      "profile_id": "prof_sol",
                      "display_name": "OpenAI",
                      "provider": "openai",
                      "default_model": "gpt-6.1-sol",
                      "models": ["gpt-6.1-sol", "gpt-5.4"],
                      "default_effort": "high"
                    }
                  ]
                }
                """#)
            case ("GET", "/v1/threads"):
                return (200, "application/json", #"""
                {
                  "threads": [
                    {
                      "id": "thr_personal",
                      "title": "Personal chat",
                      "status": "idle",
                      "pinned": true,
                      "archived": false,
                      "updated_at": "2026-11-23T11:00:00Z"
                    },
                    {
                      "id": "thr_archived",
                      "title": "Old chat",
                      "status": "idle",
                      "pinned": false,
                      "archived": true,
                      "updated_at": "2026-11-20T11:00:00Z"
                    },
                    {
                      "id": "bot_main",
                      "source_type": "bot",
                      "title": "Bot",
                      "status": "idle",
                      "updated_at": "2026-11-23T11:01:00Z"
                    }
                  ]
                }
                """#)
            case ("POST", "/v1/threads"):
                let payload = try JSONDecoder().decode([String: String].self, from: try request.bodyData())
                XCTAssertEqual(payload["space_id"], "spc_eng")
                XCTAssertEqual(payload["model_profile_id"], "prof_sol")
                XCTAssertEqual(payload["model"], "gpt-6.1-sol")
                XCTAssertEqual(payload["reasoning_effort"], "xhigh")
                return (201, "application/json", #"""
                {
                  "id": "thr_new",
                  "space_id": "spc_eng",
                  "visibility": "space",
                  "title": "Plan Q1",
                  "status": "idle",
                  "model": "gpt-6.1-sol",
                  "reasoning_effort": "xhigh",
                  "updated_at": "2026-11-23T11:05:00Z"
                }
                """#)
            case ("PUT", "/v1/threads/thr_new/user-state"):
                return (200, "application/json", #"{"pinned":true,"archived":false,"last_read_seq":0}"#)
            case ("GET", "/v1/threads/thr_new"):
                return (200, "application/json", #"""
                {
                  "id": "thr_new",
                  "space_id": "spc_eng",
                  "title": "Plan Q1",
                  "status": "idle",
                  "pinned": true,
                  "updated_at": "2026-11-23T11:06:00Z"
                }
                """#)
            case ("POST", "/v1/threads/thr_new/turns"):
                return (201, "application/json", #"""
                {
                  "turn": {"id": "turn_1", "thread_id": "thr_new", "turn_epoch": 1, "status": "queued"},
                  "replayed": false
                }
                """#)
            case ("GET", "/v1/threads/thr_new/events"):
                return (200, "text/event-stream", """
                data: {"seq":1,"thread_id":"thr_new","turn_epoch":1,"type":"thinking_delta","payload":{"delta":"Planning"},"created_at":"2026-11-23T11:06:01Z"}

                data: {"seq":2,"thread_id":"thr_new","turn_epoch":1,"type":"assistant_delta","payload":{"delta":"Done!"},"created_at":"2026-11-23T11:06:02Z"}

                data: {"seq":3,"thread_id":"thr_new","turn_epoch":1,"type":"turn_completed","payload":{},"created_at":"2026-11-23T11:06:03Z"}

                """)
            case ("POST", "/v1/threads/thr_new/steer"):
                let payload = try JSONDecoder().decode([String: String].self, from: try request.bodyData())
                XCTAssertEqual(payload["mode"], "steer")
                XCTAssertEqual(payload["text"], "Focus on iOS")
                return (202, "application/json", #"{"mode":"steer"}"#)
            case ("POST", "/v1/threads/thr_new/cancel"):
                return (200, "application/json", #"{"canceled":true,"thread_id":"thr_new"}"#)
            default:
                throw URLError(.badURL)
            }
        }

        let repo = CloudSessionRepository(client: APIClient(baseURL: baseURL, token: "cloud-jwt", session: session))

        let settings = try await repo.agentSettings()
        XCTAssertEqual(settings.enabledAgents, ["prof_sol"])
        XCTAssertEqual(settings.agentDisplayName(for: "prof_sol"), "OpenAI")
        XCTAssertEqual(settings.agentLogoKey(for: "prof_sol"), "codex")
        XCTAssertEqual(settings.models(for: "prof_sol").map(\.value), ["gpt-6.1-sol", "gpt-5.4"])

        let active = try await repo.listSessions()
        XCTAssertEqual(active.map(\.id), ["thr_personal"])
        XCTAssertEqual(active.first?.pinned, true)

        let archived = try await repo.listArchivedSessions()
        XCTAssertEqual(archived.map(\.id), ["thr_archived"])

        let created = try await repo.createSession(CreateSessionRequest(
            title: "Plan Q1",
            runtime: "acp",
            agent: "codex",
            directory: nil,
            worktree: nil,
            modelProvider: nil,
            model: "gpt-6.1-sol",
            reasoningEffort: "xhigh",
            spaceID: "spc_eng"
        ))
        XCTAssertEqual(created.id, "thr_new")
        XCTAssertEqual(created.spaceID, "spc_eng")

        let pinned = try await repo.setSessionPinned(id: "thr_new", pinned: true)
        XCTAssertEqual(pinned.pinned, true)

        var streamed: [AgentStreamEvent] = []
        for try await event in repo.streamMessage(
            sessionID: "thr_new",
            request: SendMessageRequest(message: "Draft plan", attachmentIDs: nil, planRequested: nil, voice: nil)
        ) {
            streamed.append(event)
        }
        XCTAssertEqual(streamed.map(\.type), ["accepted", "reasoning", "delta"])
        XCTAssertEqual(streamed.first { $0.type == "reasoning" }?.reasoning, "Planning")
        XCTAssertEqual(streamed.last?.delta, "Done!")

        try await repo.steerThread(id: "thr_new", text: "Focus on iOS", mode: .steer)
        try await repo.cancelSession(id: "thr_new")
        XCTAssertTrue(capturedRequests.contains(where: { $0.method == "POST" && $0.path == "/v1/threads/thr_new/cancel" }))
    }

    func testCloudSpacesBoardsSandboxedWidgetsAndTicketRefresh() async throws {
        let baseURL = freshTarget()
        var widgetTicketsSeen: [String?] = []
        var upgraded = false

        CloudWorkspaceURLProtocol.handler = { request in
            let method = request.httpMethod ?? "GET"
            let path = try XCTUnwrap(request.url?.path)
            switch (method, path) {
            case ("GET", "/v1/spaces"):
                return (200, "application/json", #"""
                {"spaces":[{"id":"spc_1","name":"Engineering","visibility":"team","created_at":"2026-11-23T10:00:00Z"}]}
                """#)
            case ("POST", "/v1/spaces"):
                return (201, "application/json", #"""
                {"id":"spc_2","name":"Product","visibility":"private","created_at":"2026-11-23T10:05:00Z"}
                """#)
            case ("GET", "/v1/apps"):
                guard request.url?.query == "kind=board" else {
                    XCTAssertNil(request.url?.query)
                    return (200, "application/json", #"{"apps":[{"id":"app_1","title":"Report","kind":"document","current_version":1}]}"#)
                }
                if upgraded {
                    return (200, "application/json", #"{"apps":[]}"#)
                }
                return (400, "application/json", #"{"error":"kind must be artifact or document"}"#)
            case ("POST", "/v1/apps"):
                XCTAssertTrue(upgraded)
                return (201, "application/json", #"{"app":{"id":"brd_new","title":"After upgrade","kind":"board"}}"#)
            case ("POST", "/v1/boards"):
                XCTAssertFalse(upgraded)
                return (201, "application/json", #"{"id":"brd_3","name":"Iterations","visibility":"private"}"#)
            case ("GET", "/v1/apps/brd_1/board"):
                if upgraded {
                    return (200, "application/json", #"{"tiles":[]}"#)
                }
                return (404, "text/plain", "404 page not found")
            case ("GET", "/v1/apps/brd_1"):
                if upgraded {
                    return (200, "application/json", #"{"app":{"id":"brd_1","title":"Migrated board","kind":"board"}}"#)
                }
                return (404, "application/json", #"{"error":"app not found"}"#)
            case ("GET", "/v1/boards"):
                return (200, "application/json", #"""
                {"boards":[
                  {"id":"brd_1","name":"My Focus","visibility":"private","widget_count":1,"updated_at":"2026-11-23T10:00:00Z"},
                  {"id":"brd_2","name":"Ops Team","visibility":"team","widget_count":2,"updated_at":"2026-11-23T10:10:00Z"}
                ]}
                """#)
            case ("GET", "/v1/boards/brd_1"):
                XCTAssertFalse(upgraded)
                return (200, "application/json", #"""
                {
                  "board": {"id":"brd_1","name":"My Focus","visibility":"private"},
                  "widgets": [
                    {
                      "id": "item_1",
                      "board_id": "brd_1",
                      "widget_id": "wid_1",
                      "title": "Build Status",
                      "current_version": 3,
                      "loop_id": "loop_1",
                      "widget_kind": "loop",
                      "updated_at": "2026-11-23T10:09:00Z"
                    },
                    {
                      "widget_id":"wid_2","app_id":"app_2","loop_id":"loop_2",
                      "title":"Published legacy tile","current_version":2
                    }
                  ]
                }
                """#)
            case ("GET", "/v1/widgets/wid_1/content"):
                let components = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)
                XCTAssertEqual(components?.queryItems?.first(where: { $0.name == "version" })?.value, "3")
                let ticket = components?.queryItems?.first(where: { $0.name == "ticket" })?.value
                widgetTicketsSeen.append(ticket)
                if ticket == "stale-ticket" {
                    return (401, "application/json", #"{"error":"ticket expired"}"#)
                }
                XCTAssertEqual(ticket, "fresh-ticket")
                return (200, "text/html", "<div>All checks green</div>")
            case ("GET", "/v1/auth/me"):
                return (200, "application/json", #"""
                {
                  "user_id": "usr_1",
                  "org_id": "org_1",
                  "org_name": "CAS",
                  "email": "member@example.invalid",
                  "resource_ticket": {"token": "fresh-ticket", "expires_at": "2099-01-01T00:00:00Z"}
                }
                """#)
            default:
                throw URLError(.badURL)
            }
        }

        let staleTicket = AuthResourceTicket(token: "stale-ticket", expiresAt: "2099-01-01T00:00:00Z")
        let repo = CloudSessionRepository(
            client: APIClient(baseURL: baseURL, token: "cloud-jwt", session: session),
            initialTicket: staleTicket
        )

        let spaces = try await repo.listSpaces()
        XCTAssertEqual(spaces.map(\.name), ["Engineering"])
        let createdSpace = try await repo.createSpace(name: "Product", visibility: "private")
        XCTAssertEqual(createdSpace.id, "spc_2")

        let createdBoard = try await repo.createBoard(name: "Iterations")
        XCTAssertEqual(createdBoard.title, "Iterations")
        XCTAssertTrue(createdBoard.isBoard)

        let apps = try await repo.listApps()
        XCTAssertEqual(apps.map(\.id), ["app_1", "brd_1", "brd_2"], "An older Cloud's boards join its apps")
        let boards = apps.filter(\.isBoard)
        XCTAssertEqual(boards.count, 2)
        XCTAssertTrue(boards[0].isPersonal)
        XCTAssertFalse(boards[1].isPersonal)

        let detail = try await repo.boardDetail(id: "brd_1")
        XCTAssertEqual(detail.app.title, "My Focus")
        XCTAssertEqual(detail.layout.tiles.map(\.contentSource), [
            .legacyWidget(id: "wid_1", version: 3), .app(id: "app_2", contentKey: .legacyRevision(2))
        ])

        let item = try XCTUnwrap(detail.layout.tiles.first)
        XCTAssertEqual(item.loopID, "loop_1")
        let source = try XCTUnwrap(item.contentSource)
        let content = try await repo.appContent(source)
        XCTAssertEqual(content, .html("<div>All checks green</div>"))
        XCTAssertEqual(widgetTicketsSeen, ["stale-ticket", "fresh-ticket"])

        upgraded = true
        let upgradedApps = try await repo.listApps()
        XCTAssertEqual(upgradedApps.map(\.id), ["app_1"], "A Cloud that keeps boards as apps is not asked for the old ones")
        let migrated = try await repo.boardDetail(id: "brd_1")
        XCTAssertEqual(migrated.app.title, "Migrated board")
        let composite = try await repo.createBoard(name: "After upgrade")
        XCTAssertEqual(composite.id, "brd_new")
    }

    func testCompositeBoardListCreateAndPublishedTilesUseApps() async throws {
        let baseURL = freshTarget()
        var issuedTickets: [String] = []
        CloudWorkspaceURLProtocol.handler = { request in
            let url = try XCTUnwrap(request.url)
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            switch (request.httpMethod ?? "GET", url.path) {
            case ("GET", "/v1/auth/me"):
                return (200, "application/json", #"{"user_id":"usr_1","org_id":"org_1","org_name":"Workspace","email":"member@example.invalid"}"#)
            case ("GET", "/v1/apps"):
                return (200, "application/json", #"""
                {"apps":[
                  {"id":"brd_1","title":"Builds","kind":"board","visibility":"private","is_owner":true},
                  {"id":"app_2","title":"Notes","kind":"document","visibility":"team","owner_display_name":"Maya","current_version":2}
                ]}
                """#)
            case ("POST", "/v1/apps"):
                let input = try JSONDecoder().decode([String: String].self, from: request.bodyData())
                XCTAssertEqual(input, ["kind":"board", "title":"Releases", "visibility":"team"])
                return (201, "application/json", #"{"app":{"id":"brd_2","title":"Releases","kind":"board","visibility":"team","can_edit":true}}"#)
            case ("GET", "/v1/apps/brd_1"):
                return (200, "application/json", #"{"app":{"id":"brd_1","title":"Builds and checks","kind":"board","visibility":"private"}}"#)
            case ("GET", "/v1/apps/brd_1/board"):
                return (200, "application/json", #"""
                {
                  "font_scale":1.2,"grid_cols":6,"row_height":120,
                  "tiles":[
                    {"app":{"id":"app_1","kind":"artifact","loop_id":"loop_1","title":"Build Status","current_version":3,"bundle_sha256":"builds-digest"},
                     "widget_id":"wid_old",
                     "loop":{"id":"loop_1","name":"Build loop","status":"active","last_run_status":"running"},
                     "x":1,"y":2,"w":3,"h":4},
                    {"app":{"id":"app_2","kind":"document","title":"Notes","current_version":2}},
                    {"app":{"id":"app_3","kind":"artifact","loop_id":"loop_3","title":"Pending","current_version":0},
                     "last_error":"Previous run failed"}
                  ]
                }
                """#)
            case ("POST", "/v1/apps/app_1/ticket"):
                issuedTickets.append(url.path)
                XCTAssertNil(query)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer cloud-jwt")
                return (200, "application/json", #"{"ticket":"routine+ticket","entry_path":"index.html","bundle_sha256":"builds-digest"}"#)
            case ("POST", "/v1/apps/app_2/ticket"):
                issuedTickets.append(url.path)
                XCTAssertNil(query)
                return (200, "application/json", #"{"ticket":"standalone-ticket","entry_path":"Notes.md"}"#)
            case ("GET", "/app-content/app_1"):
                XCTAssertEqual(query, [URLQueryItem(name: "ticket", value: "routine+ticket")])
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                XCTAssertFalse(request.httpShouldHandleCookies)
                return (200, "text/html", "<div>Builds green</div>")
            case ("GET", "/app-content/app_2"):
                XCTAssertEqual(query, [URLQueryItem(name: "ticket", value: "standalone-ticket")])
                return (200, "text/markdown", "# Notes")
            default:
                XCTFail("Unexpected request \(request.httpMethod ?? "") \(url.path)")
                throw URLError(.badURL)
            }
        }

        let library = await connectedLibrary(at: baseURL)
        XCTAssertTrue(library.isAvailable, "Cloud has a library before it is read")
        await library.refresh()
        XCTAssertEqual(library.apps.map(\.title), ["Builds", "Notes"])
        XCTAssertEqual(library.apps.map(\.appKind), [.board, .document])
        XCTAssertEqual(library.apps.map(\.isOwn), [true, false], "Only an app someone else shared is not the person's own")
        XCTAssertTrue(library.apps.first?.canEditBoard == true)
        XCTAssertNil(library.apps[0].contentSource, "A board shows tiles, not an entry file")
        XCTAssertEqual(library.apps[1].contentSource, .app(id: "app_2", contentKey: .legacyRevision(2)))

        let created = try await library.createBoard(name: "Releases", visibility: "team")
        XCTAssertEqual(created.id, "brd_2")
        XCTAssertTrue(created.canEditBoard)

        await library.loadBoard(id: "brd_1")
        await library.loadBoard(id: "brd_1", force: true)

        let detail = try XCTUnwrap(library.boards["brd_1"])
        XCTAssertEqual(detail.app.title, "Builds and checks")
        XCTAssertFalse(detail.app.canEditBoard)
        XCTAssertEqual(library.apps.map(\.title), ["Releases", "Builds and checks", "Notes"])
        XCTAssertEqual(detail.layout.fontScale, 1.2)
        XCTAssertEqual(detail.layout.tiles.map(\.id), ["app_1", "app_2", "app_3"])
        XCTAssertEqual(detail.layout.tiles.map(\.loopID), ["loop_1", nil, "loop_3"])
        XCTAssertEqual(detail.layout.tiles.first?.x, 1)
        XCTAssertTrue(detail.layout.tiles[0].isRunning)
        XCTAssertTrue(detail.layout.tiles[2].hasFailed)
        XCTAssertEqual(library.contents, [
            .app(id: "app_1", contentKey: .digest("builds-digest")): .loaded(.html("<div>Builds green</div>")),
            .app(id: "app_2", contentKey: .legacyRevision(2)): .loaded(.markdown("# Notes"))
        ])
        XCTAssertEqual(issuedTickets.sorted(), ["/v1/apps/app_1/ticket", "/v1/apps/app_2/ticket"])

        let staleContent = AppContentSource.app(id: "app_1", contentKey: .digest("older-build"))
        await library.loadContent(staleContent)
        XCTAssertEqual(library.contents[staleContent], .failed("This app changed. Reload it to see the current content."))
        XCTAssertEqual(issuedTickets.last, "/v1/apps/app_1/ticket")
    }

    func testResetWhileBoardAppLoadsDiscardsThePendingContent() async throws {
        let appRequested = expectation(description: "Board app content requested")
        let (gate, release) = AsyncStream<Void>.makeStream()
        let baseURL = freshTarget()
        CloudWorkspaceURLProtocol.handler = { request in
            let path = try XCTUnwrap(request.url?.path)
            switch path {
            case "/v1/auth/me":
                return (200, "application/json", #"{"user_id":"usr_1","org_id":"org_1","org_name":"Workspace","email":"member@example.invalid"}"#)
            case "/v1/apps/brd_1", "/v1/apps/brd_1/board":
                return (404, "application/json", #"{"error":"not found"}"#)
            case "/v1/boards/brd_1":
                return (200, "application/json", #"""
                {
                  "board":{"id":"brd_1","name":"Builds","visibility":"private"},
                  "items":[{"widget_id":"wid_1","loop_id":"loop_1","app_id":"app_1","title":"Status","current_version":1}]
                }
                """#)
            case "/v1/apps/app_1/ticket":
                return (200, "application/json", #"{"ticket":"app-ticket","entry_path":"index.html"}"#)
            case "/app-content/app_1":
                appRequested.fulfill()
                for await _ in gate {}
                return (200, "text/html", "<div>Old session content</div>")
            default:
                throw URLError(.badURL)
            }
        }

        let library = await connectedLibrary(at: baseURL)
        let load = Task { await library.loadBoard(id: "brd_1") }
        await fulfillment(of: [appRequested], timeout: 3)
        XCTAssertNotNil(library.boards["brd_1"])
        library.reset()
        release.finish()
        await load.value

        XCTAssertTrue(library.boards.isEmpty)
        XCTAssertTrue(library.contents.isEmpty)
        XCTAssertFalse(library.isLoadingBoard(id: "brd_1"))
    }

    func testAppsListKeepsEveryKindAndReadsAnAppWithoutAKindAsInteractive() async throws {
        let baseURL = freshTarget()
        CloudWorkspaceURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/v1/apps")
            XCTAssertNil(request.url?.query, "A list with a board in it needs no second question")
            return (200, "application/json", #"""
            {"apps":[
              {"id":"app_1","title":"Legacy"},
              {"id":"app_2","title":"Routine","kind":"artifact","loop_id":"loop_2","current_version":0},
              {"id":"app_3","title":"Notes","kind":"document","current_version":4,"capabilities":["storage:personal"]},
              {"id":"board_1","title":"Board","kind":"board"}
            ]}
            """#)
        }
        let repo = CloudSessionRepository(client: APIClient(baseURL: baseURL, token: "cloud-jwt", session: session))

        let apps = try await repo.listApps()

        XCTAssertEqual(apps.map(\.appKind), [.artifact, .artifact, .document, .board])
        XCTAssertEqual(apps.map(\.contentSource), [nil, nil, .app(id: "app_3", contentKey: .legacyRevision(4)), nil])
        XCTAssertEqual(apps[1].loopID, "loop_2")
        XCTAssertEqual(apps[2].capabilities, ["storage:personal"])
    }

    func testCompositeBoardErrorsDoNotSwitchToLegacyWrites() async throws {
        let baseURL = freshTarget()
        CloudWorkspaceURLProtocol.handler = { request in
            switch (request.httpMethod ?? "GET", request.url?.path) {
            case ("GET", "/v1/apps"):
                return (200, "application/json", #"{"apps":[]}"#)
            case ("POST", "/v1/apps"):
                return (503, "application/json", #"{"error":"Backend unavailable"}"#)
            case ("GET", "/v1/apps/brd_1"), ("GET", "/v1/apps/brd_1/board"):
                return (403, "application/json", #"{"error":"forbidden"}"#)
            case ("GET", "/v1/apps/brd_2/board"):
                return (200, "application/json", #"{"tiles":[]}"#)
            case ("GET", "/v1/apps/brd_2"):
                return (404, "application/json", #"{"error":"app not found"}"#)
            default:
                XCTFail("Unexpected fallback to \(request.url?.path ?? "unknown")")
                throw URLError(.badURL)
            }
        }
        let repo = CloudSessionRepository(client: APIClient(baseURL: baseURL, token: "cloud-jwt", session: session))

        do {
            _ = try await repo.createBoard(name: "Releases")
            XCTFail("Expected the create error")
        } catch let error as APIError {
            XCTAssertEqual(error, .http(status: 503, message: "Backend unavailable"))
        }

        do {
            _ = try await repo.boardDetail(id: "brd_1")
            XCTFail("Expected the forbidden response")
        } catch let error as APIError {
            XCTAssertEqual(error, .http(status: 403, message: "forbidden"))
        }

        do {
            _ = try await repo.boardDetail(id: "brd_2")
            XCTFail("Expected the App metadata error")
        } catch let error as APIError {
            XCTAssertEqual(error, .http(status: 404, message: "app not found"))
        }
    }

    func testBoardCreatedDuringAListRefreshSurvivesTheOlderResponse() async throws {
        let listStarted = expectation(description: "Initial board list requested")
        let (gate, release) = AsyncStream<Void>.makeStream()
        let baseURL = freshTarget()
        var listRequests = 0
        CloudWorkspaceURLProtocol.handler = { request in
            switch (request.httpMethod ?? "GET", request.url?.path) {
            case ("GET", "/v1/auth/me"):
                return (200, "application/json", #"{"user_id":"usr_1","org_id":"org_1","org_name":"Workspace","email":"member@example.invalid"}"#)
            case ("GET", "/v1/apps"):
                listRequests += 1
                if listRequests == 1 {
                    listStarted.fulfill()
                    for await _ in gate {}
                }
                return (200, "application/json", #"{"apps":[{"id":"brd_old","title":"Existing","kind":"board"}]}"#)
            case ("POST", "/v1/apps"):
                return (201, "application/json", #"{"app":{"id":"brd_new","title":"Created","kind":"board"}}"#)
            default:
                throw URLError(.badURL)
            }
        }
        let library = await connectedLibrary(at: baseURL)
        let refresh = Task { await library.refresh() }
        defer { release.finish() }
        await fulfillment(of: [listStarted], timeout: 3)

        _ = try await library.createBoard(name: "Created")
        XCTAssertEqual(library.apps.map(\.id), ["brd_new"])
        release.finish()
        await refresh.value

        XCTAssertEqual(library.apps.map(\.id), ["brd_new", "brd_old"])
        XCTAssertFalse(library.isLoading)
    }

    func testCloudBotsFilesAndIntervalLoopsDecodeResiliently() async throws {
        let baseURL = freshTarget()
        CloudWorkspaceURLProtocol.handler = { request in
            let method = request.httpMethod ?? "GET"
            let path = try XCTUnwrap(request.url?.path)
            switch (method, path) {
            case ("GET", "/v1/bots"):
                return (200, "application/json", #"""
                {
                  "bots": [
                    {
                      "id": "bot_1",
                      "kind": "bot",
                      "name": "Ops Assistant",
                      "avatar": {},
                      "pinned": 0,
                      "unread": false,
                      "status": "idle"
                    },
                    {
                      "id": "grp_1",
                      "kind": "group",
                      "name": "Incident Room",
                      "members": ["bot_1"],
                      "avatar": {"shape": "square", "color": "cobalt"},
                      "pinned": 1,
                      "unread": false,
                      "status": "idle"
                    }
                  ]
                }
                """#)
            case ("GET", "/v1/bots/bot_1/files"):
                return (200, "application/json", #"""
                {
                  "files": [
                    {"name": "BOTS.md", "content": "# Ops Bot", "version": "v1", "updated_at": "2026-11-23T10:00:00Z"},
                    {"name": "MEMORY.md", "content": "Remembers deploys", "version": "v2", "updated_at": "2026-11-23T10:01:00Z"}
                  ]
                }
                """#)
            case ("PUT", "/v1/bots/bot_1/files/BOTS.md"):
                return (200, "application/json", #"""
                {"name": "BOTS.md", "content": "# Updated", "version": "v2", "updated_at": "2026-11-23T10:02:00Z"}
                """#)
            case ("GET", "/v1/loops"):
                return (200, "application/json", #"""
                {
                  "loops": [
                    {
                      "id": "loop_1",
                      "name": "Status Check",
                      "status": "active",
                      "bot_id": "bot_1",
                      "prompt": "Check health",
                      "schedule": {"kind": "interval", "every_seconds": 3600}
                    }
                  ]
                }
                """#)
            case ("GET", "/v1/loops/loop_1/runs"):
                return (200, "application/json", #"""
                {
                  "runs": [
                    {"id": "run_1", "loop_id": "loop_1", "status": "completed", "started_at": "2026-11-23T10:00:00Z"}
                  ]
                }
                """#)
            default:
                throw URLError(.badURL)
            }
        }

        let repo = CloudSessionRepository(client: APIClient(baseURL: baseURL, token: "cloud-jwt", session: session))
        let bots = try await repo.listBots()
        XCTAssertEqual(bots.count, 2)
        XCTAssertNil(bots[0].pinned)
        XCTAssertEqual(bots[0].avatar, .defaultCloud)
        XCTAssertEqual(bots[1].isGroup, true)
        XCTAssertEqual(bots[1].pinned, 1)

        let files = try await repo.botFiles.list(botID: "bot_1")
        XCTAssertEqual(files.map(\.name), [.agents, .memory])
        let instructions = try XCTUnwrap(files.first)
        let saved = try await repo.botFiles.save(botID: "bot_1", file: instructions, content: "# Updated")
        XCTAssertEqual(saved.name, .agents)
        XCTAssertEqual(saved.version, "v2")

        let loops = try await repo.botRoutines(botID: "bot_1")
        XCTAssertEqual(loops.count, 1)
        XCTAssertEqual(loops.first?.timing, "Every hour")

        let runs = try await repo.routineRuns(id: "loop_1")
        XCTAssertEqual(runs.map(\.id), ["run_1"])
    }

    func testCloudWorkspaceStoreFiltersBySpaceAndPersonal() throws {
        let store = CloudWorkspaceStore(connection: ConnectionStore(settings: settings, session: session))
        let personal = try JSONDecoder().decode(CloudThread.self, from: Data(#"{"id":"t1","title":"Mine","status":"idle","updated_at":"2026-11-23T10:00:00Z"}"#.utf8))
        let eng = try JSONDecoder().decode(CloudThread.self, from: Data(#"{"id":"t2","space_id":"spc_eng","title":"Eng","status":"idle","updated_at":"2026-11-23T10:01:00Z"}"#.utf8))
        let items = [
            SessionListItem(session: CloudEventMapper.session(from: personal), child: false),
            SessionListItem(session: CloudEventMapper.session(from: eng), child: false)
        ]

        store.selectedSpaceFilter = .all
        XCTAssertEqual(store.filteredItems(items).map(\.id), ["t1", "t2"])

        store.selectedSpaceFilter = .personal
        XCTAssertEqual(store.filteredItems(items).map(\.id), ["t1"])

        store.selectedSpaceFilter = .space("spc_eng")
        XCTAssertEqual(store.filteredItems(items).map(\.id), ["t2"])
    }

    private func freshTarget() -> String {
        let target = "https://\(UUID().uuidString.lowercased()).cloudtest.invalid"
        targets.append(target)
        return target
    }

    private func connectedLibrary(at baseURL: String) async -> AppLibraryStore {
        let handler = CloudWorkspaceURLProtocol.handler
        CloudWorkspaceURLProtocol.handler = { request in
            if request.url?.path == "/.well-known/jaz-server" {
                return (200, "application/json", #"{"mode":"cloud","capabilities":{"apps":true,"boards":true}}"#)
            }
            guard let handler else { throw URLError(.unsupportedURL) }
            return try await handler(request)
        }
        settings.setToken("cloud-jwt", for: baseURL)
        settings.upsertEndpoint(url: baseURL, label: "Cloud", mode: .cloud)
        let connection = ConnectionStore(settings: settings, session: session)
        let connectionError = await connection.connect(rawURL: baseURL)
        XCTAssertNil(connectionError)
        return AppLibraryStore(connection: connection, defaults: defaults)
    }
}

private final class CloudWorkspaceURLProtocol: URLProtocol, @unchecked Sendable {
    @MainActor static var handler: ((URLRequest) async throws -> (Int, String, String))?
    @MainActor static var rawHandler: ((URLRequest) async throws -> (Int, [String: String], Data))?

    nonisolated override class func canInit(with request: URLRequest) -> Bool { true }
    nonisolated override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    nonisolated override func startLoading() {
        Task { @MainActor in
            do {
                guard let url = request.url else {
                    throw URLError(.badURL)
                }
                let status: Int
                let headers: [String: String]
                let data: Data
                if let rawHandler = Self.rawHandler {
                    (status, headers, data) = try await rawHandler(request)
                } else if let handler = Self.handler {
                    let (code, contentType, body) = try await handler(request)
                    status = code
                    headers = ["Content-Type": contentType]
                    data = Data(body.utf8)
                } else {
                    throw URLError(.badURL)
                }
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: status,
                    httpVersion: "HTTP/1.1",
                    headerFields: headers
                )!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
            }
        }
    }

    nonisolated override func stopLoading() {}
}
