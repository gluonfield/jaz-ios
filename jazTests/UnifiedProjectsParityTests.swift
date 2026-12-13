import SQLite3
import XCTest
@testable import jaz

@MainActor
final class UnifiedProjectsParityTests: XCTestCase {
    private var tempDir: URL!
    private var dbURL: URL!
    private var defaults: UserDefaults!
    private var suite: String!
    private var transport: URLSession!
    private var endpoints: [String] = []

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory
            .appending(path: "UnifiedProjectsParity-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        dbURL = tempDir.appending(path: "cache.sqlite")
        suite = "UnifiedProjectsParity.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CloudParityURLProtocol.self]
        transport = URLSession(configuration: config)
    }

    override func tearDown() async throws {
        let settings = BackendSettings(defaults: defaults)
        for endpoint in endpoints {
            settings.setToken(nil, for: endpoint)
        }
        transport.invalidateAndCancel()
        CloudParityURLProtocol.handler = nil
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: tempDir)
    }

    // MARK: - 1. Full Local <-> Cloud Canonical Projects CRUD, Documents, Files & Chat Moves

    func testLocalCanonicalProjectsRoundTripParity() async throws {
        try await assertCanonicalProjectsRoundTrip(mode: .local)
    }

    func testCloudCanonicalProjectsRoundTripParity() async throws {
        try await assertCanonicalProjectsRoundTrip(mode: .cloud)
    }

    private func assertCanonicalProjectsRoundTrip(mode: ServerMode) async throws {
        let baseURL = freshEndpoint()
        var recordedPatches: [[String: Any]] = []
        var uploadedBytes = Data()
        var uploadedContentType: String?
        var moveSpaceIDs: [String] = []

        CloudParityURLProtocol.handler = { request in
            let method = request.httpMethod ?? "GET"
            let url = try XCTUnwrap(request.url)
            let path = url.path
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func queryValue(_ name: String) -> String? {
                query.first(where: { $0.name == name })?.value
            }

            switch (method, path) {
            case ("GET", "/.well-known/jaz-server"):
                return (200, "application/json", #"{"ok":true,"mode":"\#(mode.rawValue)","auth":"none"}"#)
            case ("GET", "/health"), ("GET", "/healthz"):
                return (200, "application/json", #"{"ok":true,"auth_required":false}"#)
            case ("GET", "/v1/auth/me"):
                return (200, "application/json", #"{"user_id":"usr_1","org_id":"org_1","org_name":"CAS","email":"admin@example.invalid","role":"admin"}"#)
            case ("GET", "/v1/spaces"):
                if queryValue("archived") == "true" {
                    return (200, "application/json", #"""
                    {"spaces":[{"id":"prj_old","name":"Old Project","description":"Legacy","starred":false,"archived":true,"default_model":"","role":"admin","can_edit":true}]}
                    """#)
                }
                return (200, "application/json", #"""
                {"spaces":[
                  {"id":"prj_beta","name":"Beta","description":"Second","starred":true,"archived":false,"default_model":"claude/claude-opus-5-5","role":"admin","can_edit":true,"visibility":"private"},
                  {"id":"prj_alpha","name":"Alpha","description":"First","starred":false,"archived":false,"default_model":"","role":"admin","can_edit":true,"visibility":"team"}
                ]}
                """#)
            case ("POST", "/v1/spaces"):
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try request.bodyData()) as? [String: Any])
                XCTAssertEqual(body["name"] as? String, "Launch")
                XCTAssertEqual(body["description"] as? String, "Q4 launch plan")
                XCTAssertEqual(body["default_model"] as? String, "openai/gpt-6.1-sol")
                return (201, "application/json", #"""
                {"id":"prj_launch","name":"Launch","description":"Q4 launch plan","starred":false,"archived":false,"default_model":"openai/gpt-6.1-sol","role":"admin","can_edit":true,"visibility":"private"}
                """#)
            case ("GET", "/v1/spaces/prj_launch"):
                return (200, "application/json", #"""
                {"id":"prj_launch","name":"Launch","description":"Q4 launch plan","starred":true,"archived":false,"default_model":"openai/gpt-6.1-sol","role":"admin","can_edit":true,"visibility":"selected","members":[{"user_id":"usr_2","email":"bob@example.invalid","display_name":"Bob","role":"member"}]}
                """#)
            case ("PATCH", "/v1/spaces/prj_launch"):
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try request.bodyData()) as? [String: Any])
                recordedPatches.append(body)
                let archived = (body["archived"] as? Bool) ?? false
                return (200, "application/json", #"""
                {"id":"prj_launch","name":"Launch","description":"Q4 launch plan","starred":true,"archived":\#(archived),"default_model":"openai/gpt-6.1-sol","role":"admin","can_edit":true,"visibility":"private"}
                """#)
            case ("DELETE", "/v1/spaces/prj_launch"):
                return (200, "application/json", #"{"deleted":true,"id":"prj_launch"}"#)
            case ("GET", "/v1/instructions/space/prj_launch/agents"):
                return (404, "application/json", #"{"error":"not found"}"#)
            case ("PUT", "/v1/instructions/space/prj_launch/agents"):
                let body = try JSONDecoder().decode([String: String].self, from: try request.bodyData())
                if body["expected_version"] == "stale" {
                    return (409, "application/json", #"{"error":"conflict","current":{"body_md":"Server rules","version":"v2"}}"#)
                }
                XCTAssertEqual(body["body_md"], "Always cite line numbers.")
                return (200, "application/json", #"{"scope":"space","scope_id":"prj_launch","kind":"agents","body_md":"Always cite line numbers.","version":"v1"}"#)
            case ("GET", "/v1/memory/pages/SHORT_TERM"):
                XCTAssertEqual(queryValue("scope"), "space")
                XCTAssertEqual(queryValue("scope_id"), "prj_launch")
                return (200, "application/json", #"{"slug":"SHORT_TERM","body_md":"Initial memory","version":"m1"}"#)
            case ("PUT", "/v1/memory/pages/SHORT_TERM"):
                XCTAssertEqual(queryValue("scope"), "space")
                XCTAssertEqual(queryValue("scope_id"), "prj_launch")
                let body = try JSONDecoder().decode([String: String].self, from: try request.bodyData())
                XCTAssertEqual(body["content"], "Updated memory")
                XCTAssertEqual(body["expected_version"], "m1")
                return (200, "application/json", #"{"slug":"SHORT_TERM","body_md":"Updated memory","version":"m2"}"#)
            case ("GET", "/v1/spaces/prj_launch/files"):
                return (200, "application/json", #"""
                {"path":"","entries":[
                  {"path":"notes.md","name":"notes.md","kind":"file","size_bytes":12,"content_type":"text/markdown","updated_at":"2026-12-01T10:00:00Z"},
                  {"path":"docs","name":"docs","kind":"dir","size_bytes":0,"updated_at":"2026-12-01T09:00:00Z"}
                ]}
                """#)
            case ("PUT", "/v1/spaces/prj_launch/files/content"):
                XCTAssertEqual(queryValue("path"), "spec.txt")
                uploadedBytes = try request.bodyData()
                uploadedContentType = request.value(forHTTPHeaderField: "Content-Type")
                return (200, "application/json", #"""
                {"path":"spec.txt","name":"spec.txt","kind":"file","size_bytes":11,"content_type":"text/plain","updated_at":"2026-12-01T10:05:00Z"}
                """#)
            case ("GET", "/v1/spaces/prj_launch/files/content"):
                XCTAssertEqual(queryValue("path"), "spec.txt")
                return (200, "text/plain", "hello world")
            case ("POST", "/v1/spaces/prj_launch/files/mkdir"):
                return (201, "application/json", #"{"path":"specs","name":"specs","kind":"dir","size_bytes":0,"updated_at":"2026-12-01T10:06:00Z"}"#)
            case ("POST", "/v1/spaces/prj_launch/files/rename"):
                return (200, "application/json", #"{"path":"spec-v2.txt","name":"spec-v2.txt","kind":"file","size_bytes":11,"updated_at":"2026-12-01T10:07:00Z"}"#)
            case ("DELETE", "/v1/spaces/prj_launch/files"):
                XCTAssertEqual(queryValue("path"), "spec-v2.txt")
                XCTAssertEqual(queryValue("recursive"), "1")
                return (200, "application/json", #"{"deleted":true,"path":"spec-v2.txt"}"#)
            case ("GET", "/v1/sessions"):
                return (200, "application/json", #"""
                {"sessions":[{"id":"thr_1","slug":"thr_1","title":"Kickoff","status":"idle","runtime":"acp","created_at":"2026-12-01T10:00:00Z","updated_at":"2026-12-01T10:00:00Z","last_attention_at":"2026-12-01T10:00:00Z"}]}
                """#)
            case ("GET", "/v1/threads"):
                return (200, "application/json", #"""
                {"threads":[{"id":"thr_1","title":"Kickoff","status":"idle","updated_at":"2026-12-01T10:00:00Z"}]}
                """#)
            case ("PATCH", "/v1/threads/thr_1"):
                let body = try JSONDecoder().decode([String: String].self, from: try request.bodyData())
                let spaceID = try XCTUnwrap(body["space_id"])
                moveSpaceIDs.append(spaceID)
                if mode == .cloud {
                    return (200, "application/json", #"""
                    {"id":"thr_1","space_id":"\#(spaceID)","visibility":"\#(spaceID.isEmpty ? "private" : "space")","title":"Kickoff","status":"idle","updated_at":"2026-12-01T10:09:00Z"}
                    """#)
                }
                return (200, "application/json", #"""
                {"id":"thr_1","slug":"thr_1","title":"Kickoff","status":"idle","runtime":"acp","space_id":"\#(spaceID)","created_at":"2026-12-01T10:00:00Z","updated_at":"2026-12-01T10:09:00Z","last_attention_at":"2026-12-01T10:09:00Z"}
                """#)
            default:
                XCTFail("Unexpected \(method) \(path)")
                throw URLError(.badURL)
            }
        }

        let services = AppServices(defaults: defaults, session: transport, cacheFileURL: dbURL)
        if mode == .cloud {
            services.backendSettings.setToken("cloud-jwt", for: baseURL)
            services.backendSettings.upsertEndpoint(url: baseURL, label: "Cloud", mode: .cloud)
        }
        let err = await services.connect(rawURL: baseURL)
        XCTAssertNil(err)
        XCTAssertEqual(services.connection.mode, mode)

        // List active + archived; a legacy star decodes but does not reorder.
        await services.projects.refresh(includeArchived: true)
        XCTAssertFalse(services.projects.isLegacyFallback)
        XCTAssertEqual(services.projects.projects.map(\.id), ["prj_alpha", "prj_beta"], "A starred project does not move ahead")
        XCTAssertEqual(services.projects.archivedProjects.map(\.id), ["prj_old"])

        // Create, archive, unarchive.
        let created = try await services.projects.createProject(ProjectCreateRequest(
            name: "Launch",
            description: "Q4 launch plan",
            defaultModel: "openai/gpt-6.1-sol",
            visibility: mode == .cloud ? "private" : nil
        ))
        XCTAssertEqual(created.id, "prj_launch")

        let archived = try await services.projects.setArchived(id: "prj_launch", archived: true)
        XCTAssertTrue(archived.archived)
        XCTAssertFalse(services.projects.projects.contains(where: { $0.id == "prj_launch" }))
        XCTAssertTrue(services.projects.archivedProjects.contains(where: { $0.id == "prj_launch" }))

        let unarchived = try await services.projects.setArchived(id: "prj_launch", archived: false)
        XCTAssertFalse(unarchived.archived)
        XCTAssertEqual(recordedPatches.count, 2)

        // Load detail with members.
        let detail = await services.projects.loadProject(id: "prj_launch")
        XCTAssertEqual(detail?.members?.first?.displayName, "Bob")

        // Instructions: 404 -> empty, PUT -> v1, 409 -> conflict(current: v2).
        let emptyInstructions = await services.projects.loadDocument(projectID: "prj_launch", kind: .instructions)
        XCTAssertEqual(emptyInstructions, .empty)
        let savedInstructions = try await services.projects.saveDocument(
            projectID: "prj_launch",
            kind: .instructions,
            content: "Always cite line numbers.",
            expectedVersion: ""
        )
        XCTAssertEqual(savedInstructions, .saved(ProjectDocument(bodyMD: "Always cite line numbers.", version: "v1")))
        let conflict = try await services.projects.saveDocument(
            projectID: "prj_launch",
            kind: .instructions,
            content: "Diverged",
            expectedVersion: "stale"
        )
        XCTAssertEqual(conflict, .conflict(current: ProjectDocument(bodyMD: "Server rules", version: "v2")))

        // Memory: GET -> m1, PUT -> m2.
        let memory = await services.projects.loadDocument(projectID: "prj_launch", kind: .memory)
        XCTAssertEqual(memory?.bodyMD, "Initial memory")
        let savedMemory = try await services.projects.saveDocument(
            projectID: "prj_launch",
            kind: .memory,
            content: "Updated memory",
            expectedVersion: "m1"
        )
        XCTAssertEqual(savedMemory, .saved(ProjectDocument(bodyMD: "Updated memory", version: "m2")))

        // Canonical Project Files: list (dirs first), upload, download, mkdir, rename, delete.
        let files = await services.projects.loadFiles(projectID: "prj_launch", dirPath: "")
        XCTAssertEqual(files.map(\.name), ["docs", "notes.md"], "Directories sort before files")

        let uploaded = try await services.projects.uploadFile(
            projectID: "prj_launch",
            dirPath: "",
            fileName: "spec.txt",
            data: Data("hello world".utf8),
            contentType: "text/plain"
        )
        XCTAssertEqual(uploaded.path, "spec.txt")
        XCTAssertEqual(String(data: uploadedBytes, encoding: .utf8), "hello world")
        XCTAssertEqual(uploadedContentType, "text/plain")

        let downloaded = try await services.projects.downloadFile(projectID: "prj_launch", path: "spec.txt")
        XCTAssertEqual(String(data: downloaded, encoding: .utf8), "hello world")

        let createdDir = try await services.projects.createDirectory(projectID: "prj_launch", dirPath: "", name: "specs")
        XCTAssertTrue(createdDir.isDirectory)

        let renamed = try await services.projects.renameFile(
            projectID: "prj_launch",
            oldPath: "spec.txt",
            newName: "spec-v2.txt",
            dirPath: ""
        )
        XCTAssertEqual(renamed.name, "spec-v2.txt")
        try await services.projects.deleteFile(projectID: "prj_launch", path: "spec-v2.txt", dirPath: "")

        // Chat filing / moves: file into project, then unfile, then file and delete project.
        await services.sessions.refreshSessions()
        let moveInErr = await services.sessions.moveSession(sessionID: "thr_1", toSpaceID: "prj_launch")
        XCTAssertNil(moveInErr)
        let moveOutErr = await services.sessions.moveSession(sessionID: "thr_1", toSpaceID: nil)
        XCTAssertNil(moveOutErr)
        XCTAssertEqual(moveSpaceIDs, ["prj_launch", ""])

        // Re-file into prj_launch and verify deleting the project clears spaceID locally.
        _ = await services.sessions.moveSession(sessionID: "thr_1", toSpaceID: "prj_launch")
        try await services.projects.deleteProject(id: "prj_launch")
        XCTAssertFalse(services.projects.projects.contains(where: { $0.id == "prj_launch" }))
        XCTAssertNil(services.sessions.sessions.first(where: { $0.id == "thr_1" })?.spaceID)
    }

    // MARK: - 2. Older Local Server Fallback to /v1/projects

    func testOlderLocalServerFallsBackToLegacyFolderProjects() async throws {
        let baseURL = freshEndpoint()
        var sawLegacyProjects = false

        CloudParityURLProtocol.handler = { request in
            switch (request.httpMethod ?? "GET", request.url?.path ?? "") {
            case ("GET", "/.well-known/jaz-server"):
                return (404, "text/plain", "not found")
            case ("GET", "/health"):
                return (200, "application/json", #"{"ok":true,"auth_required":false}"#)
            case ("GET", "/v1/spaces"):
                return (404, "text/plain", "404 page not found")
            case ("GET", "/v1/projects"):
                sawLegacyProjects = true
                return (200, "application/json", #"{"projects":[{"name":"jaz-ios","path":"/work/jaz-ios","git":true}]}"#)
            default:
                return (200, "application/json", #"{}"#)
            }
        }

        let services = AppServices(defaults: defaults, session: transport, cacheFileURL: dbURL)
        let err = await services.connect(rawURL: baseURL)
        XCTAssertNil(err)

        await services.projects.refresh()
        XCTAssertTrue(sawLegacyProjects)
        XCTAssertTrue(services.projects.isLegacyFallback)
        XCTAssertFalse(services.projects.supportsCanonicalProjects)
        XCTAssertEqual(services.projects.projects.map(\.name), ["jaz-ios"])
        XCTAssertTrue(services.projects.projects.first?.isLegacyFolder == true)
        XCTAssertEqual(services.projects.projects.first?.legacyFolderPath, "/work/jaz-ios")
    }

    // MARK: - 3. Cloud Viewer & Member RBAC Enforcement

    func testCloudProjectViewerIsStrictlyReadOnlyAndBlocksMutationsBeforeNetwork() async throws {
        let baseURL = freshEndpoint()
        var mutationHits = 0

        CloudParityURLProtocol.handler = { request in
            let method = request.httpMethod ?? "GET"
            let path = request.url?.path ?? ""
            if method != "GET" {
                mutationHits += 1
            }
            switch (method, path) {
            case ("GET", "/v1/auth/me"):
                return (200, "application/json", #"{"user_id":"usr_member","org_id":"org_1","org_name":"CAS","email":"m@example.invalid","role":"member"}"#)
            case ("GET", "/v1/spaces"):
                return (200, "application/json", #"""
                {"spaces":[
                  {"id":"prj_readonly","name":"Read Only","role":"viewer","can_edit":false,"visibility":"selected"},
                  {"id":"prj_collab","name":"Team Collab","role":"member","can_edit":false,"visibility":"team"},
                  {"id":"prj_owned","name":"My Admin","role":"admin","can_edit":true,"visibility":"private"}
                ]}
                """#)
            default:
                return (200, "application/json", #"{}"#)
            }
        }

        let services = AppServices(defaults: defaults, session: transport, cacheFileURL: dbURL)
        services.backendSettings.setToken("cloud-jwt", for: baseURL)
        services.backendSettings.upsertEndpoint(url: baseURL, label: "Cloud", mode: .cloud)
        let err = await services.connect(rawURL: baseURL)
        XCTAssertNil(err)
        await services.projects.refresh()

        let viewerProject = try XCTUnwrap(services.projects.project(for: "prj_readonly"))
        XCTAssertTrue(viewerProject.isViewer)
        XCTAssertFalse(viewerProject.canManage)
        XCTAssertFalse(viewerProject.canContribute)
        XCTAssertFalse(viewerProject.canEditInstructions)
        XCTAssertFalse(viewerProject.canEditMemory)
        XCTAssertFalse(viewerProject.canEditFiles)
        XCTAssertFalse(services.projects.canStartChat(in: "prj_readonly"))

        // Member can contribute (chats, files, memory) but cannot manage settings or instructions.
        let memberProject = try XCTUnwrap(services.projects.project(for: "prj_collab"))
        XCTAssertFalse(memberProject.isViewer)
        XCTAssertFalse(memberProject.canManage)
        XCTAssertFalse(memberProject.canEditInstructions)
        XCTAssertTrue(memberProject.canEditMemory)
        XCTAssertTrue(memberProject.canEditFiles)
        XCTAssertTrue(services.projects.canStartChat(in: "prj_collab"))

        // Admin can do everything.
        let adminProject = try XCTUnwrap(services.projects.project(for: "prj_owned"))
        XCTAssertTrue(adminProject.canManage)
        XCTAssertTrue(adminProject.canEditInstructions)
        XCTAssertTrue(adminProject.canEditMemory)
        XCTAssertTrue(adminProject.canEditFiles)

        // All mutations on viewer project fail locally with 403 without sending network requests.
        await assertThrowsViewerError {
            _ = try await services.projects.updateProject(id: "prj_readonly", patch: ProjectPatchRequest(name: "Hack"))
        }
        await assertThrowsViewerError {
            try await services.projects.deleteProject(id: "prj_readonly")
        }
        await assertThrowsViewerError {
            _ = try await services.projects.saveDocument(projectID: "prj_readonly", kind: .instructions, content: "x", expectedVersion: "")
        }
        await assertThrowsViewerError {
            _ = try await services.projects.saveDocument(projectID: "prj_readonly", kind: .memory, content: "x", expectedVersion: "")
        }
        await assertThrowsViewerError {
            _ = try await services.projects.uploadFile(projectID: "prj_readonly", dirPath: "", fileName: "a.txt", data: Data(), contentType: "text/plain")
        }
        await assertThrowsViewerError {
            try await services.projects.deleteFile(projectID: "prj_readonly", path: "a.txt", dirPath: "")
        }
        // Member also cannot edit project instructions.
        await assertThrowsViewerError {
            _ = try await services.projects.saveDocument(projectID: "prj_collab", kind: .instructions, content: "x", expectedVersion: "")
        }
        XCTAssertEqual(mutationHits, 0, "Read-only guards must reject mutations before hitting the server")
    }

    // MARK: - 4. Default Model Preselection in NewChatConfiguration

    func testCanonicalProjectDefaultModelPreselectsAgentAndModelWithoutOverwritingGlobalPreference() throws {
        let preferences = AppPreferences(defaults: defaults)
        preferences.explicitAgent = "codex"
        let settings = try JSONDecoder().decode(AgentSettings.self, from: Data(#"""
        {
          "agents": ["claude", "codex"],
          "acp": {
            "claude": {"enabled": true, "model": "claude-sonnet-4", "reasoning_effort": "medium"},
            "codex": {"enabled": true, "model": "gpt-6.1-sol", "reasoning_effort": "high"}
          },
          "acp_options": {
            "claude": {
              "models": [
                {"value": "claude-opus-5-5", "label": "Opus 5.5"}
              ]
            }
          }
        }
        """#.utf8))
        let project = JazProject(
            id: "prj_1",
            name: "Research",
            defaultModel: "claude/claude-opus-5-5",
            role: .admin
        )
        let config = NewChatConfiguration(initialProjectPath: nil, initialSpaceID: project.id)
        config.reconcile(settings: settings, projects: nil, preferences: preferences)
        config.markCanonicalProjectReady()
        config.applyProjectDefaultModel(for: project, settings: settings, preferences: preferences)

        XCTAssertFalse(config.projectLaunchBlocked)
        XCTAssertEqual(config.selectedAgent, "claude")
        XCTAssertEqual(config.selectedModel, "claude-opus-5-5")
        XCTAssertEqual(preferences.explicitAgent, "codex", "Project default model must not clobber global agent preference")
    }

    // MARK: - 5. SQLite3 WAL Schema v2 Upgrade & Strict Workspace Isolation

    func testSQLiteV1UpgradesToV2AndIsolatesProjectsAcrossWorkspaces() async throws {
        // Seed a real v1 SQLite database first to verify non-destructive migration to v2.
        var rawDB: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &rawDB), SQLITE_OK)
        let v1SQL = """
        PRAGMA journal_mode = WAL;
        CREATE TABLE thread_lists (scope_key TEXT NOT NULL, kind TEXT NOT NULL, payload BLOB NOT NULL, payload_bytes INTEGER NOT NULL, updated_at REAL NOT NULL, PRIMARY KEY (scope_key, kind));
        CREATE TABLE bot_lists (scope_key TEXT NOT NULL PRIMARY KEY, payload BLOB NOT NULL, payload_bytes INTEGER NOT NULL, updated_at REAL NOT NULL);
        CREATE TABLE thread_transcripts (scope_key TEXT NOT NULL, thread_id TEXT NOT NULL, is_bot INTEGER NOT NULL DEFAULT 0, history_revision INTEGER, latest_event_seq INTEGER, replay_cursor INTEGER, session_updated_at TEXT NOT NULL DEFAULT '', payload BLOB NOT NULL, payload_bytes INTEGER NOT NULL, last_accessed_at REAL NOT NULL, updated_at REAL NOT NULL, PRIMARY KEY (scope_key, thread_id));
        PRAGMA user_version = 1;
        """
        XCTAssertEqual(sqlite3_exec(rawDB, v1SQL, nil, nil, nil), SQLITE_OK)
        sqlite3_close(rawDB)

        let localScope = try XCTUnwrap(CacheScopeKey.make(mode: .local, baseURL: "http://127.0.0.1:8080"))
        let cloudOrgA = try XCTUnwrap(CacheScopeKey.make(mode: .cloud, baseURL: "https://cloud.example", orgID: "org-a", userID: "user-1"))
        let cloudOrgB = try XCTUnwrap(CacheScopeKey.make(mode: .cloud, baseURL: "https://cloud.example", orgID: "org-b", userID: "user-1"))

        var activeScope: String? = localScope
        let cache = SQLiteThreadCache(fileURL: dbURL, scope: { activeScope }, coalesceInterval: 0)
        XCTAssertEqual(cache.database.stats().schemaVersion, LocalCacheDatabase.currentSchemaVersion)
        XCTAssertEqual(cache.database.stats().journalMode.lowercased(), "wal")

        let localProject = JazProject(id: "shared_id", name: "Local Project", description: "On Mac", role: .admin)
        let localDoc = ProjectDocument(bodyMD: "Local rules", version: "lv1")
        let localFiles = [ProjectFileEntry(path: "README.md", name: "README.md", kind: .file, sizeBytes: 42)]

        cache.setProjects([localProject], archived: false)
        cache.setProjectDetail(localProject)
        cache.setProjectDocument(localDoc, projectID: "shared_id", kind: .instructions)
        cache.setProjectFiles(localFiles, projectID: "shared_id", dirPath: "")
        await cache.flush()

        // Switch to Cloud Org A: must see zero Local rows.
        activeScope = cloudOrgA
        cache.switchScope()
        XCTAssertTrue(cache.projects(archived: false).isEmpty)
        XCTAssertNil(cache.projectDetail(for: "shared_id"))
        XCTAssertNil(cache.projectDocument(projectID: "shared_id", kind: .instructions))
        XCTAssertNil(cache.projectFiles(projectID: "shared_id", dirPath: ""))

        let cloudProjectA = JazProject(id: "shared_id", name: "Cloud Org A Project", visibility: "team", role: .viewer)
        let cloudDocA = ProjectDocument(bodyMD: "Org A secret rules", version: "cv1")
        cache.setProjects([cloudProjectA], archived: false)
        cache.setProjectDetail(cloudProjectA)
        cache.setProjectDocument(cloudDocA, projectID: "shared_id", kind: .instructions)
        await cache.flush()

        // Switch to Cloud Org B: must see zero Org A rows.
        activeScope = cloudOrgB
        cache.switchScope()
        XCTAssertTrue(cache.projects(archived: false).isEmpty)
        XCTAssertNil(cache.projectDetail(for: "shared_id"))
        XCTAssertNil(cache.projectDocument(projectID: "shared_id", kind: .instructions))

        // Cold reopen against Local scope restores Local project, document, and files cleanly.
        let reopened = SQLiteThreadCache(fileURL: dbURL, scope: { localScope }, coalesceInterval: 0)
        XCTAssertEqual(reopened.projects(archived: false).map(\.name), ["Local Project"])
        XCTAssertEqual(reopened.projectDetail(for: "shared_id")?.description, "On Mac")
        XCTAssertEqual(reopened.projectDocument(projectID: "shared_id", kind: .instructions)?.bodyMD, "Local rules")
        XCTAssertEqual(reopened.projectFiles(projectID: "shared_id", dirPath: "")?.map(\.name), ["README.md"])

        // Purge Cloud server wipes Org A without touching Local.
        reopened.purgeServer("https://cloud.example")
        await reopened.flush()
        let reopenedCloudA = SQLiteThreadCache(fileURL: dbURL, scope: { cloudOrgA }, coalesceInterval: 0)
        XCTAssertTrue(reopenedCloudA.projects(archived: false).isEmpty)
        XCTAssertNil(reopenedCloudA.projectDocument(projectID: "shared_id", kind: .instructions))
        XCTAssertEqual(reopened.projects(archived: false).map(\.name), ["Local Project"])

        // Deleting a single project wipes its detail, documents, and files from SQLite.
        reopened.removeProject(id: "shared_id")
        await reopened.flush()
        let afterDelete = SQLiteThreadCache(fileURL: dbURL, scope: { localScope }, coalesceInterval: 0)
        XCTAssertNil(afterDelete.projectDetail(for: "shared_id"))
        XCTAssertNil(afterDelete.projectDocument(projectID: "shared_id", kind: .instructions))
        XCTAssertNil(afterDelete.projectFiles(projectID: "shared_id", dirPath: ""))
    }

    // MARK: - 6. Review Hardening Regression Tests

    func testProjectCreatedDuringStaleListRefreshSurvives() async throws {
        let baseURL = freshEndpoint()
        let listStarted = expectation(description: "List request started")
        let (gate, release) = AsyncStream<Void>.makeStream()
        var listCount = 0

        CloudParityURLProtocol.handler = { request in
            switch (request.httpMethod ?? "GET", request.url?.path ?? "") {
            case ("GET", "/.well-known/jaz-server"):
                return (200, "application/json", #"{"ok":true,"mode":"local","auth":"none"}"#)
            case ("GET", "/health"):
                return (200, "application/json", #"{"ok":true,"auth_required":false}"#)
            case ("GET", "/v1/spaces"):
                listCount += 1
                if listCount == 1 {
                    listStarted.fulfill()
                    for await _ in gate {}
                }
                return (200, "application/json", #"{"spaces":[{"id":"prj_old","name":"Existing","role":"admin","can_edit":true}]}"#)
            case ("POST", "/v1/spaces"):
                return (201, "application/json", #"{"id":"prj_new","name":"Created","role":"admin","can_edit":true}"#)
            default:
                return (200, "application/json", #"{}"#)
            }
        }

        let services = AppServices(defaults: defaults, session: transport, cacheFileURL: dbURL)
        let err = await services.connect(rawURL: baseURL)
        XCTAssertNil(err)

        let refreshTask = Task { await services.projects.refresh() }
        defer { release.finish() }
        await fulfillment(of: [listStarted], timeout: 3)

        let created = try await services.projects.createProject(ProjectCreateRequest(name: "Created"))
        XCTAssertEqual(created.id, "prj_new")
        release.finish()
        await refreshTask.value

        XCTAssertTrue(
            services.projects.projects.contains(where: { $0.id == "prj_new" }),
            "A stale list refresh started before create must not wipe out the newly created project"
        )
    }

    func testFailClosedViewerCannotManageAndFileMutationsAvoidRedundantListFetches() async throws {
        let paradoxical = JazProject(id: "prj_v", name: "Conflicting", canEdit: true, role: .viewer)
        XCTAssertTrue(paradoxical.isViewer)
        XCTAssertFalse(paradoxical.canManage, "Viewer role must always fail closed")
        XCTAssertFalse(paradoxical.canContribute)

        let baseURL = freshEndpoint()
        var listFileHits = 0
        CloudParityURLProtocol.handler = { request in
            switch (request.httpMethod ?? "GET", request.url?.path ?? "") {
            case ("GET", "/.well-known/jaz-server"):
                return (200, "application/json", #"{"ok":true,"mode":"local","auth":"none"}"#)
            case ("GET", "/health"):
                return (200, "application/json", #"{"ok":true,"auth_required":false}"#)
            case ("GET", "/v1/spaces"):
                return (200, "application/json", #"{"spaces":[{"id":"prj_1","name":"Docs","role":"admin","can_edit":true}]}"#)
            case ("GET", "/v1/spaces/prj_1/files"):
                listFileHits += 1
                return (200, "application/json", #"{"path":"","entries":[]}"#)
            case ("PUT", "/v1/spaces/prj_1/files/content"):
                return (200, "application/json", #"{"path":"a.txt","name":"a.txt","kind":"file","size_bytes":2}"#)
            case ("POST", "/v1/spaces/prj_1/files/mkdir"):
                return (201, "application/json", #"{"path":"sub","name":"sub","kind":"dir","size_bytes":0}"#)
            case ("POST", "/v1/spaces/prj_1/files/rename"):
                return (200, "application/json", #"{"path":"b.txt","name":"b.txt","kind":"file","size_bytes":2}"#)
            default:
                return (200, "application/json", #"{}"#)
            }
        }

        let services = AppServices(defaults: defaults, session: transport, cacheFileURL: dbURL)
        let err = await services.connect(rawURL: baseURL)
        XCTAssertNil(err)
        await services.projects.refresh()
        _ = await services.projects.loadFiles(projectID: "prj_1", dirPath: "")
        XCTAssertEqual(listFileHits, 1)

        _ = try await services.projects.uploadFile(projectID: "prj_1", dirPath: "", fileName: "a.txt", data: Data("hi".utf8), contentType: "text/plain")
        _ = try await services.projects.createDirectory(projectID: "prj_1", dirPath: "", name: "sub")
        _ = try await services.projects.renameFile(projectID: "prj_1", oldPath: "a.txt", newName: "b.txt", dirPath: "")

        XCTAssertEqual(listFileHits, 1, "Authoritative file mutations must update cache without extra GET /files round-trips")
        let key = ProjectStore.FilesKey(projectID: "prj_1", dirPath: "")
        XCTAssertEqual(services.projects.filesByKey[key]?.map(\.name), ["sub", "b.txt"])
    }

    // MARK: - Helpers

    // MARK: - 7. Settings Edited In Place Save Alone

    func testEditingOneSettingSendsOnlyThatSettingAndAFailedSaveKeepsTheStoredValue() async throws {
        let baseURL = freshEndpoint()
        var patches: [[String: Any]] = []
        CloudParityURLProtocol.handler = { request in
            switch (request.httpMethod ?? "GET", request.url?.path ?? "") {
            case ("GET", "/v1/auth/me"):
                return (200, "application/json", #"{"user_id":"usr_owner","org_id":"org_1","org_name":"CAS","email":"o@example.invalid","role":"admin"}"#)
            case ("GET", "/v1/spaces"):
                return (200, "application/json", #"{"spaces":[{"id":"prj_shared","name":"Pumps","role":"admin","can_edit":true,"visibility":"selected"}]}"#)
            case ("PATCH", "/v1/spaces/prj_shared"):
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try request.bodyData()) as? [String: Any])
                patches.append(body)
                if body["description"] != nil {
                    return (403, "application/json", #"{"error":"org or project admin role required"}"#)
                }
                return (200, "application/json", #"""
                {"id":"prj_shared","name":"Pumps and valves","role":"admin","can_edit":true,"visibility":"selected","members":[{"user_id":"usr_2","email":"bob@example.invalid","role":"member"}]}
                """#)
            default:
                return (200, "application/json", #"{}"#)
            }
        }

        let services = AppServices(defaults: defaults, session: transport, cacheFileURL: dbURL)
        services.backendSettings.setToken("cloud-jwt", for: baseURL)
        services.backendSettings.upsertEndpoint(url: baseURL, label: "Cloud", mode: .cloud)
        let err = await services.connect(rawURL: baseURL)
        XCTAssertNil(err)
        await services.projects.refresh()

        let renamed = await services.projects.saveSetting(ProjectPatchRequest(name: "Pumps and valves"), of: "prj_shared", reporting: services.toasts)
        XCTAssertEqual(patches.last?.keys.sorted(), ["name"], "A rename must not resend members or any other setting")
        XCTAssertEqual(renamed?.members?.map(\.userID), ["usr_2"])
        XCTAssertEqual(services.projects.project(for: "prj_shared")?.name, "Pumps and valves")

        let refused = await services.projects.saveSetting(ProjectPatchRequest(description: "Bids"), of: "prj_shared", reporting: services.toasts)
        XCTAssertEqual(patches.last?.keys.sorted(), ["description"])
        XCTAssertNil(refused)
        XCTAssertEqual(services.projects.project(for: "prj_shared")?.description, "")
        XCTAssertEqual(services.toasts.toasts.last?.style, .danger)
    }

    private func freshEndpoint() -> String {
        let url = "https://\(UUID().uuidString.lowercased()).projects-parity.invalid"
        endpoints.append(url)
        return url
    }

    private func assertThrowsViewerError(_ operation: () async throws -> Void) async {
        do {
            try await operation()
            XCTFail("Expected viewer read-only error")
        } catch let error as APIError {
            XCTAssertEqual(error, ConnectionStore.viewerReadOnlyError)
        } catch {
            XCTFail("Expected APIError.http(403), got \(error)")
        }
    }
}
