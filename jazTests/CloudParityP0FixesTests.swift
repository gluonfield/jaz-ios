import Foundation
import XCTest
@testable import jaz

@MainActor
final class CloudParityP0FixesTests: XCTestCase {
    private let cloudBaseURL = "https://cloud-parity-p0.jaz.test"

    override func tearDown() {
        P0ParityURLProtocol.handler = nil
        super.tearDown()
    }

    private func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [P0ParityURLProtocol.self]
        return URLSession(configuration: config)
    }

    private func jsonResponse(for request: URLRequest, status: Int = 200, body: String) -> (HTTPURLResponse, Data) {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        return (response, Data(body.utf8))
    }

    // MARK: - 1. Cloud Notification Quick-Reply (Zero /v1/sessions/* Calls)

    func testCloudNotificationQuickReplyRoutesThroughCloudAPIAndNeverHitsLocalSessions() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "CloudParityP0FixesTests.\(UUID().uuidString)"))
        let settings = BackendSettings(defaults: defaults)
        let preferences = AppPreferences(defaults: defaults)
        let session = makeSession()

        var recorded: [(method: String, path: String, body: Data)] = []
        var failNextReply = false

        P0ParityURLProtocol.handler = { [self] request in
            let path = request.url?.path ?? ""
            let method = request.httpMethod ?? "GET"
            let body = request.readBodyData()
            recorded.append((method, path, body))

            switch (method, path) {
            case ("GET", "/.well-known/jaz-server"):
                return jsonResponse(for: request, body: #"""
                {
                  "mode": "cloud",
                  "version": "1",
                  "capabilities": {
                    "queue_mutations": true,
                    "thread_search": true,
                    "git_diff": true,
                    "github": true,
                    "environments": true,
                    "connected_machines": true
                  }
                }
                """#)
            case ("GET", "/v1/auth/me"):
                return jsonResponse(for: request, body: #"""
                {
                  "user_id": "usr_1",
                  "org_id": "org_1",
                  "org_name": "Acme",
                  "email": "dev@acme.test",
                  "role": "member"
                }
                """#)
            case ("POST", "/v1/threads/thr_42/turns"):
                XCTAssertEqual(try JSONDecoder().decode(SubmitTurn.self, from: body).mode, "steer")
                if failNextReply {
                    return jsonResponse(for: request, status: 500, body: #"{"error":"upstream failed"}"#)
                }
                return jsonResponse(for: request, body: ThreadWireFixture.admission(thread: "thr_42", queued: true))
            case ("POST", "/v1/bots/grp_9/messages"):
                return jsonResponse(for: request, body: #"{"ok":true}"#)
            default:
                return jsonResponse(for: request, status: 404, body: #"{"error":"not found"}"#)
            }
        }

        settings.setToken("cloud-jwt", for: cloudBaseURL)
        settings.upsertEndpoint(url: cloudBaseURL, label: "Cloud", mode: .cloud)
        let connection = ConnectionStore(settings: settings, session: session)
        let connectError = await connection.connect(rawURL: cloudBaseURL)
        XCTAssertNil(connectError)
        XCTAssertTrue(connection.isCloud)

        let cache = InMemoryThreadCache()
        let sessions = SessionStore(connection: connection, cache: cache)
        let navigation = NavigationStore(defaults: defaults)
        let toasts = ToastStore()
        let bots = BotStore(connection: connection, sessions: sessions, toasts: toasts, cache: cache)
        let system = SystemIntegrationStore(
            connection: connection,
            navigation: navigation,
            sessions: sessions,
            bots: bots,
            preferences: preferences,
            defaults: defaults
        )

        let installID = system.currentInstallationID
        recorded = []

        // Direct Cloud notification quick-reply with a request_id must NOT hit /v1/sessions/*/interactive-response.
        let interactiveReply = try XCTUnwrap(ConversationNotification(
            userInfo: [
                "session_id": "thr_42",
                "kind": "chat",
                "installation_id": installID,
                "request_id": "req_123"
            ],
            reply: "Ship option B"
        ))
        await system.receive(interactiveReply)

        XCTAssertFalse(
            recorded.contains { $0.path.hasPrefix("/v1/sessions/") },
            "Cloud notification quick-reply must never call Local /v1/sessions/* routes: \(recorded.map(\.path))"
        )
        let turnCall = try XCTUnwrap(recorded.last { $0.path == "/v1/threads/thr_42/turns" })
        XCTAssertEqual(turnCall.method, "POST")
        let turnJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: turnCall.body) as? [String: Any])
        XCTAssertEqual(turnJSON["text"] as? String, "Ship option B")

        // Group chat quick-reply on Cloud routes through POST /v1/bots/{id}/messages.
        let groupReply = try XCTUnwrap(ConversationNotification(
            userInfo: [
                "session_id": "grp_9",
                "kind": "group",
                "installation_id": installID
            ],
            reply: "Heads up team"
        ))
        await system.receive(groupReply)
        XCTAssertTrue(recorded.contains { $0.method == "POST" && $0.path == "/v1/bots/grp_9/messages" })

        // Failed Cloud quick-reply recovers into draft via replyOutbox identically to Local.
        preferences.setDraft("Existing note", for: "thr_42")
        failNextReply = true
        let failedReply = try XCTUnwrap(ConversationNotification(
            userInfo: [
                "session_id": "thr_42",
                "kind": "chat",
                "installation_id": installID
            ],
            reply: "Retry me"
        ))
        await system.receive(failedReply)
        XCTAssertEqual(preferences.draft(for: "thr_42"), "Existing note\n\nRetry me")
        XCTAssertTrue(system.error.contains("saved"))
    }

    // MARK: - 2. Cloud Full-Text Search & Legacy Fallback

    func testCloudSearchUsesServerSearchEndpointAndFallsBackOn404() async throws {
        let session = makeSession()
        var return404 = false
        var requestedPaths: [String] = []

        P0ParityURLProtocol.handler = { [self] request in
            let full = (request.url?.path ?? "") + (request.url?.query.map { "?\($0)" } ?? "")
            requestedPaths.append(full)

            switch request.url?.path {
            case "/v1/search/threads":
                if return404 {
                    return jsonResponse(for: request, status: 404, body: #"{"error":"not found"}"#)
                }
                return jsonResponse(for: request, body: #"""
                {
                  "results": [
                    {
                      "thread_id": "thr_hit",
                      "thread_slug": "thr_hit",
                      "thread_title": "Quarterly Billing Audit",
                      "thread_status": "queued",
                      "thread_runtime": "cloud",
                      "thread_agent": "codex",
                      "space_id": "spc_fin",
                      "archived": false,
                      "message_seq": 14,
                      "snippet": "Matched invoice mismatch in Q4",
                      "hit_count": 3,
                      "updated_at": "2026-12-01T10:00:00Z",
                      "last_attention_at": "2026-12-01T10:00:00Z"
                    }
                  ]
                }
                """#)
            case "/v1/threads":
                return jsonResponse(for: request, body: #"""
                {
                  "threads": [
                    {
                      "id": "thr_fallback",
                      "title": "Fallback Billing Thread",
                      "status": "idle",
                      "space_id": "spc_fin",
                      "updated_at": "2026-12-01T09:00:00Z"
                    }
                  ]
                }
                """#)
            default:
                return jsonResponse(for: request, status: 404, body: #"{"error":"not found"}"#)
            }
        }

        var caps = HealthResponse.Capabilities()
        caps.threadSearch = true
        let repo = CloudSessionRepository(
            client: APIClient(baseURL: cloudBaseURL, token: "jwt", session: session),
            capabilities: caps
        )

        let hits = try await repo.searchSessions(query: "invoice", limit: 15, includeArchived: true)
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits[0].threadID, "thr_hit")
        XCTAssertEqual(hits[0].snippet, "Matched invoice mismatch in Q4")
        XCTAssertEqual(hits[0].hitCount, 3)
        XCTAssertEqual(hits[0].spaceID, "spc_fin")
        XCTAssertEqual(hits[0].threadStatus, "running")
        XCTAssertTrue(requestedPaths.contains { $0.hasPrefix("/v1/search/threads?") && $0.contains("q=invoice") && $0.contains("limit=15") && $0.contains("include_archived=true") })

        return404 = true
        let fallbackHits = try await repo.searchSessions(query: "billing", limit: 10, includeArchived: false)
        XCTAssertEqual(fallbackHits.map(\.threadID), ["thr_fallback"])
        XCTAssertEqual(fallbackHits[0].spaceID, "spc_fin")
    }

    // MARK: - 3. Cloud Plugin Pages & Bot Side Chats

    func testCloudPluginsPluginPageAndBotSideChatsWorkEndToEnd() async throws {
        let session = makeSession()

        P0ParityURLProtocol.handler = { [self] request in
            switch (request.httpMethod ?? "GET", request.url?.path ?? "") {
            case ("GET", "/v1/plugins"):
                return jsonResponse(for: request, body: #"""
                {
                  "plugins": [
                    {
                      "id": "tenders",
                      "name": "tenders",
                      "display_name": "Tenders",
                      "installed": true,
                      "enabled": true,
                      "page": { "view": "page.html" }
                    },
                    {
                      "id": "disabled-kit",
                      "name": "disabled-kit",
                      "display_name": "Disabled",
                      "installed": true,
                      "enabled": false,
                      "page": { "view": "disabled.html" }
                    },
                    {
                      "id": "uninstalled-kit",
                      "name": "uninstalled-kit",
                      "display_name": "Catalog Only",
                      "origin": "marketplace",
                      "source": {"id":"official","repository":"example/library"},
                      "installed": false,
                      "enabled": false,
                      "page": { "view": "cat.html" }
                    }
                  ]
                }
                """#)
            case ("POST", "/v1/plugins/github/connect"):
                return jsonResponse(for: request, body: #"{"auth_url":"https://oauth.invalid/github"}"#)
            case ("POST", "/v1/plugins/install"):
                let body = try JSONDecoder().decode([String: String].self, from: request.readBodyData())
                XCTAssertEqual(body, ["plugin_id": "uninstalled-kit", "source_id": "official"])
                return jsonResponse(for: request, body: #"""
                {"plugins":[{"name":"uninstalled-kit","display_name":"Catalog Only","installed":true,"enabled":true}]}
                """#)
            case ("GET", "/v1/plugins/tenders/page"):
                return jsonResponse(for: request, body: #"""
                {
                  "view": "<html><body>Tenders</body></html>",
                  "items": [
                    { "folder": "tender-a", "data": { "status": "open" }, "threads": [] }
                  ]
                }
                """#)
            case ("GET", "/v1/threads"):
                XCTAssertEqual(request.url?.query, "archived=false&limit=200&parent_id=bot_1&source_type=bot_worker")
                return jsonResponse(for: request, body: #"""
                {"threads":[
                    {"id":"thr_side_1","parent_thread_id":"bot_1","source_type":"bot_worker","title":"Audit PR #42","status":"starting","updated_at":"2026-12-01T11:00:00Z"},
                    {"id":"thr_side_2","parent_thread_id":"bot_1","source_type":"bot_worker","title":"Child Worker","status":"idle","updated_at":"2026-12-01T11:05:00Z"}
                ]}
                """#)
            default:
                return jsonResponse(for: request, status: 404, body: #"{"error":"not found"}"#)
            }
        }

        let repo = CloudSessionRepository(client: APIClient(baseURL: cloudBaseURL, token: "jwt", session: session))
        let plugins = try await repo.plugins()
        XCTAssertEqual(plugins.map(\.name), ["tenders", "disabled-kit", "uninstalled-kit"])
        XCTAssertEqual(plugins.filter(\.isActivePage).map(\.name), ["tenders"])
        try await repo.installPlugin(plugins[2])
        let workspace: any SessionRepository = repo
        guard case .oauth(let url) = try await workspace.connectPlugin("github", callbackPort: 49152) else { return XCTFail("Expected GitHub OAuth") }
        XCTAssertEqual(url.absoluteString, "https://oauth.invalid/github")

        let page = try await repo.pluginPage(name: "tenders")
        XCTAssertEqual(page.view, "<html><body>Tenders</body></html>")

        let sideChats = try await repo.botSideChats(botID: "bot_1")
        XCTAssertEqual(sideChats.map(\.id), ["thr_side_1", "thr_side_2"])
        XCTAssertEqual(sideChats[0].status, "running")
        XCTAssertEqual(sideChats[0].parentID, "bot_1")
        XCTAssertEqual(sideChats[1].status, "idle")
    }

    // MARK: - 4. Cloud Git Push & Create PR (Including Multi-Repo & Connect Fallback)

    func testCloudGitPushAndCreatePRWireRealEndpoints() async throws {
        let session = makeSession()
        var pushPayload: [String: Any]?
        var prPayload: [String: Any]?

        P0ParityURLProtocol.handler = { [self] request in
            switch (request.httpMethod ?? "GET", request.url?.path ?? "") {
            case ("POST", "/v1/threads/thr_git/repo/push"):
                pushPayload = try? JSONSerialization.jsonObject(with: request.readBodyData()) as? [String: Any]
                return jsonResponse(for: request, body: #"""
                {
                  "ok": true,
                  "repo": "acme/web",
                  "mount_dir": "web",
                  "branch": "feat/parity",
                  "head_sha": "abc1234"
                }
                """#)
            case ("POST", "/v1/threads/thr_git/repo/pr"):
                prPayload = try? JSONSerialization.jsonObject(with: request.readBodyData()) as? [String: Any]
                return jsonResponse(for: request, body: #"""
                {
                  "repo": "acme/web",
                  "mount_dir": "web",
                  "pr_number": 88,
                  "pr_url": "https://github.com/acme/web/pull/88",
                  "pr_state": "open"
                }
                """#)
            case ("GET", "/v1/threads/thr_git/repo"):
                return jsonResponse(for: request, body: #"""
                {
                  "sandbox_warm": true,
                  "repos": [
                    {
                      "repo": "acme/api",
                      "mount_dir": "api",
                      "branch": "feat/parity",
                      "base_branch": "main"
                    },
                    {
                      "repo": "acme/web",
                      "mount_dir": "web",
                      "branch": "feat/parity",
                      "base_branch": "main",
                      "pr_number": 88,
                      "pr_url": "https://github.com/acme/web/pull/88"
                    }
                  ]
                }
                """#)
            default:
                return jsonResponse(for: request, status: 404, body: #"{"error":"not found"}"#)
            }
        }

        var caps = HealthResponse.Capabilities()
        caps.gitDiff = true
        caps.github = true
        let repo = CloudSessionRepository(
            client: APIClient(baseURL: cloudBaseURL, token: "jwt", session: session),
            capabilities: caps
        )

        let info = try await repo.pushRepoBranch(sessionID: "thr_git", repo: "web", commitMessage: "Sync UI")
        XCTAssertEqual(pushPayload?["repo"] as? String, "web")
        XCTAssertEqual(pushPayload?["commit_message"] as? String, "Sync UI")
        XCTAssertEqual(info.repos?.last?.branch, "feat/parity")
        XCTAssertEqual(info.repos?.last?.prNumber, 88)
        XCTAssertEqual(info.repos?.count, 2)

        let pr = try await repo.createRepoPR(
            sessionID: "thr_git",
            request: CloudRepoPRRequest(repo: "web", title: "Cloud parity", draft: true)
        )
        XCTAssertEqual(prPayload?["repo"] as? String, "web")
        XCTAssertEqual(prPayload?["title"] as? String, "Cloud parity")
        XCTAssertEqual(prPayload?["draft"] as? Bool, true)
        XCTAssertEqual(pr.prNumber, 88)
        XCTAssertEqual(pr.destinationURL?.absoluteString, "https://github.com/acme/web/pull/88")
    }

    // MARK: - 5. Cloud Environments, Machines, GitHub Repos & Thread/Project Payloads

    func testCloudEnvironmentsMachinesGitHubReposAndThreadCreationPayloads() async throws {
        let session = makeSession()
        var return428ForGitHub = false
        var createThreadBodies: [[String: Any]] = []

        P0ParityURLProtocol.handler = { [self] request in
            switch (request.httpMethod ?? "GET", request.url?.path ?? "") {
            case ("GET", "/v1/environments"):
                return jsonResponse(for: request, body: #"""
                {
                  "environments": [
                    {
                      "id": "default",
                      "name": "Default environment",
                      "visibility": "org",
                      "repos": [],
                      "allows_repo_selection": true
                    },
                    {
                      "id": "env_priv",
                      "name": "Private Sandbox",
                      "visibility": "only_me",
                      "published_version": 2,
                      "repos": [{ "repo": "acme/mobile", "branch": "main" }],
                      "allows_repo_selection": false
                    },
                    {
                      "id": "env_org",
                      "name": "Org CI",
                      "visibility": "org",
                      "published_version": 5,
                      "repos": [],
                      "allows_repo_selection": true
                    }
                  ]
                }
                """#)
            case ("GET", "/v1/machines"):
                return jsonResponse(for: request, body: #"""
                {
                  "machines": [
                    {
                      "device_id": "mac_1",
                      "display_name": "Studio Mac",
                      "platform": "darwin",
                      "online": true,
                      "folder_grants": [
                        { "id": "grant_repo", "root_path": "/work/jaz", "mode": "rw", "label": "jaz" }
                      ]
                    }
                  ]
                }
                """#)
            case ("GET", "/v1/github/repos"):
                if return428ForGitHub {
                    return jsonResponse(for: request, status: 428, body: #"""
                    {
                      "error": "GitHub authorization expired; reconnect required",
                      "repos": [],
                      "user_linked": false,
                      "connect_required": true,
                      "connect_link": "jaz://plugin/github/connect"
                    }
                    """#)
                }
                return jsonResponse(for: request, body: #"""
                {
                  "repos": [
                    {
                      "installation_id": 10,
                      "scope": "org",
                      "repo_id": 4294967297,
                      "full_name": "acme/jaz-ios",
                      "default_branch": "main",
                      "private": true,
                      "archived": false
                    }
                  ],
                  "user_linked": true,
                  "connect_required": false
                }
                """#)
            case ("POST", "/v1/threads"):
                if let body = try? JSONSerialization.jsonObject(with: request.readBodyData()) as? [String: Any] {
                    createThreadBodies.append(body)
                }
                return jsonResponse(for: request, status: 201, body: #"""
                {
                  "id": "thr_created",
                  "title": "New Cloud Chat",
                  "status": "idle",
                  "updated_at": "2026-12-01T12:00:00Z"
                }
                """#)
            default:
                return jsonResponse(for: request, status: 404, body: #"{"error":"not found"}"#)
            }
        }

        let repo = CloudSessionRepository(client: APIClient(baseURL: cloudBaseURL, token: "jwt", session: session))
        let envs = try await repo.listEnvironments()
        XCTAssertEqual(envs.map(\.id), ["default", "env_priv", "env_org"])
        XCTAssertTrue(envs[1].fits(projectVisibility: .private, projectID: "spc_1"))
        XCTAssertFalse(envs[1].fits(projectVisibility: .team, projectID: "spc_1"))
        let team = JazProject(id: "spc_1", name: "Team", visibility: "team")
        let thread = ResolvedThreadEnvironment.resolve(environments: envs, chosenID: "env_priv", project: team)
        XCTAssertEqual(thread.requestID, "env_priv")
        XCTAssertTrue(envs[2].fits(projectVisibility: .team, projectID: "spc_1"))
        let scoped = CloudEnvironment(id: "scoped", name: "Project", visibility: .space, spaceID: team.id, publishedVersion: 1)
        XCTAssertTrue(scoped.selectableForThread(in: team.id))
        XCTAssertFalse(scoped.selectableForThread(in: "spc_other"))

        let machines = try await repo.listMachines()
        XCTAssertEqual(machines.count, 1)
        XCTAssertEqual(machines[0].deviceID, "mac_1")
        XCTAssertEqual(machines[0].folderGrants.first?.id, "grant_repo")

        let gh = try await repo.listGitHubRepos()
        XCTAssertTrue(gh.userLinked)
        XCTAssertFalse(gh.connectRequired)
        XCTAssertEqual(gh.repos.map(\.fullName), ["acme/jaz-ios"])

        return428ForGitHub = true
        let ghReconnect = try await repo.listGitHubRepos()
        XCTAssertTrue(ghReconnect.connectRequired)
        XCTAssertFalse(ghReconnect.userLinked)
        XCTAssertTrue(ghReconnect.repos.isEmpty)

        let configuration = NewChatConfiguration(initialProjectPath: nil)
        configuration.selectedEnvironmentID = "env_org"
        configuration.selectedGitRepos = gh.repos.map {
            ProjectGitRepo(repo: $0.fullName, repoID: $0.repoID, baseBranch: $0.defaultBranch, mountDir: nil)
        }
        let environment = configuration.resolvedEnvironment(in: envs, project: nil)
        let cloudReq = CreateThread(
            title: "Build Feature",
            agent: "codex",
            environmentID: environment.requestID,
            gitRepos: configuration.gitRepoInputs(for: environment)
        )
        _ = try await repo.createSession(cloudReq)
        let firstBody = try XCTUnwrap(createThreadBodies.first)
        XCTAssertEqual(firstBody["environment_id"] as? String, "env_org")
        XCTAssertNil(firstBody["executor_target"])
        XCTAssertNil(firstBody["device_grant_id"])
        let encodedRepos = try XCTUnwrap(firstBody["git_repos"] as? [[String: Any]])
        XCTAssertEqual(encodedRepos.first?["repo"] as? String, "acme/jaz-ios")
        XCTAssertEqual(encodedRepos.first?["repo_id"] as? Int64, 4294967297)
        XCTAssertEqual(encodedRepos.first?["base_branch"] as? String, "main")

        let machineReq = CreateThread(
            title: "Run Locally",
            agent: "claude",
            spaceID: "spc_shared",
            executorTarget: "device:mac_1",
            deviceGrantID: "grant_repo"
        )
        _ = try await repo.createSession(machineReq)
        let secondBody = try XCTUnwrap(createThreadBodies.last)
        XCTAssertEqual(secondBody["executor_target"] as? String, "device:mac_1")
        XCTAssertEqual(secondBody["device_grant_id"] as? String, "grant_repo")
        XCTAssertEqual(secondBody["space_id"] as? String, "spc_shared")
        XCTAssertNil(secondBody["personal_sources_enabled"])

        // ProjectPatchRequest encodes default_environment_id and repos.
        let patch = ProjectPatchRequest(
            name: "Core",
            defaultEnvironmentID: "env_org",
            repos: [ProjectGitRepo(repo: "acme/jaz-ios", baseBranch: "main", mountDir: "jaz-ios")]
        )
        let patchData = try JSONEncoder().encode(patch)
        let patchJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: patchData) as? [String: Any])
        XCTAssertEqual(patchJSON["default_environment_id"] as? String, "env_org")
        XCTAssertNil(patchJSON["default_git_repos"])
        let patchRepos = try XCTUnwrap(patchJSON["repos"] as? [[String: Any]])
        XCTAssertEqual(patchRepos.first?["repo"] as? String, "acme/jaz-ios")
        XCTAssertEqual(patchRepos.first?["mount_dir"] as? String, "jaz-ios")
    }

    // MARK: - 6. Wave 3A Project Repos & Owner-Private Local Folders Parity

    func testWave3AProjectReposAndOwnerPrivateLocalFoldersParity() throws {
        let ownerOverviewJSON = #"""
        {
          "project": {
            "id": "spc_w3a",
            "name": "Wave 3A",
            "visibility": "selected",
            "repos": [
              { "repo": "acme/api", "base_branch": "main", "mount_dir": "api" },
              { "repo": "acme/web", "base_branch": "develop", "mount_dir": "frontend" }
            ],
            "local_folders": [
              {
                "id": "fld_1",
                "device_id": "mac_studio",
                "path": "/Users/dev/work/api",
                "label": "api",
                "is_default": true,
                "worktree_mode": "lazy",
                "repo_slug": "acme/api"
              },
              {
                "id": "fld_2",
                "device_id": "mac_studio",
                "path": "/Users/dev/work/docs",
                "label": "",
                "is_default": false,
                "worktree_mode": "off"
              }
            ]
          },
          "counts": {
            "total_threads": 0,
            "working_threads": 0,
            "needs_attention": 0,
            "ready_for_review": 0,
            "routines": 0,
            "active_routines": 0,
            "artifacts": 0
          },
          "threads": [],
          "routines": [],
          "artifacts": []
        }
        """#

        let ownerOverview = try JSONDecoder().decode(ProjectOverview.self, from: Data(ownerOverviewJSON.utf8))
        XCTAssertEqual(ownerOverview.project.effectiveRepos.map(\.repo), ["acme/api", "acme/web"])
        XCTAssertEqual(ownerOverview.project.effectiveRepos[1].mountDir, "frontend")
        XCTAssertEqual(ownerOverview.project.effectiveLocalFolders.count, 2)
        XCTAssertEqual(ownerOverview.project.effectiveLocalFolders[0].id, "fld_1")
        XCTAssertEqual(ownerOverview.project.effectiveLocalFolders[0].deviceID, "mac_studio")
        XCTAssertEqual(ownerOverview.project.effectiveLocalFolders[0].path, "/Users/dev/work/api")
        XCTAssertTrue(ownerOverview.project.effectiveLocalFolders[0].isDefault)
        XCTAssertEqual(ownerOverview.project.effectiveLocalFolders[0].worktreeBadge, "Worktree: lazy")
        XCTAssertEqual(ownerOverview.project.effectiveLocalFolders[0].repoSlug, "acme/api")
        XCTAssertEqual(ownerOverview.project.effectiveLocalFolders[1].displayLabel, "docs")
        XCTAssertNil(ownerOverview.project.effectiveLocalFolders[1].worktreeBadge)

        // Non-owner receives empty/omitted local_folders while keeping repos.
        let memberProjectJSON = #"""
        {
          "id": "spc_w3a",
          "name": "Wave 3A",
          "visibility": "selected",
          "role": "member",
          "repos": [
            { "repo": "acme/api", "base_branch": "main", "mount_dir": "api" }
          ]
        }
        """#
        let memberProject = try JSONDecoder().decode(JazProject.self, from: Data(memberProjectJSON.utf8))
        XCTAssertEqual(memberProject.effectiveRepos.map(\.repo), ["acme/api"])
        XCTAssertTrue(memberProject.effectiveLocalFolders.isEmpty)
    }
}

private final class P0ParityURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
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

private extension URLRequest {
    func readBodyData() -> Data {
        if let httpBody { return httpBody }
        guard let stream = httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }
}
