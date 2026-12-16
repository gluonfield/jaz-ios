import AppIntents
import ActivityKit
import SwiftUI
import XCTest
@testable import jaz

@MainActor
final class SystemIntegrationTests: XCTestCase {
    private var defaults: UserDefaults!
    private var settings: BackendSettings!
    private var connection: ConnectionStore!
    private var navigation: NavigationStore!
    private var preferences: AppPreferences!
    private var system: SystemIntegrationStore!
    private var transport: URLSession!
    private var sessions: SessionStore!
    private var bots: BotStore!
    private var requests: [URLRequest] = []
    private var voiceAvailable = true
    private var rejectReplies = false
    private var appIsActive = true
    private var voiceShortcut: LiveVoiceStore?
    private var previousStartVoice: ((ContinuousClock.Instant) async throws -> Void)?

    override func setUp() async throws {
        previousStartVoice = TalkToJazIntent.startVoice
        defaults = try XCTUnwrap(UserDefaults(suiteName: "SystemIntegrationTests.\(UUID().uuidString)"))
        settings = BackendSettings(defaults: defaults)
        let url = "https://\(UUID().uuidString.lowercased()).systems.invalid"
        settings.setToken("fixture", for: url)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        transport = URLSession(configuration: configuration)
        StubBackendURLProtocol.handler = { [unowned self] request in
            requests.append(request)
            switch request.url?.path {
            case "/health":
                return (200, Data(#"{"ok":true,"auth_required":false}"#.utf8))
            case "/v1/bots":
                return (200, Data(#"""
                {"bots":[{"id":"primary","name":"Prime","kind":"bot","main":true,"avatar":{"shape":"circle","color":"white"},"unread":false,"status":"idle","updated_at":"2026-10-20T10:00:00Z"}]}
                """#.utf8))
            case "/v1/settings/voice":
                let json = """
                {"agent":"openai","provider":"fixture","voice":"one","voices":["one"],"providers":[{"id":"fixture","label":"Fixture","available":\(voiceAvailable)}]}
                """
                return (200, Data(json.utf8))
            case "/v1/threads/conversation/turns" where !rejectReplies:
                return (202, Data(ThreadWireFixture.admission(thread: "conversation").utf8))
            case "/v1/mobile/push":
                return (200, Data(#"{"configured":true}"#.utf8))
            default:
                return (rejectReplies ? 503 : 204, Data())
            }
        }
        connection = ConnectionStore(settings: settings, session: transport)
        let connectionError = await connection.connect(rawURL: url)
        XCTAssertNil(connectionError)
        navigation = NavigationStore(defaults: defaults)
        preferences = AppPreferences(defaults: defaults)
        sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
        bots = BotStore(connection: connection, sessions: sessions, toasts: ToastStore())
        system = SystemIntegrationStore(
            connection: connection, navigation: navigation, sessions: sessions,
            bots: bots, preferences: preferences, defaults: defaults,
            appIsActive: { [unowned self] in appIsActive }
        )
    }

    override func tearDown() async throws {
        voiceShortcut?.endActiveCall()
        TalkToJazIntent.startVoice = previousStartVoice
        system.notificationsEnabled = false
        system.reset()
        await system.activate()
        connection.signOut()
        StubBackendURLProtocol.handler = nil
        SystemAppDelegate.receiveToken = nil
        SystemAppDelegate.receiveNotification = nil
        _ = SystemActionStore.takeRequest()
    }

    func testActionButtonWaitsForMicrophoneFramesWithoutOpeningJaz() async throws {
        appIsActive = false
        let peer = StubVoicePeerTransport()
        peer.autoCaptureOnAnswer = false
        peer.autoStartOnAnswer = false
        let liveVoice = try installVoiceShortcut(peer: peer)
        var returned = false
        let startup = Task {
            _ = try await StartJazVoiceIntent().perform()
            returned = true
        }
        defer { startup.cancel() }

        for _ in 0..<100 where peer.receivedAnswers.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(peer.receivedAnswers.count, 1)
        let call = try XCTUnwrap(liveVoice.activeCall)
        peer.emitDataChannelMessage(#"{"type":"session.started"}"#)
        await Task.yield()
        XCTAssertEqual(call.voice.phase, .connecting)
        XCTAssertFalse(returned)

        peer.onMicrophoneStarted?()
        try await startup.value
        XCTAssertTrue(returned)
        XCTAssertEqual(call.voice.phase, .listening)
        await system.openPendingAction()
        XCTAssertNil(navigation.primaryVoice)
        XCTAssertNil(navigation.route)
        XCTAssertNil(SystemActionStore.takeRequest())
    }

    func testControlCenterUsesTheAppVoiceStoreWithoutQueuingNavigation() async throws {
        appIsActive = false
        let liveVoice = try installVoiceShortcut(peer: StubVoicePeerTransport())
        _ = try await TalkToJazIntent().perform()
        await system.openPendingAction()
        XCTAssertEqual(liveVoice.activeCall?.sessionID, "primary")
        XCTAssertEqual(liveVoice.activeCall?.voice.phase, .listening)
        XCTAssertNil(navigation.primaryVoice)
        XCTAssertNil(navigation.route)
        XCTAssertNil(SystemActionStore.takeRequest())
    }

    func testShortcutWithoutMicrophonePermissionShowsARecordingError() async throws {
        let peer = StubVoicePeerTransport()
        let liveVoice = try installVoiceShortcut(peer: peer, hasRecordPermission: false)
        let existing = Set(Activity<ConversationActivity>.activities.map(\.id))
        let startup = Task { _ = try await TalkToJazIntent().perform() }
        defer { startup.cancel() }
        var activity: Activity<ConversationActivity>?
        for _ in 0..<100 where activity?.content.state.status != .error {
            activity = Activity<ConversationActivity>.activities.first { !existing.contains($0.id) }
            try await Task.sleep(for: .milliseconds(20))
        }
        let failedActivity = try XCTUnwrap(activity)
        XCTAssertEqual(failedActivity.content.state.status, .error)
        XCTAssertEqual(failedActivity.content.state.detail, "Allow Jaz to use the microphone in iPhone Settings.")
        do {
            try await startup.value
            XCTFail("The shortcut started without recording permission")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Allow Jaz to use the microphone in iPhone Settings.")
        }
        XCTAssertTrue(peer.createOfferCalls.isEmpty)
        XCTAssertNil(liveVoice.activeCall)
        XCTAssertNil(navigation.primaryVoice)

        let deadline = ContinuousClock.now + .seconds(8)
        while failedActivity.activityState != .ended && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(failedActivity.activityState, .ended)
    }

    func testShortcutLeavesAnExistingMicrophoneSessionInPlace() async throws {
        let liveVoice = try installVoiceShortcut(peer: StubVoicePeerTransport())
        let repository = try XCTUnwrap(connection.repository as? RemoteSessionRepository)
        let voice = LiveVoiceSession(
            client: repository.client,
            sessionID: "current",
            makeTransport: { StubVoicePeerTransport() },
            requestRecordPermission: { true }
        )
        voice.start()
        defer { voice.dispose() }
        do {
            _ = try await StartJazVoiceIntent().perform()
            XCTFail("The shortcut took the microphone from an existing call")
        } catch {
            XCTAssertEqual(error as? ShortcutBotError, .dictationAlreadyOpen)
        }
        XCTAssertNil(liveVoice.activeCall)
        XCTAssertNil(navigation.primaryVoice)
        XCTAssertEqual(voice.phase, .connecting)
    }

    func testAssistantVoiceLinkOpensPrimaryVoice() async throws {
        await system.open(try XCTUnwrap(URL(string: "jaz://assistant?mode=voice")))
        let first = try XCTUnwrap(navigation.primaryVoice)
        navigation.closePrimaryVoice(first.id, returnTo: nil)
        await system.open(try XCTUnwrap(URL(string: "jaz://assistant?voice=1")))
        let second = try XCTUnwrap(navigation.primaryVoice)
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertNil(navigation.route)
    }

    func testColdShortcutShowsCachedBotVoiceBeforeSettingsOrHistoryFinish() async throws {
        await bots.refresh()
        let cold = AppServices(defaults: defaults, session: transport)
        await cold.connection.finishSavedConnectionVerification()
        XCTAssertEqual(cold.connection.cachedPrimaryVoiceBot?.name, "Prime")
        let previous = try XCTUnwrap(StubBackendURLProtocol.handler)
        let settingsStarted = expectation(description: "Voice settings start")
        let (settingsGate, settingsRelease) = AsyncStream<Void>.makeStream()
        defer { settingsRelease.finish() }
        StubBackendURLProtocol.handler = { request in
            switch request.url?.path {
            case "/v1/bots":
                XCTFail("A cached voice launch should not wait for bot discovery")
            case "/v1/settings/voice":
                settingsStarted.fulfill()
                for await _ in settingsGate {}
            case "/v1/threads/primary/messages":
                for await _ in settingsGate {}
            default: break
            }
            return try await previous(request)
        }

        SystemActionStore.request(conversation: nil, voice: true)
        await cold.system.openPendingAction()
        XCTAssertEqual(cold.navigation.primaryVoice?.botID, "primary")
        let hosted = try showInWindow(voiceRoot(cold), size: CGSize(width: 402, height: 874))
        defer {
            cold.liveVoice.endActiveCall()
            hosted.window.isHidden = true
        }
        await fulfillment(of: [settingsStarted], timeout: 5)
        XCTAssertNil(cold.navigation.route)
        let words = try recognizedText(in: hosted.window)
        XCTAssertTrue(words.contains("Connecting"), words)
        XCTAssertTrue(words.contains("Prime"), words)
        attachPicture(of: hosted.window, named: "Direct voice while the network is blocked")
        cold.liveVoice.endActiveCall()
        for _ in 0..<50 where IdleTimerGuard.shared.isIdleTimerDisabled {
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func testColdShortcutShowsVoiceBeforeUncachedBotLookupCompletes() async throws {
        let cold = AppServices(defaults: defaults, session: transport)
        await cold.connection.finishSavedConnectionVerification()
        XCTAssertNil(cold.connection.cachedPrimaryVoiceBot)
        let previous = try XCTUnwrap(StubBackendURLProtocol.handler)
        let lookupStarted = expectation(description: "Primary bot lookup starts")
        let (gate, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        StubBackendURLProtocol.handler = { request in
            if request.url?.path == "/v1/bots" {
                lookupStarted.fulfill()
                for await _ in gate {}
            }
            return try await previous(request)
        }

        SystemActionStore.request(conversation: nil, voice: true)
        await cold.system.openPendingAction()
        let hosted = try showInWindow(voiceRoot(cold), size: CGSize(width: 402, height: 874))
        defer { hosted.window.isHidden = true }
        await fulfillment(of: [lookupStarted], timeout: 5)
        XCTAssertNotNil(cold.navigation.primaryVoice)
        XCTAssertNil(cold.navigation.route)
        XCTAssertNil(cold.navigation.primaryVoice?.botID)
        let words = try recognizedText(in: hosted.window)
        XCTAssertTrue(words.contains("Connecting"), words)
        XCTAssertFalse(requests.contains { $0.url?.path == "/v1/settings/voice" })
    }

    func testPrimaryVoiceFallsBackToTheBotChatWhenVoiceIsUnavailable() async throws {
        await bots.refresh()
        voiceAvailable = false
        let fallback = expectation(description: "Unavailable voice returns to the primary bot chat")
        let liveVoice = LiveVoiceStore(
            connection: connection, navigation: navigation, sessions: sessions, system: system,
            makeTransport: { StubVoicePeerTransport() },
            requestRecordPermission: { true },
            cleanStaleActivities: false
        )
        let view = VoiceModeView(target: .primaryBot) { botID in
            XCTAssertEqual(botID, "primary")
            fallback.fulfill()
        }
        .environment(connection)
        .environment(sessions)
        .environment(liveVoice)
        let hosted = try showInWindow(view, size: CGSize(width: 402, height: 874))
        defer { hosted.window.isHidden = true }
        await fulfillment(of: [fallback], timeout: 5)
    }

    func testChangingTheSavedCredentialClearsTheCachedVoiceBot() async {
        await bots.refresh()
        XCTAssertEqual(connection.cachedPrimaryVoiceBot?.id, "primary")
        settings.setToken("replacement", for: connection.baseURL)
        XCTAssertNil(connection.cachedPrimaryVoiceBot)
    }

    func testVoiceKeepsItsInitialHistoryWhenTheEngineRefreshesTheSnapshot() async throws {
        let repository = try XCTUnwrap(connection.repository as? RemoteSessionRepository)
        await bots.refresh()
        let bot = try XCTUnwrap(bots.bot("primary"))
        let metadata = """
        {"id":"primary","title":"Prime","slug":"prime","status":"idle","runtime":"acp","source_type":"bot",
         "created_at":"2026-10-20T08:00:00Z","updated_at":"2026-10-20T10:00:04Z"}
        """
        let cached = try JSONDecoder().decode(SessionMessagesPayload.self, from: Data("""
        {"session":\(metadata),"history_revision":1,
         "messages":[
            {"seq":1,"role":"user","content":"Earlier chat","created_at":"2026-10-20T09:00:00Z"},
            {"seq":2,"role":"user","content":"Prior chat","created_at":"2026-10-20T10:00:00Z"}
         ],
         "events":[{"seq":3,"session_id":"primary","type":"voice_message","at":"2026-10-20T10:00:02Z",
         "voice":{"id":"reply","call_id":"previous","role":"assistant","text":"Partial reply","at":"2026-10-20T10:00:01Z"}}]}
        """.utf8))
        let peer = StubVoicePeerTransport()
        let voice = LiveVoiceSession(
            client: repository.client,
            sessionID: "primary",
            cachedHistory: ThreadDetail(payload: cached),
            makeTransport: { peer },
            requestRecordPermission: { true }
        )
        defer { voice.dispose() }
        let call = LiveVoiceStore.ActiveCall(
            sessionID: "primary", bot: VoiceBot(bot), voice: voice,
            repositoryID: ObjectIdentifier(repository),
            isPrimaryShortcut: false
        )
        let previous = try XCTUnwrap(StubBackendURLProtocol.handler)
        let initial = expectation(description: "Initial voice snapshot fetched")
        let refresh = expectation(description: "Voice snapshot refreshed")
        var reads = 0
        StubBackendURLProtocol.handler = { request in
            switch request.url?.path {
            case "/v1/settings/voice":
                return (200, Data(#"{"agent":"openai","provider":"openai","voice":"cove","voices":["cove"],"providers":[{"id":"openai","label":"OpenAI Account","available":true}]}"#.utf8))
            case "/v1/voice/connect":
                return (201, Data(#"{"provider":"openai","sdp":"v=0\r\nanswer"}"#.utf8))
            case "/v1/threads/primary/messages":
                XCTAssertEqual(request.url?.query, "limit=200")
                reads += 1
                let message = reads == 1 ? "Prior chat" : "Already in the live transcript"
                if reads == 1 { initial.fulfill() } else if reads == 2 { refresh.fulfill() }
                let body = """
                {"session":\(metadata),"history_revision":1,
                 "messages":[{"seq":2,"role":"user","content":"\(message)","created_at":"2026-10-20T10:00:00Z"}],
                 "events":[{"seq":4,"session_id":"primary","type":"voice_message","at":"2026-10-20T10:00:03Z",
                 "voice":{"id":"reply","call_id":"previous","role":"assistant","text":"Prior spoken reply","at":"2026-10-20T10:00:01Z"}}],
                 "latest_event_seq":4}
                """
                return (200, Data(body.utf8))
            case "/v1/threads/primary/events":
                return (200, Data())
            default:
                return try await previous(request)
            }
        }

        XCTAssertEqual(call.history.map(\.text), ["Earlier chat", "Prior chat", "Partial reply"])
        voice.start()
        await fulfillment(of: [initial, refresh], timeout: 5)
        for _ in 0..<50 where voice.phase != .listening {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(call.history.map(\.text), ["Earlier chat", "Prior chat", "Prior spoken reply"])
    }

    func testVoiceStartupDistinguishesAMissingConversationFromAnEmptyHistory() async throws {
        let repository = try XCTUnwrap(connection.repository as? RemoteSessionRepository)
        let peer = StubVoicePeerTransport()
        let voice = LiveVoiceSession(
            client: repository.client,
            sessionID: "old-primary",
            makeTransport: { peer },
            requestRecordPermission: { true }
        )
        defer { voice.dispose() }
        let previous = try XCTUnwrap(StubBackendURLProtocol.handler)
        StubBackendURLProtocol.handler = { request in
            if request.url?.path == "/v1/settings/voice" {
                return (200, Data(#"{"agent":"openai","provider":"openai","voice":"cove","voices":["cove"],"providers":[{"id":"openai","label":"OpenAI Account","available":true}]}"#.utf8))
            }
            if request.url?.path == "/v1/threads/old-primary/messages" {
                return (404, Data(#"{"error":"Conversation not found"}"#.utf8))
            }
            return try await previous(request)
        }
        voice.start()
        for _ in 0..<50 where !voice.missingConversation {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(voice.missingConversation)
        XCTAssertNil(voice.initialHistory)
    }

    private func voiceRoot(_ services: AppServices) -> some View {
        RootView()
            .environment(services: services)
            .preferredColorScheme(.dark)
    }

    func testIslandEndStopsTheMatchingLiveVoiceSession() async throws {
        let repository = try XCTUnwrap(connection.repository as? RemoteSessionRepository)
        let sessionID = UUID().uuidString
        let voice = LiveVoiceSession(
            client: repository.client,
            sessionID: sessionID,
            makeTransport: { StubVoicePeerTransport() },
            requestRecordPermission: { true }
        )
        voice.start()
        defer { voice.dispose() }
        let activity = try XCTUnwrap(Activity<ConversationActivity>.activities.first {
            $0.attributes.conversationID == sessionID
        })
        _ = try await ControlJazVoiceIntent(activityID: "previous-activity", command: .end).perform()
        XCTAssertEqual(voice.phase, .connecting)
        _ = try await ControlJazVoiceIntent(activityID: activity.id, command: .end).perform()
        XCTAssertEqual(voice.phase, .off)
    }

    func testVoiceReservesMicrophoneUntilItsTransportCloses() async throws {
        let peer = StubVoicePeerTransport()
        peer.acknowledgeClose = false
        let liveVoice = try installVoiceShortcut(peer: peer)
        let existingIDs = Set(Activity<ConversationActivity>.activities.map(\.id))
        _ = try await TalkToJazIntent().perform()
        let voice = try XCTUnwrap(liveVoice.activeCall?.voice)
        let activity = try XCTUnwrap(Activity<ConversationActivity>.activities.first {
            !existingIDs.contains($0.id) && $0.attributes.conversationID == voice.sessionID
        })

        _ = try await ControlJazVoiceIntent(activityID: activity.id, command: .end).perform()
        XCTAssertEqual(voice.phase, .ending)
        XCTAssertFalse(peer.closed)
        do {
            _ = try await StartJazVoiceIntent().perform()
            XCTFail("A second shortcut took the microphone while the first call was ending")
        } catch {
            XCTAssertEqual(error as? ShortcutBotError, .dictationAlreadyOpen)
        }

        // If the system ends the activity, stop capturing without waiting for the provider.
        await activity.end(nil, dismissalPolicy: .immediate)
        for _ in 0..<50 where !peer.closed {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(peer.closed)
        XCTAssertEqual(voice.phase, .off)
        XCTAssertFalse(IdleTimerGuard.shared.isIdleTimerDisabled)
    }

    func testIslandShowsTheBotsFaceAndKeepsTheTimerAndLatestMicrophoneState() async throws {
        let repository = try XCTUnwrap(connection.repository as? RemoteSessionRepository)
        let sessionID = UUID().uuidString
        let (events, connectionEnd) = AsyncStream<Void>.makeStream()
        defer { connectionEnd.finish() }
        let previous = try XCTUnwrap(StubBackendURLProtocol.handler)
        StubBackendURLProtocol.handler = { request in
            switch request.url?.path {
            case "/v1/settings/voice":
                return (200, Data(#"{"agent":"openai","provider":"openai","voice":"cove","voices":["cove"],"providers":[{"id":"openai","label":"OpenAI Account","available":true}]}"#.utf8))
            case "/v1/voice/connect":
                return (201, Data(#"{"provider":"openai","sdp":"v=0\r\nanswer"}"#.utf8))
            case "/v1/threads/\(sessionID)/messages":
                return (200, Data(#"{"session":{"id":"\#(sessionID)","title":"Prime","status":"idle"},"messages":[],"events":[],"latest_event_seq":0}"#.utf8))
            case "/v1/threads/\(sessionID)/events":
                for await _ in events {}
                return (200, Data())
            default:
                return try await previous(request)
            }
        }
        let voice = LiveVoiceSession(
            client: repository.client,
            sessionID: sessionID,
            makeTransport: { StubVoicePeerTransport() },
            requestRecordPermission: { true }
        )
        defer { voice.dispose() }
        voice.activity.avatars = [try JSONDecoder().decode(BotAvatar.self, from: Data(#"{"shape":"circle","color":"white"}"#.utf8))]
        voice.start()
        for _ in 0..<50 where voice.phase != .listening {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(voice.phase, .listening)

        let activity = try XCTUnwrap(Activity<ConversationActivity>.activities.first {
            $0.attributes.conversationID == sessionID
        })
        let face = try XCTUnwrap(activity.attributes.avatar.flatMap(ActivityAvatar.file))
        XCTAssertNotNil(UIImage(contentsOfFile: face.path), "The island draws the bot's face from the shared container")
        for _ in 0..<50 where activity.content.state.startedAt == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        let since = try XCTUnwrap(activity.content.state.startedAt)
        voice.toggleMute()
        voice.toggleMute()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(activity.content.state.status, .listening)

        voice.toggleMute()
        for _ in 0..<50 where activity.content.state.status != .muted {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(activity.content.state.status, .muted)
        XCTAssertEqual(activity.content.state.startedAt, since, "The timer counts from when the call first listened")
    }

    func testVoiceLinkCannotOpenAfterReconnectToTheSameServer() async throws {
        let previous = try XCTUnwrap(StubBackendURLProtocol.handler)
        let checkingVoice = expectation(description: "Old connection is checking voice availability")
        let (released, release) = AsyncStream<Void>.makeStream()
        StubBackendURLProtocol.handler = { request in
            if request.url?.path == "/v1/settings/voice" {
                checkingVoice.fulfill()
                for await _ in released {}
            }
            return try await previous(request)
        }
        let url = try XCTUnwrap(URL(string: "jaz://sessions/old-chat?voice=1"))
        let open = Task { await system.open(url) }
        await fulfillment(of: [checkingVoice], timeout: 3)
        let error = await connection.connect(rawURL: connection.baseURL)
        XCTAssertNil(error)
        release.finish()
        await open.value
        XCTAssertNil(navigation.route)
        XCTAssertFalse(navigation.takePendingVoice(for: "old-chat"))
    }

    func testConversationShortcutAndLiveActivityOpenBotsAndChatsInVoice() async throws {
        for kind in ["bot", "chat"] {
            let intent = TalkToConversationIntent()
            intent.target = ConversationEntity(conversationID: "selected", title: "Selected", kind: kind, installationID: system.currentInstallationID)
            _ = try await intent.perform()
            await system.openPendingAction()
            XCTAssertEqual(navigation.route, kind == "bot" ? .bot("selected") : .session("selected"))
            XCTAssertTrue(navigation.takePendingVoice(for: "selected"))

            let activity = ConversationActivity(
                conversationID: "selected", title: "Selected", kind: kind,
                installationID: system.currentInstallationID
            )
            let url = try XCTUnwrap(activity.url)
            await system.open(url)
            XCTAssertEqual(navigation.route, kind == "bot" ? .bot("selected") : .session("selected"))
            XCTAssertTrue(navigation.takePendingVoice(for: "selected"))
        }
        let stale = ConversationActivity(
            conversationID: "wrong", title: "Old server", kind: "chat",
            installationID: "another-installation"
        )
        await system.open(try XCTUnwrap(stale.url))
        XCTAssertNotEqual(navigation.route, .session("wrong"))
        XCTAssertTrue(system.error.contains("different server"))
    }

    func testSavedConversationShortcutsCannotOpenOnAnotherServer() async throws {
        let original = ConversationEntity(conversationID: "same-id", title: "Original", kind: "bot", installationID: "old-server")
        SystemActionStore.conversations = [ConversationEntity(conversationID: "same-id", title: "Another server", kind: "bot", installationID: system.currentInstallationID)]
        let resolved = try await ConversationQuery().entities(for: [original.id])
        XCTAssertTrue(resolved.isEmpty, "A saved Shortcut must not resolve the same conversation ID from another server")
        let intent = TalkToConversationIntent()
        intent.target = original
        _ = try await intent.perform()
        await system.openPendingAction()
        XCTAssertNil(navigation.route)
        XCTAssertTrue(system.error.contains("different server"))
    }

    func testOnlyTheEnabledWidgetReviewURLCanOfferItsTool() async throws {
        let layout = ArtifactLayout(format: "jaz-widget/2", small: .init(type: .button, text: "Review", action: .review), tool: "list_items")
        let snapshot = ArtifactSnapshot(id: "app_1", title: "Inbox", bundle: "abc", revision: 1, widget: layout)
        let grant = ArtifactGrant(snapshot: snapshot, ticket: "sensitive", expires: 4102444800)
        let server = try XCTUnwrap(URL(string: connection.baseURL))
        let source = ArtifactSource(installation: system.currentInstallationID, server: server, grant: grant)
        try ArtifactCatalog.save([source])
        defer { ArtifactCatalog.clear() }
        let review = try XCTUnwrap(source.reviewLink)
        for (key, wrong) in [("app_1", "app_2"), ("abc", "xyz"), (source.installation, "other")] {
            let forged = try XCTUnwrap(URL(string: review.absoluteString.replacingOccurrences(of: key, with: wrong)))
            await system.open(forged)
            XCTAssertNil(system.widgetReview)
        }
        await system.open(review)
        XCTAssertEqual(system.widgetReview, review)
        XCTAssertEqual(navigation.route, .publishedApp("app_1"))
        XCTAssertFalse(requests.contains { $0.httpMethod == "POST" })
        ArtifactCatalog.clear()
        await system.open(review)
        XCTAssertNil(system.widgetReview)
    }

    func testXCTestActivationReadsPushStatusWithoutChangingRegistration() async {
        system.notificationsEnabled = true

        await system.activate()

        XCTAssertTrue(system.serverConfigured)
        let pushRequests = requests.filter { $0.url?.path == "/v1/mobile/push" }
        XCTAssertEqual(pushRequests.compactMap(\.httpMethod), ["GET"])
    }

    func testConcurrentActivationAndSignOutCleanupAreOrdered() async throws {
        system.notificationsEnabled = false
        let previous = try XCTUnwrap(StubBackendURLProtocol.handler)
        let entered = expectation(description: "First push request is in flight")
        var release: CheckedContinuation<Void, Never>?
        var pushRequests: [String] = []
        StubBackendURLProtocol.handler = { request in
            if request.url?.path == "/v1/mobile/push" {
                pushRequests.append(request.httpMethod ?? "")
                if pushRequests.count == 1 {
                    await withCheckedContinuation { continuation in
                        release = continuation
                        entered.fulfill()
                    }
                }
            }
            return try await previous(request)
        }
        let first = Task {
            await system.activate()
        }
        await fulfillment(of: [entered], timeout: 5)
        system.reset()
        let next = Task {
            await system.activate()
        }
        release?.resume()
        await first.value
        await next.value
        XCTAssertEqual(pushRequests, ["DELETE", "DELETE", "DELETE", "GET"], "Sign-out must follow the old request and precede activation on the new connection")
    }

    func testNotificationsOpenTheCorrectConversationAndRepliesUseTheRealAPI() async throws {
        for kind in ["bot", "chat"] {
            let notification = try makeNotification(kind: kind)
            await system.receive(notification)
            XCTAssertEqual(navigation.route, kind == "bot" ? .bot("conversation") : .session("conversation"))
        }
        await system.receive(try makeNotification(reply: "Go ahead"))
        let message = try XCTUnwrap(requests.last(where: { $0.url?.path == "/v1/threads/conversation/turns" }))
        XCTAssertEqual(message.httpMethod, "POST")
        let messageJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: message.bodyData()) as? [String: String])
        XCTAssertEqual(messageJSON["text"], "Go ahead")

        await system.receive(try makeNotification(requestID: "question-1", reply: "Use the second supplier"))
        let answer = try XCTUnwrap(requests.last(where: { $0.url?.path == "/v1/sessions/conversation/interactive-response" }))
        let answerJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: answer.bodyData()) as? [String: String])
        XCTAssertEqual(answerJSON["request_id"], "question-1")
        XCTAssertEqual(answerJSON["text"], "Use the second supplier")
        await system.receive(try makeNotification(kind: "group", reply: "Ask the team"))
        let group = try XCTUnwrap(requests.last(where: { $0.url?.path == "/v1/bots/conversation/messages" }))
        let groupJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: group.bodyData()) as? [String: Any])
        XCTAssertEqual(groupJSON["text"] as? String, "Ask the team")
    }

    func testFailedReplyIsSavedAndAnotherServersNotificationCannotSend() async throws {
        preferences.setDraft("Existing draft", for: "conversation")
        rejectReplies = true
        await system.receive(try makeNotification(reply: "Keep my reply"))
        XCTAssertEqual(preferences.draft(for: "conversation"), "Existing draft\n\nKeep my reply")
        XCTAssertTrue(system.error.contains("saved"))

        requests = []
        let stale = try XCTUnwrap(ConversationNotification(userInfo: [
            "session_id": "conversation", "kind": "chat", "installation_id": "different"
        ], reply: "Never send this"))
        await system.receive(stale)
        XCTAssertFalse(requests.contains { $0.httpMethod == "POST" })
    }

    func testReplyRecoveryKeepsTheOriginalServerAndPreservesDrafts() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "NotificationReplyOutboxTests.\(UUID().uuidString)"))
        let preferences = AppPreferences(defaults: defaults)
        preferences.setDraft("Original draft", for: "conversation")
        let outbox = NotificationReplyOutbox(defaults: defaults)
        _ = outbox.begin(server: "https://first.invalid", sessionID: "conversation", text: "Unsent reply")
        outbox.recover(server: "https://first.invalid", preferences: preferences)
        XCTAssertEqual(preferences.draft(for: "conversation"), "Original draft", "A reply still being sent must not reappear as a draft")
        let restarted = NotificationReplyOutbox(defaults: defaults)
        restarted.recover(server: "https://other.invalid", preferences: preferences)
        XCTAssertEqual(preferences.draft(for: "conversation"), "Original draft")
        restarted.recover(server: "https://first.invalid", preferences: preferences)
        XCTAssertEqual(preferences.draft(for: "conversation"), "Original draft\n\nUnsent reply")
        restarted.recover(server: "https://first.invalid", preferences: preferences)
        XCTAssertEqual(preferences.draft(for: "conversation"), "Original draft\n\nUnsent reply")
    }

    func testSwitchesStaySystemGreenUnderTheAppTint() async throws {
        system.notificationsEnabled = false
        let repository = try XCTUnwrap(connection.repository as? RemoteSessionRepository)
        let voice = repository.makeLiveVoiceSession(sessionID: "primary")
        defer { voice.dispose() }
        let settings = try await switches(in: SystemSettingsView().environment(system), count: 1)
        let voiceSettings = try await switches(in: LiveVoiceSettingsView(voice: voice), count: 1)
        let dark = UITraitCollection(userInterfaceStyle: .dark)
        let channels = { (color: UIColor) in
            color.resolvedColor(with: dark).cgColor.components?.map { ($0 * 255).rounded() }
        }
        let green = try XCTUnwrap(channels(.systemGreen))
        for control in settings + voiceSettings {
            XCTAssertEqual(control.onTintColor.flatMap(channels), green)
        }
    }

    private func installVoiceShortcut(
        peer: StubVoicePeerTransport,
        hasRecordPermission: Bool = true
    ) throws -> LiveVoiceStore {
        let previous = try XCTUnwrap(StubBackendURLProtocol.handler)
        StubBackendURLProtocol.handler = { request in
            switch request.url?.path {
            case "/v1/settings/voice":
                return (200, Data(#"{"agent":"openai","provider":"openai","voice":"cove","voices":["cove"],"providers":[{"id":"openai","label":"OpenAI","available":true}]}"#.utf8))
            case "/v1/voice/connect":
                return (201, Data(#"{"provider":"openai","sdp":"v=0\r\nanswer"}"#.utf8))
            case "/v1/threads/primary/messages":
                return (200, Data(#"{"messages":[],"events":[],"latest_event_seq":0}"#.utf8))
            default:
                return try await previous(request)
            }
        }
        let store = LiveVoiceStore(
            connection: connection, navigation: navigation, sessions: sessions, system: system,
            makeTransport: { peer },
            requestRecordPermission: {
                XCTFail("The background shortcut attempted to show a permission prompt")
                return false
            },
            hasRecordPermission: { hasRecordPermission },
            cleanStaleActivities: false
        )
        voiceShortcut = store
        TalkToJazIntent.startVoice = { try await store.startPrimaryBot(intentStartedAt: $0) }
        return store
    }

    /// The switches a view shows under the tint `jazApp` gives every view.
    private func switches(in view: some View, count: Int) async throws -> [UISwitch] {
        let window = try showInWindow(view.tint(JazTheme.primary), size: CGSize(width: 402, height: 874)).window
        defer { window.isHidden = true }
        var switches: [UISwitch] = []
        let shown = await layoutSettles(window) {
            switches = window.descendants(of: UISwitch.self)
            return switches.count == count
        }
        XCTAssertTrue(shown, "The view shows \(count) switches")
        return switches
    }

    private func makeNotification(kind: String = "chat", requestID: String? = nil, reply: String? = nil) throws -> ConversationNotification {
        var payload: [String: Any] = [
            "session_id": "conversation", "kind": kind, "installation_id": system.currentInstallationID
        ]
        payload["request_id"] = requestID
        return try XCTUnwrap(ConversationNotification(userInfo: payload, reply: reply))
    }
}
