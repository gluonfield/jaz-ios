import XCTest
@testable import jaz

@MainActor
final class NewChatLaunchTests: XCTestCase {
    private var connection: ConnectionStore!
    private var store: SessionStore!
    private var transport: URLSession!
    private var server: NewChatTestServer!
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() async throws {
        suite = "NewChatLaunchTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NewChatTestURLProtocol.self]
        transport = URLSession(configuration: configuration)
        server = NewChatTestServer()
        NewChatTestURLProtocol.handler = { [server] request in
            try await server!.respond(to: request)
        }
        connection = ConnectionStore(
            settings: BackendSettings(defaults: defaults),
            session: transport
        )
        let target = "https://\(UUID().uuidString.lowercased()).newchat.invalid"
        let error = await connection.connect(rawURL: target + "?key=test-root")
        XCTAssertNil(error)
        store = SessionStore(connection: connection, cache: InMemoryThreadCache())
    }

    override func tearDown() async throws {
        server.creationGate?.release()
        server.queueGate?.release()
        server.settingsGate?.release()
        server.projectsGate?.release()
        server.startFolderGate?.release()
        store.reset()
        connection.signOut()
        transport.invalidateAndCancel()
        NewChatTestURLProtocol.handler = nil
        defaults.removePersistentDomain(forName: suite)
    }

    func testImageUploadWithoutURIQueuesReturnedAttachmentID() async throws {
        let image = try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAAEElEQVR4nGL6z8AACAAA//8DCQECWLbVUAAAAABJRU5ErkJggg=="
        ))
        var submission = messageSubmission()
        submission.attachments = [
            AttachmentUpload(name: "pixel.png", mimeType: "image/png", size: image.count, data: image)
        ]
        let launch = NewChatLaunch(submission: submission, route: .newChat(projectPath: nil))

        let failure = await launch.perform(store: store)

        XCTAssertNil(failure)
        XCTAssertEqual(server.creations.first?["title"] as? String, "Expanded first message")
        XCTAssertEqual(server.uploadTargets, ["created-1"])
        let body = try XCTUnwrap(server.uploadBodies.first)
        XCTAssertNotNil(body.range(of: image), "The multipart request must contain the original image bytes")
        XCTAssertNotNil(body.range(of: Data("name=\"file\"; filename=\"pixel.png\"".utf8)))
        XCTAssertEqual(server.queueTargets, ["created-1"])
        XCTAssertEqual(
            server.queuedMessages.last?["attachment_ids"] as? [String],
            ["e21120e60a77f43bf28eb28e1f2e75b1"]
        )
        XCTAssertEqual(server.queuedMessages.last?["text"] as? String, "Expanded first message")
    }

    func testFailedMetadataLoadPreservesRequestedProjectUntilSuccessfulSnapshot() async {
        let preferences = AppPreferences(defaults: defaults)
        preferences.lastProjectPath = "/remembered"
        let configuration = NewChatConfiguration(initialProjectPath: "/requested")
        server.projectsStatus = 503
        await store.loadMetadata()
        XCTAssertNotNil(store.agentSettings, "A projects failure must not discard successful agent settings")
        XCTAssertFalse(store.hasLoadedProjects)
        XCTAssertNotNil(store.metadataError)
        reconcile(configuration, preferences: preferences)
        XCTAssertEqual(configuration.selectedProjectPath, "/requested")

        server.projectsStatus = 200
        await store.loadMetadata()
        reconcile(configuration, preferences: preferences)
        XCTAssertEqual(configuration.selectedProject?.path, "/requested")
        XCTAssertEqual(configuration.selectedAgent, "codex")

        configuration.selectedProjectPath = "/remembered"
        server.projectsStatus = 503
        await store.loadMetadata()
        reconcile(configuration, preferences: preferences)
        XCTAssertEqual(configuration.selectedProjectPath, "/remembered")

        server.projectsStatus = 200
        server.projects = []
        await store.loadMetadata()
        reconcile(configuration, preferences: preferences)
        XCTAssertEqual(configuration.selectedProjectPath, "", "A successful empty snapshot is authoritative")
    }

    func testAgentsPublishWhileProjectsWaitAndConcurrentRefreshesShareRequests() async throws {
        let gate = NewChatTestGate()
        server.projectsGate = gate
        let firstLoad = Task { await store.loadMetadata() }
        try await waitUntil { gate.started && self.store.agentSettings != nil }
        XCTAssertTrue(store.isLoadingMetadata)
        XCTAssertFalse(store.hasLoadedProjects)
        let preferences = AppPreferences(defaults: defaults)
        let configuration = NewChatConfiguration(initialProjectPath: "/requested")
        reconcile(configuration, preferences: preferences)
        XCTAssertEqual(configuration.selectedAgent, "codex")
        XCTAssertEqual(configuration.selectedProjectPath, "/requested")
        XCTAssertTrue(configuration.projectLaunchBlocked)

        let secondLoad = Task { await store.loadMetadata() }
        for _ in 0..<20 {
            await Task.yield()
        }
        gate.release()
        await firstLoad.value
        await secondLoad.value
        XCTAssertEqual(server.settingsRequests, 1)
        XCTAssertEqual(server.projectsRequests, 1)
        reconcile(configuration, preferences: preferences)
        XCTAssertEqual(configuration.selectedProject?.path, "/requested")
        XCTAssertFalse(configuration.projectLaunchBlocked)
        XCTAssertFalse(store.isLoadingMetadata)
    }

    func testProjectsPublishWhileAgentSettingsWait() async throws {
        let gate = NewChatTestGate()
        server.settingsGate = gate
        let load = Task { await store.loadMetadata() }
        try await waitUntil { gate.started && self.store.hasLoadedProjects }
        XCTAssertNil(store.agentSettings)
        let configuration = NewChatConfiguration(initialProjectPath: "/requested")
        reconcile(configuration, preferences: AppPreferences(defaults: defaults))
        XCTAssertEqual(configuration.selectedProject?.path, "/requested")
        XCTAssertFalse(configuration.hasAgent)
        gate.release()
        await load.value
        XCTAssertNotNil(store.agentSettings)
    }

    func testCachedSelectionsAreReadyWhileRefreshWaitsAndFailuresKeepThem() async throws {
        await store.loadMetadata()
        let preferences = AppPreferences(defaults: defaults)
        preferences.lastProjectPath = "/remembered"
        let gate = NewChatTestGate()
        server.settingsGate = gate
        server.projectsStatus = 503
        let refresh = Task { await store.loadMetadata() }
        try await waitUntil { gate.started }

        let configuration = NewChatConfiguration(initialProjectPath: nil)
        reconcile(configuration, preferences: preferences)
        XCTAssertEqual(configuration.selectedAgent, "codex")
        XCTAssertEqual(configuration.selectedProject?.path, "/remembered")
        XCTAssertFalse(configuration.projectLaunchBlocked)
        gate.release()
        await refresh.value
        reconcile(configuration, preferences: preferences)
        XCTAssertEqual(configuration.selectedProject?.path, "/remembered")
        XCTAssertNotNil(store.metadataError)
    }

    func testExplicitNoProjectBeforeFirstSnapshotSurvivesFailureAndRememberedProject() async throws {
        let preferences = AppPreferences(defaults: defaults)
        preferences.lastProjectPath = "/remembered"
        let configuration = NewChatConfiguration(initialProjectPath: "/requested")
        let gate = NewChatTestGate()
        server.projectsGate = gate
        server.projectsStatus = 503
        let load = Task { await store.loadMetadata() }
        try await waitUntil { gate.started && self.store.agentSettings != nil }
        reconcile(configuration, preferences: preferences)
        XCTAssertTrue(configuration.projectLaunchBlocked)

        configuration.selectProject("", projects: store.projects)
        XCTAssertEqual(configuration.selectedProjectPath, "")
        XCTAssertNil(configuration.selectedProject)
        XCTAssertFalse(configuration.projectLaunchBlocked)
        gate.release()
        await load.value
        reconcile(configuration, preferences: preferences)
        XCTAssertFalse(configuration.projectLaunchBlocked)
        XCTAssertNil(configuration.selectedProject)

        server.projectsStatus = 200
        await store.loadMetadata()
        reconcile(configuration, preferences: preferences)
        XCTAssertEqual(configuration.selectedProjectPath, "")
        XCTAssertNil(configuration.selectedProject, "An explicit No Project choice supersedes requested and remembered projects")
    }

    func testSettingsFailureStillPublishesProjectsAndResetDiscardsPendingResults() async throws {
        server.settingsStatus = 503
        await store.loadMetadata()
        XCTAssertNil(store.agentSettings)
        XCTAssertTrue(store.hasLoadedProjects)
        XCTAssertEqual(store.projects.count, 2)
        XCTAssertNotNil(store.metadataError)

        server.settingsStatus = 200
        let settingsGate = NewChatTestGate()
        let projectsGate = NewChatTestGate()
        server.settingsGate = settingsGate
        server.projectsGate = projectsGate
        let load = Task { await store.loadMetadata() }
        try await waitUntil { settingsGate.started && projectsGate.started }
        store.reset()
        settingsGate.release()
        projectsGate.release()
        await load.value
        XCTAssertNil(store.agentSettings)
        XCTAssertTrue(store.projects.isEmpty)
        XCTAssertFalse(store.hasLoadedProjects)
        XCTAssertFalse(store.isLoadingMetadata)
        XCTAssertNil(store.metadataError)
    }

    func testDefaultReasoningSelectionRemainsAnOverrideSeparateFromResolvedLabel() async {
        await store.loadMetadata()
        let configuration = NewChatConfiguration(initialProjectPath: nil)
        reconcile(configuration, preferences: AppPreferences(defaults: defaults))
        configuration.selectedReasoningEffort = "low"
        XCTAssertEqual(configuration.reasoningEffortToSend, "low")
        configuration.selectedReasoningEffort = ""
        XCTAssertEqual(configuration.selectedReasoningEffort, "")
        XCTAssertEqual(configuration.effectiveReasoningEffort, "high")
        XCTAssertEqual(configuration.reasoningEffortToSend, "")
    }

    func testModelSwitchEffortDisplayMatchesSessionCreationOverride() async throws {
        await store.loadMetadata()
        let configuration = NewChatConfiguration(initialProjectPath: nil)
        reconcile(configuration, preferences: AppPreferences(defaults: defaults))

        configuration.selectedModel = "compatible-model"
        configuration.normalizeReasoningEffort()
        XCTAssertEqual(configuration.reasoningEffortLabel, "High")
        _ = try await store.prepareSessionCreation(
            agent: configuration.selectedAgent,
            project: nil,
            model: configuration.selectedModel,
            reasoningEffort: configuration.reasoningEffortToSend
        )()
        XCTAssertEqual(server.creations.last?["model"] as? String, "compatible-model")
        XCTAssertNil(server.creations.last?["reasoning_effort"])

        configuration.selectedModel = "restricted-model"
        configuration.normalizeReasoningEffort()
        XCTAssertEqual(configuration.reasoningEffortLabel, "Extra high")
        _ = try await store.prepareSessionCreation(
            agent: configuration.selectedAgent,
            project: nil,
            model: configuration.selectedModel,
            reasoningEffort: configuration.reasoningEffortToSend
        )()
        XCTAssertEqual(server.creations.last?["model"] as? String, "restricted-model")
        XCTAssertEqual(server.creations.last?["reasoning_effort"] as? String, "xhigh")
    }

    func testMixedOwnerProjectKeepsDefaultsInheritedUntilSelectionChanges() async throws {
        let rows = (0..<10).map { index in
            ["repo": "\(index < 4 ? "first" : "second")/lib\(index)", "mount_dir": "src\(index)", "base_branch": "main"]
        }
        let json = try JSONSerialization.data(withJSONObject: ["id": "p", "name": "Demo", "repos": rows])
        let project = try JSONDecoder().decode(JazProject.self, from: json)
        let configuration = NewChatConfiguration(initialProjectPath: nil, initialSpaceID: "p")
        let environment = configuration.resolvedEnvironment(in: [], project: project)
        func createChat() async throws -> [String: Any] {
            _ = try await store.prepareSessionCreation(
                agent: "codex",
                project: nil,
                spaceID: project.id,
                gitRepos: configuration.gitRepoInputs(for: environment)
            )()
            return try XCTUnwrap(server.creations.last)
        }
        configuration.applyProjectExecutionDefaults(for: project, environments: [])
        XCTAssertEqual(configuration.selectedGitRepos.map(\.repo), rows.compactMap { $0["repo"] })
        let inherited = try await createChat()
        XCTAssertNil(inherited["git_repos"])
        configuration.selectedGitRepos = [ProjectGitRepo(repo: "second/lib6", baseBranch: "topic", mountDir: "src6")]
        let edited = try await createChat()
        let selected = try XCTUnwrap(edited["git_repos"] as? [[String: String]])
        XCTAssertEqual(selected, [["repo": "second/lib6", "base_branch": "topic", "mount_dir": "src6"]])
        configuration.selectedGitRepos = []
        // A refresh can temporarily omit the selected project.
        configuration.applyProjectExecutionDefaults(for: nil, environments: [])
        configuration.applyProjectExecutionDefaults(for: project, environments: [])
        let cleared = try await createChat()
        XCTAssertEqual((cleared["git_repos"] as? [Any])?.count, 0)
        configuration.selectedSpaceID = nil
        configuration.applyProjectExecutionDefaults(for: nil, environments: [])
        configuration.selectedSpaceID = project.id
        configuration.applyProjectExecutionDefaults(for: project, environments: [])
        XCTAssertNil(configuration.gitRepoInputs(for: environment))
        XCTAssertEqual(configuration.selectedGitRepos.count, 10)
        let encoded = try JSONEncoder().encode(ProjectPatchRequest(repos: project.effectiveRepos))
        let patch = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: [[String: String]]])
        XCTAssertEqual(patch, ["repos": rows])
        let pinned = try JSONDecoder().decode(JazProject.self, from: Data(#"{"id":"p","name":"Demo","repos":[{"repo":"first/lib0","repo_id":4294967297}]}"#.utf8))
        let create = try JSONEncoder().encode(ProjectCreateRequest(name: "Copy", repos: pinned.effectiveRepos))
        let request = try XCTUnwrap(JSONSerialization.jsonObject(with: create) as? [String: Any])
        let bindings = try XCTUnwrap(request["repos"] as? [[String: Any]])
        XCTAssertEqual(bindings.first?["repo_id"] as? Int64, 4294967297)
    }

    func testCanonicalLocalProjectWorktreeOverrideReachesSessionCreation() async throws {
        let projectID = "prj_0000000000000001"
        let repository = try XCTUnwrap(connection.repository)
        let target = NewChatWorktree.Target(repository: repository, projectID: projectID)
        let worktree = NewChatWorktree()
        await worktree.load(target)
        XCTAssertEqual(worktree.choice(for: target)?.isOn, true)

        var submission = messageSubmission()
        submission.spaceID = projectID
        // Local's CreateRequest.Worktree is *bool. Project placement inherits
        // the starting folder default only when that pointer is nil.
        for choice: Bool? in [nil, false, true] {
            if let choice {
                worktree.set(choice, for: target)
                XCTAssertEqual(worktree.choice(for: target)?.isOn, choice)
            }
            submission.worktree = worktree.choice(for: target)?.override
            let launch = NewChatLaunch(submission: submission, route: nil)
            let failure = await launch.perform(store: store)
            XCTAssertNil(failure)
            let creation = try XCTUnwrap(server.creations.last)
            XCTAssertEqual(creation["space_id"] as? String, projectID)
            XCTAssertNil(creation["directory"])
            if let choice {
                XCTAssertEqual(creation["worktree"] as? Bool, choice)
            } else {
                XCTAssertNil(creation["worktree"])
            }
        }
        XCTAssertEqual(server.creations.count, 3)
    }

    func testLateStartingFolderCannotReplaceTheSelectedProjectsOverride() async throws {
        let repository = try XCTUnwrap(connection.repository)
        let first = NewChatWorktree.Target(repository: repository, projectID: "prj_0000000000000001")
        let second = NewChatWorktree.Target(repository: repository, projectID: "prj_0000000000000002")
        let worktree = NewChatWorktree()
        let gate = NewChatTestGate()
        server.startFolderGate = gate
        let pending = Task { await worktree.load(first) }
        try await waitUntil { gate.started }

        await worktree.load(second)
        XCTAssertEqual(worktree.choice(for: second)?.isOn, false)
        worktree.set(true, for: second)
        gate.release()
        await pending.value

        XCTAssertNil(worktree.choice(for: first))
        XCTAssertEqual(worktree.choice(for: second)?.override, true)
    }

    func testLegacyGitFolderKeepsItsChoiceUntilLeavingGitFolders() async throws {
        let repository = try XCTUnwrap(connection.repository)
        let legacy = NewChatWorktree.Target(repository: repository, projectID: nil)
        let worktree = NewChatWorktree()
        await worktree.load(legacy)
        XCTAssertEqual(worktree.choice(for: legacy)?.override, false)
        worktree.set(true, for: legacy)

        await worktree.load(legacy)
        XCTAssertEqual(worktree.choice(for: legacy)?.override, true)
        await worktree.load(nil)
        XCTAssertNil(worktree.choice(for: legacy))
        await worktree.load(legacy)
        XCTAssertEqual(worktree.choice(for: legacy)?.override, false)
    }

    func testLocalStartFolderDecodesOffNonGitAndMissingFolders() async throws {
        let api = try XCTUnwrap(connection.repository).projectsAPI
        let off = try await api.startFolder(projectID: "prj_0000000000000002")
        XCTAssertEqual(off?.defaultWorktree, false)
        let nonGit = try await api.startFolder(projectID: "prj_0000000000000003")
        XCTAssertEqual(nonGit?.path, "/plain")
        XCTAssertNil(nonGit?.defaultWorktree)
        let missing = try await api.startFolder(projectID: "prj_0000000000000004")
        XCTAssertNil(missing)
    }

    func testQueueFailureRetryKeepsCreatedSessionAndCapturedMessage() async throws {
        let submission = messageSubmission()
        let launch = NewChatLaunch(submission: submission, route: .newChat(projectPath: nil))
        server.queueStatus = 500
        let failure = await launch.perform(store: store)
        XCTAssertNotNil(failure)
        XCTAssertEqual(launch.sessionID, "created-1")
        XCTAssertEqual(server.creations.count, 1)
        server.queueStatus = 200
        let retryFailure = await launch.perform(store: store)
        XCTAssertNil(retryFailure)
        XCTAssertEqual(server.creations.count, 1)
        XCTAssertEqual(server.queueTargets, ["created-1", "created-1"])
        XCTAssertEqual(server.queuedMessages.last?["text"] as? String, "Expanded first message")
        XCTAssertEqual(server.queuedMessages.last?["plan_requested"] as? Bool, true)
        XCTAssertEqual(server.creations.first?["reasoning_effort"] as? String, "low")
    }

    func testSharedPhotosAreRetiredOnlyForTheAcceptedSubmission() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let image = try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAAEElEQVR4nGL6z8AACAAA//8DCQECWLbVUAAAAABJRU5ErkJggg=="
        ))
        let draft = SharedPhotoDraft()
        let sentBatch = try await stageSharedPhoto(image, in: root, draft: draft)
        var submission = messageSubmission()
        submission.attachments = draft.uploads
        XCTAssertEqual(submission.attachments.count, 1)
        let sentIDs = Set(submission.attachments.map(\.id))
        let launch = NewChatLaunch(submission: submission, route: .newChat(projectPath: nil)) {
            XCTAssertNil(draft.remove(sentIDs))
        }

        server.queueStatus = 500
        let failure = await launch.perform(store: store)
        XCTAssertNotNil(failure)
        XCTAssertEqual(try SharedPhotoInbox.batches(in: root), [sentBatch])

        let laterBatch = try await stageSharedPhoto(image, in: root, draft: draft)
        server.queueStatus = 200
        let retryFailure = await launch.perform(store: store)
        XCTAssertNil(retryFailure)
        XCTAssertEqual(server.uploadTargets, ["created-1"])
        XCTAssertEqual(server.queuedMessages.first?["attachment_ids"] as? [String], server.queuedMessages.last?["attachment_ids"] as? [String])
        XCTAssertEqual(try SharedPhotoInbox.batches(in: root), [laterBatch])
        XCTAssertEqual(draft.uploads.count, 1)
    }

    func testQueueReceiptSurvivesWorkspaceChangeWithoutShowingOldThread() async throws {
        let gate = NewChatTestGate()
        server.queueGate = gate
        var accepted = false
        let launch = NewChatLaunch(submission: messageSubmission(), route: .newChat(projectPath: nil)) {
            accepted = true
        }
        let request = Task { await launch.perform(store: store) }
        try await waitUntil { gate.started }
        connection.signOut()
        gate.release()

        let failure = await request.value
        XCTAssertNotNil(failure)
        XCTAssertTrue(accepted)
        XCTAssertNil(store.initialTurn(for: "created-1"))
    }

    func testChangedSubmissionCreatesNewSessionWithoutRetargetingFailedLaunch() async {
        let original = messageSubmission()
        let first = NewChatLaunch(submission: original, route: .newChat(projectPath: nil))
        server.queueStatus = 500
        _ = await first.perform(store: store)
        var changed = original
        changed.model = "different-model"
        changed.prompt = "A different message"
        changed.intent = .message("A different message")
        XCTAssertNotEqual(changed, first.submission)
        first.abandon()
        let second = NewChatLaunch(submission: changed, route: .newChat(projectPath: nil))
        server.queueStatus = 200
        let failure = await second.perform(store: store)
        XCTAssertNil(failure)
        XCTAssertEqual(server.creations.count, 2)
        XCTAssertEqual(server.queueTargets, ["created-1", "created-2"])
        XCTAssertEqual(first.submission, original)
    }

    func testLeavingAndReturningToNewChatCannotRevivePendingLaunch() async throws {
        let navigation = NavigationStore()
        navigation.showNewChat(projectPath: "/requested")
        let launch = NewChatLaunch(submission: messageSubmission(), route: navigation.route)
        let gate = NewChatTestGate()
        server.creationGate = gate
        let request = Task { await launch.perform(store: store) }
        for _ in 0..<200 {
            if gate.started {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(gate.started)
        navigation.showFeed()
        XCTAssertFalse(launch.owns(route: navigation.route))
        launch.abandon()
        navigation.showNewChat(projectPath: "/requested")
        XCTAssertFalse(launch.owns(route: navigation.route))
        gate.release()
        _ = await request.value
        XCTAssertTrue(server.queueTargets.isEmpty, "An abandoned creation must not advance to message submission")
        XCTAssertEqual(navigation.route, .newChat(projectPath: "/requested"))
    }

    func testStartedThreadShowsItsFirstMessageUntilTheBackendRecordsIt() async throws {
        let launch = NewChatLaunch(submission: messageSubmission(), route: .newChat(projectPath: nil))

        let failure = await launch.perform(store: store)

        XCTAssertNil(failure)
        let turn = try XCTUnwrap(store.initialTurn(for: "created-1"))
        XCTAssertEqual(turn.user, "Expanded first message")
        XCTAssertEqual(turn.at, launch.startedAt)
        let detail = try XCTUnwrap(store.details["created-1"], "The thread is loaded before it opens")
        XCTAssertEqual(detail.session.status, "running", "The backend claims an idle thread's prompt within the queue request")
        XCTAssertEqual(detail.acpState, "starting")
        XCTAssertTrue(store.queuedMessages(for: "created-1").isEmpty, "The claimed prompt must not show as queued")
        let shown = try XCTUnwrap(LiveTurnReconciler.reconcile(
            messages: detail.messages,
            sends: [turn]
        ).sentUsers.first)

        // The agent has started and the backend recorded its own copy.
        server.messagesState = .recorded
        await store.loadThread(id: "created-1")

        let settled = try XCTUnwrap(store.initialTurn(for: "created-1"))
        XCTAssertFalse(settled.isShown)
        let recorded = try XCTUnwrap(store.details["created-1"]?.messages.first)
        let presented = try XCTUnwrap(LiveTurnReconciler.reconcile(
            messages: [recorded], sends: [settled]
        ).sentUsers.first)
        XCTAssertEqual(TimelineItem.message(presented).id, TimelineItem.message(shown).id)
        XCTAssertEqual(recorded.content, shown.content)
    }

    func testFirstMessageStaysInTranscriptAcrossAnIdleQueueSnapshot() async throws {
        let launch = NewChatLaunch(submission: messageSubmission(), route: .newChat(projectPath: nil))
        let failure = await launch.perform(store: store)
        XCTAssertNil(failure)
        XCTAssertEqual(store.initialTurn(for: "created-1")?.isShown, true)

        server.messagesState = .restoredToQueue
        await store.loadThread(id: "created-1")

        XCTAssertEqual(store.initialTurn(for: "created-1")?.isShown, true)
        XCTAssertTrue(store.queuedMessages(for: "created-1").isEmpty)

        var detail = try XCTUnwrap(store.details["created-1"])
        detail.messages = [ChatMessage(
            seq: 2, role: "user", content: "Expanded first message", createdAt: detail.session.updatedAt,
            clientMessageID: UUID().uuidString
        )]
        store.setDetail(detail, for: "created-1")
        XCTAssertEqual(store.initialTurn(for: "created-1")?.isShown, true)
    }

    func testVoiceLaunchCreatesConfiguredSessionWithoutQueueingAnEmptyMessage() async {
        var submission = messageSubmission()
        submission.intent = .voice
        submission.prompt = ""
        let launch = NewChatLaunch(submission: submission, route: .newChat(projectPath: nil))
        let failure = await launch.perform(store: store)
        XCTAssertNil(failure)
        XCTAssertTrue(launch.submission.voice)
        XCTAssertEqual(launch.sessionID, "created-1")
        XCTAssertTrue(server.queueTargets.isEmpty)
        XCTAssertEqual(server.creations.first?["model"] as? String, "selected-model")
        XCTAssertNil(server.creations.first?["title"])
    }

    private func stageSharedPhoto(_ image: Data, in root: URL, draft: SharedPhotoDraft) async throws -> URL {
        let staging = try SharedPhotoInbox.begin(in: root)
        try image.write(to: staging.appending(path: "0.image"))
        try SharedPhotoInbox.publish(staging, in: root)
        try draft.refresh(in: root)
        let batch = try XCTUnwrap(draft.nextBatch)
        let failure = await draft.load(batch)
        XCTAssertNil(failure)
        return batch
    }

    private func reconcile(_ configuration: NewChatConfiguration, preferences: AppPreferences) {
        configuration.reconcile(
            settings: store.agentSettings,
            projects: store.hasLoadedProjects ? store.projects : nil,
            preferences: preferences
        )
    }

    private func waitUntil(_ predicate: () -> Bool) async throws {
        for _ in 0..<200 {
            if predicate() {
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Metadata request did not reach the expected state")
    }

    private func messageSubmission() -> NewChatSubmission {
        NewChatSubmission(
            agent: "codex", project: nil, worktree: false, model: "selected-model", reasoningEffort: "low",
            prompt: "First message", mentionTokens: [:], attachments: [], planRequested: true,
            intent: .message("Expanded first message")
        )
    }
}

@MainActor
private final class NewChatTestServer {
    var settingsStatus = 200
    var projectsStatus = 200
    var settingsRequests = 0
    var projectsRequests = 0
    var settingsGate: NewChatTestGate?
    var projectsGate: NewChatTestGate?
    var startFolderGate: NewChatTestGate?
    var projects = [Project(name: "Requested", path: "/requested", git: true), Project(name: "Remembered", path: "/remembered", git: false)]
    var queueStatus = 200
    var queueGate: NewChatTestGate?
    var creationGate: NewChatTestGate?
    var creations: [[String: Any]] = []
    var uploadTargets: [String] = []
    var uploadBodies: [Data] = []
    var queueTargets: [String] = []
    var queuedMessages: [[String: Any]] = []
    var messagesState = MessagesState.claimed

    enum MessagesState {
        /// The agent is starting: running, nothing recorded yet.
        case claimed
        /// The agent accepted the prompt and the backend recorded it.
        case recorded
        /// The agent failed to start and the prompt went back to the queue.
        case restoredToQueue
    }

    func respond(to request: URLRequest) async throws -> (Int, Data) {
        let path = request.url!.path
        switch path {
        case "/.well-known/jaz-server":
            return json(#"{"ok":true,"mode":"local","auth":"bearer","capabilities":{"queue_mutations":true,"pagination":true}}"#)
        case "/health":
            return json(#"{"ok":true,"auth_required":true}"#)
        case "/v1/auth/check":
            return json(#"{"ok":true,"auth_kind":"bearer"}"#)
        case "/v1/settings/agents":
            settingsRequests += 1
            if let settingsGate {
                await settingsGate.wait()
            }
            if settingsStatus != 200 {
                return (settingsStatus, Data(#"{"error":"Agent settings unavailable"}"#.utf8))
            }
            return json("""
            {
              "agents": ["codex"],
              "acp": {"codex": {"enabled": true, "model": "configured-model", "reasoning_effort": "high"}},
              "acp_options": {"codex": {"models": [
                {
                  "value": "configured-model", "label": "Configured Model",
                  "reasoning": {"status": "ready", "efforts": ["low", "high"]}
                },
                {
                  "value": "compatible-model", "label": "Compatible Model",
                  "reasoning": {"status": "ready", "efforts": ["low", "high", "xhigh"], "default_effort": "low"}
                },
                {
                  "value": "restricted-model", "label": "Restricted Model",
                  "reasoning": {"status": "ready", "efforts": ["low", "xhigh"], "default_effort": "xhigh"}
                }
              ]}}
            }
            """)
        case "/v1/projects":
            projectsRequests += 1
            if let projectsGate {
                await projectsGate.wait()
            }
            if projectsStatus != 200 {
                return (projectsStatus, Data(#"{"error":"Projects unavailable"}"#.utf8))
            }
            return (200, try JSONSerialization.data(withJSONObject: ["projects": try JSONSerialization.jsonObject(with: JSONEncoder().encode(projects))]))
        case "/v1/spaces/prj_0000000000000001/start-folder":
            if let startFolderGate { await startFolderGate.wait() }
            return json(#"{"path":"/checkout","default_worktree":true}"#)
        case "/v1/spaces/prj_0000000000000002/start-folder":
            return json(#"{"path":"/checkout","default_worktree":false}"#)
        case "/v1/spaces/prj_0000000000000003/start-folder":
            return json(#"{"path":"/plain"}"#)
        case "/v1/spaces/prj_0000000000000004/start-folder":
            return json("null")
        case "/v1/threads":
            creations.append(try requestBody(request))
            let session = session(id: "created-\(creations.count)")
            if let creationGate {
                await creationGate.wait()
            }
            return (200, try JSONEncoder().encode(session))
        default:
            let id = path.components(separatedBy: "/")[3]
            if path.hasSuffix("/attachments") {
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertNil(request.value(forHTTPHeaderField: "X-Jaz-Client-Platform"))
                XCTAssertTrue(request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data; boundary=") == true)
                uploadTargets.append(id)
                uploadBodies.append(try requestData(request))
                // Captured HTTP 200 response from the real backend upload handler
                // on 2026-09-14. Server locations are intentionally omitted.
                return json(#"{"id":"e21120e60a77f43bf28eb28e1f2e75b1","name":"pixel.png","mime_type":"image/png","size":73}"#)
            }
            if path.hasSuffix("/queue") {
                if case .restoredToQueue = messagesState, let prompt = queuedMessages.last {
                    let message = String(decoding: try JSONSerialization.data(withJSONObject: prompt), as: UTF8.self)
                    return json(ThreadWireFixture.queue([ThreadWireFixture.row("queue-1", message: message, request: prompt["client_request_id"] as? String, thread: id)]))
                }
                return json(ThreadWireFixture.queue())
            }
            if path.hasSuffix("/turns") {
                queueTargets.append(id)
                let turn = try requestBody(request)
                XCTAssertEqual(turn["mode"] as? String, "steer")
                queuedMessages.append(turn)
                if let queueGate { await queueGate.wait() }
                if queueStatus != 200 {
                    return (queueStatus, Data(#"{"error":"Queue unavailable"}"#.utf8))
                }
                return json(ThreadWireFixture.admission(thread: id))
            }
            if path.hasSuffix("/messages") {
                return (200, try messagesPayload(id: id))
            }
            throw URLError(.badURL)
        }
    }

    private func session(id: String, status: String = "idle", queued: [String: Any]? = nil) -> JazSession {
        var session = JazSession(id: id, slug: id, status: status, runtime: "acp", createdAt: "2026-09-12T12:00:00Z", updatedAt: "2026-09-12T12:00:00Z", lastAttentionAt: "2026-09-12T12:00:00Z")
        if let queued, let text = queued["text"] as? String {
            session.queuedMessages = [QueuedMessage(id: "queue-1", text: text)]
        }
        return session
    }

    private func messagesPayload(id: String) throws -> Data {
        let thread: JazSession
        var messages: [[String: Any]] = []
        var state = "starting"
        switch messagesState {
        case .claimed:
            thread = session(id: id, status: "running")
        case .recorded:
            thread = session(id: id, status: "running")
            state = "running"
            let text = queuedMessages.last?["text"] as? String ?? ""
            messages = [[
                "seq": 1, "role": "user", "content": text,
                "blocks": [["type": "text", "text": text]],
                "created_at": "2026-09-12T12:00:03Z"
            ]]
        case .restoredToQueue:
            thread = session(id: id, status: "idle", queued: queuedMessages.last)
            state = "not_running"
        }
        let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(thread)))
        return try JSONSerialization.data(withJSONObject: [
            "session": encoded, "messages": messages, "events": [], "acp_state": state
        ])
    }

    private func json(_ value: String) -> (Int, Data) {
        (200, Data(value.utf8))
    }

    private func requestBody(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: requestData(request)) as? [String: Any])
    }

    private func requestData(_ request: URLRequest) throws -> Data {
        let data: Data
        if let body = request.httpBody {
            data = body
        } else {
            let stream = try XCTUnwrap(request.httpBodyStream)
            stream.open()
            defer { stream.close() }
            var bytes = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count >= 0 else { throw URLError(.cannotDecodeContentData) }
                if count == 0 {
                    break
                }
                bytes.append(contentsOf: buffer.prefix(count))
            }
            data = bytes
        }
        return data
    }
}

@MainActor
private final class NewChatTestGate {
    var started = false
    private var continuations: [CheckedContinuation<Void, Never>] = []
    private var released = false

    func wait() async {
        started = true
        guard !released else { return }
        await withCheckedContinuation { continuations.append($0) }
    }

    func release() {
        released = true
        for continuation in continuations {
            continuation.resume()
        }
        continuations.removeAll()
    }
}

private final class NewChatTestURLProtocol: URLProtocol, @unchecked Sendable {
    @MainActor static var handler: ((URLRequest) async throws -> (Int, Data))?

    nonisolated override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host?.hasSuffix(".newchat.invalid") == true
    }

    nonisolated override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    nonisolated override func startLoading() {
        Task { @MainActor in
            do {
                guard let handler = Self.handler, let url = request.url else { throw URLError(.badURL) }
                let (status, data) = try await handler(request)
                let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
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
