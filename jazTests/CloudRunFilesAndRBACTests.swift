import XCTest
@testable import jaz

@MainActor
final class CloudRunFilesAndRBACTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var settings: BackendSettings!
    private var session: URLSession!
    private var targets: [String] = []

    override func setUp() async throws {
        suiteName = "CloudRunFilesAndRBACTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        settings = BackendSettings(defaults: defaults)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CloudRunFilesURLProtocol.self]
        session = URLSession(configuration: config)
    }

    override func tearDown() async throws {
        for target in targets {
            settings.setToken(nil, for: target)
        }
        session.invalidateAndCancel()
        CloudRunFilesURLProtocol.handler = nil
        CloudRunFilesURLProtocol.rawHandler = nil
        defaults.removePersistentDomain(forName: suiteName)
    }

    // MARK: - Path Normalization & URL Validation

    func testCloudRunFilePathRejectsTraversalNullBytesAndArbitraryHTTPURLs() throws {
        XCTAssertEqual(try CloudRunFilePath.normalizeRelpath("/workspace/docs/spec.md"), "docs/spec.md")
        XCTAssertEqual(try CloudRunFilePath.normalizeRelpath("file:///workspace/sub%20dir/a.txt#L10"), "sub dir/a.txt")
        XCTAssertEqual(
            try CloudRunFilePath.normalizeRelpath("https://cloud.example.invalid/v1/runs/run_1/files/sub/a.md?ticket=abc", runID: "run_1"),
            "sub/a.md"
        )

        XCTAssertThrowsError(try CloudRunFilePath.normalizeRelpath("../../etc/passwd"))
        XCTAssertThrowsError(try CloudRunFilePath.normalizeRelpath("/workspace/../etc/passwd"))
        XCTAssertThrowsError(try CloudRunFilePath.normalizeRelpath("notes\0.txt"))
        XCTAssertThrowsError(try CloudRunFilePath.normalizeRelpath("file:///workspace/a%00b.txt"))
        XCTAssertThrowsError(try CloudRunFilePath.normalizeRelpath("/v1/runs/run_1/files/%2e%2e/secret", runID: "run_1"))
        XCTAssertThrowsError(try CloudRunFilePath.normalizeRelpath("https://evil.example.invalid/secret.txt", runID: "run_1"))
        XCTAssertThrowsError(try CloudRunFilePath.normalizeRelpath("https://cloud.example.invalid/v1/runs/other_run/files/a.txt", runID: "run_1"))
        XCTAssertThrowsError(try CloudRunFilePath.normalizeRelpath("/workspace"))
        XCTAssertThrowsError(try CloudRunFilePath.resolveExternalURL("//evil.example.invalid/a", relativeTo: URL(string: "https://cloud.example.invalid"), errorMessage: "bad"))
        XCTAssertThrowsError(try CloudRunFilePath.resolveExternalURL("https://user:pass@storage.example.invalid/a", relativeTo: nil, errorMessage: "bad"))
    }

    // MARK: - Presigned Cloud Uploads

    func testCloudPresignedUploadStripsAuthAndCookieHeadersAndRoundTrips() async throws {
        let baseURL = freshTarget()
        let storageURL = "https://storage.example.invalid/uploads/obj-1?signature=abc"
        let payloadBytes = Data("hello cloud upload".utf8)
        let expectedSHA = CloudRunFilePath.sha256Hex(payloadBytes)
        var putAuthHeader: String?
        var putCookieHeader: String?
        var putCookiesAllowed = true
        var putContentType: String?
        var putUploadedBytes: Data?
        var previewPaths: [String] = []

        CloudRunFilesURLProtocol.rawHandler = { request in
            let method = request.httpMethod ?? "GET"
            let url = try XCTUnwrap(request.url)
            let path = url.path

            if url.absoluteString == storageURL {
                XCTAssertEqual(method, "PUT")
                putAuthHeader = request.value(forHTTPHeaderField: "Authorization")
                putCookieHeader = request.value(forHTTPHeaderField: "Cookie")
                putCookiesAllowed = request.httpShouldHandleCookies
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
                  "put_url": "\(storageURL)",
                  "headers": {
                    "Authorization": "Bearer should-be-stripped",
                    "Cookie": "session=should-be-stripped",
                    "x-goog-meta-custom": "ok"
                  }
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
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
                XCTAssertEqual(query?.first { $0.name == "input_id" }?.value, "in_123")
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
            attachment: AttachmentUpload(name: "notes.txt", mimeType: "text/plain", size: payloadBytes.count, data: payloadBytes),
            progress: { _ in }
        )
        XCTAssertNil(putAuthHeader, "Presigned PUT must strip Authorization header")
        XCTAssertNil(putCookieHeader, "Presigned PUT must strip Cookie header")
        XCTAssertFalse(putCookiesAllowed, "Presigned PUT must disable cookie handling")
        XCTAssertEqual(putContentType, "text/plain")
        XCTAssertEqual(putUploadedBytes, payloadBytes)
        XCTAssertEqual(uploaded.id, "in_123")
        XCTAssertEqual(uploaded.serverPath, "/workspace/notes.txt")
        XCTAssertEqual(uploaded.uri, "/v1/runs/run_custom_42/files/notes.txt")
        XCTAssertEqual(uploaded.size, payloadBytes.count)

        let downloaded = try await repo.attachmentData(sessionID: "thr_up", attachmentID: uploaded.id, uri: uploaded.uri)
        XCTAssertEqual(downloaded, payloadBytes)
        XCTAssertTrue(previewPaths.first?.contains("ticket=tkt_upload") == true)
        do {
            _ = try await repo.attachmentData(sessionID: "thr_up", attachmentID: "notes.txt", uri: nil)
            XCTFail("A file path must not identify an upload")
        } catch APIError.http(404, _) {}
        XCTAssertEqual(previewPaths.count, 1)
    }

    func testCloudPresignedUploadRejectsInsecurePutURL() async throws {
        let baseURL = freshTarget()
        CloudRunFilesURLProtocol.rawHandler = { request in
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
                attachment: AttachmentUpload(name: "a.txt", mimeType: "text/plain", size: 2, data: Data("hi".utf8)),
                progress: { _ in }
            )
            XCTFail("Expected insecure put_url to throw")
        } catch let APIError.http(status, _) {
            XCTAssertEqual(status, 502)
        }
    }

    // MARK: - 0-Pod File Previews & Redirect Security

    func testRunImageRetainsInputIDAndRenewsBearerBeforeSignedDownload() async throws {
        let baseURL = freshTarget()
        let storageURL = "https://storage.example.invalid/photo?X-Goog-Signature=a%2Fb%2Bc&other=a+b"
        let path = "/v1/runs/run_a/files/photo%20one.jpg?input_id=in%2B1&ticket=old"
        let url = try XCTUnwrap(URL(string: baseURL + path))
        var headers: [String?] = []
        let payload = Data([0xff, 0xd8, 0xff])
        CloudRunFilesURLProtocol.rawHandler = { request in
            let target = try XCTUnwrap(request.url)
            let auth = request.value(forHTTPHeaderField: "Authorization")
            if target.absoluteString == storageURL {
                XCTAssertNil(auth)
                XCTAssertFalse(request.httpShouldHandleCookies)
                return (200, ["Content-Type": "image/jpeg"], payload)
            }
            XCTAssertEqual(target.path, "/v1/runs/run_a/files/photo one.jpg")
            let items = URLComponents(url: target, resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(items?.first { $0.name == "input_id" }?.value, "in+1")
            XCTAssertEqual(items?.first { $0.name == "ticket" }?.value, "fresh")
            headers.append(auth)
            guard auth == "Bearer renewed" else { return (401, [:], Data()) }
            return (302, ["Location": storageURL], Data())
        }
        let client = APIClient(baseURL: baseURL, token: "expired", session: session, sessionRefresher: { _ in
            .refreshed("renewed")
        })
        let repo = CloudSessionRepository(
            client: client,
            initialTicket: AuthResourceTicket(token: "fresh", expiresAt: "2099-01-01T00:00:00Z")
        )
        let relativePath = try XCTUnwrap(BackendImagePath.relativePath(for: url, baseURL: baseURL))
        let imagePath = try XCTUnwrap(BackendImagePath(relativePath))
        let result = try await repo.imageData(for: imagePath)
        XCTAssertEqual(result, payload)
        XCTAssertEqual(headers, ["Bearer expired", "Bearer renewed"])
    }

    func testCloudRunFilePreviewFollows302WithoutCredentialsRefreshesTicketAndRejectsTeleportRedirect() async throws {
        let baseURL = freshTarget()
        let signedTextURL = "https://storage.googleapis.com/bucket/doc.md?sig=1"
        let signedBinaryURL = "https://storage.googleapis.com/bucket/report.pdf?sig=2"
        let teleportLoginURL = "\(baseURL)/web/launch/teleport.example.invalid"
        let pdfBytes = Data([0x25, 0x50, 0x44, 0x46, 0x2D, 0x00, 0xFF])
        var redirectedAuthHeaders: [String?] = []
        var redirectedCookieFlags: [Bool] = []
        var ticketsSeen: [String?] = []
        var followedTeleportRedirect = false

        CloudRunFilesURLProtocol.rawHandler = { request in
            let url = try XCTUnwrap(request.url)
            if url.absoluteString == teleportLoginURL {
                followedTeleportRedirect = true
                return (200, ["Content-Type": "text/html"], Data("<html>login</html>".utf8))
            }
            if url.absoluteString == signedTextURL {
                redirectedAuthHeaders.append(request.value(forHTTPHeaderField: "Authorization"))
                redirectedCookieFlags.append(request.httpShouldHandleCookies)
                return (200, ["Content-Type": "text/markdown"], Data("# Spec\nHello world".utf8))
            }
            if url.absoluteString == signedBinaryURL {
                redirectedAuthHeaders.append(request.value(forHTTPHeaderField: "Authorization"))
                redirectedCookieFlags.append(request.httpShouldHandleCookies)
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
            case ("GET", "/v1/runs/run_prev/files/teleport.txt"):
                return (302, ["Location": teleportLoginURL], Data())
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
        XCTAssertEqual(redirectedCookieFlags, [false, false, false], "Presigned GET redirects must disable cookies")

        do {
            _ = try await repo.sessionFileData(sessionID: "thr_prev", path: "teleport.txt")
            XCTFail("Expected Teleport login 302 redirect to be rejected")
        } catch let APIError.http(status, _) {
            XCTAssertEqual(status, 302)
        }
        XCTAssertFalse(followedTeleportRedirect)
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

        CloudRunFilesURLProtocol.handler = { request in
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

    // MARK: - Cloud & Local Push Guard (/v1/mobile/push)

    func testSystemIntegrationStoreSkipsMobilePushOnCloudAndHandlesLocal501Cleanly() async throws {
        let cloudURL = freshTarget()
        var cloudPaths: [String] = []

        CloudRunFilesURLProtocol.handler = { request in
            let path = try XCTUnwrap(request.url?.path)
            cloudPaths.append("\(request.httpMethod ?? "GET") \(path)")
            switch path {
            case "/v1/auth/me":
                return (200, "application/json", #"{"user_id":"usr_1","org_id":"org_1","role":"member","org_name":"CAS"}"#)
            default:
                throw URLError(.badURL)
            }
        }

        settings.setToken("cloud-jwt", for: cloudURL)
        settings.upsertEndpoint(url: cloudURL, label: "Cloud", mode: .cloud)
        let connection = ConnectionStore(settings: settings, session: session)
        let connectError = await connection.connect(rawURL: cloudURL)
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
        system.syncConversations()
        system.reset()
        try? await Task.sleep(for: .milliseconds(50))

        XCTAssertFalse(system.supportsPush)
        XCTAssertEqual(system.error, "")
        XCTAssertFalse(cloudPaths.contains(where: { $0.contains("/v1/mobile/push") || $0.contains("/v1/mobile/activities") }))

        // Local server returning 501 for /v1/mobile/push disables push without surfacing an error banner.
        let localURL = freshTarget()
        CloudRunFilesURLProtocol.handler = { request in
            let path = try XCTUnwrap(request.url?.path)
            switch path {
            case "/.well-known/jaz-server":
                return (200, "application/json", #"{"mode":"local"}"#)
            case "/health", "/v1/auth/check":
                return (200, "application/json", #"{"ok":true}"#)
            case "/v1/mobile/push":
                return (501, "application/json", #"{"error":"not implemented"}"#)
            default:
                throw URLError(.badURL)
            }
        }
        settings.setToken("local-tok", for: localURL)
        settings.upsertEndpoint(url: localURL, label: "Local", mode: .local)
        let localConnectError = await connection.connect(rawURL: localURL)
        XCTAssertNil(localConnectError)
        XCTAssertFalse(connection.isCloud)

        system.notificationsEnabled = false
        await system.activate()
        XCTAssertFalse(system.supportsPush)
        XCTAssertFalse(system.serverConfigured)
        XCTAssertEqual(system.error, "")
    }

    // MARK: - Cloud Viewer Read-Only RBAC

    func testCloudViewerRolePersistsAndBlocksAllWorkspaceWrites() async throws {
        let baseURL = freshTarget()
        var writeMethodsSeen: [String] = []

        CloudRunFilesURLProtocol.handler = { request in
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
        let library = AppLibraryStore(connection: connection, defaults: defaults)
        do {
            _ = try await library.createBoard(name: "Blocked Board")
            XCTFail("Expected viewer createBoard to throw 403")
        } catch let APIError.http(status, _) {
            XCTAssertEqual(status, 403)
        }
        let loopErr = await library.runTileLoop(loopID: "loop_1", boardID: "brd_1")
        XCTAssertEqual(loopErr, ConnectionStore.viewerReadOnlyMessage)

        let sessionStore = SessionStore(connection: connection, cache: InMemoryThreadCache())
        do {
            _ = try await sessionStore.prepareSessionCreation(agent: "codex", project: nil, title: "Blocked")()
            XCTFail("Expected viewer createSession to throw 403")
        } catch let APIError.http(status, _) {
            XCTAssertEqual(status, 403)
        }
        let pinErr = await sessionStore.setPinned(sessionID: "thr_1", pinned: true)
        XCTAssertEqual(pinErr, ConnectionStore.viewerReadOnlyMessage)
        let archiveErr = await sessionStore.archive(sessionID: "thr_1")
        XCTAssertEqual(archiveErr, ConnectionStore.viewerReadOnlyMessage)
        let toasts = ToastStore()
        let streams = StreamCoordinator(connection: connection, sessionStore: sessionStore, toastStore: toasts)
        for route in [TurnRoute.steer, .queue] {
            let error = await streams.sendMessage(sessionID: "thr_1", text: "Blocked", planRequested: false, route: route).value
            XCTAssertEqual(error, ConnectionStore.viewerReadOnlyMessage)
        }
        XCTAssertTrue(streams.sends(for: "thr_1").isEmpty)
        await streams.cancel(sessionID: "thr_1")
        do {
            try await streams.sendFallback(sessionID: "thr_1", text: "Hello")
            XCTFail("Expected viewer sendFallback to throw 403")
        } catch let APIError.http(status, _) {
            XCTAssertEqual(status, 403)
        }
        do {
            try await streams.answer(
                sessionID: "thr_1",
                request: InteractiveResponseRequest(requestID: "req_1", optionID: "yes", text: nil, planRequested: false, parentVisible: false, answers: nil)
            )
            XCTFail("Expected viewer answer to throw 403")
        } catch let APIError.http(status, _) {
            XCTAssertEqual(status, 403)
        }

        let feed = FeedStore(connection: connection, sessions: sessionStore)
        let seenErr = await feed.markSeen(sessionID: "thr_1")
        XCTAssertNil(seenErr)

        let bots = BotStore(connection: connection, sessions: sessionStore, toasts: toasts)
        let createdBot = await bots.createBot()
        XCTAssertNil(createdBot)
        await bots.postToGroup("grp_1", text: "Blocked", attachments: [])
        XCTAssertTrue(bots.pendingPosts.isEmpty)

        let routine = BotRoutine(id: "loop_1", name: "Daily", status: "active")
        let panel = BotPanel(botID: "bot_1", connection: connection, toasts: toasts) {}
        await panel.run(routine)
        await panel.toggle(routine)
        await panel.delete(routine)

        let draft = BotFileDraft(
            file: BotFile(filename: .bots, content: "original", version: "v1", updatedAt: nil),
            botID: "bot_1",
            connection: connection,
            onFile: { _ in }
        )
        draft.edit("mutated")
        XCTAssertEqual(draft.text, "original")
        await draft.keepMine()

        XCTAssertTrue(writeMethodsSeen.isEmpty, "Viewer RBAC must block write requests before hitting the network: \(writeMethodsSeen)")
    }

    private func freshTarget() -> String {
        let target = "https://\(UUID().uuidString.lowercased()).cloudruntest.invalid"
        targets.append(target)
        return target
    }
}

private final class CloudRunFilesURLProtocol: URLProtocol, @unchecked Sendable {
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
