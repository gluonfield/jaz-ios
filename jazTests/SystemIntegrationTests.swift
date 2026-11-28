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

    override func setUp() async throws {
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
            bots: bots, preferences: preferences, defaults: defaults
        )
    }

    override func tearDown() async throws {
        system.notificationsEnabled = false
        system.reset()
        await system.activate()
        connection.signOut()
        transport.invalidateAndCancel()
        StubBackendURLProtocol.handler = nil
        SystemAppDelegate.receiveToken = nil
        SystemAppDelegate.receiveNotification = nil
        _ = SystemActionStore.takeRequest()
    }

    func testActionButtonOpensPrimaryVoiceWithoutOpeningChat() async throws {
        _ = try await TalkToJazIntent().perform()
        let requestCount = requests.count
        await system.openPendingAction()
        XCTAssertNotNil(navigation.primaryVoice)
        XCTAssertNil(navigation.route)
        XCTAssertFalse(navigation.takePendingVoice(for: "primary"))
        XCTAssertEqual(requests.count, requestCount)
    }

    func testParameterlessVoiceShortcutAndAssistantLinkOpenPrimaryVoice() async throws {
        _ = try await StartJazVoiceIntent().perform()
        await system.openPendingAction()
        XCTAssertNil(navigation.route)
        let first = try XCTUnwrap(navigation.primaryVoice)
        navigation.closePrimaryVoice(first.id, returnTo: nil)
        await system.open(try XCTUnwrap(URL(string: "jaz://assistant?mode=voice")))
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
            case "/v1/sessions/primary/messages":
                XCTFail("The voice engine owns the initial history request")
            default: break
            }
            return try await previous(request)
        }

        _ = try await StartJazVoiceIntent().perform()
        cold.system.openPendingPrimaryVoice()
        XCTAssertEqual(cold.navigation.primaryVoice?.botID, "primary")
        let hosted = try showInWindow(voiceRoot(cold), size: CGSize(width: 402, height: 874))
        defer { hosted.window.isHidden = true }
        await fulfillment(of: [settingsStarted], timeout: 5)
        XCTAssertNil(cold.navigation.route)
        let words = try recognizedText(in: hosted.window)
        XCTAssertTrue(words.contains("Connecting"), words)
        XCTAssertTrue(words.contains("Prime"), words)
        attachPicture(of: hosted.window, named: "Direct voice while the network is blocked")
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

        _ = try await StartJazVoiceIntent().perform()
        cold.system.openPendingPrimaryVoice()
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
        let view = VoiceModeView(target: .primaryBot) { botID in
            XCTAssertEqual(botID, "primary")
            fallback.fulfill()
        }
        .environment(connection)
        .environment(sessions)
        .environment(system)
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
        let voice = repository.makeLiveVoiceSession(sessionID: "primary")
        defer { voice.dispose() }
        let previous = try XCTUnwrap(StubBackendURLProtocol.handler)
        let initial = expectation(description: "Initial voice snapshot fetched")
        let refresh = expectation(description: "Voice snapshot refreshed")
        var reads = 0
        StubBackendURLProtocol.handler = { request in
            guard request.url?.path == "/v1/sessions/primary/messages" else { return try await previous(request) }
            XCTAssertEqual(request.url?.query, "turns=32")
            reads += 1
            let message = reads == 1 ? "Prior chat" : "Already in the live transcript"
            (reads == 1 ? initial : refresh).fulfill()
            let body = """
            {"messages":[{"seq":1,"role":"user","content":"\(message)","blocks":[],"created_at":"2026-10-20T10:00:00Z"}],"events":[]}
            """
            return (200, Data(body.utf8))
        }

        voice.receive(["type": "state", "value": ["phase": "connecting"]])
        voice.receive(["type": "request", "operation": "snapshot", "id": "initial"])
        await fulfillment(of: [initial], timeout: 3)
        for _ in 0..<50 where voice.initialHistory == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(voice.initialHistory?.messages?.first?.content, "Prior chat")

        voice.receive(["type": "state", "value": ["phase": "listening"]])
        voice.receive(["type": "request", "operation": "snapshot", "id": "refresh"])
        await fulfillment(of: [refresh], timeout: 3)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(voice.initialHistory?.messages?.first?.content, "Prior chat")
    }

    func testVoiceStartupDistinguishesAMissingConversationFromAnEmptyHistory() async throws {
        let repository = try XCTUnwrap(connection.repository as? RemoteSessionRepository)
        let voice = repository.makeLiveVoiceSession(sessionID: "old-primary")
        defer { voice.dispose() }
        let previous = try XCTUnwrap(StubBackendURLProtocol.handler)
        StubBackendURLProtocol.handler = { request in
            if request.url?.path == "/v1/sessions/old-primary/messages" {
                return (404, Data(#"{"error":"Conversation not found"}"#.utf8))
            }
            return try await previous(request)
        }
        voice.receive(["type": "state", "value": ["phase": "connecting"]])
        voice.receive(["type": "request", "operation": "snapshot", "id": "initial"])
        for _ in 0..<50 where !voice.missingConversation {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(voice.missingConversation)
        XCTAssertNil(voice.initialHistory)
    }

    private func voiceRoot(_ services: AppServices) -> some View {
        RootView()
            .environment(services)
            .environment(services.connection)
            .environment(services.sessions)
            .environment(services.sessions.uploads)
            .environment(services.system)
            .environment(services.toasts)
            .preferredColorScheme(.dark)
    }

    func testIslandEndStopsTheMatchingLiveVoiceSession() async throws {
        let repository = try XCTUnwrap(connection.repository as? RemoteSessionRepository)
        let sessionID = UUID().uuidString
        let voice = repository.makeLiveVoiceSession(sessionID: sessionID)
        voice.start()
        defer { voice.dispose() }
        let activity = try XCTUnwrap(Activity<ConversationActivity>.activities.first {
            $0.attributes.mode == "voice" && $0.attributes.conversationID == sessionID
        })
        _ = try await ControlJazVoiceIntent(activityID: "previous-activity", command: .end).perform()
        XCTAssertEqual(voice.phase, .connecting)
        _ = try await ControlJazVoiceIntent(activityID: activity.id, command: .end).perform()
        XCTAssertEqual(voice.phase, .off)
    }

    func testIslandKeepsTheLatestMicrophoneState() async throws {
        let repository = try XCTUnwrap(connection.repository as? RemoteSessionRepository)
        let sessionID = UUID().uuidString
        let voice = repository.makeLiveVoiceSession(sessionID: sessionID)
        defer { voice.dispose() }
        func update(muted: Bool) {
            voice.receive(["type": "state", "value": ["phase": "listening", "muted": muted]])
        }

        update(muted: false)
        let activity = try XCTUnwrap(Activity<ConversationActivity>.activities.first {
            $0.attributes.conversationID == sessionID
        })
        update(muted: true)
        update(muted: false)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(activity.content.state.status, "listening")

        update(muted: true)
        for _ in 0..<50 where activity.content.state.status != "muted" {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(activity.content.state.status, "muted")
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
            var intent = TalkToConversationIntent()
            intent.target = ConversationEntity(conversationID: "selected", title: "Selected", kind: kind, installationID: system.currentInstallationID)
            _ = try await intent.perform()
            await system.openPendingAction()
            XCTAssertEqual(navigation.route, kind == "bot" ? .bot("selected") : .session("selected"))
            XCTAssertTrue(navigation.takePendingVoice(for: "selected"))

            let activity = ConversationActivity(
                conversationID: "selected", title: "Selected", kind: kind,
                mode: "voice", installationID: system.currentInstallationID
            )
            let url = try XCTUnwrap(activity.url)
            await system.open(url)
            XCTAssertEqual(navigation.route, kind == "bot" ? .bot("selected") : .session("selected"))
            XCTAssertTrue(navigation.takePendingVoice(for: "selected"))
        }
        let stale = ConversationActivity(
            conversationID: "wrong", title: "Old server", kind: "chat",
            mode: "voice", installationID: "another-installation"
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
        var intent = TalkToConversationIntent()
        intent.target = original
        _ = try await intent.perform()
        await system.openPendingAction()
        XCTAssertNil(navigation.route)
        XCTAssertTrue(system.error.contains("different server"))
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

    func testWorkStaysQuietAndFreshCompletionsDismissAutomatically() async throws {
        let installation = system.currentInstallationID
        let client = APIClient(baseURL: connection.baseURL, token: "fixture", session: transport)
        let activities = ConversationActivities()
        for kind in ["bot", "chat"] {
            let sessionID = UUID().uuidString
            var progress = ConversationProgress(
                id: sessionID, title: "Research", kind: kind, status: "finished",
                completedAt: Date().addingTimeInterval(-120).ISO8601Format()
            )
            activities.reconcile([progress], client: client, installationID: installation, enabled: true)
            XCTAssertFalse(Activity<ConversationActivity>.activities.contains { $0.attributes.conversationID == sessionID }, "Opening Jaz must not announce old replies")
            for status in ["working", "waiting", "error"] {
                progress.status = status
                activities.reconcile([progress, progress], client: client, installationID: installation, enabled: true)
                XCTAssertFalse(Activity<ConversationActivity>.activities.contains { $0.attributes.conversationID == sessionID }, "Work, questions and errors must leave Dynamic Island quiet")
            }
            progress.status = "finished"
            activities.reconcile([progress], client: client, installationID: installation, enabled: true)
            XCTAssertFalse(Activity<ConversationActivity>.activities.contains { $0.attributes.conversationID == sessionID }, "A status change alone is not a new completed reply")
            progress.completedAt = Date().addingTimeInterval(-1).ISO8601Format()
            activities.reconcile([progress], client: client, installationID: installation, enabled: true)
            let activity = try XCTUnwrap(Activity<ConversationActivity>.activities.first { $0.attributes.conversationID == sessionID })
            XCTAssertEqual(activity.attributes.mode, "completion")
            XCTAssertEqual(activity.content.state, .init(status: "finished", detail: "Finished"))
            XCTAssertNil(activity.content.staleDate)
            XCTAssertNil(activity.pushToken, "Completion notices must not subscribe to ongoing work updates")
            activities.reconcile([progress], client: client, installationID: installation, enabled: true)
            XCTAssertEqual(Activity<ConversationActivity>.activities.filter { $0.attributes.conversationID == sessionID }.map(\.id), [activity.id])
            for _ in 0..<120 where activity.activityState == .active || activity.activityState == .stale {
                try await Task.sleep(for: .milliseconds(100))
            }
            XCTAssertTrue(activity.activityState == .ended || activity.activityState == .dismissed, "Completion must disappear without another server event")
            activities.reconcile([progress], client: client, installationID: installation, enabled: true)
            XCTAssertFalse(Activity<ConversationActivity>.activities.contains { $0.attributes.conversationID == sessionID && $0.activityState == .active }, "A dismissed completion must stay dismissed")
        }
        await activities.reset().value
        XCTAssertFalse(requests.contains { $0.httpMethod == "PUT" && $0.url?.path.hasPrefix("/v1/mobile/activities/") == true })
    }

    func testLegacyWorkActivityIsRemovedAndVoiceIsPreserved() async throws {
        let installation = system.currentInstallationID
        let client = APIClient(baseURL: connection.baseURL, token: "fixture", session: transport)
        let activities = ConversationActivities()
        let attributes = ConversationActivity(conversationID: UUID().uuidString, title: "Research", kind: "chat", mode: "work", installationID: installation)
        let content = ActivityContent(state: ConversationActivity.ContentState(status: "working", detail: "Working"), staleDate: Date().addingTimeInterval(-60))
        let legacy = try Activity.request(attributes: attributes, content: content, pushType: .token)
        var voiceAttributes = attributes
        voiceAttributes.mode = "voice"
        let voice = try Activity.request(attributes: voiceAttributes, content: ActivityContent(state: .init(status: "listening", detail: "Listening"), staleDate: nil), pushType: nil)
        activities.reconcile([], client: client, installationID: installation, enabled: false)
        await activities.reset().value
        for _ in 0..<100 where legacy.activityState == .active || legacy.activityState == .stale {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(legacy.activityState == .ended || legacy.activityState == .dismissed)
        XCTAssertEqual(voice.activityState, .active)
        XCTAssertTrue(requests.contains { $0.httpMethod == "DELETE" && $0.url?.path == "/v1/mobile/activities/\(legacy.id)" })
        await voice.end(nil, dismissalPolicy: .immediate)
        for _ in 0..<100 where voice.activityState == .active || voice.activityState == .stale {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(voice.activityState == .ended || voice.activityState == .dismissed)

        let offlineLegacy = try Activity.request(attributes: attributes, content: content, pushType: nil)
        let restarted = ConversationActivities()
        await restarted.reset().value
        for _ in 0..<100 where offlineLegacy.activityState == .active || offlineLegacy.activityState == .stale {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(offlineLegacy.activityState == .ended || offlineLegacy.activityState == .dismissed, "Startup must clear old work even before a server connection exists")
    }

    func testSavedBotAndChatCompletionReachTheActivityThroughRealStores() async throws {
        let previous = try XCTUnwrap(StubBackendURLProtocol.handler)
        var botCompletedAt = Date().addingTimeInterval(-120).ISO8601Format()
        var chatCompletedAt = botCompletedAt
        StubBackendURLProtocol.handler = { request in
            if request.url?.path == "/v1/sessions" {
                let json = """
                {"sessions":[{"id":"chat","slug":"chat","status":"idle","runtime":"acp","created_at":"2026-10-20T10:00:00Z","updated_at":"2026-10-20T10:00:00Z","last_attention_at":"2026-10-20T10:00:00Z","completed_at":"\(chatCompletedAt)"}]}
                """
                return (200, Data(json.utf8))
            }
            let (status, data) = try await previous(request)
            if request.url?.path == "/v1/bots" {
                var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                var bots = try XCTUnwrap(json["bots"] as? [[String: Any]])
                bots[0]["completed_at"] = botCompletedAt
                json["bots"] = bots
                return (status, try JSONSerialization.data(withJSONObject: json))
            }
            return (status, data)
        }
        await bots.refresh()
        await sessions.refreshSessions()
        system.syncProgress()
        XCTAssertEqual(Set(system.progress.map(\.id)), ["primary", "chat"])
        for id in ["primary", "chat"] {
            if id == "primary" {
                botCompletedAt = Date().addingTimeInterval(-1).ISO8601Format()
                await bots.refresh()
            } else {
                chatCompletedAt = Date().addingTimeInterval(-1).ISO8601Format()
                await sessions.refreshSessions()
            }
            system.syncProgress()
            let activity = try XCTUnwrap(Activity<ConversationActivity>.activities.first { $0.attributes.conversationID == id && $0.attributes.mode == "completion" })
            XCTAssertEqual(activity.attributes.kind, id == "primary" ? "bot" : "chat")
            XCTAssertEqual(JazDeepLink.parse(try XCTUnwrap(activity.attributes.url)), id == "primary" ? .bot(id: id, voice: false) : .session(id: id, messageSeq: nil, voice: false))
        }
        system.notificationsEnabled = false
        system.reset()
        await system.activate()
    }

    func testNotificationsOpenTheCorrectConversationAndRepliesUseTheRealAPI() async throws {
        for kind in ["bot", "chat"] {
            let notification = try makeNotification(kind: kind)
            await system.receive(notification)
            XCTAssertEqual(navigation.route, kind == "bot" ? .bot("conversation") : .session("conversation"))
        }
        await system.receive(try makeNotification(reply: "Go ahead"))
        let message = try XCTUnwrap(requests.last(where: { $0.url?.path == "/v1/sessions/conversation/agent/input" }))
        XCTAssertEqual(message.httpMethod, "POST")
        let messageJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: message.bodyData()) as? [String: String])
        XCTAssertEqual(messageJSON["message"], "Go ahead")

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

    func testNativeLiveActivitySwitchUpdatesTheSavedPreference() async throws {
        system.notificationsEnabled = false
        let controller = UIHostingController(rootView: SystemSettingsView().environment(system).preferredColorScheme(.dark))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        var switches: [UISwitch] = []
        for _ in 0..<40 where switches.count < 2 {
            try await Task.sleep(for: .milliseconds(50))
            switches = descendants(controller.view).compactMap { $0 as? UISwitch }
        }
        XCTAssertEqual(switches.count, 2)
        let enabledSwitches = switches.filter(\.isOn)
        XCTAssertEqual(enabledSwitches.count, 1, "Notifications are off and Live Activities are on in this fixture")
        let progressSwitch = try XCTUnwrap(enabledSwitches.first)
        XCTAssertTrue(progressSwitch.isOn)
        progressSwitch.setOn(false, animated: false)
        progressSwitch.sendActions(for: .valueChanged)
        for _ in 0..<20 where system.progressEnabled {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(system.progressEnabled)
        if let output = ProcessInfo.processInfo.environment["JAZ_SYSTEM_SCREENSHOT"] {
            let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
            let snapshot = renderer.image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            try XCTUnwrap(snapshot.pngData()).write(to: URL(fileURLWithPath: output))
        }
    }

    func testSwitchesStaySystemGreenUnderTheAppTint() async throws {
        system.notificationsEnabled = false
        let repository = try XCTUnwrap(connection.repository as? RemoteSessionRepository)
        let voice = repository.makeLiveVoiceSession(sessionID: "primary")
        defer { voice.dispose() }
        let size = CGSize(width: 402, height: 874)
        // The tint `jazApp` gives every view.
        let settings = try showInWindow(SystemSettingsView().environment(system).tint(JazTheme.primary), size: size).window
        defer { settings.isHidden = true }
        let voiceSettings = try showInWindow(LiveVoiceSettingsView(voice: voice).tint(JazTheme.primary), size: size).window
        defer { voiceSettings.isHidden = true }
        var switches: [UISwitch] = []
        let shown = await layoutSettles(settings) {
            switches = settings.descendants(of: UISwitch.self) + voiceSettings.descendants(of: UISwitch.self)
            return switches.count == 3
        }
        XCTAssertTrue(shown, "Notifications, Live Activities and Speaker are the app's switches")
        let dark = UITraitCollection(userInterfaceStyle: .dark)
        let green = try XCTUnwrap(UIColor.systemGreen.resolvedColor(with: dark).cgColor.components)
        for control in switches {
            let fill = try XCTUnwrap(control.onTintColor?.resolvedColor(with: dark).cgColor.components)
            XCTAssertEqual(fill.count, green.count)
            for (component, expected) in zip(fill, green) {
                XCTAssertEqual(component, expected, accuracy: 0.001)
            }
        }
    }

    private func descendants(_ root: UIView) -> [UIView] {
        [root] + root.subviews.flatMap(descendants)
    }

    private func makeNotification(kind: String = "chat", requestID: String? = nil, reply: String? = nil) throws -> ConversationNotification {
        var payload: [String: Any] = [
            "session_id": "conversation", "kind": kind, "installation_id": system.currentInstallationID
        ]
        payload["request_id"] = requestID
        return try XCTUnwrap(ConversationNotification(userInfo: payload, reply: reply))
    }
}
