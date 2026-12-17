import Foundation
import os
import XCTest
@testable import jaz

/// Real wire-contract decoding and repository tests grounded directly in
/// serialized JSON shapes produced by `jaz-cloud` Go structs (`b8767c4`),
/// verifying every polymorphic `json.RawMessage`, `omitzero`, and nullable field.
@MainActor
final class RealJazCloudContractTests: XCTestCase {

    // MARK: - 1. CloudThread `runtime_ref_json` (`json.RawMessage`) & Thread CRUD

    func testCloudThreadsDecodeRealObjectEmptyAndStringRuntimeRefJSON() async throws {
        // Real jaz-cloud `storage.Thread` declares `RuntimeRefJSON json.RawMessage`,
        // which Postgres initializes to `{}` or an object like `{"agent":"codex","cwd":"/workspace"}`.
        let payload = """
        {
          "threads": [
            {
              "id": "th-empty-obj",
              "org_id": "org-1",
              "owner_user_id": "usr-1",
              "space_id": "sp-1",
              "parent_thread_id": "th-root",
              "run_id": "run-1",
              "title": "Empty runtime ref object",
              "status": "idle",
              "turn_epoch": 1,
              "model_profile_id": "openai",
              "model": "gpt-6.2-sol",
              "reasoning_effort": "high",
              "runtime_ref_json": {},
              "pinned": true,
              "archived": false,
              "created_at": "2026-12-03T02:15:10.123456Z",
              "last_attention_at": "2026-12-03T02:20:00.654321Z",
              "unread": true,
              "updated_at": "2026-12-03T02:20:00.654321Z",
              "latest_event_seq": 12,
              "last_seq": 12,
              "user_state": {
                "thread_id": "",
                "user_id": "",
                "pinned": true,
                "archived": false,
                "last_read_seq": 5
              }
            },
            {
              "id": "th-populated-obj",
              "org_id": "org-1",
              "owner_user_id": "usr-1",
              "run_id": "run-2",
              "title": "Populated runtime ref object",
              "status": "running",
              "turn_epoch": 2,
              "model_profile_id": "anthropic",
              "model": "claude-opus-5-5",
              "runtime_ref_json": {
                "type": "acp",
                "agent": "claude",
                "session_id": "ses-99",
                "cwd": "/workspace/app",
                "execution_mode": "cloud"
              },
              "created_at": "2026-12-03T02:00:00Z",
              "updated_at": "2026-12-03T02:05:00Z",
              "latest_event_seq": 4,
              "last_seq": 4,
              "user_state": {
                "pinned": false,
                "archived": false,
                "last_read_seq": 4
              }
            },
            {
              "id": "th-legacy-str",
              "org_id": "org-1",
              "owner_user_id": "usr-1",
              "run_id": "run-3",
              "title": "Legacy stringified runtime ref",
              "status": "idle",
              "turn_epoch": 0,
              "runtime_ref_json": "{\\"agent\\":\\"gemini\\",\\"cwd\\":\\"/workspace/web\\"}",
              "created_at": "2026-12-03T01:00:00Z",
              "updated_at": "2026-12-03T01:00:00Z",
              "latest_event_seq": 0,
              "user_state": {
                "pinned": false,
                "archived": false,
                "last_read_seq": 0
              }
            }
          ]
        }
        """

        let session = makeSession { request in
            XCTAssertEqual(request.url?.path, "/v1/threads")
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Jaz-Client-Platform"))
            return Self.jsonResponse(url: request.url!, body: payload)
        }
        let repo = CloudSessionRepository(client: APIClient(baseURL: "https://cloud.jaz.test", token: "tok", session: session))

        let sessions = try await repo.listSessions()
        XCTAssertEqual(sessions.count, 3)

        let first = try XCTUnwrap(sessions.first { $0.id == "th-empty-obj" })
        XCTAssertEqual(first.spaceID, "sp-1")
        XCTAssertEqual(first.parentID, "th-root")
        XCTAssertEqual(first.pinned, true)
        XCTAssertEqual(first.unread, true)
        XCTAssertNil(first.runtimeRef?.agent)

        let second = try XCTUnwrap(sessions.first { $0.id == "th-populated-obj" })
        XCTAssertEqual(second.status, "running")
        XCTAssertEqual(second.runtimeRef?.agent, "claude")
        XCTAssertEqual(second.runtimeRef?.cwd, "/workspace/app")
        XCTAssertEqual(second.runtimeRef?.sessionID, "ses-99")

        let third = try XCTUnwrap(sessions.first { $0.id == "th-legacy-str" })
        XCTAssertEqual(third.runtimeRef?.agent, "gemini")
        XCTAssertEqual(third.runtimeRef?.cwd, "/workspace/web")
    }

    func testCreateThreadDecodesRealThreadViewWithObjectRuntimeRefJSON() async throws {
        let createdPayload = """
        {
          "id": "th-new-1",
          "org_id": "org-1",
          "owner_user_id": "usr-1",
          "run_id": "th-new-1",
          "title": "",
          "status": "queued",
          "turn_epoch": 1,
          "model_profile_id": "openai",
          "model": "gpt-6.2-sol",
          "reasoning_effort": "high",
          "runtime_ref_json": {},
          "opening_turn_id": "turn-open-1",
          "environment_id": "default",
          "latest_event_seq": 1,
          "last_seq": 1,
          "created_at": "2026-12-03T03:00:00.123456Z",
          "updated_at": "2026-12-03T03:00:00.123456Z",
          "user_state": {
            "pinned": false,
            "archived": false,
            "last_read_seq": 0
          }
        }
        """

        let session = makeSession { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/v1/threads")
            return Self.jsonResponse(url: request.url!, status: 201, body: createdPayload)
        }
        let capabilities = HealthResponse.Capabilities(createWithInitialMessage: true)
        let repo = CloudSessionRepository(
            client: APIClient(baseURL: "https://cloud.jaz.test", token: "tok", session: session),
            capabilities: capabilities
        )

        let create = try repo.prepareSessionCreation(CreateThread(
            agent: "codex",
            modelProvider: "openai",
            model: "gpt-6.2-sol",
            reasoningEffort: "high",
            clientMessageID: "req-create-1",
            idempotencyKey: "req-create-1",
            initialMessage: InitialMessage(text: "Hello Cloud")
        ))
        let created = try await create()
        XCTAssertEqual(created.id, "th-new-1")
        XCTAssertEqual(created.openingTurnID, "turn-open-1")
        XCTAssertEqual(created.status, "running")
    }

    // MARK: - 2. Bot Identity Files (`"BOTS.md"` & `"MEMORY.md"` on Jaz Cloud)

    func testCloudBotFilesListAndSavePreserveWireFilenames() async throws {
        let savedPaths = OSAllocatedUnfairLock<[String]>(initialState: [])
        let session = makeSession { request in
            let path = request.url?.path ?? ""
            if request.httpMethod == "GET" && path == "/v1/bots/bot_prime/files" {
                // Exact JSON serialized by jaz-cloud `handleBotFiles` (`bots.go:299-340`).
                return Self.jsonResponse(url: request.url!, body: """
                {
                  "files": [
                    {
                      "name": "BOTS.md",
                      "label": "Instructions",
                      "content": "# Prime\\nCoordinate work.",
                      "version": "v1-abc123",
                      "updated_at": "2026-12-03T03:00:00Z"
                    },
                    {
                      "name": "MEMORY.md",
                      "label": "Memory",
                      "content": "",
                      "version": ""
                    }
                  ]
                }
                """)
            }
            if request.httpMethod == "PUT" && path == "/v1/bots/bot_prime/files/BOTS.md" {
                savedPaths.withLock { $0.append(path) }
                return Self.jsonResponse(url: request.url!, body: """
                {
                  "name": "BOTS.md",
                  "label": "Instructions",
                  "content": "# Prime\\nUpdated rules.",
                  "version": "v2-def456",
                  "updated_at": "2026-12-03T03:05:00Z"
                }
                """)
            }
            XCTFail("Unexpected request: \(request.httpMethod ?? "") \(path)")
            return Self.jsonResponse(url: request.url!, status: 404, body: #"{"error":"not found"}"#)
        }
        let api = BotFilesAPI(client: APIClient(baseURL: "https://cloud.jaz.test", token: "tok", session: session))

        let files = try await api.list(botID: "bot_prime")
        XCTAssertEqual(files.count, 2)

        let instructions = try XCTUnwrap(files.first { $0.name == .instructions })
        XCTAssertEqual(instructions.filename, .bots)
        XCTAssertEqual(instructions.content, "# Prime\nCoordinate work.")
        XCTAssertEqual(instructions.version, "v1-abc123")

        let memory = try XCTUnwrap(files.first { $0.name == .memory })
        XCTAssertEqual(memory.filename, .memory)
        XCTAssertEqual(memory.content, "")
        XCTAssertNil(memory.updatedAt)

        let saved = try await api.save(botID: "bot_prime", file: instructions, content: "# Prime\nUpdated rules.")
        XCTAssertEqual(savedPaths.withLock { $0 }, ["/v1/bots/bot_prime/files/BOTS.md"])
        XCTAssertEqual(saved.name, .instructions)
        XCTAssertEqual(saved.filename, .bots)
        XCTAssertEqual(saved.version, "v2-def456")
    }

    // MARK: - 3. Transcript Messages + Embedded Queue (`storage.QueuedTurn`)

    func testCloudTranscriptWithEmbeddedQueueSeparatesPendingSteersAndAttachments() throws {
        // The Cloud turn admission test asserts that POST /turns carries the
        // request ID into projectedMessage in both the full and delta history.
        let requestID = "220D91B0-039D-4566-8CEE-87947C95C5D0"
        let json = """
        {
          "session": {
            "id": "th-1",
            "slug": "th-1",
            "title": "Parity check",
            "status": "running",
            "runtime": "acp",
            "runtime_ref": { "type": "acp", "agent": "codex", "cwd": "/workspace" },
            "model_provider": "openai",
            "model": "gpt-6.2-sol",
            "run_id": "run-1",
            "backend": "cloud",
            "created_at": "2026-12-03T03:00:00Z",
            "updated_at": "2026-12-03T03:01:00Z",
            "last_attention_at": "2026-12-03T03:01:00Z"
          },
          "messages": [
            {
              "seq": 1,
              "client_message_id": "\(requestID)",
              "role": "user",
              "from_user": true,
              "content": "Run tests",
              "reactions": [{ "emoji": "👍", "count": 1, "reacted_by_me": true }],
              "created_at": "2026-12-03T03:00:01Z"
            }
          ],
          "events": [],
          "acp_state": "running",
          "queue": [
            {
              "id": "turn-q1",
              "thread_id": "th-1",
              "org_id": "org-1",
              "actor_user_id": "usr-1",
              "client_request_id": "cli-1",
              "turn_epoch": 0,
              "worker_release": "",
              "status": "queued",
              "created_at": "2026-12-03T03:00:10Z",
              "message": {
                "text": "Follow up after tests",
                "attachment_ids": ["att-1"]
              }
            },
            {
              "id": "turn-q2",
              "thread_id": "th-1",
              "org_id": "org-1",
              "actor_user_id": "usr-1",
              "client_request_id": "cli-2",
              "turn_epoch": 0,
              "worker_release": "",
              "status": "queued",
              "created_at": "2026-12-03T03:00:11Z",
              "message": {"text":""}
            }
          ],
          "revision": "qrev",
          "allowed_actions": ["edit","steer"],
          "pending_steers": [
            {
              "id": "turn-q3",
              "thread_id": "th-1",
              "org_id": "org-1",
              "actor_user_id": "usr-1",
              "client_request_id": "cli-3",
              "turn_epoch": 0,
              "worker_release": "",
              "status": "steered",
              "created_at": "2026-12-03T03:00:12Z",
              "message": {"text":"Continue","plan_requested":true}
            }
          ],
          "has_earlier": false,
          "oldest_seq": 1,
          "server_head_seq": 3,
          "replay_cursor": 3,
          "last_seq": 3,
          "history_revision": 1,
          "latest_event_seq": 3
        }
        """

        let payload = try JSONDecoder().decode(SessionMessagesPayload.self, from: Data(json.utf8))
        XCTAssertEqual(payload.session.id, "th-1")
        XCTAssertEqual(payload.messages?.count, 1)
        let message = try XCTUnwrap(payload.messages?.first)
        let turn = LiveTurn(sessionID: payload.session.id, user: message.content, sendID: try XCTUnwrap(UUID(uuidString: requestID)))
        XCTAssertTrue(turn.isCopy(message))
        XCTAssertEqual(message.clientMessageID, requestID)
        XCTAssertEqual(payload.messages?.first?.reactions?.first?.emoji, "👍")
        var session = payload.session
        session.apply(try XCTUnwrap(payload.queueSnapshot))
        XCTAssertEqual(session.pendingSteers?.first?.text, "Continue")
        XCTAssertEqual(session.pendingSteers?.first?.planRequested, true)
        XCTAssertEqual(session.queueActions, ["edit", "steer"])
        XCTAssertEqual(session.queueRevision, "qrev")
        let prompts = try XCTUnwrap(session.queuedMessages)
        XCTAssertEqual(prompts.count, 1)
        XCTAssertEqual(prompts.first?.text, "Follow up after tests")
        XCTAssertEqual(prompts.first?.attachmentIDs, ["att-1"])
    }

    // MARK: - 4. Routines (`storage.Loop.trigger` `json.RawMessage`), Bots & Activity

    func testCloudLoopsWithEmptyTriggerObjectAndWebhookDecodeCorrectly() throws {
        let json = """
        {
          "loops": [
            {
              "id": "loop_cron",
              "bot_id": "bot_1",
              "name": "Morning standup",
              "prompt": "Summarize PRs",
              "schedule": { "kind": "cron", "expr": "0 9 * * 1-5", "timezone": "UTC" },
              "trigger": {},
              "when_missed": "skip",
              "thread": "child",
              "status": "active",
              "runtime": "acp",
              "created_at": "2026-12-01T00:00:00Z",
              "updated_at": "2026-12-03T00:00:00Z"
            },
            {
              "id": "loop_hook",
              "bot_id": "bot_1",
              "name": "Deploy hook",
              "prompt": "Inspect webhook payload",
              "schedule": { "kind": "" },
              "trigger": { "kind": "webhook" },
              "when_missed": "skip",
              "thread": "main",
              "status": "active",
              "runtime": "acp",
              "last_run_status": "completed",
              "created_at": "2026-12-01T00:00:00Z",
              "updated_at": "2026-12-03T00:00:00Z"
            }
          ]
        }
        """

        let decoded = try JSONDecoder().decode(BotRoutinesResponse.self, from: Data(json.utf8))
        let loops = try XCTUnwrap(decoded.loops)
        XCTAssertEqual(loops.count, 2)

        XCTAssertNil(loops[0].trigger)
        XCTAssertEqual(loops[0].cadence, .weekdays)
        XCTAssertFalse(loops[0].isWebhook)

        XCTAssertEqual(loops[1].trigger?.kind, "webhook")
        XCTAssertEqual(loops[1].cadence, .onArrival)
        XCTAssertTrue(loops[1].isWebhook)
        XCTAssertEqual(loops[1].lastRunStatus, .ok)
    }

    // MARK: - 5. Thread Plugin Views on Jaz Cloud

    func testCloudThreadPluginViewsListOpenGetAndSaveState() async throws {
        let sawPutState = OSAllocatedUnfairLock<Bool>(initialState: false)
        let session = makeSession { request in
            let path = request.url?.path ?? ""
            switch (request.httpMethod, path) {
            case ("GET", "/v1/threads/th-1/plugin-views"):
                return Self.jsonResponse(url: request.url!, body: """
                {
                  "plugin_views": [
                    {
                      "reference": "tenders/status",
                      "title": "Tender Status",
                      "widget_code": "<div>ok</div>",
                      "file": "status.json"
                    }
                  ]
                }
                """)
            case ("POST", "/v1/threads/th-1/plugin-views"):
                return Self.jsonResponse(url: request.url!, body: """
                {
                  "reference": "tenders/detail",
                  "title": "Line Detail",
                  "widget_code": "<div>detail</div>",
                  "file": "status.json"
                }
                """)
            case ("GET", "/v1/threads/th-1/plugin-views/state"):
                let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
                XCTAssertEqual(query.first { $0.name == "reference" }?.value, "tenders/status")
                XCTAssertEqual(query.first { $0.name == "file" }?.value, "status.json")
                return Self.jsonResponse(url: request.url!, body: #"{"tab":"summary","selected":2}"#)
            case ("PUT", "/v1/threads/th-1/plugin-views/state"):
                sawPutState.withLock { $0 = true }
                return Self.jsonResponse(url: request.url!, status: 204, body: "")
            default:
                XCTFail("Unexpected request: \(request.httpMethod ?? "") \(path)")
                return Self.jsonResponse(url: request.url!, status: 404, body: #"{"error":"not found"}"#)
            }
        }
        let repo = CloudSessionRepository(client: APIClient(baseURL: "https://cloud.jaz.test", token: "tok", session: session))

        let views = try await repo.sessionPluginViews(sessionID: "th-1")
        XCTAssertEqual(views.count, 1)
        let first = try XCTUnwrap(views.first)
        XCTAssertEqual(first.reference, "tenders/status")

        let opened = try await repo.openPluginView(
            sessionID: "th-1",
            request: OpenPluginViewRequest(reference: "tenders/status", file: "status.json", name: "detail", title: "Line Detail")
        )
        XCTAssertEqual(opened.reference, "tenders/detail")

        let state = try await repo.pluginViewState(sessionID: "th-1", view: first)
        XCTAssertEqual(state.object?["tab"]?.string, "summary")

        try await repo.savePluginViewState(sessionID: "th-1", view: first, state: .object(["tab": .string("risks")]))
        XCTAssertTrue(sawPutState.withLock { $0 })
    }

    // MARK: - 6. Discovery, Models, Environments, Voice, Apps, Plugins, Search, Git & Projects

    func testCloudDiscoveryEnvironmentsVoiceAppsPluginsAndGitContractsDecode() throws {
        // /.well-known/jaz-server (exact keys from jaz-cloud `handleWellKnownJazServer`)
        let discoveryJSON = """
        {
          "ok": true,
          "mode": "cloud",
          "auth": "oidc",
          "oidc_login_url": "/v1/auth/login",
          "oidc_issuer": "https://accounts.google.com",
          "public_url": "https://cloud.jaz.test",
          "capabilities": {
            "auth_refresh": true,
            "apps": true,
            "mcp_apps": true,
            "spaces": true,
            "boards": true,
            "bots": true,
            "loops": true,
            "widgets": true,
            "thread_controls": true,
            "plan_mode": true,
            "thread_plugin_views": true,
            "message_replies": true,
            "message_reactions": true,
            "cloud_environments": true,
            "unified_local_execution": true,
            "thread_search": true,
            "pagination": true,
            "sse_resume": true,
            "create_with_initial_message": true,
            "queue_mutations": true,
            "git_diff": true,
            "push": true,
            "voice": true,
            "server_bot_context": true,
            "environments": true,
            "memory": true,
            "github": true,
            "connected_machines": true
          }
        }
        """
        let discovery = try JSONDecoder().decode(ServerDiscovery.self, from: Data(discoveryJSON.utf8))
        XCTAssertEqual(discovery.mode, .cloud)
        XCTAssertEqual(discovery.capabilities?.authRefresh, true)
        XCTAssertEqual(discovery.capabilities?.threadPluginViews, true)
        XCTAssertEqual(discovery.capabilities?.mcpApps, true)
        XCTAssertEqual(discovery.capabilities?.planMode, true)
        XCTAssertEqual(discovery.capabilities?.unifiedLocalExecution, true)

        // POST /v1/auth/exchange and POST /v1/auth/refresh (exact keys from jaz-cloud `handleAuthExchange` / `handleAuthRefresh`)
        let exchangeJSON = """
        {
          "token": "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJleHAiOjE5MDAwMDAwMDB9.sig",
          "expires_at": "2026-12-07T10:00:00Z",
          "refresh_token": "rt_contract_123",
          "refresh_expires_at": "2027-01-05T10:00:00Z",
          "user": {
            "user_id": "usr-1",
            "org_id": "org-1",
            "email": "member@example.test",
            "display_name": "Member",
            "role": "admin",
            "token_version": 2,
            "sid": "fam-123"
          },
          "resource_ticket": {
            "token": "ticket-jwt",
            "expires_at": "2026-12-06T11:00:00Z"
          }
        }
        """
        let exchange = try JSONDecoder().decode(AuthExchangeResponse.self, from: Data(exchangeJSON.utf8))
        XCTAssertEqual(exchange.refreshToken, "rt_contract_123")
        XCTAssertEqual(exchange.expiresAt, "2026-12-07T10:00:00Z")
        XCTAssertEqual(exchange.refreshExpiresAt, "2027-01-05T10:00:00Z")
        XCTAssertEqual(exchange.user?.cloudProfile(resourceTicket: exchange.resourceTicket).userID, "usr-1")
        XCTAssertEqual(exchange.user?.cloudProfile(resourceTicket: exchange.resourceTicket).role, "admin")
        XCTAssertEqual(exchange.resourceTicket?.token, "ticket-jwt")

        // GET /v1/environments (`environmentRepo` emits `base_branch`, not `branch`)
        let envJSON = """
        {
          "environments": [
            {
              "id": "env-1",
              "name": "Backend CI",
              "visibility": "space",
              "space_id": "sp-1",
              "owner_user_id": "usr-1",
              "can_edit": true,
              "published_version": 3,
              "repos": [
                { "repo": "gluonfield/jaz", "base_branch": "main", "mount_dir": "jaz" }
              ],
              "allows_repo_selection": false,
              "updated_at": "2026-12-03T03:00:00Z"
            }
          ]
        }
        """
        let envs = try JSONDecoder().decode(CloudEnvironmentsResponse.self, from: Data(envJSON.utf8))
        XCTAssertEqual(envs.environments?.first?.repos.first?.branch, "main")
        XCTAssertEqual(envs.environments?.first?.repos.first?.mountDir, "jaz")

        // GET /v1/settings/voice when `voices` is null (Go `voiceCatalog` returns nil for unsupported provider)
        let voiceJSON = """
        {
          "agent": "openai",
          "provider": "claude",
          "voice": "",
          "providers": [
            { "id": "openai", "label": "OpenAI Account", "available": false, "reason": "Sign in to Codex in Settings → Agents." }
          ],
          "voices": null,
          "server_bot_context": true
        }
        """
        let voice = try JSONDecoder().decode(LiveVoiceSettings.self, from: Data(voiceJSON.utf8))
        XCTAssertEqual(voice.voices, [])
        XCTAssertEqual(voice.providers.count, 1)

        // GET /v1/apps and GET /v1/apps/{id}/board when keys are omitted or null
        let emptyApps = try JSONDecoder().decode(PublishedAppList.self, from: Data("{}".utf8))
        XCTAssertEqual(emptyApps.apps, [])
        let emptyBoard = try JSONDecoder().decode(BoardLayout.self, from: Data(#"{"font_scale":1.0,"grid_cols":12,"row_height":80}"#.utf8))
        XCTAssertEqual(emptyBoard.tiles.count, 0)

        // GET /v1/plugins with null plugins and real pluginUIView
        let emptyPlugins = try JSONDecoder().decode(PluginCatalog.self, from: Data(#"{"plugins":null}"#.utf8))
        XCTAssertEqual(emptyPlugins.plugins, [])
        let pluginCatalog = try JSONDecoder().decode(PluginCatalog.self, from: Data(#"""
        {"plugins":[
          {"id":"reports","name":"reports","display_name":"Reports","installed":true,"enabled":true,
           "config_variables":[{"name":"API_KEY","required":true,"secret":true}]},
          {"id":"docs","name":"docs","display_name":"Docs","installed":true,"enabled":true,
           "config_variables":[{"name":"TOKEN","required":true}],"config_set":{"TOKEN":true}}
        ]}
        """#.utf8))
        XCTAssertEqual(pluginCatalog.plugins.map(\.needsConfig), [true, false])

        // GET /v1/models mobile shape (`[]string`) & Llama empty default_effort
        let modelsJSON = """
        {
          "models": [
            {
              "profile_id": "openai",
              "provider": "openai",
              "scope": "org",
              "display_name": "OpenAI",
              "agent": "codex",
              "default_model": "gpt-6.2-sol",
              "default_effort": "high",
              "models": ["gpt-6.2-sol", "gpt-6.1-sol"]
            },
            {
              "profile_id": "llama",
              "provider": "meta",
              "scope": "org",
              "display_name": "Meta Llama",
              "agent": "llama",
              "default_model": "Llama-4-Maverick-17B-128E-Instruct-FP8",
              "default_effort": "",
              "models": ["Llama-4-Maverick-17B-128E-Instruct-FP8"]
            }
          ]
        }
        """
        let modelsResp = try JSONDecoder().decode(CloudModelsResponse.self, from: Data(modelsJSON.utf8))
        let mapped = CloudModelMapping.agentSettings(from: modelsResp.models ?? [])
        XCTAssertEqual(mapped.settings.enabledAgents, ["openai", "llama"])
        XCTAssertEqual(mapped.settings.acp["openai"]?.reasoningEffort, "high")
        XCTAssertNil(mapped.settings.acp["llama"]?.reasoningEffort)

        // GET /v1/threads/{id}/repo/changes & diff resilience
        let repoChanges = try JSONDecoder().decode(RepoChanges.self, from: Data(#"{"base":"abc123","files":null}"#.utf8))
        XCTAssertEqual(repoChanges.files, [])
        XCTAssertEqual(repoChanges.totalAdded, 0)
        let repoDiff = try JSONDecoder().decode(RepoFilePatch.self, from: Data(#"{"diffs":[],"available":false}"#.utf8))
        XCTAssertEqual(repoDiff.path, "")
        XCTAssertEqual(repoDiff.available, false)

        // GET /v1/memory/pages/SHORT_TERM (`memschema.Page`)
        let memPageJSON = """
        {
          "id": 7,
          "slug": "SHORT_TERM",
          "lane": "short_term",
          "title": "Short Term",
          "body_md": "# Project Memory\\n- Keep parity.",
          "body_chars": 32,
          "version": "sha-1234",
          "updated_at": "2026-12-03T03:00:00Z"
        }
        """
        let memDoc = try JSONDecoder().decode(ProjectDocument.self, from: Data(memPageJSON.utf8))
        XCTAssertEqual(memDoc.bodyMD, "# Project Memory\n- Keep parity.")
        XCTAssertEqual(memDoc.version, "sha-1234")
    }

    // MARK: - Helpers

    private func makeSession(
        handler: @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)
    ) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ContractURLProtocol.self]
        ContractURLProtocol.handler = handler
        return URLSession(configuration: config)
    }

    nonisolated private static func jsonResponse(url: URL, status: Int = 200, body: String) -> (HTTPURLResponse, Data) {
        let response = HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        return (response, Data(body.utf8))
    }
}

private final class ContractURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
