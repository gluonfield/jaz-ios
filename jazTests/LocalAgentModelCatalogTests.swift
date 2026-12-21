import XCTest
@testable import jaz

/// A Local server lists an agent's models at `/v1/acp/agents/{agent}/models`,
/// not in its settings. New Chat must show and start what that list says, as
/// Desktop does: Antigravity's saved `neon-xhigh` runs Neon at Extra high.
/// The payloads are the real Local handlers' responses for that setup.
@MainActor
final class LocalAgentModelCatalogTests: XCTestCase {
    private var transport: URLSession!
    private var connection: ConnectionStore!
    private var store: SessionStore!
    private var defaults: UserDefaults!
    private var suite: String!
    private var catalogue: (Int, Data)!
    private var catalogueRequests = 0
    private var holdsCatalogue = false
    private var heldCatalogue: CheckedContinuation<Void, Never>?
    private var creations: [[String: Any]] = []

    override func setUp() async throws {
        suite = "LocalAgentModelCatalogTests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        catalogue = (200, try fixture("local-antigravity-models"))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        transport = URLSession(configuration: configuration)
        StubBackendURLProtocol.handler = { [unowned self] request in
            try await self.respond(to: request)
        }
        connection = ConnectionStore(settings: BackendSettings(defaults: defaults), session: transport)
        let target = "https://\(UUID().uuidString.lowercased()).models.invalid"
        let error = await connection.connect(rawURL: target + "?key=test-root")
        XCTAssertNil(error)
        store = SessionStore(connection: connection, cache: InMemoryThreadCache())
    }

    override func tearDown() async throws {
        releaseCatalogue()
        store.reset()
        connection.signOut()
        transport.invalidateAndCancel()
        StubBackendURLProtocol.handler = nil
        defaults.removePersistentDomain(forName: suite)
    }

    func testSavedAliasShowsAndStartsAtTheLevelItNames() async throws {
        await store.loadMetadata()

        XCTAssertEqual(catalogueRequests, 1)
        let settings = try XCTUnwrap(store.agentSettings)
        XCTAssertEqual(settings.models(for: "antigravity").map(\.value), ["neon"])
        XCTAssertEqual(
            settings.reasoningAvailability(for: "antigravity", model: "neon-xhigh").options.map(\.value),
            ["medium", "xhigh"]
        )

        let configuration = reconciledConfiguration()
        XCTAssertEqual(configuration.selectedAgent, "antigravity")
        XCTAssertEqual(configuration.modelLabel, "Neon")
        XCTAssertEqual(configuration.reasoningEffortLabel, "Extra high")
        XCTAssertFalse(configuration.reasoningLaunchBlocked)
        try await start(configuration)
        XCTAssertEqual(creations.last?["agent"] as? String, "antigravity")
        XCTAssertNil(creations.last?["model"], "The saved alias stays the backend's to resolve")
        XCTAssertEqual(creations.last?["reasoning_effort"] as? String, "xhigh")

        configuration.selectedReasoningEffort = "medium"
        XCTAssertEqual(configuration.reasoningEffortLabel, "Medium")
        try await start(configuration)
        XCTAssertNil(creations.last?["model"])
        XCTAssertEqual(creations.last?["reasoning_effort"] as? String, "medium")
    }

    func testUnansweredCatalogueHoldsTheLaunchInsteadOfSendingNone() async throws {
        holdsCatalogue = true
        let load = Task {
            await store.loadMetadata()
        }
        try await waitUntil { self.store.agentSettings != nil }

        let configuration = reconciledConfiguration()
        XCTAssertTrue(configuration.reasoningLaunchBlocked)
        XCTAssertNotEqual(configuration.reasoningEffortToSend, "none")

        try await waitUntil { self.heldCatalogue != nil }
        releaseCatalogue()
        await load.value
        reconcile(configuration)
        XCTAssertFalse(configuration.reasoningLaunchBlocked)
        XCTAssertEqual(configuration.reasoningEffortLabel, "Extra high")
        XCTAssertEqual(configuration.reasoningEffortToSend, "xhigh")

        // Returning to New Chat refreshes settings; the answered list stays while it is asked again.
        let refresh = Task {
            await store.loadMetadata()
        }
        try await waitUntil { self.heldCatalogue != nil }
        reconcile(configuration)
        XCTAssertFalse(configuration.reasoningLaunchBlocked)
        XCTAssertEqual(configuration.reasoningEffortToSend, "xhigh")
        releaseCatalogue()
        await refresh.value
        XCTAssertEqual(catalogueRequests, 2)
    }

    func testFailedCatalogueHoldsTheLaunchUntilARetryAnswers() async throws {
        catalogue = (502, Data(#"{"error":"context deadline exceeded"}"#.utf8))
        await store.loadMetadata()

        XCTAssertEqual(catalogueRequests, 1)
        XCTAssertNotNil(store.agentSettings)
        let configuration = reconciledConfiguration()
        XCTAssertTrue(configuration.reasoningLaunchBlocked)
        XCTAssertNotEqual(configuration.reasoningEffortToSend, "none")
        XCTAssertEqual(store.agentModelErrors["antigravity"], "context deadline exceeded")

        catalogue = (200, try fixture("local-antigravity-models"))
        await store.loadMetadata()
        reconcile(configuration)
        XCTAssertNil(store.agentModelErrors["antigravity"])
        XCTAssertFalse(configuration.reasoningLaunchBlocked)
        XCTAssertEqual(configuration.reasoningEffortToSend, "xhigh")
    }

    func testNullModelListIsAnAnsweredEmptyList() async throws {
        // Go encodes a nil `models` slice as null.
        catalogue = (200, Data(#"{"models":null}"#.utf8))
        await store.loadMetadata()

        XCTAssertEqual(catalogueRequests, 1)
        XCTAssertNil(store.agentModelErrors["antigravity"])
        XCTAssertEqual(store.agentSettings?.acpOptions?["antigravity"]?.models, [])
    }

    private func respond(to request: URLRequest) async throws -> (Int, Data) {
        switch request.url?.path {
        case "/v1/settings/agents":
            return (200, try fixture("local-agent-settings"))
        case "/v1/acp/agents/antigravity/models":
            catalogueRequests += 1
            if holdsCatalogue {
                await withCheckedContinuation { heldCatalogue = $0 }
            }
            return catalogue
        case "/v1/projects":
            return (200, Data(#"{"projects":[]}"#.utf8))
        case "/v1/threads":
            let body = try JSONSerialization.jsonObject(with: request.bodyData())
            creations.append(try XCTUnwrap(body as? [String: Any]))
            let id = "created-\(creations.count)"
            let session = JazSession(
                id: id,
                slug: id,
                status: "idle",
                runtime: "acp",
                createdAt: "2026-12-21T12:00:00Z",
                updatedAt: "2026-12-21T12:00:00Z",
                lastAttentionAt: "2026-12-21T12:00:00Z"
            )
            return (200, try JSONEncoder().encode(session))
        default:
            return (404, Data(#"{"error":"not found"}"#.utf8))
        }
    }

    private func releaseCatalogue() {
        heldCatalogue?.resume()
        heldCatalogue = nil
    }

    private func reconciledConfiguration() -> NewChatConfiguration {
        let configuration = NewChatConfiguration(initialProjectPath: nil)
        reconcile(configuration)
        return configuration
    }

    private func reconcile(_ configuration: NewChatConfiguration) {
        configuration.reconcile(
            settings: store.agentSettings,
            projects: [],
            preferences: AppPreferences(defaults: defaults)
        )
    }

    private func start(_ configuration: NewChatConfiguration) async throws {
        let create = try store.prepareSessionCreation(
            agent: configuration.selectedAgent,
            project: nil,
            model: configuration.selectedModel,
            reasoningEffort: configuration.reasoningEffortToSend
        )
        _ = try await create()
    }

    private func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "json"))
        return try Data(contentsOf: url)
    }

    private func waitUntil(_ predicate: () -> Bool) async throws {
        for _ in 0..<200 {
            if predicate() {
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("The store did not reach the expected state")
    }
}
