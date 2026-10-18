import XCTest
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

    func testRoutinesGroupByHowOftenTheyRun() throws {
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

/// A bot's activity, as its panel lists it.
final class BotActivityTests: XCTestCase {
    func testActivitySaysWhatHappenedAndOpensWhatItConcerns() throws {
        let items = try JSONDecoder().decode(BotActivityResponse.self, from: Data(#"""
        {"items":[
         {"kind":"side_chat","at":"2026-10-18T10:00:00Z","running":true,"title":"Inbox sweep","thread_id":"t1"},
         {"kind":"routine","at":"2026-10-18T09:00:00Z","title":"Morning inbox","status":"error","text":"Gmail is not connected","loop_id":"l1"},
         {"kind":"routine","at":"2026-10-18T08:00:00Z","title":"Morning inbox","status":"skipped","loop_id":"l1"},
         {"kind":"message_sent","at":"2026-10-18T07:00:00Z","title":"Researcher","text":"Can you check the market?"},
         {"kind":"file_changed","at":"2026-10-18T06:00:00Z","title":"MEMORY.md"},
         {"kind":"file_changed","at":"2026-10-18T05:00:00Z","title":"AGENTS.md"},
         {"kind":"file_edited","at":"2026-10-18T04:00:00Z","title":"MEMORY.md"}
        ]}
        """#.utf8)).items ?? []

        let entries = items.map(BotActivityEntry.init)

        XCTAssertEqual(entries.map(\.title), [
            "Inbox sweep", "Morning inbox", "Morning inbox", "Messaged Researcher",
            "Learned something new", "Updated Agents", "You edited Memory",
        ])
        XCTAssertEqual(entries.map(\.detail), ["Side chat", "Gmail is not connected", "Skipped", "Can you check the market?", "Memory", nil, nil])
        XCTAssertEqual(entries.map(\.failed), [false, true, false, false, false, false, false])
        XCTAssertEqual(entries.map(\.target), [.thread("t1"), .routine("l1"), .routine("l1"), .message, .file(.memory), .file(.agents), .file(.memory)])
        XCTAssertTrue(items[0].isRunning)
    }
}

/// A bot's panel through the real store over a stubbed backend that keeps
/// file versions and routine runs as the server does.
@MainActor
final class BotPanelTests: XCTestCase {
    private var transport: URLSession!
    private var connection: ConnectionStore!
    private var store: BotStore!
    private var file = BotFile(name: .memory, content: "Likes short answers", version: "v1")
    private var saves: [SaveBotFileRequest] = []
    private var savesFail = false
    private var ran = false

    override func setUp() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        transport = URLSession(configuration: configuration)
        StubBackendURLProtocol.handler = { [unowned self] request in
            try self.respond(to: request)
        }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "BotPanelTests.\(UUID().uuidString)"))
        connection = ConnectionStore(settings: BackendSettings(defaults: defaults), identity: DeviceIdentity(), session: transport)
        let error = await connection.connect(rawURL: "https://\(UUID().uuidString.lowercased()).files.invalid/#/connect?key=test-root")
        XCTAssertNil(error)
        let sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
        store = BotStore(connection: connection, sessions: sessions, toasts: ToastStore())
    }

    override func tearDown() async throws {
        connection.signOut()
        transport.invalidateAndCancel()
        StubBackendURLProtocol.handler = nil
    }

    func testRunNowShowsTheQueuedRunAtOnceAndSpeedsUpPolling() async throws {
        let panel = store.panel("bot-1")
        await panel.reload()
        let routine = try XCTUnwrap(panel.routine("r1"))
        await panel.keepRunsLoaded("r1")
        XCTAssertEqual(panel.runs["r1"]?.map(\.status), [.ok])
        XCTAssertFalse(panel.isBusy)

        await panel.run(routine)

        XCTAssertEqual(panel.runs["r1"]?.map(\.status), [.starting, .ok], "The routine's page shows the queued run without waiting for a poll")
        XCTAssertEqual(panel.routine("r1")?.lastRunStatus, .starting)
        XCTAssertTrue(panel.isBusy, "The panel polls every 3s from now on")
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

    private func openMemory() async throws -> BotFileDraft {
        try await store.panel("bot-1").draft(.memory)
    }

    private func botWrites(_ content: String) {
        file = BotFile(name: .memory, content: content, version: "v\(Int(file.version.dropFirst())! + 1)")
    }

    private func respond(to request: URLRequest) throws -> (Int, Data) {
        let encoder = JSONEncoder()
        switch (request.httpMethod ?? "GET", request.url?.path) {
        case ("GET", "/v1/bots/bot-1/activity"):
            return (200, Data(#"{"items":[]}"#.utf8))
        case ("GET", "/v1/bots"):
            return (200, Data(#"{"bots":[]}"#.utf8))
        case ("GET", "/v1/loops"):
            let status = ran ? "starting" : "ok"
            return (200, Data(#"{"loops":[{"id":"r1","name":"Inbox sweep","status":"active","schedule":{"expr":"0 9 * * *"},"last_run_status":"\#(status)"}]}"#.utf8))
        case ("POST", "/v1/loops/r1/run"):
            ran = true
            return (200, Data("{}".utf8))
        case ("GET", "/v1/loops/r1"):
            let queued = ran ? #"{"id":"run-2","status":"starting"},"# : ""
            return (200, Data(#"{"runs":[\#(queued){"id":"run-1","status":"ok"}]}"#.utf8))
        case ("GET", "/v1/bots/bot-1/files"):
            return (200, try encoder.encode(["files": [file, BotFile(name: .agents, content: "", version: "")]]))
        case ("PUT", "/v1/bots/bot-1/files/MEMORY.md"):
            let body = try request.bodyData()
            let save = try JSONDecoder().decode(SaveRequest.self, from: body)
            saves.append(SaveBotFileRequest(content: save.content, version: save.version))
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

    private struct SaveRequest: Decodable {
        var content: String
        var version: String
    }
}
