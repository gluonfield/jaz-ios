import SwiftUI
import UIKit
import XCTest
@testable import jaz

@MainActor
final class CloudLocalParityTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var settings: BackendSettings!
    private var session: URLSession!
    private var targets: [String] = []

    override func setUp() async throws {
        suiteName = "CloudLocalParityTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        settings = BackendSettings(defaults: defaults)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CloudParityURLProtocol.self]
        session = URLSession(configuration: config)
    }

    override func tearDown() async throws {
        for target in targets {
            settings.setToken(nil, for: target)
        }
        session.invalidateAndCancel()
        CloudParityURLProtocol.handler = nil
        defaults.removePersistentDomain(forName: suiteName)
    }

    func testLocalBotFilesOpenAndSaveWithBOTSFilename() async throws {
        try await assertBotFilesRoundTrip(mode: .local, instructionsFilename: "BOTS.md")
    }

    func testLocalBotFilesOpenAndSaveWithLegacyAGENTSFilename() async throws {
        try await assertBotFilesRoundTrip(mode: .local, instructionsFilename: "AGENTS.md")
    }

    func testCloudBotFilesOpenAndSaveWithBOTSFilename() async throws {
        try await assertBotFilesRoundTrip(mode: .cloud, instructionsFilename: "BOTS.md")
    }

    func testCloudBotFilesOpenAndSaveWithLegacyAGENTSFilename() async throws {
        try await assertBotFilesRoundTrip(mode: .cloud, instructionsFilename: "AGENTS.md")
    }

    private func assertBotFilesRoundTrip(mode: ServerMode, instructionsFilename: String) async throws {
        let baseURL = freshTarget()
        CloudParityURLProtocol.handler = { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/.well-known/jaz-server"):
                return (200, "application/json", #"{"ok":true,"mode":"\#(mode.rawValue)","auth":"none"}"#)
            case ("GET", "/v1/bots/bot_1/files"):
                return (200, "application/json", #"""
                {"files":[
                    {"name":"\#(instructionsFilename)","content":"Original instructions","version":"v1"},
                    {"name":"NOTES.md","content":"Extra file","version":"n1"},
                    {"name":"MEMORY.md","content":"A memory","version":"m1"}
                ]}
                """#)
            case ("PUT", "/v1/bots/bot_1/files/\(instructionsFilename)"):
                let body = try JSONDecoder().decode([String: String].self, from: request.bodyData())
                XCTAssertEqual(body, ["content": "Updated instructions", "version": "v1"])
                return (200, "application/json", #"{"name":"\#(instructionsFilename)","content":"Updated instructions","version":"v2"}"#)
            case ("PUT", "/v1/bots/bot_1/files/MEMORY.md"):
                let body = try JSONDecoder().decode([String: String].self, from: request.bodyData())
                XCTAssertEqual(body, ["content": "Updated memory", "version": "m1"])
                return (200, "application/json", #"{"name":"MEMORY.md","content":"Updated memory","version":"m2"}"#)
            default:
                throw URLError(.badURL)
            }
        }

        let connection = ConnectionStore(settings: settings, session: session)
        let connectionError = await connection.connect(rawURL: baseURL)
        XCTAssertNil(connectionError)
        XCTAssertEqual(connection.mode, mode)

        let panel = BotPanel(botID: "bot_1", connection: connection, toasts: ToastStore()) {}
        let memory = try await panel.draft(.memory)
        let instructions = try await panel.draft(.agents)
        XCTAssertEqual(memory.text, "A memory")
        XCTAssertEqual(instructions.text, "Original instructions")

        instructions.edit("Updated instructions")
        await instructions.save()
        XCTAssertEqual(instructions.state, .saved)
        XCTAssertEqual(panel.files?[.agents]?.version, "v2")
        XCTAssertEqual(panel.files?[.agents]?.filename.rawValue, instructionsFilename)

        memory.edit("Updated memory")
        await memory.save()
        XCTAssertEqual(memory.state, .saved)
        XCTAssertEqual(panel.files?[.memory]?.version, "m2")
    }

    // MARK: - 1. /v1/models Object-Array & Legacy String-Array Contract

    func testCloudModelsObjectArrayDecodesRealJazCloudCatalogAndPreservesPerModelReasoning() async throws {
        let baseURL = freshTarget()
        var createdPayloads: [[String: String]] = []

        CloudParityURLProtocol.handler = { request in
            let method = request.httpMethod ?? "GET"
            let path = try XCTUnwrap(request.url?.path)
            switch (method, path) {
            case ("GET", "/v1/models"):
                return (200, "application/json", #"""
                {
                  "models": [
                    {
                      "profile_id": "openai",
                      "provider": "openai",
                      "display_name": "OpenAI",
                      "default_model": "gpt-6.2-sol",
                      "default_effort": "high",
                      "models": [
                        {
                          "value": "gpt-6.2-sol",
                          "label": "GPT-6.2 Sol",
                          "reasoning": {
                            "status": "ready",
                            "efforts": ["low", "medium", "high", "xhigh"],
                            "default_effort": "high"
                          }
                        },
                        {
                          "value": "gpt-5.4-mini",
                          "label": "GPT-5.4 Mini",
                          "reasoning": {
                            "status": "ready",
                            "efforts": ["low", "medium", "high"],
                            "default_effort": "medium"
                          }
                        }
                      ]
                    },
                    {
                      "profile_id": "vertex",
                      "provider": "vertex_gemini",
                      "display_name": "Vertex AI",
                      "default_model": "gemini-3.1-pro",
                      "models": [
                        {
                          "value": "gemini-3.1-pro",
                          "label": "Gemini 3.1 Pro",
                          "reasoning": {
                            "status": "ready",
                            "efforts": ["low", "high"],
                            "default_effort": "high"
                          }
                        }
                      ]
                    },
                    {
                      "profile_id": "xai",
                      "provider": "xai",
                      "display_name": "xAI",
                      "default_model": "grok-4",
                      "models": [
                        {
                          "value": "grok-4",
                          "label": "Grok 4",
                          "reasoning": {
                            "efforts": ["low", "high"],
                            "default_effort": "high"
                          }
                        }
                      ]
                    },
                    {
                      "profile_id": "meta",
                      "provider": "openai_compatible",
                      "display_name": "Llama",
                      "default_model": "meta/llama-4-maverick",
                      "models": [
                        {
                          "value": "meta/llama-4-maverick",
                          "reasoning": {
                            "status": "ready",
                            "efforts": []
                          }
                        }
                      ]
                    },
                    {
                      "profile_id": "acp:claude",
                      "provider": "claude_oauth",
                      "agent": "claude",
                      "display_name": "Claude",
                      "default_model": "claude-opus-5-5",
                      "default_effort": "high",
                      "models": [
                        {
                          "value": "claude-opus-5-5",
                          "label": "Opus 5.5",
                          "reasoning": {
                            "status": "ready",
                            "efforts": ["low", "medium", "high", "max"],
                            "default_effort": "high"
                          }
                        }
                      ]
                    }
                  ]
                }
                """#)
            case ("POST", "/v1/threads"):
                let decoded = try JSONDecoder().decode([String: String].self, from: try request.bodyData())
                createdPayloads.append(decoded)
                return (201, "application/json", #"""
                {
                  "id": "thr_created",
                  "title": "New Cloud Thread",
                  "status": "idle",
                  "model_profile_id": "acp:claude",
                  "model": "claude-opus-5-5",
                  "updated_at": "2026-11-28T10:00:00Z"
                }
                """#)
            default:
                throw URLError(.badURL)
            }
        }

        let repo = CloudSessionRepository(client: APIClient(baseURL: baseURL, token: "cloud-jwt", session: session))
        let agentSettings = try await repo.agentSettings()

        XCTAssertEqual(agentSettings.enabledAgents, ["openai", "vertex", "xai", "meta", "acp:claude"])
        XCTAssertEqual(agentSettings.agentDisplayName(for: "openai"), "OpenAI")
        XCTAssertEqual(agentSettings.agentLogoKey(for: "openai"), "codex")
        XCTAssertEqual(agentSettings.agentDisplayName(for: "vertex"), "Vertex AI")
        XCTAssertEqual(agentSettings.agentLogoKey(for: "vertex"), "antigravity")
        XCTAssertEqual(agentSettings.agentDisplayName(for: "xai"), "xAI")
        XCTAssertEqual(agentSettings.agentLogoKey(for: "xai"), "grok")
        XCTAssertEqual(agentSettings.agentDisplayName(for: "acp:claude"), "Claude")
        XCTAssertEqual(agentSettings.agentLogoKey(for: "acp:claude"), "claude")

        // Model label fallback strips provider prefix when label is omitted.
        XCTAssertEqual(agentSettings.models(for: "meta").first?.label, "llama-4-maverick")

        // Per-model reasoning capabilities stay exact instead of hardcoded 4 efforts.
        XCTAssertEqual(
            agentSettings.reasoningAvailability(for: "xai", model: "grok-4").options.map(\.value),
            ["low", "high"]
        )
        XCTAssertEqual(
            agentSettings.reasoningAvailability(for: "acp:claude", model: "claude-opus-5-5").options.map(\.value),
            ["low", "medium", "high", "max"]
        )
        XCTAssertEqual(
            agentSettings.reasoningAvailability(for: "meta", model: "meta/llama-4-maverick").options.map(\.value),
            ["none"]
        )

        // Cross-mode agent preference ("claude" from Local) matches Cloud's "acp:claude".
        let preferences = AppPreferences(defaults: defaults)
        preferences.explicitAgent = "claude"
        let config = NewChatConfiguration(initialProjectPath: nil)
        config.reconcile(settings: agentSettings, projects: [], preferences: preferences)
        XCTAssertEqual(config.selectedAgent, "acp:claude")
        XCTAssertEqual(config.selectedAgentDisplayName, "Claude")
        XCTAssertEqual(config.selectedAgentLogoKey, "claude")
        XCTAssertEqual(config.modelLabel, "Opus 5.5")
        XCTAssertEqual(config.effectiveReasoningEffort, "high")

        // Creating a Cloud session with the default model (empty model string) still sends the exact model_profile_id.
        _ = try await repo.createSession(CreateSessionRequest(
            title: nil,
            runtime: "acp",
            agent: config.selectedAgent,
            directory: nil,
            worktree: nil,
            modelProvider: nil,
            model: nil,
            reasoningEffort: "max",
            spaceID: nil
        ))
        XCTAssertEqual(createdPayloads.last?["model_profile_id"], "acp:claude")
        XCTAssertEqual(createdPayloads.last?["reasoning_effort"], "max")
    }

    func testCloudModelsDecoderAcceptsLegacyStringArraysAndAlternateWrappers() throws {
        let profilesWrapperJSON = #"""
        {
          "profiles": [
            {
              "profile_id": "prof_legacy",
              "provider": "openai",
              "display_name": "OpenAI Legacy",
              "default_model": "openai/gpt-6.1-sol",
              "models": ["openai/gpt-6.1-sol", "openai/gpt-5.4"],
              "default_effort": "xhigh"
            }
          ]
        }
        """#
        let decoded = try JSONDecoder().decode(CloudModelsResponse.self, from: Data(profilesWrapperJSON.utf8))
        let mapped = CloudEventMapper.agentSettings(from: decoded.models ?? [])
        XCTAssertEqual(mapped.settings.enabledAgents, ["prof_legacy"])
        XCTAssertEqual(mapped.settings.models(for: "prof_legacy").map(\.label), ["gpt-6.1-sol", "gpt-5.4"])
        XCTAssertEqual(
            mapped.settings.reasoningAvailability(for: "prof_legacy", model: "openai/gpt-6.1-sol").options.map(\.value),
            ["low", "medium", "high", "xhigh"]
        )

        let bareArrayJSON = #"[{"profile_id":"bare_1","provider":"anthropic","display_name":"Anthropic","models":[{"value":"claude-sonnet-4-6"}]}]"#
        let bareDecoded = try JSONDecoder().decode(CloudModelsResponse.self, from: Data(bareArrayJSON.utf8))
        XCTAssertEqual(bareDecoded.models?.map(\.profileID), ["bare_1"])
    }

    // MARK: - 2. Chat List Parity: Untitled UUID Titles, Sourced Filtering, Runtime Agent, Space Grouping

    func testCloudThreadsFormatUntitledUUIDsFilterSourcedAndInferRealAgents() async throws {
        let baseURL = freshTarget()
        CloudParityURLProtocol.handler = { request in
            switch (request.httpMethod ?? "GET", request.url?.path ?? "") {
            case ("GET", "/v1/threads"):
                return (200, "application/json", #"""
                {
                  "threads": [
                    {
                      "id": "a1b2c3d4-e5f6-4789-abcd-0123456789ef",
                      "title": "",
                      "status": "idle",
                      "model_profile_id": "acp:claude",
                      "model": "claude-opus-5-5",
                      "runtime_ref_json": "{\"agent\":\"claude\",\"cwd\":\"/workspace/app\"}",
                      "unread": true,
                      "pinned": false,
                      "archived": false,
                      "updated_at": "2026-11-28T09:15:00Z"
                    },
                    {
                      "id": "thr_space",
                      "space_id": "spc_eng",
                      "title": "Q4 Roadmap",
                      "status": "running",
                      "model_profile_id": "vertex",
                      "model": "gemini-3.1-pro",
                      "pinned": true,
                      "archived": false,
                      "updated_at": "2026-11-28T09:30:00Z"
                    },
                    {
                      "id": "bot_main",
                      "source_type": "bot",
                      "title": "Chief of Staff",
                      "status": "idle",
                      "updated_at": "2026-11-28T09:35:00Z"
                    },
                    {
                      "id": "loop_run_1",
                      "source_type": "loop_run",
                      "title": "Daily Digest",
                      "status": "idle",
                      "updated_at": "2026-11-28T09:36:00Z"
                    },
                    {
                      "id": "mcp_ctx_1",
                      "source_type": "native_mcp_context",
                      "title": "Internal context",
                      "status": "idle",
                      "updated_at": "2026-11-28T09:37:00Z"
                    }
                  ]
                }
                """#)
            default:
                throw URLError(.badURL)
            }
        }

        let repo = CloudSessionRepository(client: APIClient(baseURL: baseURL, token: "cloud-jwt", session: session))
        let sessions = try await repo.listSessions()

        // All sourced threads (bot, loop_run, native_mcp_context) are excluded, matching Local.
        XCTAssertEqual(sessions.map(\.id), ["a1b2c3d4-e5f6-4789-abcd-0123456789ef", "thr_space"])

        let untitled = sessions[0]
        XCTAssertTrue(untitled.displayTitle.hasPrefix("Chat "), "Untitled Cloud UUID thread must format as 'Chat <date/time>', got: \(untitled.displayTitle)")
        XCTAssertFalse(untitled.displayTitle.contains("a1b2c3d4"), "Must never leak raw UUID into thread row title")
        XCTAssertEqual(untitled.runtimeRef?.agent, "claude")
        XCTAssertEqual(untitled.runtimeRef?.cwd, "/workspace/app")
        XCTAssertEqual(untitled.unread, true)

        let spaceSession = sessions[1]
        XCTAssertEqual(spaceSession.runtimeRef?.agent, "antigravity")
        XCTAssertEqual(spaceSession.status, "running")

        let searchHits = try await repo.searchSessions(query: "daily", limit: 10, includeArchived: true)
        XCTAssertTrue(searchHits.isEmpty, "Sourced loop_run threads must not appear in thread search")
    }

    func testCloudSpacesGroupIdenticallyToLocalProjects() {
        let engSpace = CloudSpace(id: "spc_eng", name: "Engineering", visibility: "team")
        let designSpace = CloudSpace(id: "spc_design", name: "Design", visibility: "team")

        let pinned = makeSession(id: "s1", title: "Pinned Brief", pinned: true, spaceID: "spc_eng", updatedAt: "2026-11-28T10:00:00Z")
        let engA = makeSession(id: "s2", title: "API Migration", spaceID: "spc_eng", updatedAt: "2026-11-28T10:20:00Z")
        let personalNew = makeSession(id: "s3", title: "Quick Question", spaceID: nil, updatedAt: "2026-11-28T10:15:00Z")
        let designA = makeSession(id: "s4", title: "Icon Audit", spaceID: "spc_design", updatedAt: "2026-11-28T10:10:00Z")

        let sections = SessionGrouping.displaySections(
            from: [pinned, engA, personalNew, designA],
            projects: [],
            spaces: [designSpace, engSpace],
            expandedProjectKeys: []
        )

        XCTAssertEqual(sections.map(\.kind), [.pinned, .ungrouped, .project, .project])
        XCTAssertEqual(sections[0].label, "Pinned")
        XCTAssertEqual(sections[0].items.map(\.id), ["s1"])
        XCTAssertEqual(sections[1].items.map(\.id), ["s3"])
        XCTAssertEqual(sections[2].label, "Design")
        XCTAssertEqual(sections[2].key, "spc_design")
        XCTAssertEqual(sections[2].items.map(\.id), ["s4"])
        XCTAssertEqual(sections[3].label, "Engineering")
        XCTAssertEqual(sections[3].key, "spc_eng")
        XCTAssertEqual(sections[3].items.map(\.id), ["s2"])
    }

    // MARK: - 3. Canonical /v1/threads/{id}/messages, Artifacts, Maps, Images, Citations, Bots & Fallback

    func testCloudSessionMessagesUsesCanonicalEndpointWithOmitEmptyFieldsArtifactsMapsAndImages() async throws {
        let baseURL = freshTarget()
        var sawMessagesRoute = false

        CloudParityURLProtocol.handler = { request in
            switch (request.httpMethod ?? "GET", request.url?.path ?? "") {
            case ("GET", "/v1/threads/thr_rich/messages"):
                sawMessagesRoute = true
                return (200, "application/json", #"""
                {
                  "session": {
                    "id": "thr_rich",
                    "slug": "thr_rich",
                    "title": "London Coffee & Chart",
                    "status": "idle",
                    "runtime": "acp",
                    "runtime_ref": {"type": "acp", "agent": "claude"},
                    "run_id": "run_99",
                    "visibility": "private",
                    "unread": false,
                    "created_at": "2026-11-28T09:00:00Z",
                    "updated_at": "2026-11-28T09:05:00Z",
                    "last_attention_at": "2026-11-28T09:05:00Z"
                  },
                  "messages": [
                    {
                      "seq": 1,
                      "role": "user",
                      "content": "Show chart and map",
                      "created_at": "2026-11-28T09:00:01Z"
                    },
                    {
                      "seq": 6,
                      "role": "assistant",
                      "content": "Here is your chart and map.",
                      "blocks": [
                        {
                          "type": "text",
                          "text": "Here is your chart and map.",
                          "citations": [
                            {"type": "web", "url": "https://example.com/coffee", "title": "London Coffee Guide"}
                          ]
                        },
                        {
                          "type": "image",
                          "image": {
                            "url": "https://example.com/chart.png",
                            "media_type": "image/png"
                          }
                        }
                      ],
                      "created_at": "2026-11-28T09:00:10Z"
                    }
                  ],
                  "events": [
                    {
                      "seq": 2,
                      "session_id": "thr_rich",
                      "type": "acp_thought",
                      "projection_key": "acp_thought:thr_rich:1",
                      "projection_op": "append",
                      "acp": {
                        "id": "thr_rich",
                        "slug": "thr_rich",
                        "session_id": "thr_rich",
                        "thought": "Checking places"
                      },
                      "at": "2026-11-28T09:00:02Z"
                    },
                    {
                      "seq": 3,
                      "session_id": "thr_rich",
                      "type": "acp_tool",
                      "projection_key": "acp_tool:thr_rich:call_1",
                      "projection_op": "replace",
                      "acp": {
                        "id": "thr_rich",
                        "slug": "thr_rich",
                        "session_id": "thr_rich",
                        "state": "running",
                        "tool_calls": [
                          {
                            "id": "call_1",
                            "title": "Run check",
                            "status": "completed",
                            "kind": "execute",
                            "runtime": {
                              "terminal_cwd": "/workspace",
                              "terminal_output": "ok\n",
                              "terminal_exit_code": 0
                            }
                          }
                        ]
                      },
                      "at": "2026-11-28T09:00:03Z"
                    },
                    {
                      "seq": 4,
                      "session_id": "thr_rich",
                      "type": "artifact",
                      "artifact": {
                        "kind": "artifact",
                        "presented": true,
                        "artifact": {
                          "title": "Latency Chart",
                          "widget_code": "<svg viewBox='0 0 100 40'></svg>"
                        }
                      },
                      "at": "2026-11-28T09:00:04Z"
                    },
                    {
                      "seq": 5,
                      "session_id": "thr_rich",
                      "type": "artifact",
                      "projection_key": "map:turn1:coffee",
                      "projection_op": "replace",
                      "artifact": {
                        "kind": "map",
                        "presented": true,
                        "map": {
                          "title": "Coffee",
                          "places": [
                            {"name": "Monmouth", "latitude": 51.514, "longitude": -0.127}
                          ]
                        }
                      },
                      "at": "2026-11-28T09:00:05Z"
                    }
                  ],
                  "has_earlier": false,
                  "history_revision": 1,
                  "latest_event_seq": 6,
                  "acp_state": "idle"
                }
                """#)
            default:
                throw URLError(.badURL)
            }
        }

        let repo = CloudSessionRepository(client: APIClient(baseURL: baseURL, token: "cloud-jwt", session: session))
        let payload = try await repo.sessionMessages(id: "thr_rich")
        XCTAssertTrue(sawMessagesRoute)
        XCTAssertEqual(payload.messages?.count, 2)
        XCTAssertEqual(payload.messages?.first?.blocks, [], "Missing blocks key must decode as empty array")
        XCTAssertEqual(payload.messages?.last?.blocks.compactMap(\.image).first?.url, "https://example.com/chart.png")
        XCTAssertEqual(payload.messages?.last?.blocks.first?.citations?.first?.displayLabel, "London Coffee Guide")
        XCTAssertEqual(payload.events?.count, 4, "Events omitting optional agent/state must not be dropped")
        XCTAssertEqual(payload.events?[1].acp?.toolCalls?.first?.runtime?.terminalOutput, "ok\n")

        let timeline = TimelineBuilder.build(
            messages: payload.messages ?? [],
            events: payload.events ?? [],
            sessionID: "thr_rich"
        )
        let hasArtifact = timeline.items.contains { item in
            if case let .event(event, _) = item, case .artifact = event.presentation?.surface {
                return true
            }
            return false
        }
        let hasMap = timeline.items.contains { item in
            if case let .event(event, _) = item, case .map = event.presentation?.surface {
                return true
            }
            return false
        }
        XCTAssertTrue(hasArtifact)
        XCTAssertTrue(hasMap)
        let resolvedRunID = await repo.resolveRunID(for: "thr_rich")
        XCTAssertEqual(resolvedRunID, "run_99", "run_id from /messages must be cached without a second /threads fetch")
    }

    func testCloudBotMessagesProjectAssistantRepliesIntoRoomMessagesForBotChatBuilder() async throws {
        let baseURL = freshTarget()
        CloudParityURLProtocol.handler = { request in
            switch (request.httpMethod ?? "GET", request.url?.path ?? "") {
            case ("GET", "/v1/threads/bot_1/messages"):
                return (200, "application/json", #"""
                {
                  "session": {
                    "id": "bot_1",
                    "slug": "bot_1",
                    "title": "Chief of Staff",
                    "source_type": "bot",
                    "status": "idle",
                    "runtime": "acp",
                    "created_at": "2026-11-28T09:00:00Z",
                    "updated_at": "2026-11-28T09:01:00Z",
                    "last_attention_at": "2026-11-28T09:01:00Z"
                  },
                  "messages": [
                    {"seq": 1, "role": "user", "content": "Status?", "created_at": "2026-11-28T09:00:01Z"},
                    {"seq": 2, "role": "assistant", "content": "Everything is green.", "created_at": "2026-11-28T09:00:05Z"}
                  ],
                  "events": [],
                  "latest_event_seq": 2,
                  "acp_state": "idle"
                }
                """#)
            default:
                throw URLError(.badURL)
            }
        }

        let repo = CloudSessionRepository(client: APIClient(baseURL: baseURL, token: "cloud-jwt", session: session))
        let payload = try await repo.sessionMessages(id: "bot_1")
        let log = BotChatBuilder.build(messages: payload.messages ?? [], events: payload.events ?? [])

        XCTAssertEqual(log.entries.count, 2)
        guard case let .user(userText, _) = log.entries[0].content else {
            return XCTFail("Expected user message first")
        }
        XCTAssertEqual(userText, "Status?")
        guard case let .bot(_, name, text) = log.entries[1].content else {
            return XCTFail("Expected bot room_message reply second")
        }
        XCTAssertEqual(name, "Chief of Staff")
        XCTAssertEqual(text, "Everything is green.")
    }

    func testCloudSessionMessagesFallsBackToLegacySnapshotWhenMessagesRouteIsMissing() async throws {
        let baseURL = freshTarget()
        CloudParityURLProtocol.handler = { request in
            switch (request.httpMethod ?? "GET", request.url?.path ?? "") {
            case ("GET", "/v1/threads/thr_old/messages"):
                return (404, "application/json", #"{"error":"not found"}"#)
            case ("GET", "/v1/threads/thr_old"):
                return (200, "application/json", #"{"id":"thr_old","title":"Legacy","status":"idle","updated_at":"2026-11-28T09:00:00Z"}"#)
            case ("GET", "/v1/threads/thr_old/events"):
                return (200, "text/event-stream", """
                data: {"seq":1,"thread_id":"thr_old","turn_epoch":1,"type":"user_message","payload":{"text":"Hi"},"created_at":"2026-11-28T09:00:01Z"}

                data: {"seq":2,"thread_id":"thr_old","turn_epoch":1,"type":"assistant_delta","payload":{"delta":"Hello"},"created_at":"2026-11-28T09:00:02Z"}

                """)
            default:
                throw URLError(.badURL)
            }
        }

        let repo = CloudSessionRepository(client: APIClient(baseURL: baseURL, token: "cloud-jwt", session: session))
        let payload = try await repo.sessionMessages(id: "thr_old")
        XCTAssertEqual(payload.messages?.first?.content, "Hi")
        XCTAssertEqual(payload.events?.first?.content, "Hello")
    }

    // MARK: - 4. Live SSE ?format=session Stream & MCP Apps Parity

    func testCloudStreamEventsUsesFormatSessionAndNormalizesAssistantAndUserEvents() async throws {
        let baseURL = freshTarget()
        var capturedQuery: String?

        CloudParityURLProtocol.handler = { request in
            capturedQuery = request.url?.query
            return (200, "text/event-stream", """
            data:{"seq":10,"session_id":"thr_live","type":"user_message","content":"Hello","at":"2026-11-28T10:00:00Z"}

            data: {"seq":11,"session_id":"thr_live","type":"acp","acp":{"id":"thr_live","slug":"thr_live","session_id":"thr_live","state":"running","assistant":"Working on it..."},"at":"2026-11-28T10:00:01Z"}

            data: {"seq":12,"session_id":"thr_live","type":"artifact","artifact":{"kind":"artifact","presented":true,"artifact":{"title":"Live Chart","widget_code":"<svg/>"}},"at":"2026-11-28T10:00:02Z"}

            data: {"seq":13,"session_id":"thr_live","type":"acp","acp":{"id":"thr_live","slug":"thr_live","session_id":"thr_live","state":"idle"},"at":"2026-11-28T10:00:03Z"}

            """)
        }

        let repo = CloudSessionRepository(client: APIClient(baseURL: baseURL, token: "cloud-jwt", session: session))
        var received: [SessionEvent] = []
        for try await event in repo.streamEvents(sessionID: "thr_live", afterSeq: 9) {
            received.append(event)
        }

        XCTAssertEqual(capturedQuery, "format=session&after_seq=9")
        XCTAssertEqual(received.map(\.type), ["session", "acp", "artifact", "acp"])
        XCTAssertEqual(received[1].content, "Working on it...")
        XCTAssertEqual(received[1].projectionOp, "replace")
        XCTAssertNotNil(received[2].presentation?.surface)
        XCTAssertEqual(received[3].acp?.state, "idle")
    }

    func testCloudMCPAppsWireIdenticallyToLocal() async throws {
        let baseURL = freshTarget()
        CloudParityURLProtocol.handler = { request in
            switch (request.httpMethod ?? "GET", request.url?.path ?? "") {
            case ("GET", "/v1/mcp/apps"):
                return (200, "application/json", #"""
                {
                  "entrypoints": [
                    {
                      "server_id": "jaz-crm",
                      "tool": "open_crm",
                      "type": "global",
                      "title": "CRM"
                    }
                  ]
                }
                """#)
            case ("GET", "/v1/mcp/apps/jaz-crm/resource"):
                XCTAssertEqual(request.url?.query, "tool=open_crm")
                return (200, "application/json", #"{"html":"<html><body>CRM</body></html>"}"#)
            case ("POST", "/v1/mcp/apps/jaz-crm/tools/call"):
                return (200, "application/json", #"{"content":[{"type":"text","text":"ok"}]}"#)
            default:
                throw URLError(.badURL)
            }
        }

        let repo = CloudSessionRepository(client: APIClient(baseURL: baseURL, token: "cloud-jwt", session: session))
        let entrypoints = try await repo.mcpEntrypoints()
        XCTAssertEqual(entrypoints.map(\.serverID), ["jaz-crm"])
        let html = try await repo.mcpAppHTML(serverID: "jaz-crm", tool: "open_crm")
        XCTAssertEqual(html, "<html><body>CRM</body></html>")
        let result = try await repo.callMCPAppTool(serverID: "jaz-crm", request: Data(#"{"name":"ping"}"#.utf8))
        XCTAssertTrue(String(decoding: result, as: UTF8.self).contains("ok"))
    }

    func testCloud12e5babSchemaCompatibilityUploadsAttachmentReloadAndBotRoomMessages() async throws {
        let baseURL = freshTarget()
        var turnPayload: [String: Any] = [:]

        CloudParityURLProtocol.handler = { request in
            switch (request.httpMethod ?? "GET", request.url?.path ?? "") {
            case ("GET", "/v1/models"):
                // Exact 12e5bab mobile response shape (string IDs + default_effort "" for Llama).
                return (200, "application/json", #"""
                {
                  "models": [
                    {
                      "profile_id": "llama",
                      "provider": "meta",
                      "display_name": "Meta Llama",
                      "agent": "llama",
                      "default_model": "Llama-4-Maverick-17B-128E-Instruct-FP8",
                      "default_effort": "",
                      "models": ["Llama-4-Maverick-17B-128E-Instruct-FP8"]
                    }
                  ]
                }
                """#)
            case ("GET", "/v1/threads"):
                return (200, "application/json", #"""
                {
                  "threads": [
                    {
                      "id": "thr_v57",
                      "title": "Staging rev 57",
                      "status": "idle",
                      "latest_event_seq": 12,
                      "last_seq": 12,
                      "created_at": "2026-11-28T08:00:00Z",
                      "updated_at": "2026-11-28T08:30:00Z",
                      "last_attention_at": "2026-11-28T08:29:00Z",
                      "user_state": {"pinned": false, "archived": false, "last_read_seq": 10}
                    }
                  ]
                }
                """#)
            case ("GET", "/v1/threads/thr_v57/messages"):
                return (200, "application/json", #"""
                {
                  "session": {
                    "id": "thr_v57",
                    "slug": "thr_v57",
                    "title": "Staging rev 57",
                    "status": "idle",
                    "runtime": "acp",
                    "run_id": "run_v57",
                    "created_at": "2026-11-28T08:00:00Z",
                    "updated_at": "2026-11-28T08:30:00Z",
                    "last_attention_at": "2026-11-28T08:29:00Z"
                  },
                  "messages": [
                    {
                      "seq": 1,
                      "role": "user",
                      "content": "See photo",
                      "blocks": [
                        {"type": "text", "text": "See photo"},
                        {
                          "type": "attachment",
                          "id": "inp_42",
                          "name": "photo.jpg",
                          "mime_type": "image/jpeg",
                          "size": 1024,
                          "uri": "/v1/runs/run_v57/files/uploads/photo.jpg"
                        }
                      ],
                      "created_at": "2026-11-28T08:00:01Z"
                    }
                  ],
                  "events": [],
                  "latest_event_seq": 12,
                  "acp_state": "idle"
                }
                """#)
            case ("GET", "/v1/runs/run_v57/files/uploads/photo.jpg"):
                return (200, "image/jpeg", "JPEG_BYTES")
            case ("POST", "/v1/threads/thr_v57/turns"):
                turnPayload = try XCTUnwrap(JSONSerialization.jsonObject(with: try request.bodyData()) as? [String: Any])
                return (201, "application/json", #"{"turn":{"id":"turn_1","thread_id":"thr_v57","turn_epoch":2,"status":"queued"},"replayed":false}"#)
            case ("GET", "/v1/threads/thr_v57/events"):
                return (200, "text/event-stream", "data: {\"seq\":13,\"thread_id\":\"thr_v57\",\"turn_epoch\":2,\"type\":\"turn_completed\",\"payload\":{},\"created_at\":\"2026-11-28T08:31:00Z\"}\n\n")
            case ("GET", "/v1/threads/bot_v57/messages"):
                // 12e5bab attaches room_message directly on the terminal acp event.
                return (200, "application/json", #"""
                {
                  "session": {
                    "id": "bot_v57",
                    "slug": "bot_v57",
                    "title": "Chief",
                    "source_type": "bot",
                    "status": "idle",
                    "runtime": "acp",
                    "created_at": "2026-11-28T08:00:00Z",
                    "updated_at": "2026-11-28T08:05:00Z",
                    "last_attention_at": "2026-11-28T08:05:00Z"
                  },
                  "messages": [
                    {"seq": 1, "role": "user", "content": "Ping", "created_at": "2026-11-28T08:00:01Z"},
                    {"seq": 2, "role": "assistant", "content": "Pong from rev 57", "created_at": "2026-11-28T08:00:02Z"}
                  ],
                  "events": [
                    {
                      "seq": 3,
                      "session_id": "bot_v57",
                      "type": "acp",
                      "acp": {"id": "bot_v57", "slug": "bot_v57", "session_id": "bot_v57", "state": "idle"},
                      "room_message": {"speaker": "bot", "bot_id": "bot_v57", "name": "Chief", "text": "Pong from rev 57"},
                      "at": "2026-11-28T08:00:02Z"
                    }
                  ],
                  "latest_event_seq": 3,
                  "acp_state": "idle"
                }
                """#)
            default:
                throw URLError(.badURL)
            }
        }

        let repo = CloudSessionRepository(
            client: APIClient(baseURL: baseURL, token: "cloud-jwt", session: session),
            initialTicket: AuthResourceTicket(token: "tkt", expiresAt: "2099-01-01T00:00:00Z")
        )

        let llamaSettings = try await repo.agentSettings()
        XCTAssertEqual(
            llamaSettings.reasoningAvailability(for: "llama", model: "Llama-4-Maverick-17B-128E-Instruct-FP8").options.map(\.value),
            ["none"],
            "Explicit empty default_effort on mobile string-ID profile must not invent reasoning efforts"
        )

        let sessions = try await repo.listSessions()
        XCTAssertEqual(sessions.first?.lastAttentionAt, "2026-11-28T08:29:00Z")
        XCTAssertEqual(sessions.first?.unread, true)

        _ = try await repo.sessionMessages(id: "thr_v57")
        let photoBytes = try await repo.attachmentData(sessionID: "thr_v57", attachmentID: "inp_42")
        XCTAssertEqual(String(decoding: photoBytes, as: UTF8.self), "JPEG_BYTES", "Reloaded Cloud attachment blocks must resolve via attachmentData")

        for try await _ in repo.streamMessage(
            sessionID: "thr_v57",
            request: SendMessageRequest(message: "Check photo", attachmentIDs: ["inp_42"], planRequested: nil, voice: nil)
        ) {}
        let uploads = try XCTUnwrap(turnPayload["uploads"] as? [[String: String]])
        XCTAssertEqual(uploads, [["id": "inp_42", "path": "uploads/photo.jpg", "name": "photo.jpg"]])

        let botPayload = try await repo.sessionMessages(id: "bot_v57")
        let botLog = BotChatBuilder.build(messages: botPayload.messages ?? [], events: botPayload.events ?? [])
        XCTAssertEqual(botLog.entries.count, 2)
        if case let .bot(_, _, text) = botLog.entries[1].content {
            XCTAssertEqual(text, "Pong from rev 57")
        } else {
            XCTFail("Expected server-emitted room_message on terminal acp event to render once without duplication")
        }
    }

    // MARK: - Helpers

    private func makeSession(
        id: String,
        title: String,
        pinned: Bool = false,
        spaceID: String?,
        updatedAt: String
    ) -> JazSession {
        JazSession(
            id: id,
            slug: id,
            title: title,
            parentID: nil,
            status: "idle",
            error: nil,
            archived: false,
            pinned: pinned,
            unread: false,
            runtime: "acp",
            runtimeRef: RuntimeRef(type: "acp", agent: "codex", sessionID: id),
            modelProvider: nil,
            model: nil,
            reasoningEffort: nil,
            usage: nil,
            queuedMessages: nil,
            createdAt: updatedAt,
            updatedAt: updatedAt,
            lastAttentionAt: updatedAt,
            spaceID: spaceID
        )
    }

    func testCloudThreadCreationSendsExplicitProfileAgentAndDefaultModelAcrossProviders() async throws {
        let baseURL = freshTarget()
        var createdPayloads: [[String: String]] = []
        CloudParityURLProtocol.handler = { request in
            switch (request.httpMethod ?? "GET", request.url?.path ?? "") {
            case ("GET", "/v1/models"):
                return (200, "application/json", #"""
                {
                  "models": [
                    {
                      "profile_id": "vertex-default",
                      "provider": "vertex",
                      "display_name": "Vertex AI",
                      "agent": "gemini",
                      "default_model": "google/gemini-4-neon",
                      "default_effort": "high",
                      "models": ["google/gemini-4-neon", "google/gemini-4-hydrogen"]
                    },
                    {
                      "profile_id": "acp:codex",
                      "provider": "codex_oauth",
                      "display_name": "Codex",
                      "agent": "codex",
                      "default_model": "gpt-6.2-sol",
                      "default_effort": "high",
                      "models": ["gpt-6.2-sol", "gpt-6.2-astra"]
                    },
                    {
                      "profile_id": "acp:claude",
                      "provider": "anthropic",
                      "display_name": "Claude Code",
                      "agent": "claude",
                      "default_model": "claude-opus-5-5",
                      "default_effort": "high",
                      "models": ["claude-opus-5-5", "claude-sonnet-5-5"]
                    },
                    {
                      "profile_id": "acp:antigravity",
                      "provider": "gemini",
                      "display_name": "Antigravity",
                      "agent": "antigravity",
                      "default_model": "gemini-4-neon",
                      "default_effort": "high",
                      "models": ["gemini-4-neon"]
                    },
                    {
                      "profile_id": "acp:grok",
                      "provider": "grok",
                      "display_name": "Grok",
                      "agent": "grok",
                      "default_model": "grok-4.7",
                      "default_effort": "high",
                      "models": ["grok-4.7", "grok-4.6"]
                    }
                  ]
                }
                """#)
            case ("POST", "/v1/threads"):
                let decoded = try JSONDecoder().decode([String: String].self, from: try request.bodyData())
                createdPayloads.append(decoded)
                let profile = decoded["model_profile_id"] ?? ""
                let model = decoded["model"] ?? ""
                return (201, "application/json", """
                {
                  "id": "thr_\(createdPayloads.count)",
                  "space_id": "\(decoded["space_id"] ?? "")",
                  "title": "Contract",
                  "status": "idle",
                  "model_profile_id": "\(profile)",
                  "model": "\(model)",
                  "updated_at": "2026-12-03T05:21:00Z"
                }
                """)
            default:
                throw URLError(.badURL)
            }
        }

        let repo = CloudSessionRepository(client: APIClient(baseURL: baseURL, token: "cloud-jwt", session: session))
        let agentSettings = try await repo.agentSettings()
        let suite = "CloudProviderRouting.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = AppPreferences(defaults: defaults)

        let geminiProject = JazProject(
            id: "spc_jaz",
            name: "Jaz",
            defaultModel: "vertex-default/google/gemini-4-neon"
        )
        let config = NewChatConfiguration(initialProjectPath: nil, initialSpaceID: geminiProject.id)
        config.reconcile(settings: agentSettings, projects: [], preferences: preferences)
        config.applyProjectDefaultModel(for: geminiProject, settings: agentSettings, preferences: preferences)
        XCTAssertEqual(config.selectedAgent, "vertex-default")
        XCTAssertEqual(config.effectiveModel, "google/gemini-4-neon")

        // User explicitly switches to each provider (leaving selectedModel empty for the default model)
        // inside a Gemini-default project: Cloud creation must ALWAYS send explicit model_profile_id,
        // canonical agent, and the selected profile's default model.
        let cases: [(profile: String, agent: String, model: String)] = [
            ("acp:codex", "codex", "gpt-6.2-sol"),
            ("acp:claude", "claude", "claude-opus-5-5"),
            ("acp:antigravity", "antigravity", "gemini-4-neon"),
            ("acp:grok", "grok", "grok-4.7"),
        ]
        for expected in cases {
            config.selectAgent(expected.profile, explicit: true, preferences: preferences)
            XCTAssertEqual(config.selectedModel, "")
            XCTAssertEqual(config.effectiveModel, expected.model)
            _ = try await repo.createSession(CreateSessionRequest(
                title: nil,
                runtime: "acp",
                agent: config.selectedAgent,
                directory: nil,
                worktree: nil,
                modelProvider: nil,
                model: nil,
                reasoningEffort: "xhigh",
                spaceID: geminiProject.id
            ))
            XCTAssertEqual(createdPayloads.last?["space_id"], geminiProject.id)
            XCTAssertEqual(createdPayloads.last?["model_profile_id"], expected.profile)
            XCTAssertEqual(createdPayloads.last?["agent"], expected.agent)
            XCTAssertEqual(createdPayloads.last?["model"], expected.model)
        }
    }

    func testCloudFailedThreadPreservesRealErrorOnDetailAndMessagesWithoutUnknownErrorCollapse() async throws {
        let rawThread = #"""
        {
          "id": "thr_failed_1",
          "title": "How bot works",
          "status": "failed",
          "error": "codex_oauth api error (status 400): model not supported",
          "model_profile_id": "acp:codex",
          "model": "gpt-6.2-sol",
          "updated_at": "2026-12-03T05:21:00Z"
        }
        """#
        let decodedThread = try JSONDecoder().decode(CloudThread.self, from: Data(rawThread.utf8))
        let mappedSession = CloudEventMapper.session(from: decodedThread)
        XCTAssertEqual(mappedSession.status, "error")
        XCTAssertEqual(mappedSession.error, "codex_oauth api error (status 400): model not supported")

        // Even when an older Cloud server puts the error only on acp_error (omitting session.error),
        // normalizeMessagesPayload backfills session.error so ChatView never collapses to "Unknown error.".
        let rawMessages = #"""
        {
          "session": {
            "id": "thr_failed_1",
            "slug": "thr_failed_1",
            "title": "How bot works",
            "status": "error",
            "runtime": "acp",
            "model_provider": "acp:codex",
            "model": "gpt-6.2-sol",
            "created_at": "2026-12-03T05:20:55Z",
            "updated_at": "2026-12-03T05:21:00Z"
          },
          "messages": [],
          "events": [],
          "acp_state": "failed",
          "acp_error": "upstream quota exceeded"
        }
        """#
        let decodedPayload = try JSONDecoder().decode(SessionMessagesPayload.self, from: Data(rawMessages.utf8))
        let normalized = CloudEventMapper.normalizeMessagesPayload(decodedPayload)
        XCTAssertEqual(normalized.session.status, "error")
        XCTAssertEqual(normalized.session.error, "upstream quota exceeded")
        XCTAssertEqual(normalized.acpError, "upstream quota exceeded")
    }

    private func freshTarget() -> String {
        let target = "https://\(UUID().uuidString.lowercased()).cloudparity.invalid"
        targets.append(target)
        return target
    }
}

final class CloudParityURLProtocol: URLProtocol, @unchecked Sendable {
    @MainActor static var handler: ((URLRequest) async throws -> (Int, String, String))?

    nonisolated override class func canInit(with request: URLRequest) -> Bool { true }
    nonisolated override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    nonisolated override func startLoading() {
        Task { @MainActor in
            do {
                guard let url = request.url, let handler = Self.handler else {
                    throw URLError(.badURL)
                }
                let (code, contentType, body) = try await handler(request)
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: code,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": contentType]
                )!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(body.utf8))
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
            }
        }
    }

    nonisolated override func stopLoading() {}
}
