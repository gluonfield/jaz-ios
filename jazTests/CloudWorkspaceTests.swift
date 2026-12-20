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

    func testQueuedMessageUsesOneAdmissionAndLeavesProjectionToTheThread() async throws {
        let baseURL = freshTarget()
        var turnRequest: [String: Any] = [:]
        CloudWorkspaceURLProtocol.handler = { request in
            switch (request.httpMethod ?? "GET", request.url?.path ?? "") {
            case ("POST", "/v1/threads/thr_queued/turns"):
                turnRequest = try XCTUnwrap(JSONSerialization.jsonObject(with: try request.bodyData()) as? [String: Any])
                return (202, "application/json", ThreadWireFixture.admission("turn_9", thread: "thr_queued", request: "send-1", queued: true))
            default:
                throw URLError(.badURL)
            }
        }
        let repo = CloudSessionRepository(client: APIClient(baseURL: baseURL, token: "cloud-jwt", session: session))

        let receipt = try await repo.submitTurn(
            sessionID: "thr_queued",
            request: SubmitTurn(clientRequestID: "send-1", mode: "queue", text: "And the paint shop")
        )
        XCTAssertTrue(receipt.queued)
        XCTAssertEqual(receipt.turn.id, "turn_9")
        XCTAssertEqual(turnRequest["mode"] as? String, "queue")
        XCTAssertEqual(turnRequest["client_request_id"] as? String, "send-1", "A send tried again names itself the same way, so the server records it once")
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
                if query == "archived=true&limit=200" {
                    return (200, "application/json", #"{"threads":[{"id":"thr_archived","status":"idle","archived":true,"updated_at":"2026-11-20T11:00:00Z"}]}"#)
                }
                XCTAssertEqual(query, "archived=false&limit=200")
                return (200, "application/json", #"{"threads":[{"id":"thr_personal","status":"idle","pinned":true,"updated_at":"2026-11-23T11:00:00Z"}]}"#)
            case ("POST", "/v1/threads"):
                let payload = try JSONDecoder().decode([String: String].self, from: try request.bodyData())
                XCTAssertEqual(payload["title"], "Plan Q1")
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
                return (201, "application/json", ThreadWireFixture.admission("turn_1", thread: "thr_new"))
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

        let created = try await repo.createSession(CreateThread(
            title: "Plan Q1",
            runtime: "acp",
            agent: "prof_sol",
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

        let receipt = try await repo.submitTurn(
            sessionID: "thr_new", request: SubmitTurn(clientRequestID: "send", text: "Draft plan")
        )
        XCTAssertFalse(receipt.queued)
        XCTAssertEqual(receipt.turn.id, "turn_1")
        try await repo.answerInteractive(sessionID: "thr_new", request: InteractiveResponseRequest(text: "Focus on iOS"))
        try await repo.cancelSession(id: "thr_new")
        XCTAssertTrue(capturedRequests.contains(where: { $0.method == "POST" && $0.path == "/v1/threads/thr_new/cancel" }))
    }

    func testCloudSpacesListAndCreate() async throws {
        let baseURL = freshTarget()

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
            default:
                throw URLError(.badURL)
            }
        }

        let repo = CloudSessionRepository(client: APIClient(baseURL: baseURL, token: "cloud-jwt", session: session))

        let spaces = try await repo.listSpaces()
        XCTAssertEqual(spaces.map(\.name), ["Engineering"])
        let createdSpace = try await repo.createSpace(name: "Product", visibility: "private")
        XCTAssertEqual(createdSpace.id, "spc_2")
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
        XCTAssertEqual(library.apps[1].contentSource, .init(id: "app_2", contentKey: .legacyRevision(2)))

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
            .init(id: "app_1", contentKey: .digest("builds-digest")): .loaded(.html("<div>Builds green</div>")),
            .init(id: "app_2", contentKey: .legacyRevision(2)): .loaded(.markdown("# Notes"))
        ])
        XCTAssertEqual(issuedTickets.sorted(), ["/v1/apps/app_1/ticket", "/v1/apps/app_2/ticket"])

        let staleContent = AppContentSource(id: "app_1", contentKey: .digest("older-build"))
        await library.loadContent(staleContent)
        XCTAssertEqual(library.contents[staleContent], .failed("This app changed. Reload it to see the current content."))
        XCTAssertEqual(issuedTickets.last, "/v1/apps/app_1/ticket")
    }

    func testMigratedBoardReadsLayoutSharingAndInlineHTMLThroughApps() async throws {
        let baseURL = freshTarget()
        let boardID = "a8a8f50125e99e34e87ff3d27e"
        let routineID = "1a542d95a41b612e560ecddd1a"
        let digest = "2bb67a0286d36b3a0cc8420d4246c8dea41e928d98b704420fc96cf20354899e"
        // From GetAppForUser and GetBoardView after migration 023, using
        // the member in Cloud's TestBoardsAsAppsMigrationPreservesLayoutACLAndHTML.
        let board = #"{"id":"\#(boardID)","title":"Legacy board","kind":"board","visibility":"selected","owner_display_name":"Owner","current_version":0,"status":"active"}"#
        CloudWorkspaceURLProtocol.handler = { request in
            let url = try XCTUnwrap(request.url)
            switch (request.httpMethod ?? "GET", url.path) {
            case ("GET", "/v1/apps"):
                XCTAssertNil(url.query)
                return (200, "application/json", #"{"apps":[\#(board)]}"#)
            case ("GET", "/v1/apps/\(boardID)"):
                return (200, "application/json", #"{"app":\#(board)}"#)
            case ("GET", "/v1/apps/\(boardID)/board"):
                return (200, "application/json", #"""
                {
                  "font_scale":1.25,"grid_cols":6,"row_height":120,
                  "tiles":[
                    {"app":{"id":"test-pinned-app","title":"Pinned artifact","kind":"artifact","visibility":"team","current_version":1},
                     "x":0,"y":0,"w":2,"h":3},
                    {"app":{"id":"\#(routineID)","loop_id":"routine","title":"Legacy routine","kind":"artifact","visibility":"private",
                            "current_version":3,"bundle_sha256":"\#(digest)","entry_path":"index.html"},
                     "x":2,"y":3,"w":2,"h":3,"loop":{"id":"routine","name":"Routine","status":"active"}},
                    {"app":{"id":"d6a6ea861b11d76db88627080e","loop_id":"waiting","title":"Waiting routine","kind":"artifact","current_version":0},
                     "x":4,"y":3,"w":2,"h":3,"loop":{"id":"waiting","name":"Waiting routine","status":"active"}}
                  ]
                }
                """#)
            case ("POST", "/v1/apps/\(routineID)/ticket"):
                return (200, "application/json", #"{"ticket":"app-ticket","entry_path":"index.html","bundle_sha256":"\#(digest)"}"#)
            case ("GET", "/app-content/\(routineID)"):
                XCTAssertEqual(url.query, "ticket=app-ticket")
                return (200, "text/html", "<div>Current £12</div>")
            default:
                XCTFail("Unexpected request \(request.httpMethod ?? "") \(url.path)")
                throw URLError(.badURL)
            }
        }

        let repo = CloudSessionRepository(client: APIClient(baseURL: baseURL, token: "cloud-jwt", session: session))
        let list = try await repo.publishedApps.list()
        let detail = try await repo.publishedApps.board(id: boardID)
        XCTAssertEqual(list, [detail.app])
        XCTAssertEqual(detail.app.visibility, "selected")
        XCTAssertEqual(detail.app.ownerDisplayName, "Owner")
        XCTAssertFalse(detail.app.isOwn)
        XCTAssertFalse(detail.app.canEditBoard)
        XCTAssertEqual(detail.layout.fontScale, 1.25)
        XCTAssertEqual(detail.layout.gridCols, 6)
        XCTAssertEqual(detail.layout.rowHeight, 120)
        let routine = try XCTUnwrap(detail.layout.tiles.first { $0.loopID == "routine" })
        XCTAssertEqual([routine.x, routine.y, routine.w, routine.h], [2, 3, 2, 3])
        let source = try XCTUnwrap(routine.app.contentSource)
        XCTAssertEqual(source.contentKey, .digest(digest))
        let content = try await repo.publishedApps.content(source)
        XCTAssertEqual(content, .html("<div>Current £12</div>"))
        let waiting = try XCTUnwrap(detail.layout.tiles.first { $0.loopID == "waiting" })
        XCTAssertNil(waiting.app.contentSource)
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
            case "/v1/apps/brd_1":
                return (200, "application/json", #"{"app":{"id":"brd_1","title":"Builds","kind":"board","visibility":"private"}}"#)
            case "/v1/apps/brd_1/board":
                return (200, "application/json", #"""
                {
                  "font_scale":1,"grid_cols":6,"row_height":120,
                  "tiles":[{"app":{"id":"app_1","loop_id":"loop_1","title":"Status","kind":"artifact","current_version":1},"x":0,"y":0,"w":3,"h":2}]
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
            XCTAssertNil(request.url?.query)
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

        let apps = try await repo.publishedApps.list()

        XCTAssertEqual(apps.map(\.appKind), [.artifact, .artifact, .document, .board])
        XCTAssertEqual(apps.map(\.contentSource), [nil, nil, .init(id: "app_3", contentKey: .legacyRevision(4)), nil])
        XCTAssertEqual(apps[1].loopID, "loop_2")
        XCTAssertEqual(apps[2].capabilities, ["storage:personal"])
    }

    func testBoardOperationsSurfaceAppsAPIErrors() async throws {
        let baseURL = freshTarget()
        CloudWorkspaceURLProtocol.handler = { request in
            switch (request.httpMethod ?? "GET", request.url?.path) {
            case ("GET", "/v1/apps") where request.url?.query == nil:
                return (200, "application/json", #"{"apps":[]}"#)
            case ("POST", "/v1/apps"):
                return (503, "application/json", #"{"error":"Backend unavailable"}"#)
            case ("GET", "/v1/apps/brd_1"), ("GET", "/v1/apps/brd_1/board"):
                return (403, "application/json", #"{"error":"forbidden"}"#)
            case ("GET", "/v1/apps/brd_2/board"):
                return (200, "application/json", #"{"tiles":[]}"#)
            case ("GET", "/v1/apps/brd_2"):
                return (404, "application/json", #"{"error":"app not found"}"#)
            case ("GET", "/v1/apps/brd_3"):
                return (200, "application/json", #"{"app":{"id":"brd_3","title":"Removed","kind":"board"}}"#)
            case ("GET", "/v1/apps/brd_3/board"):
                return (404, "application/json", #"{"error":"board not found"}"#)
            default:
                XCTFail("Unexpected request \(request.httpMethod ?? "") \(request.url?.path ?? "unknown")")
                throw URLError(.badURL)
            }
        }
        let repo = CloudSessionRepository(client: APIClient(baseURL: baseURL, token: "cloud-jwt", session: session))

        let apps = try await repo.publishedApps.list()
        XCTAssertTrue(apps.isEmpty)

        do {
            _ = try await repo.publishedApps.createBoard(name: "Releases", visibility: "private")
            XCTFail("Expected the create error")
        } catch let error as APIError {
            XCTAssertEqual(error, .http(status: 503, message: "Backend unavailable"))
        }

        do {
            _ = try await repo.publishedApps.board(id: "brd_1")
            XCTFail("Expected the forbidden response")
        } catch let error as APIError {
            XCTAssertEqual(error, .http(status: 403, message: "forbidden"))
        }

        do {
            _ = try await repo.publishedApps.board(id: "brd_2")
            XCTFail("Expected the App metadata error")
        } catch let error as APIError {
            XCTAssertEqual(error, .http(status: 404, message: "app not found"))
        }

        do {
            _ = try await repo.publishedApps.board(id: "brd_3")
            XCTFail("Expected the board layout error")
        } catch let error as APIError {
            XCTAssertEqual(error, .http(status: 404, message: "board not found"))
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
        XCTAssertEqual(files.map(\.name), [.instructions, .memory])
        let instructions = try XCTUnwrap(files.first)
        let saved = try await repo.botFiles.save(botID: "bot_1", file: instructions, content: "# Updated")
        XCTAssertEqual(saved.name, .instructions)
        XCTAssertEqual(saved.version, "v2")

        let loops = try await repo.botRoutines(botID: "bot_1")
        XCTAssertEqual(loops.count, 1)
        XCTAssertEqual(loops.first?.timing, "Every hour")

        let runs = try await repo.routineRuns(id: "loop_1")
        XCTAssertEqual(runs.map(\.id), ["run_1"])
    }

    func testGitHubAccountChangesInvalidateRepositorySelection() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let services = AppServices(defaults: defaults, session: session, cacheFileURL: directory.appending(path: "cache.sqlite"))
        let workspace = services.cloudWorkspace
        let plugins = services.plugins
        services.connection.activate(
            target: freshTarget(), token: "", refreshToken: nil, mode: .cloud, label: nil,
            profile: CloudProfile(userID: "owner", orgID: "org"),
            capabilities: ThreadCapabilities(github: true), resourceTicket: nil
        )
        var login: String?
        var disconnectDuringRead = false
        var reads = 0
        CloudWorkspaceURLProtocol.handler = { request in
            switch request.url?.path {
            case "/v1/plugins":
                return (200, "application/json", #"{"plugins":[]}"#)
            case "/v1/github/status":
                if disconnectDuringRead { return (503, "application/json", "{}") }
                return (200, "application/json", #"{"configured":true,"user_linked":\#(login != nil),"github_login":"\#(login ?? "")"}"#)
            case "/v1/connectors":
                return (200, "application/json", #"{"connectors":[{"id":"account","server_id":"github"}]}"#)
            case "/v1/github/repos":
                reads += 1
                guard let login else { return (428, "application/json", #"{"error":"Connect GitHub"}"#) }
                if disconnectDuringRead {
                    let github = try XCTUnwrap(plugins.plugin("github"))
                    try await plugins.disconnect(XCTUnwrap(github.accounts.first), from: github)
                }
                return (200, "application/json", #"{"repos":[{"repo_id":13,"full_name":"\#(login)/app"}],"user_linked":true}"#)
            case "/v1/plugins/accounts/account":
                login = nil
                return (200, "application/json", "{}")
            default:
                throw URLError(.badURL)
            }
        }
        await plugins.refresh()
        await workspace.refreshExecutionContext()
        XCTAssertTrue(workspace.githubReposResult.connectRequired)
        for account in ["first", "second"] {
            login = account
            await plugins.refresh()
            await workspace.refreshExecutionContext()
            XCTAssertEqual(workspace.githubRepos.map(\.fullName), [account + "/app"])
            await plugins.refresh()
            await workspace.refreshExecutionContext()
        }
        XCTAssertEqual(reads, 3)
        disconnectDuringRead = true
        await workspace.refreshExecutionContext(force: true)
        XCTAssertTrue(workspace.githubRepos.isEmpty)
        await workspace.refreshExecutionContext()
        XCTAssertTrue(workspace.githubReposResult.connectRequired)
        XCTAssertEqual(reads, 5)

        // Status recovers only after the next account has already connected.
        disconnectDuringRead = false
        login = "third"
        await plugins.refresh()
        await workspace.refreshExecutionContext()
        XCTAssertEqual(workspace.githubRepos.map(\.fullName), ["third/app"])
    }

    func testChangingAccountsOnTheSameServerDropsCachedAndInFlightMachineGrants() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let services = AppServices(defaults: defaults, session: session, cacheFileURL: directory.appending(path: "cache.sqlite"))
        let workspace = services.cloudWorkspace
        let endpoint = freshTarget()
        func activate(_ user: String) {
            services.connection.activate(
                target: endpoint, token: "", refreshToken: nil, mode: .cloud, label: nil,
                profile: CloudProfile(userID: user, orgID: "org"),
                capabilities: ThreadCapabilities(connectedMachines: true), resourceTicket: nil
            )
        }
        activate("first")
        var reads = 0
        CloudWorkspaceURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/v1/machines")
            reads += 1
            if reads == 2 {
                activate("second")
                XCTAssertTrue(workspace.machines.isEmpty)
            }
            let owner = reads <= 2 ? "first" : "second"
            return (200, "application/json", #"{"machines":[{"device_id":"mac","folder_grants":[{"id":"\#(owner)"}]}]}"#)
        }

        await workspace.refreshExecutionContext()
        XCTAssertEqual(workspace.machines.first?.folderGrants.first?.id, "first")
        await workspace.refreshExecutionContext(force: true)
        XCTAssertTrue(workspace.machines.isEmpty)
        await workspace.refreshExecutionContext()
        XCTAssertEqual(workspace.machines.first?.folderGrants.first?.id, "second")
    }

    func testFailedMachineRefreshClearsGrantsAndRetriesAfterOtherCatalogsSucceed() async {
        let connection = ConnectionStore(settings: settings, session: session)
        let workspace = CloudWorkspaceStore(connection: connection)
        let target = freshTarget()
        connection.activate(
            target: target, token: "", refreshToken: nil, mode: .cloud, label: nil,
            profile: CloudProfile(userID: "owner", orgID: "org"),
            capabilities: ThreadCapabilities(environments: true, connectedMachines: true), resourceTicket: nil
        )
        var unavailable = false
        CloudWorkspaceURLProtocol.handler = { request in
            if request.url?.path == "/v1/environments" {
                return (200, "application/json", #"{"environments":[]}"#)
            }
            XCTAssertEqual(request.url?.path, "/v1/machines")
            if unavailable { return (403, "application/json", #"{"error":"Forbidden"}"#) }
            return (200, "application/json", #"{"machines":[{"device_id":"mac","folder_grants":[{"id":"repo"}]}]}"#)
        }
        await workspace.refreshExecutionContext()
        XCTAssertEqual(workspace.machines.first?.folderGrants.first?.id, "repo")
        unavailable = true
        await workspace.refreshExecutionContext(force: true)
        XCTAssertTrue(workspace.machines.isEmpty)
        unavailable = false
        await workspace.refreshExecutionContext()
        XCTAssertEqual(workspace.machines.first?.folderGrants.first?.id, "repo")
        connection.applyCapabilities(ThreadCapabilities(environments: true, connectedMachines: false), for: target, mode: .cloud)
        XCTAssertTrue(workspace.machines.isEmpty)
        await workspace.refreshExecutionContext()
        XCTAssertTrue(workspace.machines.isEmpty)
    }

    func testCloudWorkspaceStoreFiltersBySpaceAndPersonal() throws {
        let store = CloudWorkspaceStore(connection: ConnectionStore(settings: settings, session: session))
        let personal = try JSONDecoder().decode(JazSession.self, from: Data(#"{"id":"t1","title":"Mine","status":"idle","updated_at":"2026-11-23T10:00:00Z"}"#.utf8))
        let eng = try JSONDecoder().decode(JazSession.self, from: Data(#"{"id":"t2","space_id":"spc_eng","title":"Eng","status":"idle","updated_at":"2026-11-23T10:01:00Z"}"#.utf8))
        let items = [
            SessionListItem(session: personal, child: false),
            SessionListItem(session: eng, child: false)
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
