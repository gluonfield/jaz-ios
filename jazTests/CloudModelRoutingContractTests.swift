import XCTest
@testable import jaz

@MainActor
final class CloudModelRoutingContractTests: XCTestCase {
    private var session: URLSession!

    override func setUp() {
        super.setUp()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CloudParityURLProtocol.self]
        session = URLSession(configuration: config)
        CloudParityURLProtocol.handler = nil
    }

    override func tearDown() {
        CloudParityURLProtocol.handler = nil
        session.invalidateAndCancel()
        session = nil
        super.tearDown()
    }

    func testCloudThreadCreationSendsExplicitProfileAgentAndDefaultModelAcrossProviders() async throws {
        let baseURL = "https://\(UUID().uuidString.lowercased()).cloudrouting.invalid"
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
                      "models": [
                        "gpt-6.2-sol",
                        {
                          "value": "gpt-6.3-astra",
                          "label": "GPT-6.3 Astra",
                          "reasoning": {
                            "status": "ready",
                            "efforts": ["low", "medium", "high", "xhigh", "max"],
                            "default_effort": "medium"
                          }
                        }
                      ]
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

        // Switching to each provider (leaving selectedModel empty for the default model) inside
        // a Gemini-default project must always send explicit model_profile_id, canonical agent,
        // and the selected profile's default model.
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
        config.selectAgent("acp:codex", explicit: true, preferences: preferences)
        config.selectedModel = "gpt-6.3-astra"
        config.normalizeReasoningEffort()
        XCTAssertEqual(config.reasoningEffortLabel, "Medium")
        XCTAssertEqual(config.reasoningEffortToSend, "")
        config.selectedReasoningEffort = "max"
        XCTAssertEqual(config.reasoningEffortToSend, "max")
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
        let mappedSession = CloudModelMapping.session(from: decodedThread)
        XCTAssertEqual(mappedSession.status, "error")
        XCTAssertEqual(mappedSession.error, "codex_oauth api error (status 400): model not supported")

        let rawMessages = #"""
        {
          "session": {
            "id": "thr_failed_1",
            "slug": "thr_failed_1",
            "title": "How bot works",
            "status": "error",
            "error": "upstream quota exceeded",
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
        let normalized = decodedPayload
        XCTAssertEqual(normalized.session.status, "error")
        XCTAssertEqual(normalized.session.error, "upstream quota exceeded")
        XCTAssertEqual(normalized.acpError, "upstream quota exceeded")
    }
}
