import XCTest
import SwiftUI
import UIKit
import WebKit
import Vision
@testable import jaz

/// Routines read as the desktop reads them.
final class BotRoutineWordingTests: XCTestCase {
    func testSchedulesReadAsPlainWordsAndOddOnesLeaveTheNextRunToSpeak() {
        let cases = [
            "0 */2 * * *": "Every 2 hours",
            "*/15 * * * *": "Every 15 minutes",
            "0 * * * *": "Hourly",
            "0 9-18/2 * * 1-5": "Weekdays · Every 2 hours, 9 AM–6 PM",
            "0 9-17 * * *": "Hourly, 9 AM–5 PM",
            "30 9 * * *": "Daily · 9:30 AM",
            "0 9,17 * * 1-5": "Weekdays · 9:00 AM, 5:00 PM",
            "0 8 * * 1": "Mondays · 8:00 AM",
            "0 9 1 * *": "",
            "5 4 * * 2,4": "",
        ]
        for (expr, label) in cases {
            XCTAssertEqual(RoutineSchedule.compact(expr, paused: false), label, expr)
        }
        XCTAssertEqual(RoutineSchedule.compact("0 */2 * * *", paused: true), "Manual")
    }

    func testARoutineThatCatchesUpOnMissedRunsSaysSoWhereItIsListed() throws {
        let daily = try routine(#"{"id":"r","name":"Daily","status":"active","schedule":{"expr":"30 9 * * *"},"when_missed":"catch_up"}"#)
        XCTAssertEqual(daily.when, "Daily · 9:30 AM · catches up if missed")
        let skips = try routine(#"{"id":"r","name":"Daily","status":"active","schedule":{"expr":"30 9 * * *"},"when_missed":"skip"}"#)
        XCTAssertEqual(skips.when, "Daily · 9:30 AM")
        let mail = try routine(#"{"id":"r","name":"Mail","status":"active","schedule":{"expr":""},"trigger":{"kind":"gmail","from":"ujjwal"},"when_missed":"catch_up"}"#)
        XCTAssertEqual(mail.when, "New Gmail from ujjwal · catches up if missed")
        let hook = try routine(#"{"id":"r","name":"Hook","status":"active","schedule":{"expr":""},"trigger":{"kind":"webhook"},"when_missed":"catch_up"}"#)
        XCTAssertEqual(hook.when, "Webhook")
    }

    func testRoutinesKnowHowOftenTheyRun() throws {
        let cases: [String: RoutineCadence] = [
            "*/30 * * * *": .throughTheDay,
            "0 9-17 * * 1-5": .throughTheDay,
            "0 10 * * *": .daily,
            "0 9,17 * * 1-5": .weekdays,
            "0 8 * * 1": .weekly,
            "0 9 1 * *": .other,
        ]
        for (expr, cadence) in cases {
            XCTAssertEqual(try routine(#"{"id":"r","name":"R","status":"active","schedule":{"expr":"\#(expr)"}}"#).cadence, cadence, expr)
        }
        XCTAssertEqual(try routine(#"{"id":"r","name":"R","status":"active","trigger":{"kind":"gmail"}}"#).cadence, .onArrival)
    }

    private func routine(_ json: String) throws -> BotRoutine {
        try JSONDecoder().decode(BotRoutine.self, from: Data(json.utf8))
    }
}

/// A bot's panel through the real store over a stubbed backend that keeps
/// file versions and routine runs as the server does.
@MainActor
final class BotPanelTests: XCTestCase {
    private var transport: URLSession!
    private var services: AppServices!
    private var connection: ConnectionStore { services.connection }
    private var store: BotStore { services.bots }
    private var file = FileResponse(name: "MEMORY.md", content: "Likes short answers", version: "v1", updatedAt: "2026-12-20T10:00:00Z")
    private var saves: [SaveRequest] = []
    private var savesFail = false
    private var toggleFails = false
    private var routinePaused = false
    private var ran = false
    private var answers: [String]?
    private var limits: [String] = []
    private var failOlder = false
    private var standaloneQuestion = false

    override func setUp() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        transport = URLSession(configuration: configuration)
        StubBackendURLProtocol.handler = { [unowned self] request in
            try self.respond(to: request)
        }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "BotPanelTests.\(UUID().uuidString)"))
        services = AppServices(defaults: defaults, session: transport)
        let error = await connection.connect(rawURL: "https://\(UUID().uuidString.lowercased()).files.invalid/#/connect?key=test-root")
        XCTAssertNil(error)
    }

    override func tearDown() async throws {
        services.streams.clear()
        connection.signOut()
        services = nil
        transport.invalidateAndCancel()
        StubBackendURLProtocol.handler = nil
    }

    private func renderedText(_ window: UIWindow, containing text: String) async throws -> String {
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        var recognized = ""
        repeat {
            window.layoutIfNeeded()
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["en-US"]
            try VNImageRequestHandler(cgImage: XCTUnwrap(snapshot(window).cgImage)).perform([request])
            recognized = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            if recognized.contains(text) {
                return recognized
            }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        return recognized
    }

    private func snapshot(_ window: UIWindow) -> UIImage {
        UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
    }

    private func capture(_ window: UIWindow, name: String) {
        let attachment = XCTAttachment(image: snapshot(window))
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testThreadHistoryExpandsWithoutLosingActiveWorkersOrTheLastGoodPage() async throws {
        let panel = store.panel("bot-1")
        await panel.load(.tasks)
        let page = try XCTUnwrap(panel.threads)
        XCTAssertEqual(page.threads.map(\.section), [.waiting, .working, .resolved, .stopped])
        XCTAssertEqual(page.threads.first?.description, "Choose the regions for the next report.")
        XCTAssertTrue(panel.isBusy(.tasks))
        XCTAssertEqual(page.more, true)

        failOlder = true
        await panel.load(.tasks, older: true)
        XCTAssertEqual(panel.threads, page)
        XCTAssertNotNil(panel.loads[.tasks]?.error)
        XCTAssertEqual(panel.loads[.tasks]?.older, true)
        failOlder = false
        await panel.load(.tasks, older: true)
        await panel.load(.tasks)
        XCTAssertEqual(limits, ["50", "100", "100", "100"])
        XCTAssertNil(panel.loads[.tasks])
        XCTAssertNil(panel.threads?.more)
        XCTAssertEqual(panel.threads?.threads.map(\.id), ["worker-7", "worker-6", "worker-5", "worker-4", "worker-3"])
    }

    func testRefreshAfterAnswerSupersedesHistoryWithoutLosingTheLargerWindow() async throws {
        let panel = store.panel("bot-1")
        await panel.load(.tasks)
        let started = expectation(description: "History request started")
        var resumeHistory: CheckedContinuation<Void, Never>?
        StubBackendURLProtocol.handler = { [unowned self] request in
            let response = try self.respond(to: request)
            if self.limits.count == 2 {
                await withCheckedContinuation { continuation in
                    resumeHistory = continuation
                    started.fulfill()
                }
            }
            return response
        }

        let older = Task { await panel.load(.tasks, older: true) }
        await fulfillment(of: [started], timeout: 3)
        answers = ["Europe"]
        await panel.load(.tasks)
        resumeHistory?.resume()
        await older.value
        XCTAssertEqual(limits, ["50", "100", "100"])
        XCTAssertEqual(panel.threads?.threads.first?.section, .working)
        XCTAssertEqual(panel.threads?.threads.last?.id, "worker-3")
    }

    func testFreeTextReplacesASingleChoiceButAddsToMultipleSelections() throws {
        let single = ACPQuestion(id: "period", question: "When?")
        let multiple = ACPQuestion(id: "region", question: "Where?", multiSelect: true)
        let form = ACPPermission(id: "ask-1", questions: [single, multiple])
        var answers = QuestionAnswers()
        answers.pick("This week", for: single)
        answers[text: single] = "   "
        answers.pick("Europe", for: multiple)
        XCTAssertNil(answers.response(to: form))
        answers[text: single] = " Next week "
        answers.pick("Asia", for: multiple)
        answers.pick("Europe", for: multiple)
        answers[text: multiple] = " Africa "
        let first = try XCTUnwrap(answers.response(to: form)?.answers)
        XCTAssertEqual(first["period"]?.answers, ["Next week"])
        XCTAssertEqual(first["region"]?.answers, ["Asia", "Africa"])

        answers.pick("Today", for: single)
        answers[text: multiple] = "Asia"
        let changed = try XCTUnwrap(answers.response(to: form)?.answers)
        XCTAssertEqual(changed["period"]?.answers, ["Today"])
        XCTAssertEqual(changed["region"]?.answers, ["Asia"])
    }

    func testCloudBotQuestionUsesItsOwnerAndStructuredAnswers() async throws {
        let repo = CloudSessionRepository(client: APIClient(baseURL: "https://cloud.invalid", token: "test", session: transport))
        let page = try await repo.botThreads(botID: "bot-1", limit: 50)
        let event = try XCTUnwrap(page.threads.first?.questions?.first)
        XCTAssertEqual(event.sessionID, "bot-1")
        XCTAssertEqual(event.permission?.questions?.first?.multiSelect, true)
        try await repo.answerInteractive(sessionID: event.sessionID, request: InteractiveResponseRequest(
            requestID: event.permission?.id,
            answers: ["region": InteractiveAnswerValue(answers: ["Europe", "Asia"])]
        ))
        XCTAssertEqual(answers, ["Europe", "Asia"])
        let refreshed = try await repo.botThreads(botID: "bot-1", limit: 50)
        XCTAssertFalse(refreshed.threads.contains { $0.section == .waiting })
    }

    func testArtifactsFollowTheOpaqueCursorAndPreferTheSavedAppToItsWidget() async throws {
        let panel = store.panel("bot-1")
        await panel.load(.artifacts)
        XCTAssertEqual(panel.artifacts?.items.map(\.id), ["app_summary", "widget:00000000000000000003"])
        XCTAssertEqual(panel.artifacts?.next, "1780000000000000.widget:00000000000000000003")
        await panel.load(.artifacts, older: true)
        XCTAssertEqual(panel.artifacts?.items.map(\.id), ["app_summary", "app_saved", "app_plan"])
        XCTAssertNil(panel.artifacts?.next)
    }

    private func withDetails(_ check: (UIWindow, NavigationStore) async throws -> Void) async throws {
        await store.refresh()
        await services.sessions.loadMetadata()
        let (window, _) = try showInWindow(
            BotDetailsView(botID: "bot-1", hero: SheetHero())
                .environment(services: services)
        )
        defer {
            AccessibilityAutomation.restore()
            window.isHidden = true
            window.rootViewController = nil
        }
        XCTAssertTrue(AccessibilityAutomation.turnOn())
        let loaded = await layoutSettles(window) { self.store.panel("bot-1").threads != nil }
        XCTAssertTrue(loaded)
        try await check(window, services.navigation)
    }

    private func press(_ label: String, in window: UIWindow) async {
        let activated = await window.activate(label)
        XCTAssertTrue(activated, label)
    }

    private func select(_ tab: BotPanel.Tab, in window: UIWindow) throws {
        let picker = try XCTUnwrap(window.descendants(of: UISegmentedControl.self).first)
        picker.selectedSegmentIndex = try XCTUnwrap(BotPanel.Tab.allCases.firstIndex(of: tab))
        picker.sendActions(for: .valueChanged)
    }

    private func checkAppearance(
        _ window: UIWindow, name: String, showing text: String,
        ready: (ColorScheme) -> Bool = { _ in true }
    ) async throws {
        for (style, mode) in [(UIUserInterfaceStyle.light, "light"), (.dark, "dark")] {
            window.overrideUserInterfaceStyle = style
            let rendered = await layoutSettles(window, within: .seconds(10)) { ready(style == .dark ? .dark : .light) }
            XCTAssertTrue(rendered, "\(name) in \(mode)")
            let words = try await renderedText(window, containing: text)
            capture(window, name: "\(name)-\(mode)")
            XCTAssertTrue(words.contains(text), words)
        }
    }

    func testUnassignedBotQuestionNeedsNoSyntheticWorkerOrStoppedSection() async throws {
        standaloneQuestion = true
        try await withDetails { window, navigation in
            let words = try await renderedText(window, containing: "Which regions")
            XCTAssertTrue(words.contains("Which regions"), words)
            XCTAssertFalse(words.contains("Stopped"), words)
            XCTAssertFalse(words.contains("Open thread"), words)
            await press("Europe", in: window)
            await press("Submit", in: window)
            let answered = await layoutSettles(window) { self.store.panel("bot-1").threads?.questions == nil }
            XCTAssertTrue(answered)
            XCTAssertEqual(answers, ["Europe"])
            XCTAssertNil(navigation.route)
        }
    }

    func testWaitingThreadOpensTheWorkerWithoutSubmittingItsQuestion() async throws {
        try await withDetails { window, navigation in
            await press("Market research", in: window)
            await press("Open thread", in: window)
            XCTAssertNil(answers)
            XCTAssertEqual(navigation.route, .session("worker-7"))
        }
    }

    func testTasksExpandAnAnswerInPlaceThenOpenTheWorker() async throws {
        try await withDetails { window, navigation in
            try await checkAppearance(window, name: "tasks", showing: "Choose the regions")
            XCTAssertFalse(window.containsAccessibilityElement("Budget review"))
            await press("Stopped, 1", in: window)
            let expanded = await layoutSettles(window) { window.containsAccessibilityElement("Budget review") }
            XCTAssertTrue(expanded)
            await press("Stopped, 1", in: window)
            await press("Market research", in: window)
            await press("Europe", in: window)
            await press("Asia", in: window)
            try await checkAppearance(window, name: "answer", showing: "Open thread")
            XCTAssertNil(navigation.route)
            await press("Submit", in: window)
            let refreshed = await layoutSettles(window) {
                self.store.panel("bot-1").threads?.threads.first?.section == .working
            }
            XCTAssertTrue(refreshed)
            XCTAssertEqual(answers, ["Europe", "Asia"])
            await press("Weekly briefing", in: window)
            XCTAssertEqual(navigation.route, .session("worker-6"))
        }
    }

    func testArtifactsRenderAndOpenBothKindsOfPage() async throws {
        try await withDetails { window, _ in
            try select(.artifacts, in: window)
            try await checkAppearance(window, name: "artifacts", showing: "Daily totals") { scheme in
                [self.summaryHTML, self.widgetHTML].allSatisfy { html in
                    AppPagePreviewRenderer.shared.cached(.init(html: html, colorScheme: scheme)) != nil
                }
            }
            for (name, content) in [("Week in focus", "Weekly target"), ("Daily totals", "Orders today")] {
                await press(name, in: window)
                let webView = try await findWebView(in: window)
                let opened = await layoutSettles(window) { !webView.isLoading }
                XCTAssertTrue(opened)
                let body = try await webView.evaluateJavaScript("document.body.innerText") as? String
                XCTAssertTrue(body?.contains(content) == true, body ?? "")
                await press("Close", in: window)
                let closed = await layoutSettles(window) { window.rootViewController?.presentedViewController == nil }
                XCTAssertTrue(closed)
            }
        }
    }

    func testRoutinesAndIdentityIncludeSettingsAndTheAvatarPicker() async throws {
        try await withDetails { window, _ in
            try select(.routines, in: window)
            try await checkAppearance(window, name: "routines", showing: "Inbox sweep")
            try select(.identity, in: window)
            try await checkAppearance(window, name: "identity", showing: "Memory")
            let words = try await renderedText(window, containing: "Model")
            for text in ["Instructions", "Agent", "Model"] {
                XCTAssertTrue(words.contains(text), words)
            }
            await press("Change face", in: window)
            let picker = await layoutSettles(window) {
                window.containsAccessibilityElement("teal") && window.containsAccessibilityElement("circle")
            }
            XCTAssertTrue(picker)
        }
    }

    func testRunNowShowsTheQueuedRunAtOnceAndSpeedsUpPolling() async throws {
        let panel = store.panel("bot-1")
        await panel.load(.routines)
        let routine = try XCTUnwrap(panel.routine("r1"))
        await panel.keepRunsLoaded("r1")
        XCTAssertEqual(panel.runs["r1"]?.map(\.status), [.ok])
        XCTAssertFalse(panel.isBusy(.routines))

        await panel.run(routine)

        XCTAssertEqual(panel.runs["r1"]?.map(\.status), [.starting, .ok], "The routine's page shows the queued run without waiting for a poll")
        XCTAssertEqual(panel.routine("r1")?.lastRunStatus, .starting)
        XCTAssertTrue(panel.isBusy(.routines), "The panel polls every 3s from now on")
        XCTAssertTrue(panel.isRunning("r1"), "The runs poll every 2s from now on")
    }

    func testKeepingMyEditSavesItOverWhatTheBotWroteMeanwhile() async throws {
        let draft = try await openMemory()
        botWrites("Likes short answers. Works in London.")

        draft.edit("Likes long answers")
        await draft.save()

        XCTAssertEqual(draft.state, .conflict, "A save over a stale version is refused, not forced")
        XCTAssertEqual(file.content, "Likes short answers. Works in London.")
        XCTAssertTrue(draft.isPending)

        await draft.keepMine()

        XCTAssertEqual(draft.state, .saved)
        XCTAssertFalse(draft.isPending)
        XCTAssertEqual(file.content, "Likes long answers")
        XCTAssertEqual(saves.map(\.version), ["v1", "v2"], "The second save goes over the bot's version")
        XCTAssertEqual(store.panel("bot-1").files?[.memory]?.version, file.version, "The panel shows the saved version")
    }

    func testUsingTheirsDropsMyEditForTheBotsVersion() async throws {
        let draft = try await openMemory()
        botWrites("Works in London.")
        draft.edit("Mine")
        await draft.save()
        XCTAssertEqual(draft.state, .conflict)

        await draft.takeTheirs()

        XCTAssertEqual(draft.text, "Works in London.")
        XCTAssertEqual(draft.state, .saved)
        XCTAssertFalse(draft.isPending)
        XCTAssertEqual(saves.count, 1, "Taking theirs writes nothing")
    }

    func testWhatIsTypedWhileASaveIsUnderWaySavesNextOverTheNewVersion() async throws {
        let draft = try await openMemory()
        draft.edit("Likes long answers")
        let first = Task {
            await draft.save()
        }
        while draft.state != .saving {
            await Task.yield()
        }

        draft.edit("Likes long answers with examples")
        await draft.save()
        await first.value

        XCTAssertEqual(saves.map(\.content), ["Likes long answers", "Likes long answers with examples"])
        XCTAssertEqual(saves.map(\.version), ["v1", "v2"], "The second save goes over the version the first wrote")
        XCTAssertEqual(file.content, "Likes long answers with examples")
        XCTAssertEqual(draft.state, .saved)
        XCTAssertFalse(draft.isPending)
    }

    func testAnEditThatCouldNotSaveIsThereWhenTheEditorOpensAgain() async throws {
        let draft = try await openMemory()
        savesFail = true
        draft.edit("Likes long answers")
        // Leaving the editor saves.
        await draft.save()
        guard case .failed = draft.state else {
            return XCTFail("A failed save says so, got \(draft.state)")
        }

        let reopened = try await openMemory()

        XCTAssertTrue(reopened === draft, "Leaving the editor keeps the unsaved edit")
        XCTAssertEqual(reopened.text, "Likes long answers")

        savesFail = false
        await reopened.save()
        XCTAssertEqual(reopened.state, .saved)
        XCTAssertEqual(file.content, "Likes long answers", "Retrying saves the kept edit")
    }

    func testDiscardingReturnsToTheFileAndTheNextVisitReadsItAfresh() async throws {
        let draft = try await openMemory()
        savesFail = true
        draft.edit("Likes long answers")
        await draft.save()

        draft.discard()

        XCTAssertEqual(draft.text, "Likes short answers")
        XCTAssertFalse(draft.isPending)
        botWrites("Works in London.")
        let reopened = try await openMemory()
        XCTAssertEqual(reopened.text, "Works in London.", "Nothing kept, so the editor reads the file as it is now")
    }

    func testIdentityPanelReflectsDraftSaveFailuresAndOptimisticRoutineToggleRollsBack() async throws {
        let panel = store.panel("bot-1")
        await panel.load(.routines)
        let draft = try await panel.draft(.memory)
        savesFail = true
        draft.edit("Updated memory note")
        await draft.save()
        XCTAssertEqual(panel.draftStatusLabel(.memory), "Couldn't save")
        if case .failed = panel.draftState(.memory) {
            // Expected failure state surfaced to BotIdentitySection.
        } else {
            XCTFail("Expected failed draft state, got \(String(describing: panel.draftState(.memory)))")
        }
        savesFail = false
        await draft.save()
        XCTAssertNil(panel.draftStatusLabel(.memory))

        let routine = try XCTUnwrap(panel.routine("r1"))
        XCTAssertFalse(routine.isPaused)
        toggleFails = true
        await panel.toggle(routine)
        XCTAssertFalse(try XCTUnwrap(panel.routine("r1")?.isPaused), "Failed toggle must roll back to active")

        toggleFails = false
        await panel.toggle(routine)
        XCTAssertTrue(try XCTUnwrap(panel.routine("r1")?.isPaused))
    }

    func testBotChatHeaderTransitionSourceRendersInNavigationStack() async throws {
        await store.refresh()
        let (window, _) = try showInWindow(
            NavigationStack {
                BotChatView(botID: "bot-1")
            }
            .environment(services: services),
            size: CGSize(width: 390, height: 844)
        )
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        let rendered = try await renderedText(window, containing: "Planning Bot")
        XCTAssertTrue(rendered.contains("Planning Bot"), rendered)
    }

    private func openMemory() async throws -> BotFileDraft {
        try await store.panel("bot-1").draft(.memory)
    }

    private func botWrites(_ content: String) {
        file = FileResponse(name: "MEMORY.md", content: content, version: "v\(Int(file.version.dropFirst())! + 1)")
    }

    private func respond(to request: URLRequest) throws -> (Int, Data) {
        let encoder = JSONEncoder()
        switch (request.httpMethod ?? "GET", request.url?.path) {
        case ("GET", "/v1/bots"):
            return (200, Data(#"{"bots":[{"id":"bot-1","kind":"bot","name":"Planning Bot","agent":"codex","avatar":{"shape":"circle","color":"teal"},"unread":false,"status":"idle","updated_at":"2026-10-24T10:00:00Z"}]}"#.utf8))
        case ("GET", "/v1/settings/agents"):
            return (200, Data(#"""
            {"agents":["codex"],"acp":{"codex":{"enabled":true,"model":"default"}},
             "acp_options":{"codex":{"models":[{"value":"default","label":"Default","reasoning":{"status":"ready","efforts":["low","medium","high"],"default_effort":"medium"}}]}}}
            """#.utf8))
        case ("GET", "/v1/bots/bot-1/threads"):
            let limit = try XCTUnwrap(request.url?.query?.split(separator: "=").last)
            limits.append(String(limit))
            if failOlder { return (503, Data("{}".utf8)) }
            return (200, threads(includeOlder: limit == "100"))
        case ("POST", "/v1/sessions/bot-1/interactive-response"), ("POST", "/v1/threads/bot-1/interactive-response"):
            let cloud = request.url?.host == "cloud.invalid"
            XCTAssertEqual(request.url?.path, cloud ? "/v1/threads/bot-1/interactive-response" : "/v1/sessions/bot-1/interactive-response")
            let response = try XCTUnwrap(JSONSerialization.jsonObject(with: request.bodyData()) as? [String: Any])
            XCTAssertEqual(response["request_id"] as? String, "ask-1")
            let values = try XCTUnwrap(response["answers"] as? [String: [String: [String]]])
            answers = values["region"]?["answers"]
            if cloud { return (201, Data(ThreadWireFixture.admission(thread: "bot-1").utf8)) }
            return (200, Data(#"{"ok":true}"#.utf8))
        case ("GET", "/v1/threads/bot-1/messages"):
            return (200, Data(#"""
            {"session":{"id":"bot-1","slug":"planner","title":"Planning Bot","status":"idle","runtime":"acp","source_type":"bot",
            "created_at":"2026-10-11T08:00:00Z","updated_at":"2026-10-11T09:30:00Z","last_attention_at":"2026-10-11T09:30:00Z"},
            "messages":[],"events":[]}
            """#.utf8))
        case ("GET", "/v1/bots/bot-1/artifacts"):
            if let query = request.url?.query?.removingPercentEncoding {
                XCTAssertEqual(query, "before=1780000000000000.widget:00000000000000000003")
                let source = ArtifactEvent(title: "Week in focus", widgetCode: widgetHTML).sourceKey
                return (200, Data(#"""
                {"items":[{"id":"app_saved","title":"Week in focus","source_key":"\#(source)","updated_at":"2026-05-25T08:00:00Z"},
                          {"id":"app_plan","title":"Launch plan","updated_at":"2026-05-24T08:00:00Z"}]}
                """#.utf8))
            }
            return (200, Data(#"""
            {"items":[{"id":"app_summary","title":"Daily totals","updated_at":"2026-05-29T12:00:00Z"},
                      {"id":"widget:00000000000000000003","title":"Week in focus","updated_at":"2026-05-28T20:26:40Z",
                       "widget":{"title":"Week in focus","widget_code":"\#(widgetHTML)","artifact_type":"html"}}],
             "next":"1780000000000000.widget:00000000000000000003"}
            """#.utf8))
        case ("GET", "/v1/apps"):
            return (200, Data(#"""
            {"apps":[{"id":"app_summary","title":"Daily totals","kind":"artifact","visibility":"private",
            "current_version":1,"is_owner":true,"can_edit":true,"updated_at":"2026-05-29T12:00:00Z"}]}
            """#.utf8))
        case ("POST", "/v1/apps/app_summary/ticket"):
            return (200, Data(#"{"ticket":"read-summary","entry_path":"index.html"}"#.utf8))
        case ("GET", "/app-content/app_summary"):
            return (200, Data(summaryHTML.utf8))
        case ("GET", "/v1/loops"):
            let status = ran ? "starting" : "ok"
            let routineStatus = routinePaused ? "paused" : "active"
            return (200, Data(#"{"loops":[{"id":"r1","name":"Inbox sweep","status":"\#(routineStatus)","schedule":{"expr":"0 9 * * *"},"last_run_status":"\#(status)"}]}"#.utf8))
        case ("PATCH", "/v1/loops/r1"):
            if toggleFails {
                return (500, Data(#"{"error":"toggle failed"}"#.utf8))
            }
            let body = try request.bodyData()
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            routinePaused = (payload["status"] as? String) == "paused"
            return (200, Data("{}".utf8))
        case ("POST", "/v1/loops/r1/run"):
            ran = true
            return (200, Data("{}".utf8))
        case ("GET", "/v1/loops/r1"):
            let queued = ran ? #"{"id":"run-2","status":"starting"},"# : ""
            return (200, Data(#"{"runs":[\#(queued){"id":"run-1","status":"ok"}]}"#.utf8))
        case ("GET", "/v1/bots/bot-1/files"):
            return (200, try encoder.encode(["files": [file, FileResponse(name: "AGENTS.md", content: "", version: "")]]))
        case ("PUT", "/v1/bots/bot-1/files/MEMORY.md"):
            let body = try request.bodyData()
            let save = try JSONDecoder().decode(SaveRequest.self, from: body)
            saves.append(save)
            if savesFail {
                return (500, Data(#"{"error":"disk full"}"#.utf8))
            }
            guard save.version == file.version else {
                return (409, try encoder.encode(file))
            }
            botWrites(save.content)
            return (200, try encoder.encode(file))
        default:
            return (404, Data("{}".utf8))
        }
    }

    private let summaryHTML = #"""
    <body style="background:#e1efe9;color:#054939;font:26px system-ui;padding:24px">Orders today<h1 style="margin:6px 0">1,247</h1>
    <svg width="330" height="92"><path stroke="#318067" stroke-width="7" fill="none" d="M0 84L55 40L102 57L187 24L242 38L322 4"/></svg>
    """#

    private let widgetHTML = "<div style='background:#ebe6ff;color:#433573;font:32px system-ui;padding:24px;height:100vh'>Weekly target<h1 style='margin:4px 0'>78%</h1><progress value='78' max='100'></progress></div>"

    // protocol.BotThreadPage binds the bot's question to worker-7. The
    // worker is the navigation target, but the form belongs to bot-1.
    private func threads(includeOlder: Bool) -> Data {
        let now = Date()
        func ago(_ minutes: Int) -> String {
            ISO8601DateFormatter().string(from: now.addingTimeInterval(-60 * Double(minutes)))
        }
        let binding = standaloneQuestion ? "" : #""worker_thread_id":"worker-7","#
        let question = #"""
        "questions":[{"session_id":"bot-1","seq":5,"type":"permission_request","at":"\#(ago(2))",
            "permission":{"id":"ask-1","title":"Questions","status":"pending","session_id":"bot-1",\#(binding)"questions":[
                {"id":"region","question":"Which regions should I include?","is_other":true,"multi_select":true,
                 "options":[{"label":"Europe"},{"label":"Asia"}]}
            ]}}]
        """#
        if standaloneQuestion {
            return Data((answers == nil ? #"{"threads":[],\#(question)}"# : #"{"threads":[]}"#).utf8)
        }
        let state = answers == nil ? #""section":"waiting",\#(question)"# : #""section":"working""#
        let older = includeOlder ? #",{"id":"worker-3","title":"Travel plans","section":"resolved","updated_at":"\#(ago(810))"}"# : ""
        let more = includeOlder ? "" : #","more":true"#
        return Data(#"""
        {"threads":[
          {"id":"worker-7","title":"Market research","description":"Choose the regions for the next report.","updated_at":"\#(ago(2))",\#(state)},
          {"id":"worker-6","title":"Weekly briefing","description":"Reviewing the latest project updates.","section":"working","updated_at":"\#(ago(6))"},
          {"id":"worker-5","title":"Meeting notes","section":"resolved","updated_at":"\#(ago(60))"},
          {"id":"worker-4","title":"Budget review","section":"stopped","updated_at":"\#(ago(90))"}\#(older)
        ]\#(more)}
        """#.utf8)
    }

    private struct FileResponse: Encodable {
        let name: String
        let content: String
        let version: String
        var updatedAt: String?

        enum CodingKeys: String, CodingKey {
            case name, content, version
            case updatedAt = "updated_at"
        }
    }

    private struct SaveRequest: Decodable {
        let content: String
        let version: String
    }
}
