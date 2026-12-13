import XCTest
@testable import jaz

@MainActor
final class PrimaryBotShortcutTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var session: URLSession!
    private var endpoint = ""
    private var cloudEndpoint = ""
    private var services: AppServices?

    override func setUpWithError() throws {
        let id = UUID().uuidString.lowercased()
        suiteName = "PrimaryBotShortcutTests.\(id)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        endpoint = "https://\(id).shortcut.invalid"
        cloudEndpoint = "https://\(id).cloud.shortcut.invalid"
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ShortcutURLProtocol.self]
        session = URLSession(configuration: configuration)
    }

    override func tearDown() async throws {
        await services?.connection.finishSavedConnectionVerification()
        session.invalidateAndCancel()
        ShortcutURLProtocol.handler = nil
        BackendSettings(defaults: defaults).setToken(nil, for: endpoint)
        BackendSettings(defaults: defaults).setToken(nil, for: cloudEndpoint)
        defaults.removePersistentDomain(forName: suiteName)
    }

    func testColdLocalShortcutRestoresAnonymousConnectionAndSendsOnlyToPrimaryBot() async throws {
        var paths: [String] = []
        ShortcutURLProtocol.handler = { request in
            let path = try XCTUnwrap(request.url?.path)
            paths.append(path)
            switch path {
            case "/.well-known/jaz-server":
                return (200, Self.localDiscovery)
            case "/health":
                return (200, Data(#"{"ok":true,"auth_required":false}"#.utf8))
            case "/v1/bots":
                return (200, Self.bots)
            case "/v1/threads/primary/turns":
                XCTAssertEqual(request.httpMethod, "POST")
                let body = try JSONDecoder().decode([String: String].self, from: request.bodyData())
                XCTAssertEqual(body["text"], "Take a note.")
                let id = try XCTUnwrap(body["client_request_id"])
                XCTAssertNotNil(UUID(uuidString: id))
                return (201, Data(ThreadWireFixture.admission(thread: "primary", request: id).utf8))
            default:
                throw URLError(.unsupportedURL)
            }
        }
        let services = coldLaunch(mode: .local)
        XCTAssertEqual(services.connection.status, .checking)
        _ = try await intent("  Take a note.\n", in: services).perform()
        XCTAssertEqual(services.connection.status, .connected)
        // Discovery is read beside health, in either order.
        XCTAssertEqual(paths.prefix(2).sorted(), ["/.well-known/jaz-server", "/health"])
        XCTAssertEqual(paths.dropFirst(2), ["/v1/bots", "/v1/threads/primary/turns"])
        XCTAssertNil(services.navigation.route)
    }

    func testColdCloudShortcutUsesSavedCredentialAndSendsDirectly() async throws {
        var writes = 0
        ShortcutURLProtocol.handler = { request in
            if request.url?.path == "/.well-known/jaz-server" {
                return (200, Data(#"{"mode":"cloud","capabilities":{}}"#.utf8))
            }
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture")
            switch request.url?.path {
            case "/v1/auth/me":
                return (200, Data(#"{"role":"member"}"#.utf8))
            case "/v1/bots":
                return (200, Self.bots)
            case "/v1/threads/primary/turns":
                writes += 1
                XCTAssertEqual(request.httpMethod, "POST")
                let body = try JSONDecoder().decode([String: String].self, from: request.bodyData())
                XCTAssertEqual(body["text"], "Take a note.")
                XCTAssertEqual(body["mode"], "steer")
                let id = try XCTUnwrap(body["client_request_id"])
                XCTAssertNotNil(UUID(uuidString: id))
                return (201, Data(ThreadWireFixture.admission(thread: "primary", request: id).utf8))
            default:
                XCTFail("Unexpected request: \(request)")
                throw URLError(.unsupportedURL)
            }
        }
        let services = coldLaunch(mode: .cloud, token: "fixture")
        _ = try await intent("Take a note.", in: services).perform()
        XCTAssertEqual(writes, 1)
        XCTAssertNil(services.navigation.route)
    }

    func testBlankDictationAndMissingPrimaryBotNeverWrite() async throws {
        var lookups = 0
        ShortcutURLProtocol.handler = { request in
            switch request.url?.path {
            case "/.well-known/jaz-server":
                return (200, Self.localDiscovery)
            case "/health":
                return (200, Data(#"{"ok":true,"auth_required":false}"#.utf8))
            case "/v1/bots":
                lookups += 1
                return (200, Data(#"{"bots":[]}"#.utf8))
            default:
                XCTFail("Unexpected request: \(request)")
                throw URLError(.unsupportedURL)
            }
        }
        let services = coldLaunch(mode: .local)
        await assertFailure(" \n", in: services, message: "Enter or dictate a message to send.")
        XCTAssertEqual(lookups, 0)
        await assertFailure("A note", in: services, message: "This Jaz workspace has no primary bot.")
        XCTAssertEqual(lookups, 1)
    }

    func testCloudViewerCannotSendFromAShortcut() async {
        ShortcutURLProtocol.handler = { request in
            switch request.url?.path {
            case "/v1/auth/me":
                return (200, Data(#"{"role":"viewer"}"#.utf8))
            case "/.well-known/jaz-server":
                return (200, Data(#"{"mode":"cloud","capabilities":{}}"#.utf8))
            default:
                XCTFail("Read-only shortcut requested \(request.url?.path ?? "")")
                throw URLError(.unsupportedURL)
            }
        }
        let viewer = coldLaunch(mode: .cloud, token: "fixture", role: "viewer")
        await assertFailure("A note", in: viewer, message: ConnectionStore.viewerReadOnlyMessage)
    }

    func testBackendRejectionDoesNotReportSentOrRetry() async {
        var writes = 0
        ShortcutURLProtocol.handler = { request in
            switch request.url?.path {
            case "/.well-known/jaz-server":
                return (200, Self.localDiscovery)
            case "/health":
                return (200, Data(#"{"ok":true,"auth_required":false}"#.utf8))
            case "/v1/bots":
                return (200, Self.bots)
            case "/v1/threads/primary/turns":
                writes += 1
                return (503, Data(#"{"error":"Backend unavailable"}"#.utf8))
            default:
                XCTFail("Unexpected request: \(request)")
                throw URLError(.unsupportedURL)
            }
        }
        let local = coldLaunch(mode: .local)
        await assertFailure("A note", in: local, message: "Backend unavailable")
        XCTAssertEqual(writes, 1)
    }

    func testSigningOutWhileResolvingPrimaryBotPreventsSend() async throws {
        let lookup = expectation(description: "Primary bot lookup started")
        let (release, continuation) = AsyncStream<Void>.makeStream()
        ShortcutURLProtocol.handler = { request in
            switch request.url?.path {
            case "/.well-known/jaz-server":
                return (200, Self.localDiscovery)
            case "/health":
                return (200, Data(#"{"ok":true,"auth_required":false}"#.utf8))
            case "/v1/bots":
                lookup.fulfill()
                for await _ in release {}
                return (200, Self.bots)
            case "/v1/mobile/push" where request.httpMethod == "DELETE":
                return (204, Data())
            default:
                XCTFail("Unexpected request: \(request)")
                throw URLError(.unsupportedURL)
            }
        }
        let services = coldLaunch(mode: .local)
        let send = Task {
            await assertFailure("A note", in: services, message: "The Jaz connection changed. Run the shortcut again.")
        }
        await fulfillment(of: [lookup], timeout: 3)
        await services.signOut().value
        continuation.finish()
        await send.value
    }

    func testPickerListsLocalAndCloudWithScopedIDsAndPersistedAvatars() async throws {
        let services = prepareBothWorkspaces()
        var listRequests = 0
        ShortcutURLProtocol.handler = { request in
            switch request.url?.path {
            case "/health":
                return (200, Data(#"{"ok":true,"auth_required":false}"#.utf8))
            case "/v1/bots":
                listRequests += 1
                return (200, Self.bots)
            default:
                throw URLError(.unsupportedURL)
            }
        }
        let query = BotEntityQuery(connection: services.connection)
        let choices = try await query.suggestedEntities()
        XCTAssertEqual(choices.map(\.name), ["Ask Each Time", "Primary fixture", "Other", "Primary fixture", "Other"])
        XCTAssertEqual(Set(choices.map(\.id)).count, 5)
        XCTAssertEqual(choices[2].workspace, "Local · Local fixture")
        XCTAssertEqual(choices[4].workspace, "Cloud · Cloud fixture")
        let primaryIcon = try XCTUnwrap(choices[1].image)
        let otherIcon = try XCTUnwrap(choices[2].image)
        XCTAssertEqual(Array(otherIcon.prefix(8)), [137, 80, 78, 71, 13, 10, 26, 10])
        XCTAssertNotEqual(primaryIcon, otherIcon)
        XCTAssertEqual(otherIcon, choices[4].image)
        let matching = try await query.entities(matching: "cloud")
        XCTAssertEqual(matching.map(\.id), [choices[3].id, choices[4].id])

        let relaunched = AppServices(defaults: defaults, session: session)
        let restoredQuery = BotEntityQuery(connection: relaunched.connection)
        await relaunched.connection.finishSavedConnectionVerification()
        let restored = try await restoredQuery.entities(for: [choices[4].id, choices[0].id])
        XCTAssertEqual(restored.map(\.id), [choices[4].id, choices[0].id])
        XCTAssertEqual(restored.first?.image, otherIcon)
        XCTAssertEqual(listRequests, 2)
    }

    func testPrimaryShortcutRefreshesCloudDirectoryWithoutAPrimary() async throws {
        let services = prepareBothWorkspaces()
        let cloudHost = try XCTUnwrap(URL(string: cloudEndpoint)?.host)
        let secondaryOnly = Data(#"{"bots":[{"id":"other","name":"Other","kind":"bot","main":false,"avatar":{"shape":"triangle","color":"teal"},"unread":false,"status":"idle"}]}"#.utf8)
        var cloudLists = 0
        ShortcutURLProtocol.handler = { request in
            switch request.url?.path {
            case "/health":
                return (200, Data(#"{"ok":true,"auth_required":false}"#.utf8))
            case "/v1/auth/me":
                return (200, Data(#"{"role":"member"}"#.utf8))
            case "/.well-known/jaz-server":
                return (200, Data(#"{"mode":"cloud","capabilities":{}}"#.utf8))
            case "/v1/bots":
                if request.url?.host != cloudHost {
                    return (200, Self.bots)
                }
                cloudLists += 1
                return (200, cloudLists == 1 ? secondaryOnly : Self.bots)
            default:
                throw URLError(.unsupportedURL)
            }
        }
        _ = await services.connection.suggestedShortcutBots()
        XCTAssertEqual(cloudLists, 1)
        let error = await services.connection.connect(rawURL: cloudEndpoint)
        XCTAssertNil(error)
        let primary = try await services.connection.resolveShortcutBot(nil, preferCache: true)
        XCTAssertEqual(primary.workspace.url, cloudEndpoint)
        XCTAssertEqual(primary.botID, "primary")
        XCTAssertEqual(cloudLists, 2)
    }

    func testPinnedCloudBotSendsFromLocalWithoutSwitchingWorkspace() async throws {
        let services = prepareBothWorkspaces()
        var sends = 0
        ShortcutURLProtocol.handler = { request in
            switch request.url?.path {
            case "/.well-known/jaz-server":
                return (200, Self.localDiscovery)
            case "/health":
                return (200, Data(#"{"ok":true,"auth_required":false}"#.utf8))
            case "/v1/bots":
                return (200, Self.bots)
            case "/v1/threads/other/turns":
                XCTAssertEqual(request.url?.host, URL(string: self.cloudEndpoint)?.host)
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer cloud-fixture")
                XCTAssertEqual(request.httpMethod, "POST")
                let body = try JSONDecoder().decode([String: String].self, from: request.bodyData())
                XCTAssertEqual(body["text"], "Cloud note")
                XCTAssertEqual(body["mode"], "steer")
                sends += 1
                let id = try XCTUnwrap(body["client_request_id"])
                return (201, Data(ThreadWireFixture.admission(thread: "other", request: id).utf8))
            default:
                XCTFail("Unexpected request: \(request)")
                throw URLError(.unsupportedURL)
            }
        }
        let choices = try await BotEntityQuery(connection: services.connection).suggestedEntities()
        let cloudBot = try XCTUnwrap(choices.first { $0.workspace == "Cloud · Cloud fixture" && $0.name == "Other" })
        _ = try await SendToPrimaryBotIntent(message: " Cloud note ", bot: cloudBot, connection: services.connection).perform()
        XCTAssertEqual(sends, 1)
        XCTAssertEqual(services.connection.baseURL, endpoint)
        XCTAssertNil(services.navigation.route)
    }

    func testSigningOutOfPinnedWorkspaceDoesNotRedirectToPrimaryBot() async throws {
        let services = prepareBothWorkspaces()
        ShortcutURLProtocol.handler = { request in
            switch request.url?.path {
            case "/.well-known/jaz-server":
                return (200, Self.localDiscovery)
            case "/health":
                return (200, Data(#"{"ok":true,"auth_required":false}"#.utf8))
            case "/v1/bots":
                return (200, Self.bots)
            case "/v1/auth/logout":
                return (204, Data())
            default:
                XCTFail("Unexpected request: \(request)")
                throw URLError(.unsupportedURL)
            }
        }
        let query = BotEntityQuery(connection: services.connection)
        let choices = try await query.suggestedEntities()
        let cloudBot = try XCTUnwrap(choices.first { $0.workspace == "Cloud · Cloud fixture" })
        let draft = try await services.connection.resolveShortcutBot(cloudBot)
        await services.connection.signOut(url: cloudEndpoint).value
        do {
            try await services.connection.sendShortcutMessage("Reviewed note", to: draft)
            XCTFail("Review must not retain authorization after sign-out")
        } catch {
            XCTAssertEqual(error as? ShortcutBotError, .connectionChanged)
        }
        let unavailable = try await query.entities(for: [cloudBot.id])
        let pinned = try XCTUnwrap(unavailable.first)
        XCTAssertEqual(pinned.id, cloudBot.id)
        XCTAssertNil(pinned.image)
        do {
            _ = try await SendToPrimaryBotIntent(message: "Do not redirect", bot: pinned, connection: services.connection).perform()
            XCTFail("A signed-out bot should be unavailable")
        } catch {
            XCTAssertEqual(error as? ShortcutBotError, .botUnavailable)
        }
    }

    func testSavedAnonymousLocalBotRemainsAvailableAfterSwitchingToCloud() async throws {
        let services = prepareBothWorkspaces()
        var sends = 0
        ShortcutURLProtocol.handler = { request in
            switch request.url?.path {
            case "/health":
                return (200, Data(#"{"ok":true,"auth_required":false}"#.utf8))
            case "/v1/auth/me":
                return (200, Data(#"{"role":"member"}"#.utf8))
            case "/.well-known/jaz-server":
                return (200, Data(#"{"mode":"cloud","capabilities":{}}"#.utf8))
            case "/v1/bots":
                return (200, Self.bots)
            case "/v1/threads/other/turns":
                XCTAssertEqual(request.url?.host, URL(string: self.endpoint)?.host)
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                sends += 1
                let body = try JSONDecoder().decode([String: String].self, from: request.bodyData())
                let id = try XCTUnwrap(body["client_request_id"])
                return (201, Data(ThreadWireFixture.admission(thread: "other", request: id).utf8))
            default:
                XCTFail("Unexpected request: \(request)")
                throw URLError(.unsupportedURL)
            }
        }
        let connection = services.connection
        let query = BotEntityQuery(connection: connection)
        let choices = try await query.suggestedEntities()
        let localBot = try XCTUnwrap(choices.first { $0.workspace == "Local · Local fixture" && $0.name == "Other" })
        let error = await connection.connect(rawURL: cloudEndpoint)
        XCTAssertNil(error)
        let switched = try await query.suggestedEntities()
        XCTAssertTrue(switched.contains(where: { $0.id == localBot.id }))
        _ = try await SendToPrimaryBotIntent(message: "Local note", bot: localBot, connection: connection).perform()
        XCTAssertEqual(sends, 1)
        XCTAssertEqual(connection.baseURL, cloudEndpoint)

        await connection.signOut(url: endpoint).value
        let signedOut = try await query.suggestedEntities()
        XCTAssertFalse(signedOut.contains(where: { $0.id == localBot.id }))
    }

    private static let localDiscovery = Data(
        #"{"mode":"local","auth":"none","capabilities":{"message_replies":true,"message_reactions":true}}"#.utf8
    )

    private static let bots = Data(#"""
    {"bots":[
      {"id":"other","name":"Other","kind":"bot","main":false,"avatar":{"shape":"triangle","color":"teal"},"unread":false,"status":"idle","updated_at":"2026-10-20T10:00:00Z"},
      {"id":"primary","name":"Primary fixture","kind":"bot","main":true,"avatar":{"shape":"circle","color":"white"},"unread":false,"status":"idle","updated_at":"2026-10-20T10:00:00Z"}
    ]}
    """#.utf8)

    private func prepareBothWorkspaces() -> AppServices {
        let settings = BackendSettings(defaults: defaults)
        settings.upsertEndpoint(url: endpoint, label: "Local fixture", mode: .local)
        settings.upsertEndpoint(url: cloudEndpoint, label: "Cloud fixture", mode: .cloud)
        settings.setToken("cloud-fixture", for: cloudEndpoint)
        return coldLaunch(mode: .local)
    }

    private func coldLaunch(mode: ServerMode, token: String? = nil, role: String? = nil) -> AppServices {
        let settings = BackendSettings(defaults: defaults)
        settings.setBaseURL(endpoint)
        settings.setToken(token, for: endpoint)
        settings.upsertEndpoint(url: endpoint, mode: mode, userRole: role)
        let services = AppServices(defaults: defaults, session: session)
        self.services = services
        return services
    }

    private func intent(_ text: String, in services: AppServices) -> SendToPrimaryBotIntent {
        SendToPrimaryBotIntent(message: text, connection: services.connection)
    }

    private func assertFailure(_ text: String, in services: AppServices, message: String) async {
        do {
            _ = try await intent(text, in: services).perform()
            XCTFail("Shortcut should fail")
        } catch {
            XCTAssertEqual(error.localizedDescription, message)
        }
    }
}

private final class ShortcutURLProtocol: StubBackendURLProtocol, @unchecked Sendable {
    @MainActor override class func response(to request: URLRequest) async throws -> (Int, Data) {
        try await XCTUnwrap(handler)(request)
    }
}
