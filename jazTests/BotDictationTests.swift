import ActivityKit
import SwiftUI
import XCTest
@testable import jaz

/// Start Dictation records outside Jaz; the bot's chat stops or sends the
/// same recording.
@MainActor
final class BotDictationTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var session: URLSession!
    private var endpoint = ""
    private var cloudEndpoint = ""
    private var services: AppServices!
    private var store: BotDictationStore!
    private var engines: [StubDictationEngine] = []
    private var nextEngine: StubDictationEngine?
    private var listeners: IdleTimerGuard!
    private var sent: [String] = []
    private var botListRequests = 0
    private var appActive = true
    private var hasRecordPermission = true
    private var sendStatus = 201

    override func setUp() async throws {
        let id = UUID().uuidString.lowercased()
        suiteName = "BotDictationTests.\(id)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        endpoint = "https://\(id).dictation.invalid"
        cloudEndpoint = "https://\(id).cloud.dictation.invalid"
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DictationURLProtocol.self]
        session = URLSession(configuration: configuration)
        DictationURLProtocol.handler = { [unowned self] request in
            switch request.url?.path {
            case "/health":
                return (200, Data(#"{"ok":true,"auth_required":false}"#.utf8))
            case "/.well-known/jaz-server":
                return (200, Data(#"{"mode":"local","auth":"none","capabilities":{}}"#.utf8))
            case "/v1/auth/me":
                return (200, Data(#"{"role":"member"}"#.utf8))
            case "/v1/bots":
                botListRequests += 1
                return (200, Self.bots)
            case "/v1/skills":
                return (200, Data(#"{"skills":[]}"#.utf8))
            case "/v1/threads/primary/turns":
                let body = try JSONDecoder().decode([String: String].self, from: request.bodyData())
                sent.append(body["text"] ?? "")
                let id = try XCTUnwrap(body["client_request_id"])
                return (sendStatus, Data(ThreadWireFixture.admission(thread: "primary", request: id).utf8))
            default:
                XCTFail("Unexpected request: \(request)")
                throw URLError(.unsupportedURL)
            }
        }
        let settings = BackendSettings(defaults: defaults)
        settings.setBaseURL(endpoint)
        settings.upsertEndpoint(url: endpoint, label: "Local fixture", mode: .local)
        settings.upsertEndpoint(url: cloudEndpoint, label: "Cloud fixture", mode: .cloud)
        settings.setToken("cloud-fixture", for: cloudEndpoint)
        services = AppServices(defaults: defaults, session: session)
        let listeners = IdleTimerGuard { _ in }
        self.listeners = listeners
        let dictation = ComposerDictation(
            idleTimerGuard: listeners,
            notificationCenter: NotificationCenter(),
            backgroundTaskHandler: .init(begin: { _, _ in .invalid }, end: { _ in }),
            makeEngine: { [unowned self] in
                let engine = nextEngine ?? StubDictationEngine()
                nextEngine = nil
                engines.append(engine)
                return engine
            }
        )
        store = BotDictationStore(
            connection: services.connection,
            navigation: services.navigation,
            preferences: services.preferences,
            toasts: services.toasts,
            recorder: dictation,
            listeners: listeners,
            backgroundTasks: .init(begin: { _, _ in .invalid }, end: { _ in }),
            hasRecordPermission: { [unowned self] in hasRecordPermission },
            appActive: { [unowned self] in appActive }
        )
    }

    override func tearDown() async throws {
        store.cancel()
        try await waitUntil { Activity<DictationActivity>.activities.allSatisfy { $0.activityState != .active } }
        await services.connection.finishSavedConnectionVerification()
        session.invalidateAndCancel()
        DictationURLProtocol.handler = nil
        BackendSettings(defaults: defaults).setToken(nil, for: cloudEndpoint)
        defaults.removePersistentDomain(forName: suiteName)
    }

    func testStartDictationRecordsWithoutOpeningASheetAndShowsTheBotInTheIsland() async throws {
        _ = try await intent().perform()

        XCTAssertEqual(store.recording?.destination.botID, "primary")
        XCTAssertNotNil(store.recording?.startedAt)
        XCTAssertEqual(store.recorder.phase, .recording)
        XCTAssertEqual(services.navigation.route, .bot("primary"))
        XCTAssertNil(services.navigation.shortcutDictation)
        XCTAssertTrue(store.records(inChat: "primary"))
        XCTAssertFalse(store.records(inChat: "other"))

        let activity = try XCTUnwrap(Activity<DictationActivity>.activities.first { $0.activityState == .active })
        XCTAssertEqual(activity.attributes.botName, "Primary fixture")
        let avatar = try XCTUnwrap(activity.attributes.avatar)
        let file = try XCTUnwrap(ActivityAvatar.file(avatar))
        XCTAssertNotNil(UIImage(contentsOfFile: file.path), "The island draws the bot's face from the shared container")
        try await waitUntil { activity.content.state.startedAt != nil }

        do {
            _ = try await intent().perform()
            XCTFail("A second shortcut must not replace the recording")
        } catch {
            XCTAssertEqual(error as? ShortcutBotError, .dictationAlreadyOpen)
        }
        XCTAssertEqual(engines.count, 1)
        XCTAssertEqual(sent, [])
    }

    func testTappingTheIslandReturnsToTheRecordingChat() async throws {
        _ = try await intent().perform()
        services.navigation.showFeed()

        XCTAssertTrue(store.open(try XCTUnwrap(DictationActivity.url)))
        XCTAssertEqual(services.navigation.route, .bot("primary"))

        XCTAssertFalse(store.open(try XCTUnwrap(URL(string: "jaz://bots/primary"))), "Other links keep their own routing")
    }

    func testStopKeepsTheWordsAsTheBotsDraftAndEndsTheActivity() async throws {
        services.preferences.setDraft("Note:", for: "primary")
        _ = try await intent().perform()
        engines[0].emit("buy milk", isFinal: true)

        store.stop()
        try await waitUntil { self.store.recording == nil }

        XCTAssertEqual(services.preferences.draft(for: "primary"), "Note: buy milk")
        XCTAssertEqual(sent, [])
        XCTAssertNil(store.error)
        try await waitUntil { Activity<DictationActivity>.activities.allSatisfy { $0.activityState != .active } }
    }

    func testSendFromTheIslandDeliversTheWordsWithoutADraft() async throws {
        _ = try await intent().perform()
        engines[0].emit("Book the flight", isFinal: true)

        _ = try await ControlDictationIntent(.send).perform()
        try await waitUntil { self.store.recording == nil }

        XCTAssertEqual(sent, ["Book the flight"])
        XCTAssertEqual(services.preferences.draft(for: "primary"), "")
        XCTAssertNil(store.error)
    }

    func testFailedFinalizationNeverDeliversPartialSpeech() async throws {
        for inChat in [true, false] {
            services.preferences.setDraft("Note:", for: "primary")
            _ = try await intent().perform()
            let engine = try XCTUnwrap(engines.last)
            engine.finalizeError = NSError(domain: "DictationTests", code: 1)
            engine.emit("partial", isFinal: true)
            try await Task.sleep(for: .milliseconds(20))
            if inChat {
                store.send { _ in XCTFail("sent partial transcript to chat") }
            } else {
                store.send()
            }
            try await waitUntil { self.store.recording == nil }
            XCTAssertTrue(sent.isEmpty)
            XCTAssertEqual(services.preferences.draft(for: "primary"), "Note: partial")
        }
    }

    func testAFailedSendKeepsTheWordsAsADraft() async throws {
        sendStatus = 500
        _ = try await intent().perform()
        engines[0].emit("Book the flight", isFinal: true)

        store.send()
        try await waitUntil { self.store.recording == nil }

        XCTAssertEqual(sent, ["Book the flight"])
        XCTAssertEqual(services.preferences.draft(for: "primary"), "Book the flight")
        XCTAssertNotNil(store.error)
    }

    func testTheOpenChatSendsTheWordsAsItsOwnMessage() async throws {
        _ = try await intent().perform()
        engines[0].emit("Book the flight", isFinal: true)
        var typed: [String] = []

        store.send { typed.append($0) }
        try await waitUntil { self.store.recording == nil }

        XCTAssertEqual(typed, ["Book the flight"])
        XCTAssertEqual(sent, [], "The chat's own send delivers the message")
        XCTAssertEqual(services.preferences.draft(for: "primary"), "")
    }

    func testABotInAnotherWorkspaceRecordsInASheet() async throws {
        let choices = try await BotEntityQuery(connection: services.connection).suggestedEntities()
        let cloud = try XCTUnwrap(choices.first { $0.name == "Other" && $0.workspace?.hasPrefix("Cloud") == true })

        _ = try await intent(bot: cloud).perform()

        XCTAssertEqual(services.navigation.shortcutDictation?.botID, "other")
        XCTAssertNil(services.navigation.route)
        XCTAssertFalse(store.records(inChat: "other"), "Its chat is not in the open workspace")
        XCTAssertEqual(store.recorder.phase, .recording)
    }

    func testUnifiedChatComposerHostsBackgroundDictationAndStopsIntoDraftOnDisappear() async throws {
        _ = try await intent().perform()
        engines[0].emit("call Alpine", isFinal: true)
        let composer = ChatComposer(
            sessionID: "primary",
            fileRoot: nil,
            onSend: { _, _, _, _ in }
        )
        .environment(store)
        .environment(services: services)
        let shown = try showInWindow(AnyView(composer), size: CGSize(width: 390, height: 80))
        defer { shown.window.isHidden = true }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(store.recorder.phase, .recording, "The unified composer keeps recording while mounted")

        shown.host.rootView = AnyView(EmptyView())

        try await waitUntil { self.store.recording == nil }
        XCTAssertEqual(services.preferences.draft(for: "primary"), "call Alpine")
    }

    func testAMicrophoneThatCannotOpenFailsTheShortcutAndLeavesNothingRecording() async throws {
        let engine = StubDictationEngine()
        engine.prepareError = StubError("Allow microphone access for Jaz in Settings.")
        nextEngine = engine

        do {
            _ = try await intent().perform()
            XCTFail("The shortcut must report why it cannot record")
        } catch {
            XCTAssertEqual(error as? ShortcutBotError, .dictationFailed("Allow microphone access for Jaz in Settings."))
        }

        XCTAssertNil(store.recording)
        XCTAssertNil(store.error, "The shortcut already reported the failure")
        XCTAssertNil(services.navigation.route, "A failed start must not alter navigation")
        try await waitUntil { Activity<DictationActivity>.activities.allSatisfy { $0.activityState != .active } }
    }

    func testBackgroundRefusalNeverOpensJazAndFailsCleanly() async throws {
        appActive = false
        let refused = StubDictationEngine()
        refused.startCaptureError = StubError("Session activation failed (NSOSStatusErrorDomain 560557684 '!int')")
        nextEngine = refused

        do {
            _ = try await intent().perform()
            XCTFail("A background refusal must fail without forcing Jaz open")
        } catch {
            XCTAssertEqual(
                error as? ShortcutBotError,
                .dictationFailed("Session activation failed (NSOSStatusErrorDomain 560557684 '!int')")
            )
        }

        XCTAssertEqual(engines.count, 1, "Must not retry by forcing Jaz into the foreground")
        XCTAssertNil(store.recording)
        XCTAssertNil(store.error)
        XCTAssertNil(services.navigation.route)
        XCTAssertNil(services.navigation.shortcutDictation)
        try await waitUntil { Activity<DictationActivity>.activities.allSatisfy { $0.activityState != .active } }
    }

    func testBackgroundStartWithoutMicrophonePermissionFailsImmediately() async throws {
        appActive = false
        hasRecordPermission = false

        do {
            _ = try await intent().perform()
            XCTFail("Background dictation without permission must fail cleanly")
        } catch {
            XCTAssertEqual(
                error as? ShortcutBotError,
                .dictationFailed("Allow Jaz to use the microphone in iPhone Settings.")
            )
        }

        XCTAssertEqual(engines.count, 0, "Must not invoke permission prompt or audio engine in background")
        XCTAssertNil(store.recording)
        XCTAssertNil(services.navigation.route)
        try await waitUntil { Activity<DictationActivity>.activities.allSatisfy { $0.activityState != .active } }
    }

    func testCachedShortcutBotStartsBackgroundDictationWithoutNetworkRoundTrip() async throws {
        _ = try await intent().perform()
        XCTAssertEqual(botListRequests, 1)
        store.cancel()
        try await waitUntil { self.store.recording == nil }

        appActive = false
        _ = try await intent().perform()
        XCTAssertEqual(botListRequests, 1, "Subsequent background starts resolve from cache before opening audio")
        XCTAssertEqual(store.recording?.destination.botID, "primary")
        XCTAssertEqual(store.recorder.phase, .recording)
    }

    func testASystemRefusalIsReportedWithItsCode() {
        let refusal = NSError(
            domain: NSOSStatusErrorDomain,
            code: 561_015_905,
            userInfo: [NSLocalizedDescriptionKey: "Session activation failed"]
        )
        XCTAssertEqual(
            SystemErrorText.describing(refusal),
            "Session activation failed (NSOSStatusErrorDomain 561015905 '!pla')"
        )
        let other = NSError(domain: "com.apple.ActivityKit", code: 7, userInfo: [NSLocalizedDescriptionKey: "Not allowed"])
        XCTAssertEqual(SystemErrorText.describing(other), "Not allowed (com.apple.ActivityKit 7)")
    }

    func testAMicrophoneRefusedInsideJazFailsWithoutLeavingRecordingOpen() async throws {
        let refused = StubDictationEngine()
        refused.startCaptureError = StubError("Session activation failed")
        nextEngine = refused
        let destination = try await services.connection.resolveShortcutBot(nil)

        do {
            try await store.start(destination)
            XCTFail("The shortcut must report why it cannot record")
        } catch {
            XCTAssertEqual(error as? ShortcutBotError, .dictationFailed("Session activation failed"))
        }
        XCTAssertEqual(engines.count, 1)
        XCTAssertNil(store.recording)
    }

    func testCancellingStartDictationWhileOpeningCleansUpRecordingAndActivity() async throws {
        appActive = false
        var enteredPrepare = false
        let slow = StubDictationEngine()
        slow.onPrepare = {
            enteredPrepare = true
            try await Task.sleep(for: .seconds(30))
        }
        nextEngine = slow

        let task = Task {
            _ = try await self.intent().perform()
        }
        try await waitUntil { enteredPrepare }
        task.cancel()
        do {
            try await task.value
            XCTFail("Cancelling an opening dictation must throw CancellationError")
        } catch is CancellationError {
            // Expected
        }

        try await waitUntil { self.store.recording == nil }
        XCTAssertNil(store.recorder.phase)
        XCTAssertNil(services.navigation.route)
        try await waitUntil { Activity<DictationActivity>.activities.allSatisfy { $0.activityState != .active } }
    }

    func testSilenceEndsTheRecordingWithAnErrorInsteadOfADraft() async throws {
        _ = try await intent().perform()

        store.stop()
        try await waitUntil { self.store.recording == nil }

        XCTAssertEqual(store.error, "No speech was detected. Try again.")
        XCTAssertEqual(services.preferences.draft(for: "primary"), "")
    }

    func testAnotherListenerKeepsTheMicrophone() async throws {
        let lease = listeners.acquire()
        defer { lease.invalidate() }

        do {
            _ = try await intent().perform()
            XCTFail("Live voice or another dictation holds the microphone")
        } catch {
            XCTAssertEqual(error as? ShortcutBotError, .dictationAlreadyOpen)
        }
        XCTAssertNil(store.recording)
        XCTAssertEqual(engines.count, 0)
    }

    private func intent(bot: BotEntity? = nil) -> StartDictationIntent {
        StartDictationIntent(bot: bot, connection: services.connection, dictation: store)
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out waiting for the dictation")
                throw URLError(.timedOut)
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private static let bots = Data(#"""
    {"bots":[
      {"id":"other","name":"Other","kind":"bot","main":false,"avatar":{"shape":"triangle","color":"teal"},"unread":false,"status":"idle","updated_at":"2026-10-20T10:00:00Z"},
      {"id":"primary","name":"Primary fixture","kind":"bot","main":true,"avatar":{"shape":"circle","color":"white"},"unread":false,"status":"idle","updated_at":"2026-10-20T10:00:00Z"}
    ]}
    """#.utf8)
}

private final class DictationURLProtocol: StubBackendURLProtocol, @unchecked Sendable {
    @MainActor override class func response(to request: URLRequest) async throws -> (Int, Data) {
        try await XCTUnwrap(handler)(request)
    }
}
