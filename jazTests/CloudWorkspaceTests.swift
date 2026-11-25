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

    // MARK: - Single Cloud Workspace Semantics

    func testBackendSettingsReplacesPreviousCloudEndpointAndClearsItsToken() throws {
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

        XCTAssertEqual(settings.cloudEndpoint?.url, cloudB)
        XCTAssertEqual(settings.cloudEndpoint?.orgName, "Org B")
        XCTAssertEqual(settings.cloudEndpoint?.userEmail, "b@example.invalid")
        XCTAssertEqual(settings.savedEndpoints.filter { $0.mode == .cloud }.count, 1)
        XCTAssertNil(settings.endpoint(for: cloudA))
        XCTAssertEqual(settings.token(for: cloudA), "")
        XCTAssertEqual(settings.token(for: cloudB), "token-b")
        XCTAssertEqual(settings.token(for: localMac), "token-local")
    }

    func testBackendSettingsPrunesLegacyDuplicateCloudEndpointsOnInit() throws {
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
        XCTAssertEqual(reloaded.savedEndpoints.filter { $0.mode == .cloud }.count, 1)
        XCTAssertEqual(reloaded.localEndpoints.map(\.url), [localMac])
        XCTAssertEqual(reloaded.token(for: cloudOld), "")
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
        XCTAssertEqual(settings.enabledAgents, ["codex"])
        XCTAssertEqual(settings.models(for: "codex").map(\.value), ["gpt-6.1-sol", "gpt-5.4"])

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
        XCTAssertEqual(streamed.map(\.type), ["reasoning", "delta"])
        XCTAssertEqual(streamed.first?.reasoning, "Planning")
        XCTAssertEqual(streamed.last?.delta, "Done!")

        try await repo.steerThread(id: "thr_new", text: "Focus on iOS", mode: .steer)
        try await repo.cancelSession(id: "thr_new")
        XCTAssertTrue(capturedRequests.contains(where: { $0.method == "POST" && $0.path == "/v1/threads/thr_new/cancel" }))
    }

    func testCloudSpacesBoardsSandboxedWidgetsAndTicketRefresh() async throws {
        let baseURL = freshTarget()
        var widgetTicketsSeen: [String?] = []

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
            case ("GET", "/v1/boards"):
                return (200, "application/json", #"""
                {"boards":[
                  {"id":"brd_1","name":"My Focus","visibility":"private","widget_count":1,"updated_at":"2026-11-23T10:00:00Z"},
                  {"id":"brd_2","name":"Ops Team","visibility":"team","widget_count":2,"updated_at":"2026-11-23T10:10:00Z"}
                ]}
                """#)
            case ("GET", "/v1/boards/brd_1"):
                return (200, "application/json", #"""
                {
                  "board": {"id":"brd_1","name":"My Focus","visibility":"private"},
                  "items": [
                    {
                      "id": "item_1",
                      "board_id": "brd_1",
                      "widget_id": "wid_1",
                      "title": "Build Status",
                      "current_version": 3,
                      "loop_id": "loop_1",
                      "updated_at": "2026-11-23T10:09:00Z"
                    }
                  ]
                }
                """#)
            case ("GET", "/v1/widgets/wid_1/content"):
                let components = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)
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

        let boards = try await repo.listBoards()
        XCTAssertEqual(boards.count, 2)
        XCTAssertTrue(boards[0].isPersonal)
        XCTAssertFalse(boards[1].isPersonal)

        let detail = try await repo.boardDetail(id: "brd_1")
        XCTAssertEqual(detail.board.name, "My Focus")
        XCTAssertEqual(detail.items.count, 1)
        XCTAssertEqual(detail.items.first?.widgetID, "wid_1")

        let html = try await repo.widgetContentHTML(id: "wid_1", version: 3)
        XCTAssertEqual(html, "<div>All checks green</div>")
        XCTAssertEqual(widgetTicketsSeen, ["stale-ticket", "fresh-ticket"])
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

        let files = try await repo.botFiles(botID: "bot_1")
        XCTAssertEqual(files.map(\.name), [.agents, .memory])
        let saved = try await repo.saveBotFile(botID: "bot_1", name: .agents, content: "# Updated", version: "v1")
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

    // MARK: - Presigned Cloud Uploads & 0-Pod File Previews

    func testCloudPresignedUploadAndAttachmentDataRoundTrip() async throws {
        let baseURL = freshTarget()
        let storageURL = "https://storage.example.invalid/uploads/obj-1?signature=abc"
        let payloadBytes = Data("hello cloud upload".utf8)
        let expectedSHA = CloudSessionRepository.sha256Hex(payloadBytes)
        var putAuthHeader: String?
        var putContentType: String?
        var putUploadedBytes: Data?
        var previewPaths: [String] = []

        CloudWorkspaceURLProtocol.rawHandler = { request in
            let method = request.httpMethod ?? "GET"
            let url = try XCTUnwrap(request.url)
            let path = url.path

            if url.absoluteString == storageURL {
                XCTAssertEqual(method, "PUT")
                putAuthHeader = request.value(forHTTPHeaderField: "Authorization")
                putContentType = request.value(forHTTPHeaderField: "Content-Type")
                putUploadedBytes = try request.bodyData()
                return (200, ["Content-Type": "text/plain"], Data())
            }

            switch (method, path) {
            case ("GET", "/v1/threads/thr_up"):
                return (200, ["Content-Type": "application/json"], Data(#"""
                {"id":"thr_up","run_id":"run_custom_42","title":"Uploads","status":"idle","updated_at":"2026-11-25T10:00:00Z"}
                """#.utf8))
            case ("POST", "/v1/runs/run_custom_42/uploads/presign"):
                let body = try JSONDecoder().decode([String: JSONValue].self, from: try request.bodyData())
                XCTAssertEqual(body["relpath"], .string("notes.txt"))
                XCTAssertEqual(body["content_type"], .string("text/plain"))
                XCTAssertEqual(body["sha256"], .string(expectedSHA))
                XCTAssertEqual(body["size_bytes"], .integer(payloadBytes.count))
                return (200, ["Content-Type": "application/json"], Data("""
                {
                  "input_id": "in_123",
                  "relpath": "notes.txt",
                  "object_key": "org/usr/run_custom_42/objects/\(expectedSHA)",
                  "content_type": "text/plain",
                  "put_url": "\(storageURL)"
                }
                """.utf8))
            case ("POST", "/v1/runs/run_custom_42/uploads/commit"):
                let body = try JSONDecoder().decode([String: JSONValue].self, from: try request.bodyData())
                XCTAssertEqual(body["input_id"], .string("in_123"))
                XCTAssertEqual(body["sha256"], .string(expectedSHA))
                XCTAssertEqual(body["size_bytes"], .integer(payloadBytes.count))
                return (201, ["Content-Type": "application/json"], Data("""
                {
                  "run_id": "run_custom_42",
                  "upload_seq": 1,
                  "input_id": "in_123",
                  "relpath": "notes.txt",
                  "object_key": "org/usr/run_custom_42/objects/\(expectedSHA)",
                  "sha256": "\(expectedSHA)",
                  "size_bytes": \(payloadBytes.count),
                  "content_type": "text/plain"
                }
                """.utf8))
            case ("GET", "/v1/runs/run_custom_42/files/notes.txt"):
                previewPaths.append(url.absoluteString)
                return (200, ["Content-Type": "text/plain"], payloadBytes)
            default:
                throw URLError(.badURL)
            }
        }

        let ticket = AuthResourceTicket(token: "tkt_upload", expiresAt: "2099-01-01T00:00:00Z")
        let repo = CloudSessionRepository(
            client: APIClient(baseURL: baseURL, token: "cloud-jwt", session: session),
            initialTicket: ticket
        )

        let uploaded = try await repo.uploadAttachment(
            sessionID: "thr_up",
            attachment: AttachmentUpload(name: "notes.txt", mimeType: "text/plain", size: payloadBytes.count, data: payloadBytes)
        )
        XCTAssertNil(putAuthHeader, "Presigned PUT must omit Jaz Authorization header")
        XCTAssertEqual(putContentType, "text/plain")
        XCTAssertEqual(putUploadedBytes, payloadBytes)
        XCTAssertEqual(uploaded.id, "in_123")
        XCTAssertEqual(uploaded.serverPath, "/workspace/notes.txt")
        XCTAssertEqual(uploaded.uri, "/v1/runs/run_custom_42/files/notes.txt")
        XCTAssertEqual(uploaded.size, payloadBytes.count)

        let downloaded = try await repo.attachmentData(sessionID: "thr_up", attachmentID: "in_123")
        XCTAssertEqual(downloaded, payloadBytes)
        XCTAssertTrue(previewPaths.first?.contains("ticket=tkt_upload") == true)
    }

    func testCloudPresignedUploadRejectsInsecurePutURL() async throws {
        let baseURL = freshTarget()
        CloudWorkspaceURLProtocol.rawHandler = { request in
            let method = request.httpMethod ?? "GET"
            let path = try XCTUnwrap(request.url?.path)
            switch (method, path) {
            case ("GET", "/v1/threads/thr_sec"):
                return (200, ["Content-Type": "application/json"], Data(#"{"id":"thr_sec","run_id":"thr_sec","title":"Sec","status":"idle","updated_at":"2026-11-25T10:00:00Z"}"#.utf8))
            case ("POST", "/v1/runs/thr_sec/uploads/presign"):
                return (200, ["Content-Type": "application/json"], Data(#"""
                {"input_id":"in_1","relpath":"a.txt","object_key":"org/usr/thr_sec/objects/abc","content_type":"text/plain","put_url":"http://evil.example.invalid/upload"}
                """#.utf8))
            default:
                throw URLError(.badURL)
            }
        }

        let repo = CloudSessionRepository(client: APIClient(baseURL: baseURL, token: "cloud-jwt", session: session))
        do {
            _ = try await repo.uploadAttachment(
                sessionID: "thr_sec",
                attachment: AttachmentUpload(name: "a.txt", mimeType: "text/plain", size: 2, data: Data("hi".utf8))
            )
            XCTFail("Expected insecure put_url to throw")
        } catch let APIError.http(status, _) {
            XCTAssertEqual(status, 502)
        }
    }

    func testCloudRunFilePreviewFollows302WithoutBearerRefreshesTicketAndDetectsBinary() async throws {
        let baseURL = freshTarget()
        let signedTextURL = "https://storage.googleapis.com/bucket/doc.md?sig=1"
        let signedBinaryURL = "https://storage.googleapis.com/bucket/report.pdf?sig=2"
        let pdfBytes = Data([0x25, 0x50, 0x44, 0x46, 0x2D, 0x00, 0xFF])
        var redirectedAuthHeaders: [String?] = []
        var ticketsSeen: [String?] = []

        CloudWorkspaceURLProtocol.rawHandler = { request in
            let url = try XCTUnwrap(request.url)
            if url.absoluteString == signedTextURL {
                redirectedAuthHeaders.append(request.value(forHTTPHeaderField: "Authorization"))
                return (200, ["Content-Type": "text/markdown"], Data("# Spec\nHello world".utf8))
            }
            if url.absoluteString == signedBinaryURL {
                redirectedAuthHeaders.append(request.value(forHTTPHeaderField: "Authorization"))
                return (200, ["Content-Type": "application/pdf"], pdfBytes)
            }
            switch (request.httpMethod ?? "GET", url.path) {
            case ("GET", "/v1/threads/thr_prev"):
                return (200, ["Content-Type": "application/json"], Data(#"{"id":"thr_prev","run_id":"run_prev","title":"Prev","status":"idle","updated_at":"2026-11-25T10:00:00Z"}"#.utf8))
            case ("GET", "/v1/runs/run_prev/files/docs/spec.md"):
                let ticket = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "ticket" })?.value
                ticketsSeen.append(ticket)
                if ticket == "stale-file-ticket" {
                    return (401, ["Content-Type": "application/json"], Data(#"{"error":"expired"}"#.utf8))
                }
                return (302, ["Location": signedTextURL], Data())
            case ("GET", "/v1/runs/run_prev/files/report.pdf"):
                return (302, ["Location": signedBinaryURL], Data())
            case ("GET", "/v1/auth/me"):
                return (200, ["Content-Type": "application/json"], Data(#"""
                {"user_id":"usr_1","org_id":"org_1","role":"member","resource_ticket":{"token":"fresh-file-ticket","expires_at":"2099-01-01T00:00:00Z"}}
                """#.utf8))
            default:
                throw URLError(.badURL)
            }
        }

        let repo = CloudSessionRepository(
            client: APIClient(baseURL: baseURL, token: "cloud-jwt", session: session),
            initialTicket: AuthResourceTicket(token: "stale-file-ticket", expiresAt: "2099-01-01T00:00:00Z")
        )

        let textFile = try await repo.sessionFile(sessionID: "thr_prev", path: "/workspace/docs/spec.md")
        XCTAssertEqual(textFile.relativePath, "docs/spec.md")
        XCTAssertEqual(textFile.path, "/workspace/docs/spec.md")
        XCTAssertEqual(textFile.content, "# Spec\nHello world")
        XCTAssertEqual(textFile.binary, false)
        XCTAssertEqual(textFile.truncated, false)
        XCTAssertEqual(ticketsSeen, ["stale-file-ticket", "fresh-file-ticket"])

        let binaryFile = try await repo.sessionFile(sessionID: "thr_prev", path: "file:///workspace/report.pdf#page=2")
        XCTAssertEqual(binaryFile.binary, true)
        XCTAssertNil(binaryFile.content)
        XCTAssertEqual(binaryFile.size, pdfBytes.count)

        let rawPDF = try await repo.sessionFileData(sessionID: "thr_prev", path: "/v1/runs/run_prev/files/report.pdf")
        XCTAssertEqual(rawPDF, pdfBytes)
        XCTAssertEqual(redirectedAuthHeaders, [nil, nil, nil], "Presigned GET redirects must never forward Jaz Bearer tokens")

        XCTAssertThrowsError(try CloudSessionRepository.normalizeCloudRunRelpath("../../etc/passwd"))
    }

    // MARK: - Cloud Webhook URL & Secret Rotation

    func testBotRoutineWebhookURLAndCloudSecretRotation() async throws {
        let baseURL = freshTarget()
        let routine = BotRoutine(
            id: "loop_abc/1",
            name: "Deploy Hook",
            status: "active",
            trigger: BotRoutine.Trigger(kind: "webhook")
        )
        XCTAssertTrue(routine.isWebhook)
        XCTAssertEqual(
            routine.webhookURL(baseURL: baseURL + "/", isCloud: true),
            "\(baseURL)/v1/loops/loop_abc%2F1/webhook"
        )
        XCTAssertEqual(
            routine.webhookURL(baseURL: baseURL + "/", isCloud: false),
            "\(baseURL)/v1/hooks/loop_abc%2F1"
        )

        let decodedRun = try JSONDecoder().decode(
            RoutineRun.self,
            from: Data(#"{"id":"r1","status":"completed"}"#.utf8)
        )
        XCTAssertEqual(decodedRun.status, .ok)
        let failedRun = try JSONDecoder().decode(
            RoutineRun.self,
            from: Data(#"{"id":"r2","status":"failed"}"#.utf8)
        )
        XCTAssertEqual(failedRun.status, .error)

        CloudWorkspaceURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/v1/loops/loop_1/webhook-secret")
            return (200, "application/json", """
            {"secret":"whsec_test_123","webhook_url":"\(baseURL)/v1/loops/loop_1/webhook"}
            """)
        }
        let repo = CloudSessionRepository(client: APIClient(baseURL: baseURL, token: "cloud-jwt", session: session))
        let rotated = try await repo.rotateLoopWebhookSecret(id: "loop_1")
        XCTAssertEqual(rotated.secret, "whsec_test_123")
        XCTAssertEqual(rotated.webhookURL, "\(baseURL)/v1/loops/loop_1/webhook")
    }

    // MARK: - Cloud Push Guard (/v1/mobile/push)

    func testSystemIntegrationStoreSkipsMobilePushOnCloud() async throws {
        let baseURL = freshTarget()
        var requestedPaths: [String] = []

        CloudWorkspaceURLProtocol.handler = { request in
            let path = try XCTUnwrap(request.url?.path)
            requestedPaths.append("\(request.httpMethod ?? "GET") \(path)")
            switch path {
            case "/v1/auth/me":
                return (200, "application/json", #"{"user_id":"usr_1","org_id":"org_1","role":"member","org_name":"CAS"}"#)
            default:
                throw URLError(.badURL)
            }
        }

        settings.setToken("cloud-jwt", for: baseURL)
        settings.upsertEndpoint(url: baseURL, label: "Cloud", mode: .cloud)
        let connection = ConnectionStore(settings: settings, session: session)
        let connectError = await connection.connect(rawURL: baseURL)
        XCTAssertNil(connectError)
        XCTAssertTrue(connection.isCloud)

        let nav = NavigationStore()
        let sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
        let toasts = ToastStore()
        let bots = BotStore(connection: connection, sessions: sessions, toasts: toasts)
        let preferences = AppPreferences(defaults: defaults)
        let system = SystemIntegrationStore(
            connection: connection,
            navigation: nav,
            sessions: sessions,
            bots: bots,
            preferences: preferences,
            defaults: defaults
        )

        await system.activate()
        system.syncProgress()
        system.reset()
        try? await Task.sleep(for: .milliseconds(50))

        XCTAssertFalse(system.supportsPush)
        XCTAssertEqual(system.error, "")
        XCTAssertFalse(requestedPaths.contains(where: { $0.contains("/v1/mobile/push") || $0.contains("/v1/mobile/activities") }))
    }

    // MARK: - Cloud Viewer Read-Only RBAC

    func testCloudViewerRolePersistsAndBlocksWorkspaceWrites() async throws {
        let baseURL = freshTarget()
        var writeMethodsSeen: [String] = []

        CloudWorkspaceURLProtocol.handler = { request in
            let method = request.httpMethod ?? "GET"
            let path = try XCTUnwrap(request.url?.path)
            if method != "GET" {
                writeMethodsSeen.append("\(method) \(path)")
            }
            switch path {
            case "/v1/auth/me":
                return (200, "application/json", #"""
                {
                  "user_id": "usr_view",
                  "org_id": "org_1",
                  "org_name": "CAS",
                  "email": "viewer@example.invalid",
                  "role": "viewer"
                }
                """#)
            default:
                throw URLError(.badURL)
            }
        }

        settings.setToken("viewer-jwt", for: baseURL)
        settings.upsertEndpoint(url: baseURL, label: "Cloud", mode: .cloud)
        let connection = ConnectionStore(settings: settings, session: session)
        let connectError = await connection.connect(rawURL: baseURL)
        XCTAssertNil(connectError)
        XCTAssertEqual(connection.cloudRole, "viewer")
        XCTAssertTrue(connection.isCloudViewer)
        XCTAssertFalse(connection.canWriteWorkspace)
        XCTAssertEqual(settings.cloudEndpoint?.userRole, "viewer")

        let workspace = CloudWorkspaceStore(connection: connection)
        do {
            _ = try await workspace.createSpace(name: "Blocked Space")
            XCTFail("Expected viewer createSpace to throw 403")
        } catch let APIError.http(status, _) {
            XCTAssertEqual(status, 403)
        }
        do {
            _ = try await workspace.createBoard(name: "Blocked Board")
            XCTFail("Expected viewer createBoard to throw 403")
        } catch let APIError.http(status, _) {
            XCTAssertEqual(status, 403)
        }
        let loopError = await workspace.runWidgetLoop(loopID: "loop_1", boardID: "brd_1")
        XCTAssertNotNil(loopError)

        let sessionStore = SessionStore(connection: connection, cache: InMemoryThreadCache())
        do {
            _ = try await sessionStore.createSession(agent: "codex", project: nil, title: "Blocked")
            XCTFail("Expected viewer createSession to throw 403")
        } catch let APIError.http(status, _) {
            XCTAssertEqual(status, 403)
        }
        let pinErr = await sessionStore.setPinned(sessionID: "thr_1", pinned: true)
        XCTAssertNotNil(pinErr)
        let archiveErr = await sessionStore.archive(sessionID: "thr_1")
        XCTAssertNotNil(archiveErr)
        let queueErr = await sessionStore.queuePrompt(sessionID: "thr_1", text: "Blocked", planRequested: false, attachments: [])
        XCTAssertNotNil(queueErr)

        let toasts = ToastStore()
        let streams = StreamCoordinator(connection: connection, sessionStore: sessionStore, toastStore: toasts)
        let sendTask = streams.sendMessage(sessionID: "thr_1", text: "Hello", planRequested: false)
        XCTAssertNil(sendTask)

        let feed = FeedStore(connection: connection, sessions: sessionStore)
        let seenErr = await feed.markSeen(sessionID: "thr_1")
        XCTAssertNil(seenErr)

        let bots = BotStore(connection: connection, sessions: sessionStore, toasts: toasts)
        let createdBot = await bots.createBot()
        XCTAssertNil(createdBot)

        XCTAssertTrue(writeMethodsSeen.isEmpty, "Viewer RBAC must block write requests before hitting the network: \(writeMethodsSeen)")
    }

    private func freshTarget() -> String {
        let target = "https://\(UUID().uuidString.lowercased()).cloudtest.invalid"
        targets.append(target)
        return target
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
