import SQLite3
import SwiftUI
import XCTest
@testable import jaz

@MainActor
final class ProjectOverviewAndDeltaSyncTests: XCTestCase {
    private var tempDir: URL!
    private var dbURL: URL!
    private var defaults: UserDefaults!
    private var suite: String!
    private var transport: URLSession!
    private var endpoints: [String] = []

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory
            .appending(path: "ProjectOverviewWave2D-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        dbURL = tempDir.appending(path: "cache.sqlite")
        suite = "ProjectOverviewWave2D.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Wave2DTestURLProtocol.self]
        transport = URLSession(configuration: config)
    }

    override func tearDown() async throws {
        let settings = BackendSettings(defaults: defaults)
        for endpoint in endpoints {
            settings.setToken(nil, for: endpoint)
        }
        transport.invalidateAndCancel()
        Wave2DTestURLProtocol.handler = nil
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: tempDir)
    }

    // MARK: - 1. Local <-> Cloud Canonical Overview Decode & Nested Tree Parity

    func testLocalOverviewFullContractParity() async throws {
        try await assertOverviewParity(mode: .local)
    }

    func testCloudOverviewFullContractParity() async throws {
        try await assertOverviewParity(mode: .cloud)
    }

    private func assertOverviewParity(mode: ServerMode) async throws {
        let baseURL = freshEndpoint()
        Wave2DTestURLProtocol.handler = { request in
            let url = try XCTUnwrap(request.url)
            switch (request.httpMethod ?? "GET", url.path) {
            case ("GET", "/.well-known/jaz-server"):
                return Wave2DResponse.json(#"{"ok":true,"mode":"\#(mode.rawValue)","auth":"none"}"#)
            case ("GET", "/health"), ("GET", "/healthz"):
                return Wave2DResponse.json(#"{"ok":true,"auth_required":false}"#)
            case ("GET", "/v1/auth/me"):
                return Wave2DResponse.json(#"{"user_id":"usr_1","org_id":"org_1","org_name":"CAS","email":"admin@example.invalid","role":"admin"}"#)
            case ("GET", "/v1/spaces/prj_1/overview"):
                return Wave2DResponse.json(Self.sampleOverviewJSON(revision: 3, paused: false))
            default:
                return Wave2DResponse.json(#"{"error":"unexpected route \#(url.path)"}"#, status: 404)
            }
        }

        let (connection, cache, store) = try await makeStores(baseURL: baseURL, mode: mode)
        _ = connection
        let loaded = await store.loadOverview(projectID: "prj_1")
        let overview = try XCTUnwrap(loaded)

        XCTAssertFalse(store.isOverviewUnsupported(for: "prj_1"))
        XCTAssertEqual(overview.project.id, "prj_1")
        XCTAssertEqual(overview.project.coordinatorBotID, "bot_coord")
        XCTAssertEqual(overview.project.paused, false)
        XCTAssertEqual(overview.statusCanvas?.title, "Release Dashboard")
        XCTAssertEqual(overview.statusCanvas?.revision, 3)
        XCTAssertTrue(overview.statusCanvas?.hasRenderableHTML == true)

        XCTAssertEqual(overview.coordinator?.botID, "bot_coord")
        XCTAssertEqual(overview.coordinator?.name, "Release Lead")
        XCTAssertEqual(overview.coordinator?.worker?.activeTool?.displayLabel, "Check CI")
        XCTAssertEqual(overview.coordinator?.todo.completed, 2)
        XCTAssertEqual(overview.coordinator?.todo.total, 3)

        XCTAssertEqual(overview.threads.count, 1)
        let parent = try XCTUnwrap(overview.threads.first)
        XCTAssertEqual(parent.id, "thr_parent")
        XCTAssertEqual(parent.stateKind, .working)
        XCTAssertEqual(parent.childTally?.done, 1)
        XCTAssertEqual(parent.childTally?.total, 2)
        XCTAssertEqual(parent.gitRepos?.first?.branch, "feat/wave-2d")
        XCTAssertEqual(parent.gitRepos?.first?.prNumber, 42)
        XCTAssertEqual(parent.children.count, 1)
        let child = try XCTUnwrap(parent.children.first)
        XCTAssertEqual(child.id, "thr_child")
        XCTAssertEqual(child.parentThreadID, "thr_parent")
        XCTAssertEqual(child.worker?.activeTool?.tool, "bash")
        XCTAssertEqual(child.todo.items.count, 2)

        XCTAssertEqual(overview.routines.count, 1)
        XCTAssertEqual(overview.routines.first?.effectiveStatus, "active")
        XCTAssertEqual(overview.routines.first?.running, true)

        XCTAssertEqual(overview.artifacts.count, 2)
        XCTAssertEqual(overview.artifacts.first?.kind, "app")
        XCTAssertEqual(overview.artifacts.first?.appID, "app_status")
        XCTAssertEqual(overview.counts.workingThreads, 2)
        XCTAssertEqual(overview.counts.artifacts, 2)

        await cache.flush()
        let reopened = SQLiteThreadCache(fileURL: dbURL, scope: { connection.cacheScopeKey }, coalesceInterval: 0)
        XCTAssertEqual(reopened.projectOverview(for: "prj_1")?.statusCanvas?.revision, 3)
        XCTAssertEqual(reopened.projectOverview(for: "prj_1")?.threads.first?.children.first?.id, "thr_child")
    }

    // MARK: - 2. Older-Server Graceful Fallback (404/405/501)

    func testOverviewOlderServerFallbackOnLocalAndCloud() async throws {
        for mode in [ServerMode.local, ServerMode.cloud] {
            let baseURL = freshEndpoint()
            var overviewRequests = 0
            var sseRequests = 0
            Wave2DTestURLProtocol.handler = { request in
                let url = try XCTUnwrap(request.url)
                switch url.path {
                case "/.well-known/jaz-server":
                    return Wave2DResponse.json(#"{"ok":true,"mode":"\#(mode.rawValue)","auth":"none"}"#)
                case "/health", "/healthz":
                    return Wave2DResponse.json(#"{"ok":true,"auth_required":false}"#)
                case "/v1/auth/me":
                    return Wave2DResponse.json(#"{"user_id":"usr_1","org_id":"org_1","org_name":"CAS","email":"admin@example.invalid","role":"admin"}"#)
                case "/v1/spaces/prj_legacy/overview":
                    overviewRequests += 1
                    return Wave2DResponse.json(#"{"error":"not found"}"#, status: 404)
                case "/v1/spaces/prj_legacy/overview/events":
                    sseRequests += 1
                    return Wave2DResponse.json(#"{"error":"not found"}"#, status: 404)
                default:
                    return Wave2DResponse.json("{}", status: 404)
                }
            }

            let (_, _, store) = try await makeStores(baseURL: baseURL, mode: mode)
            let overview = await store.loadOverview(projectID: "prj_legacy")
            XCTAssertNil(overview)
            XCTAssertTrue(store.isOverviewUnsupported(for: "prj_legacy"))
            XCTAssertNil(store.overviewErrors["prj_legacy"])
            XCTAssertEqual(overviewRequests, 1)

            // SSE observer immediately returns when overview is unsupported.
            await store.observeOverview(projectID: "prj_legacy")
            XCTAssertEqual(sseRequests, 0)
        }
    }

    // MARK: - 3. Live SSE Incremental Diff Updates & Tree Preservation

    func testOverviewSSEIncrementalUpdatesPreserveTreeAndPersistToSQLite() async throws {
        let baseURL = freshEndpoint()
        let ssePayload = [
            "id: 1\nevent: snapshot\ndata: \(Self.sampleOverviewJSON(revision: 3, paused: false).replacingOccurrences(of: "\n", with: ""))\n\n",
            "id: 2\nevent: status_canvas\ndata: {\"status_canvas\":{\"title\":\"Release Dashboard\",\"summary\":\"All green\",\"html\":\"<section>Progress 90%</section>\",\"revision\":4}}\n\n",
            "id: 3\nevent: thread_updated\ndata: {\"id\":\"thr_parent\",\"title\":\"Ship Wave 2D (Updated)\",\"status\":\"running\",\"overview_state\":\"working\",\"latest_event_seq\":15,\"worker\":{\"status\":\"running\",\"thinking\":true},\"todo\":{\"completed\":2,\"in_progress\":1,\"pending\":0,\"total\":3}}\n\n",
            "id: 4\nevent: thread_updated\ndata: {\"id\":\"thr_grandchild\",\"title\":\"Run Swift tests\",\"status\":\"running\",\"overview_state\":\"working\",\"parent_thread_id\":\"thr_child\",\"latest_event_seq\":5,\"todo\":{\"completed\":1,\"in_progress\":0,\"pending\":0,\"total\":1}}\n\n",
            "id: 5\nevent: counts\ndata: {\"total_threads\":3,\"working_threads\":3,\"ready_for_review\":0,\"needs_attention\":0,\"idle_threads\":0,\"resolved\":0,\"routines\":1,\"active_routines\":1,\"files\":2,\"artifacts\":2}\n\n",
            "id: 6\nevent: closed\ndata: {\"reason\":\"access_revoked\"}\n\n",
        ].joined()

        Wave2DTestURLProtocol.handler = { request in
            let url = try XCTUnwrap(request.url)
            switch url.path {
            case "/.well-known/jaz-server":
                return Wave2DResponse.json(#"{"ok":true,"mode":"cloud","auth":"none","capabilities":{"spaces":true,"pagination":true,"sse_resume":true,"queue_mutations":true}}"#)
            case "/health", "/healthz":
                return Wave2DResponse.json(#"{"ok":true,"auth_required":false}"#)
            case "/v1/auth/me":
                return Wave2DResponse.json(#"{"user_id":"usr_1","org_id":"org_1","org_name":"CAS","email":"admin@example.invalid","role":"admin"}"#)
            case "/v1/spaces/prj_1/overview/events":
                return Wave2DResponse(status: 200, headers: ["Content-Type": "text/event-stream"], data: Data(ssePayload.utf8))
            default:
                return Wave2DResponse.json("{}", status: 404)
            }
        }

        let (connection, cache, store) = try await makeStores(baseURL: baseURL, mode: .cloud)
        await store.observeOverview(projectID: "prj_1")

        let overview = try XCTUnwrap(store.overview(for: "prj_1"))
        XCTAssertEqual(overview.statusCanvas?.revision, 4)
        XCTAssertEqual(overview.statusCanvas?.html, "<section>Progress 90%</section>")
        XCTAssertEqual(overview.counts.totalThreads, 3)

        // Parent update carried flattened `children: nil`, yet existing `thr_child` stayed attached
        // and new `thr_grandchild` attached cleanly beneath `thr_child`.
        let parent = try XCTUnwrap(overview.threads.first)
        XCTAssertEqual(parent.title, "Ship Wave 2D (Updated)")
        XCTAssertEqual(parent.worker?.thinking, true)
        XCTAssertEqual(parent.children.map(\.id), ["thr_child"])
        XCTAssertEqual(parent.children.first?.children.map(\.id), ["thr_grandchild"])

        await cache.flush()
        let reopened = SQLiteThreadCache(fileURL: dbURL, scope: { connection.cacheScopeKey }, coalesceInterval: 0)
        XCTAssertEqual(reopened.projectOverview(for: "prj_1")?.statusCanvas?.revision, 4)
        XCTAssertEqual(reopened.projectOverview(for: "prj_1")?.threads.first?.children.first?.children.first?.id, "thr_grandchild")
    }

    // MARK: - 4. Coordinator Bot Binding, Pause Toggle & Viewer Read-Only Guards

    func testCoordinatorBindingPauseToggleAndViewerReadOnlyGuard() async throws {
        let baseURL = freshEndpoint()
        var recordedPatches: [[String: Any]] = []
        var routineRuns = 0
        var routineStatuses: [String] = []
        var currentPaused = false
        var currentCoordinator = ""

        Wave2DTestURLProtocol.handler = { request in
            let url = try XCTUnwrap(request.url)
            let method = request.httpMethod ?? "GET"
            switch (method, url.path) {
            case ("GET", "/.well-known/jaz-server"):
                return Wave2DResponse.json(#"{"ok":true,"mode":"cloud","auth":"none"}"#)
            case ("GET", "/health"), ("GET", "/healthz"):
                return Wave2DResponse.json(#"{"ok":true,"auth_required":false}"#)
            case ("GET", "/v1/auth/me"):
                return Wave2DResponse.json(#"{"user_id":"usr_1","org_id":"org_1","org_name":"CAS","email":"admin@example.invalid","role":"admin"}"#)
            case ("PATCH", "/v1/spaces/prj_1"):
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try request.bodyData()) as? [String: Any])
                recordedPatches.append(body)
                if let p = body["paused"] as? Bool { currentPaused = p }
                if let c = body["coordinator_bot_id"] as? String { currentCoordinator = c }
                return Wave2DResponse.json(#"{"id":"prj_1","name":"Alpha","paused":\#(currentPaused),"coordinator_bot_id":"\#(currentCoordinator)","role":"admin","can_edit":true}"#)
            case ("GET", "/v1/spaces/prj_1/overview"):
                return Wave2DResponse.json(Self.sampleOverviewJSON(revision: 3, paused: currentPaused))
            case ("POST", "/v1/loops/rt_1/run"):
                routineRuns += 1
                return Wave2DResponse.json(#"{"ok":true}"#)
            case ("PATCH", "/v1/loops/rt_1"):
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try request.bodyData()) as? [String: Any])
                routineStatuses.append((body["status"] as? String) ?? "")
                return Wave2DResponse.json(#"{"ok":true}"#)
            default:
                return Wave2DResponse.json("{}", status: 404)
            }
        }

        let (_, _, adminStore) = try await makeStores(baseURL: baseURL, mode: .cloud)
        _ = await adminStore.loadOverview(projectID: "prj_1")

        let bound = try await adminStore.setCoordinatorBot(id: "prj_1", botID: "bot_coord")
        XCTAssertEqual(bound.coordinatorBotID, "bot_coord")
        let paused = try await adminStore.setPaused(id: "prj_1", paused: true)
        XCTAssertTrue(paused.paused)
        let unbound = try await adminStore.setCoordinatorBot(id: "prj_1", botID: nil)
        XCTAssertNil(unbound.coordinatorBotID)

        try await adminStore.runProjectRoutine(id: "rt_1", projectID: "prj_1")
        try await adminStore.setProjectRoutineStatus(id: "rt_1", paused: true, projectID: "prj_1")

        XCTAssertEqual(recordedPatches.count, 3)
        XCTAssertEqual(recordedPatches[0]["coordinator_bot_id"] as? String, "bot_coord")
        XCTAssertEqual(recordedPatches[1]["paused"] as? Bool, true)
        XCTAssertEqual(recordedPatches[2]["coordinator_bot_id"] as? String, "")
        XCTAssertEqual(routineRuns, 1)
        XCTAssertEqual(routineStatuses, ["paused"])

        // Viewer must fail closed with zero mutations sent over the wire.
        let viewerURL = freshEndpoint()
        var viewerWriteCount = 0
        Wave2DTestURLProtocol.handler = { request in
            let url = try XCTUnwrap(request.url)
            let method = request.httpMethod ?? "GET"
            if method != "GET" { viewerWriteCount += 1 }
            switch url.path {
            case "/.well-known/jaz-server":
                return Wave2DResponse.json(#"{"ok":true,"mode":"cloud","auth":"none","capabilities":{"spaces":true,"pagination":true,"sse_resume":true,"queue_mutations":true}}"#)
            case "/health", "/healthz":
                return Wave2DResponse.json(#"{"ok":true,"auth_required":false}"#)
            case "/v1/auth/me":
                return Wave2DResponse.json(#"{"user_id":"usr_v","org_id":"org_1","org_name":"CAS","email":"viewer@example.invalid","role":"viewer"}"#)
            case "/v1/spaces/prj_1/overview":
                return Wave2DResponse.json(Self.sampleOverviewJSON(revision: 3, paused: false, role: "viewer", canEdit: false))
            default:
                return Wave2DResponse.json("{}", status: 404)
            }
        }
        let (_, _, viewerStore) = try await makeStores(baseURL: viewerURL, mode: .cloud)
        _ = await viewerStore.loadOverview(projectID: "prj_1")

        do {
            _ = try await viewerStore.setPaused(id: "prj_1", paused: true)
            XCTFail("Viewer pause must throw")
        } catch {}
        do {
            _ = try await viewerStore.setCoordinatorBot(id: "prj_1", botID: "bot_coord")
            XCTFail("Viewer coordinator bind must throw")
        } catch {}
        do {
            try await viewerStore.runProjectRoutine(id: "rt_1", projectID: "prj_1")
            XCTFail("Viewer routine run must throw")
        } catch {}
        XCTAssertEqual(viewerWriteCount, 0)
    }

    // MARK: - 5. SQLite Migration, Isolation & Delete Cleanup

    func testSQLiteMigrationIsolationAndDeleteCleanup() async throws {
        // Seed a genuine v2 database without `project_overviews`.
        var rawDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &rawDB), SQLITE_OK)
        let v2Seed = """
        CREATE TABLE thread_lists (scope_key TEXT NOT NULL, kind TEXT NOT NULL, payload BLOB NOT NULL, payload_bytes INTEGER NOT NULL, updated_at REAL NOT NULL, PRIMARY KEY (scope_key, kind));
        CREATE TABLE bot_lists (scope_key TEXT NOT NULL PRIMARY KEY, payload BLOB NOT NULL, payload_bytes INTEGER NOT NULL, updated_at REAL NOT NULL);
        CREATE TABLE thread_transcripts (scope_key TEXT NOT NULL, thread_id TEXT NOT NULL, is_bot INTEGER NOT NULL DEFAULT 0, history_revision INTEGER, latest_event_seq INTEGER, replay_cursor INTEGER, session_updated_at TEXT NOT NULL DEFAULT '', payload BLOB NOT NULL, payload_bytes INTEGER NOT NULL, last_accessed_at REAL NOT NULL, updated_at REAL NOT NULL, PRIMARY KEY (scope_key, thread_id));
        CREATE TABLE project_lists (scope_key TEXT NOT NULL, kind TEXT NOT NULL, payload BLOB NOT NULL, payload_bytes INTEGER NOT NULL, updated_at REAL NOT NULL, PRIMARY KEY (scope_key, kind));
        CREATE TABLE project_details (scope_key TEXT NOT NULL, project_id TEXT NOT NULL, payload BLOB NOT NULL, payload_bytes INTEGER NOT NULL, updated_at REAL NOT NULL, PRIMARY KEY (scope_key, project_id));
        CREATE TABLE project_documents (scope_key TEXT NOT NULL, project_id TEXT NOT NULL, kind TEXT NOT NULL, payload BLOB NOT NULL, payload_bytes INTEGER NOT NULL, updated_at REAL NOT NULL, PRIMARY KEY (scope_key, project_id, kind));
        CREATE TABLE project_files (scope_key TEXT NOT NULL, project_id TEXT NOT NULL, dir_path TEXT NOT NULL, payload BLOB NOT NULL, payload_bytes INTEGER NOT NULL, updated_at REAL NOT NULL, PRIMARY KEY (scope_key, project_id, dir_path));
        INSERT INTO thread_lists VALUES ('cloud|https://a.example.invalid|org_a|usr_1', 'active', X'01', 1, 1);
        INSERT INTO thread_lists VALUES ('local|server', 'active', X'02', 1, 1);
        INSERT INTO thread_transcripts (scope_key, thread_id, is_bot, payload, payload_bytes, last_accessed_at, updated_at)
        VALUES ('cloud|https://a.example.invalid|org_a|usr_1', 'chat', 0, X'03', 1, 1, 1),
               ('cloud|https://a.example.invalid|org_a|usr_1', 'bot', 1, X'04', 1, 1, 1);
        PRAGMA user_version = 2;
        """
        XCTAssertEqual(sqlite3_exec(rawDB, v2Seed, nil, nil, nil), SQLITE_OK)
        sqlite3_close(rawDB)

        var currentScope = "cloud|https://a.example.invalid|org_a|usr_1"
        let cache = SQLiteThreadCache(fileURL: dbURL, scope: { currentScope }, coalesceInterval: 0)
        XCTAssertEqual(cache.database.stats().schemaVersion, LocalCacheDatabase.currentSchemaVersion)
        XCTAssertNil(cache.database.readThreadList(scopeKey: currentScope))
        XCTAssertNil(cache.database.readTranscript(scopeKey: currentScope, threadID: "chat"))
        XCTAssertEqual(cache.database.readTranscript(scopeKey: currentScope, threadID: "bot"), Data([4]))
        XCTAssertEqual(cache.database.readThreadList(scopeKey: "local|server"), Data([2]))

        let overviewA = ProjectOverview(
            project: JazProject(id: "prj_shared", name: "Org A Project"),
            statusCanvas: ProjectStatusCanvas(title: "A", html: "<p>A</p>", revision: 1)
        )
        cache.setProjectOverview(overviewA, for: "prj_shared")
        await cache.flush()

        // Scope B must not see Scope A's cached overview.
        currentScope = "cloud|https://b.example.invalid|org_b|usr_2"
        cache.switchScope()
        XCTAssertNil(cache.projectOverview(for: "prj_shared"))

        // Switch back to Scope A and verify delete cleanup.
        currentScope = "cloud|https://a.example.invalid|org_a|usr_1"
        cache.switchScope()
        XCTAssertEqual(cache.projectOverview(for: "prj_shared")?.project.name, "Org A Project")

        cache.removeProject(id: "prj_shared")
        await cache.flush()
        let reopened = SQLiteThreadCache(fileURL: dbURL, scope: { currentScope }, coalesceInterval: 0)
        XCTAssertNil(reopened.projectOverview(for: "prj_shared"))
    }

    // MARK: - 6. Cloud Delta Sync (`after_seq`, `history_revision`, `304`, Embedded Queue & `409`)

    func testCloudDeltaSyncEmbeddedQueue304And409Recovery() async throws {
        let baseURL = freshEndpoint()
        var queueRouteCalls = 0
        var recordedQueries: [String?] = []
        var recordedIfNoneMatch: [String?] = []
        var step = 0

        Wave2DTestURLProtocol.handler = { request in
            let url = try XCTUnwrap(request.url)
            switch url.path {
            case "/.well-known/jaz-server":
                return Wave2DResponse.json(#"{"ok":true,"mode":"cloud","auth":"none","capabilities":{"spaces":true,"pagination":true,"sse_resume":true,"queue_mutations":true}}"#)
            case "/health", "/healthz":
                return Wave2DResponse.json(#"{"ok":true,"auth_required":false}"#)
            case "/v1/auth/me":
                return Wave2DResponse.json(#"{"user_id":"usr_1","org_id":"org_1","org_name":"CAS","email":"admin@example.invalid","role":"admin"}"#)
            case "/v1/capabilities":
                return Wave2DResponse.json(#"{"pagination":true,"sse_resume":true,"queue_mutations":true}"#)
            case "/v1/threads/thr_1/queue":
                queueRouteCalls += 1
                return Wave2DResponse.json(#"{"queue":[]}"#)
            case "/v1/threads/thr_1/messages":
                step += 1
                recordedQueries.append(url.query)
                recordedIfNoneMatch.append(request.value(forHTTPHeaderField: "If-None-Match"))
                switch step {
                case 1:
                    // Initial full load with ETag + embedded queue (must skip GET /queue!).
                    return Wave2DResponse(
                        status: 200,
                        headers: ["Content-Type": "application/json", "ETag": #""etag-full-1""#],
                        data: Data(Self.cloudTranscriptJSON(
                            id: "thr_1",
                            messageSeqs: [1],
                            eventSeqs: [10],
                            oldestSeq: 1,
                            head: 10,
                            revision: 1,
                            queuedText: "Queued from /messages"
                        ).utf8)
                    )
                case 2:
                    // Warm delta load with after_seq=10&history_revision=1 -> 304 Not Modified!
                    XCTAssertEqual(url.query, "limit=200&after_seq=10&history_revision=1")
                    XCTAssertNil(request.value(forHTTPHeaderField: "If-None-Match"))
                    return Wave2DResponse(status: 304, headers: [:], data: Data())
                case 3:
                    // Warm delta load returning new seq 11 message + seq 12 event + updated embedded queue.
                    XCTAssertEqual(url.query, "limit=200&after_seq=10&history_revision=1")
                    return Wave2DResponse(
                        status: 200,
                        headers: ["Content-Type": "application/json", "ETag": #""etag-delta-12""#],
                        data: Data(Self.cloudTranscriptJSON(
                            id: "thr_1",
                            messageSeqs: [11],
                            eventSeqs: [12],
                            oldestSeq: 11,
                            head: 12,
                            revision: 1,
                            queuedText: "Updated queue item"
                        ).utf8)
                    )
                case 4:
                    // Warm delta load returning 409 Conflict -> client must recover via full fetch!
                    XCTAssertEqual(url.query, "limit=200&after_seq=12&history_revision=1")
                    return Wave2DResponse.json(#"{"error":"session history changed"}"#, status: 409)
                case 5:
                    // Automatic full resync after 409 with revision 2 and new ETag.
                    XCTAssertEqual(url.query, "limit=200")
                    return Wave2DResponse(
                        status: 200,
                        headers: ["Content-Type": "application/json", "ETag": #""etag-full-2""#],
                        data: Data(Self.cloudTranscriptJSON(
                            id: "thr_1",
                            messageSeqs: [100],
                            eventSeqs: [101],
                            oldestSeq: 100,
                            head: 101,
                            revision: 2,
                            queuedText: nil
                        ).utf8)
                    )
                case 6:
                    // Force refresh sends full-page If-None-Match -> 304 Not Modified.
                    XCTAssertEqual(url.query, "limit=200")
                    XCTAssertEqual(request.value(forHTTPHeaderField: "If-None-Match"), #""etag-full-2""#)
                    return Wave2DResponse(status: 304, headers: ["ETag": #""etag-full-2""#], data: Data())
                default:
                    return Wave2DResponse.json("{}", status: 500)
                }
            default:
                return Wave2DResponse.json("{}", status: 404)
            }
        }

        let (connection, cache, _) = try await makeStores(baseURL: baseURL, mode: .cloud)
        let sessions = SessionStore(connection: connection, cache: cache)

        // 1. Initial full load hydrates embedded queue with 0 `/queue` requests.
        let loaded1 = await sessions.loadThread(id: "thr_1")
        XCTAssertTrue(loaded1)
        XCTAssertEqual(queueRouteCalls, 0, "Embedded queue in /messages must skip GET /queue")
        XCTAssertEqual(sessions.details["thr_1"]?.session.queuedMessages?.map(\.text), ["Queued from /messages"])
        XCTAssertEqual(sessions.details["thr_1"]?.etag, #""etag-full-1""#)

        // 2. Warm delta sync -> 304 Not Modified preserves everything.
        let loaded2 = await sessions.loadThread(id: "thr_1")
        XCTAssertTrue(loaded2)
        XCTAssertEqual(sessions.details["thr_1"]?.messages.map(\.seq), [1])
        XCTAssertEqual(sessions.details["thr_1"]?.replayCursor, 10)

        // 3. Warm delta sync -> 200 OK merges new seq 11 + 12 and updates embedded queue.
        let loaded3 = await sessions.loadThread(id: "thr_1")
        XCTAssertTrue(loaded3)
        XCTAssertEqual(sessions.details["thr_1"]?.messages.map(\.seq), [1, 11])
        XCTAssertEqual(sessions.details["thr_1"]?.replayCursor, 12)
        XCTAssertEqual(sessions.details["thr_1"]?.session.queuedMessages?.map(\.text), ["Updated queue item"])
        XCTAssertEqual(queueRouteCalls, 0)

        // 4. Warm delta sync -> 409 Conflict triggers clean full resync to revision 2.
        let loaded4 = await sessions.loadThread(id: "thr_1")
        XCTAssertTrue(loaded4)
        XCTAssertEqual(sessions.details["thr_1"]?.historyRevision, 2)
        XCTAssertEqual(sessions.details["thr_1"]?.messages.map(\.seq), [100])
        XCTAssertEqual(sessions.details["thr_1"]?.session.queuedMessages, [])

        // 5. Forced refresh sends full-page ETag and handles 304 cleanly.
        let loaded5 = await sessions.loadThread(id: "thr_1", force: true)
        XCTAssertTrue(loaded5)
        XCTAssertEqual(sessions.details["thr_1"]?.messages.map(\.seq), [100])
        XCTAssertEqual(step, 6)
        XCTAssertEqual(recordedQueries.count, 6)
        XCTAssertEqual(recordedIfNoneMatch.last ?? nil, #""etag-full-2""#)
    }

    // MARK: - 7. Local Delta Sync (`after_seq` + `304` + `409`)

    func testLocalDeltaSync304DeltaMergeAndRevisionConflict() async throws {
        let baseURL = freshEndpoint()
        var step = 0

        Wave2DTestURLProtocol.handler = { request in
            let url = try XCTUnwrap(request.url)
            switch url.path {
            case "/.well-known/jaz-server":
                return Wave2DResponse.json(#"{"ok":true,"mode":"local","auth":"none","capabilities":{"queue_mutations":true,"pagination":true}}"#)
            case "/health":
                return Wave2DResponse.json(#"{"ok":true,"auth_required":false}"#)
            case "/v1/threads/loc_1/queue":
                let item = ThreadWireFixture.row("q1", message: #"{"text":"New task"}"#, thread: "loc_1")
                return Wave2DResponse.json(ThreadWireFixture.queue(step == 2 ? [item] : []))
            case "/v1/threads/loc_1/messages":
                step += 1
                switch step {
                case 1:
                    return Wave2DResponse.json(Self.localTranscriptJSON(id: "loc_1", messageSeqs: [1, 2], head: 10, revision: 1))
                case 2:
                    XCTAssertEqual(url.query, "limit=200&after_seq=10&history_revision=1")
                    return Wave2DResponse(status: 304, headers: [:], data: Data())
                case 3:
                    XCTAssertEqual(url.query, "limit=200&after_seq=10&history_revision=1")
                    return Wave2DResponse.json(Self.localTranscriptJSON(id: "loc_1", messageSeqs: [11], oldestSeq: 11, head: 11, revision: 1))
                case 4:
                    XCTAssertEqual(url.query, "limit=200&after_seq=11&history_revision=1")
                    return Wave2DResponse.json(#"{"error":"history changed"}"#, status: 409)
                case 5:
                    XCTAssertEqual(url.query, "limit=200")
                    return Wave2DResponse.json(Self.localTranscriptJSON(id: "loc_1", messageSeqs: [1, 2, 11, 12], head: 12, revision: 1))
                default:
                    return Wave2DResponse.json("{}", status: 500)
                }
            default:
                return Wave2DResponse.json("{}", status: 404)
            }
        }

        let (connection, cache, _) = try await makeStores(baseURL: baseURL, mode: .local)
        let sessions = SessionStore(connection: connection, cache: cache)

        let ok1 = await sessions.loadThread(id: "loc_1")
        XCTAssertTrue(ok1)
        XCTAssertEqual(sessions.details["loc_1"]?.messages.map(\.seq), [1, 2])

        // 304 Not Modified
        let ok2 = await sessions.loadThread(id: "loc_1")
        XCTAssertTrue(ok2)
        XCTAssertEqual(sessions.details["loc_1"]?.messages.map(\.seq), [1, 2])
        XCTAssertEqual(sessions.queuedMessages(for: "loc_1").map(\.text), ["New task"])

        // Delta merge seq 11
        let ok3 = await sessions.loadThread(id: "loc_1")
        XCTAssertTrue(ok3)
        XCTAssertEqual(sessions.details["loc_1"]?.messages.map(\.seq), [1, 2, 11])
        XCTAssertEqual(sessions.details["loc_1"]?.replayCursor, 11)
        XCTAssertEqual(sessions.queuedMessages(for: "loc_1"), [])

        // A revision conflict replaces the cached page.
        let ok4 = await sessions.loadThread(id: "loc_1")
        XCTAssertTrue(ok4)
        XCTAssertEqual(sessions.details["loc_1"]?.messages.map(\.seq), [1, 2, 11, 12])
        XCTAssertEqual(step, 5)
    }

    // MARK: - 8. Sandboxed Status Canvas Shell Security Contract

    func testStatusCanvasShellEnforcesStrictCSPAndThemeVariables() {
        let lightShell = ProjectStatusCanvasWebView.Coordinator.shellHTML(colorScheme: .light)
        let darkShell = ProjectStatusCanvasWebView.Coordinator.shellHTML(colorScheme: .dark)
        for shell in [lightShell, darkShell] {
            XCTAssertTrue(shell.contains("script-src 'none'"))
            XCTAssertTrue(shell.contains("frame-src 'none'"))
            XCTAssertTrue(shell.contains("base-uri 'none'"))
            XCTAssertTrue(shell.contains("form-action 'none'"))
            XCTAssertTrue(shell.contains("id=\"jaz-status-canvas-root\""))
            XCTAssertTrue(shell.contains("id=\"jaz-canvas-author-style\""))
        }
        XCTAssertTrue(lightShell.contains("color-scheme:light"))
        XCTAssertTrue(darkShell.contains("color-scheme:dark"))

        // Zero-reload contract: updating canvas HTML across revisions never reloads the shell.
        let coordinator = ProjectStatusCanvasWebView.Coordinator()
        coordinator.loadShell(colorScheme: .light)
        XCTAssertEqual(coordinator.shellLoadCount, 1)
        coordinator.applyCanvas(html: "<p>Step 1</p>", revision: 1)
        coordinator.applyCanvas(html: "<p>Step 2</p>", revision: 2)
        coordinator.applyCanvas(html: "<p>Step 3</p>", revision: 3)
        XCTAssertEqual(coordinator.shellLoadCount, 1, "Canvas progress updates must never reload the WebView shell")

        // In-place sibling order preservation on `thread_updated` SSE diffs.
        let base = ProjectOverview(
            project: JazProject(id: "prj_order", name: "Order"),
            threads: [
                ProjectOverviewThread(
                    id: "p1",
                    title: "Parent",
                    children: [
                        ProjectOverviewThread(id: "c1", title: "First", parentThreadID: "p1"),
                        ProjectOverviewThread(id: "c2", title: "Second", parentThreadID: "p1"),
                    ]
                )
            ]
        )
        let updated = base.applying(.threadUpdated(
            ProjectOverviewThread(id: "c1", title: "First (Tick)", status: "running", parentThreadID: "p1")
        ))
        XCTAssertEqual(updated.threads.first?.children.map(\.id), ["c1", "c2"])
        XCTAssertEqual(updated.threads.first?.children.first?.title, "First (Tick)")
    }

    // MARK: - Fixtures & Helpers

    private func freshEndpoint() -> String {
        let url = "https://wave2d-\(UUID().uuidString.prefix(8).lowercased()).example.invalid"
        endpoints.append(url)
        return url
    }

    private func makeStores(baseURL: String, mode: ServerMode) async throws -> (ConnectionStore, SQLiteThreadCache, ProjectStore) {
        let settings = BackendSettings(defaults: defaults)
        let connection = ConnectionStore(settings: settings, session: transport)
        let error = await connection.connect(rawURL: baseURL)
        XCTAssertNil(error)
        XCTAssertEqual(connection.status, .connected)
        XCTAssertEqual(connection.mode, mode)
        let cache = SQLiteThreadCache(fileURL: dbURL, scope: { connection.cacheScopeKey }, coalesceInterval: 0)
        let store = ProjectStore(connection: connection, cache: cache)
        return (connection, cache, store)
    }

    private static func sampleOverviewJSON(
        revision: Int,
        paused: Bool,
        role: String = "admin",
        canEdit: Bool = true
    ) -> String {
        #"""
        {
          "project": {
            "id": "prj_1",
            "name": "Alpha",
            "description": "Unified wave 2D",
            "starred": true,
            "archived": false,
            "paused": \#(paused),
            "coordinator_bot_id": "bot_coord",
            "default_model": "openai/gpt-6.1-sol",
            "visibility": "team",
            "role": "\#(role)",
            "can_edit": \#(canEdit)
          },
          "status_canvas": {
            "title": "Release Dashboard",
            "summary": "2 tasks working",
            "html": "<div class=\"card\"><h3>Status</h3><p>50% complete</p></div>",
            "revision": \#(revision),
            "updated_by": "bot_coord",
            "updated_at": "2026-12-01T10:00:00Z"
          },
          "coordinator": {
            "bot_id": "bot_coord",
            "thread_id": "thr_coord",
            "name": "Release Lead",
            "avatar": {"shape": "squircle", "color": "teal"},
            "agent": "codex",
            "model": "gpt-6.1-sol",
            "status": "running",
            "thinking": false,
            "unread": true,
            "preview": "Coordinating release",
            "worker": {
              "status": "running",
              "active_tool": {"id": "tc_1", "tool": "bash", "title": "Check CI", "status": "in_progress"}
            },
            "todo": {
              "completed": 2,
              "in_progress": 1,
              "pending": 0,
              "total": 3,
              "items": [
                {"content": "Build models", "status": "completed"},
                {"content": "Wire SSE", "status": "completed"},
                {"content": "Verify tests", "status": "in_progress"}
              ]
            },
            "updated_at": "2026-12-01T10:00:00Z"
          },
          "threads": [
            {
              "id": "thr_parent",
              "title": "Ship Wave 2D",
              "status": "running",
              "overview_state": "working",
              "git_repos": [{"repo":"gluonfield/jaz-ios","branch":"feat/wave-2d","pr_number":42}],
              "unread": true,
              "latest_event_seq": 10,
              "created_at": "2026-12-01T09:00:00Z",
              "updated_at": "2026-12-01T10:00:00Z",
              "worker": {"status": "running", "thinking": false},
              "todo": {"completed": 1, "in_progress": 1, "pending": 0, "total": 2},
              "child_tally": {"done": 1, "working": 1, "total": 2},
              "children": [
                {
                  "id": "thr_child",
                  "title": "Implement SQLite v3",
                  "status": "running",
                  "overview_state": "working",
                  "parent_thread_id": "thr_parent",
                  "latest_event_seq": 6,
                  "created_at": "2026-12-01T09:10:00Z",
                  "updated_at": "2026-12-01T09:55:00Z",
                  "worker": {
                    "status": "running",
                    "active_tool": {"id": "tc_2", "tool": "bash", "status": "in_progress"}
                  },
                  "todo": {
                    "completed": 1,
                    "in_progress": 1,
                    "pending": 0,
                    "total": 2,
                    "items": [
                      {"content": "Add table", "status": "completed"},
                      {"content": "Run migration test", "status": "in_progress"}
                    ]
                  }
                }
              ]
            }
          ],
          "routines": [
            {
              "id": "rt_1",
              "name": "Nightly Check",
              "status": "active",
              "effective_status": "\#(paused ? "paused" : "active")",
              "running": true,
              "schedule": {"kind": "cron", "expr": "0 9 * * *", "timezone": "UTC"}
            }
          ],
          "artifacts": [
            {
              "id": "art_1",
              "kind": "app",
              "title": "Status Board App",
              "app_id": "app_status",
              "version": 2,
              "created_at": "2026-12-01T09:00:00Z",
              "updated_at": "2026-12-01T09:30:00Z"
            },
            {
              "id": "art_2",
              "kind": "inline_artifact",
              "title": "Architecture Diagram",
              "thread_id": "thr_parent",
              "created_at": "2026-12-01T09:20:00Z",
              "updated_at": "2026-12-01T09:20:00Z"
            }
          ],
          "files": [
            {"path": "spec.md", "name": "spec.md", "kind": "file", "size_bytes": 512, "revision": 1, "updated_at": "2026-12-01T09:00:00Z"}
          ],
          "counts": {
            "total_threads": 2,
            "working_threads": 2,
            "ready_for_review": 0,
            "needs_attention": 0,
            "idle_threads": 0,
            "resolved": 0,
            "routines": 1,
            "active_routines": \#(paused ? 0 : 1),
            "files": 1,
            "artifacts": 2
          }
        }
        """#
    }

    private static func cloudTranscriptJSON(
        id: String,
        messageSeqs: [Int],
        eventSeqs: [Int],
        oldestSeq: Int,
        head: Int,
        revision: Int,
        queuedText: String?
    ) -> String {
        let messages = messageSeqs.map { seq in
            #"{"seq":\#(seq),"role":"user","content":"Message \#(seq)","blocks":[{"type":"text","text":"Message \#(seq)"}],"created_at":"2026-12-01T10:00:00Z"}"#
        }.joined(separator: ",")
        let events = eventSeqs.map { seq in
            #"{"seq":\#(seq),"session_id":"\#(id)","type":"acp_message","content":"Reply \#(seq)","at":"2026-12-01T10:00:01Z"}"#
        }.joined(separator: ",")
        let queueJSON: String
        if let queuedText {
            let item = ThreadWireFixture.row("q1", message: #"{"text":"\#(queuedText)"}"#, thread: id)
            queueJSON = "[\(item)]"
        } else {
            queueJSON = "[]"
        }
        return #"""
        {
          "session": {
            "id": "\#(id)",
            "slug": "\#(id)",
            "title": "Cloud Thread",
            "status": "idle",
            "runtime": "acp",
            "created_at": "2026-12-01T09:00:00Z",
            "updated_at": "2026-12-01T10:00:01Z"
          },
          "messages": [\#(messages)],
          "events": [\#(events)],
          "queue": \#(queueJSON), "pending_steers": [], "allowed_actions": [], "revision": "revision",
          "has_earlier": false,
          "oldest_seq": \#(oldestSeq),
          "server_head_seq": \#(head),
          "replay_cursor": \#(head),
          "last_seq": \#(head),
          "history_revision": \#(revision),
          "latest_event_seq": \#(head)
        }
        """#
    }

    private static func localTranscriptJSON(
        id: String,
        messageSeqs: [Int],
        oldestSeq: Int? = nil,
        head: Int,
        revision: Int
    ) -> String {
        let messages = messageSeqs.map { seq in
            #"{"seq":\#(seq),"role":"user","content":"Local \#(seq)","blocks":[{"type":"text","text":"Local \#(seq)"}],"created_at":"2026-12-01T10:00:00Z"}"#
        }.joined(separator: ",")
        let oldestField = oldestSeq.map { #""oldest_seq":\#($0),"# } ?? ""
        return #"""
        {
          "session": {
            "id": "\#(id)",
            "slug": "\#(id)",
            "title": "Local Thread",
            "status": "idle",
            "runtime": "acp",
            "created_at": "2026-12-01T09:00:00Z",
            "updated_at": "2026-12-01T10:00:01Z"
          },
          "messages": [\#(messages)],
          "events": [],
          "has_earlier": false,
          \#(oldestField)
          "server_head_seq": \#(head),
          "replay_cursor": \#(head),
          "last_seq": \#(head),
          "history_revision": \#(revision),
          "latest_event_seq": \#(head)
        }
        """#
    }
}

private struct Wave2DResponse: Sendable {
    var status: Int
    var headers: [String: String]
    var data: Data

    static func json(_ body: String, status: Int = 200, headers: [String: String] = [:]) -> Wave2DResponse {
        var allHeaders = headers
        if allHeaders["Content-Type"] == nil {
            allHeaders["Content-Type"] = "application/json"
        }
        return Wave2DResponse(status: status, headers: allHeaders, data: Data(body.utf8))
    }
}

private final class Wave2DTestURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> Wave2DResponse)?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let reply = try handler(request)
            let response = HTTPURLResponse(
                url: url,
                statusCode: reply.status,
                httpVersion: "HTTP/1.1",
                headerFields: reply.headers
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !reply.data.isEmpty {
                client?.urlProtocol(self, didLoad: reply.data)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
