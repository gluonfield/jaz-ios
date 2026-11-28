import XCTest
import SwiftUI
import UIKit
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
         {"kind":"file_edited","at":"2026-10-18T04:00:00Z","title":"MEMORY.md"}
        ]}
        """#.utf8)).items ?? []

        let entries = items.map(BotActivityEntry.init)

        XCTAssertEqual(entries.map(\.title), [
            "Inbox sweep", "Morning inbox", "Morning inbox", "Messaged Researcher",
            "Learned something new", "You edited Memory",
        ])
        XCTAssertEqual(entries.map(\.detail), ["Side chat", "Gmail is not connected", "Skipped", "Can you check the market?", "Memory", nil])
        XCTAssertEqual(entries.map(\.failed), [false, true, false, false, false, false])
        XCTAssertEqual(entries.map(\.target), [.thread("t1"), .routine("l1"), .routine("l1"), .message, .file(.memory), .file(.memory)])
        XCTAssertTrue(items[0].isRunning)
    }

    func testTasksListUnderTheirStatesOpenThenClosedAndStayOutOfActivity() throws {
        let response = try JSONDecoder().decode(BotActivityResponse.self, from: Data(#"""
        {"items":[
          {"kind":"task","at":"2026-11-22T10:00:00Z","title":"Release audit","status":"completed","task":{
            "id":99,"name":"Release audit","request":"Audit the release checklist","status":"completed","opened_at":"2026-11-22T09:00:00Z",
            "threads":[{"id":"t-a","title":"Build check","state":"finished"},{"id":"t-b","title":"Sign-off","state":"finished"}]
          }},
          {"kind":"side_chat","at":"2026-11-22T09:30:00Z","title":"Inbox sweep","thread_id":"t1"},
          {"kind":"task","at":"2026-11-21T10:00:00Z","title":"Old idea","status":"cancelled","task":{
            "id":100,"request":"Old idea","status":"cancelled","opened_at":"2026-11-21T09:00:00Z"
          }}
        ],"owed":[
          {"id":1,"request":"Ship the build","status":"in_progress","moving":true,"opened_at":"2026-11-22T09:00:00Z"},
          {"id":2,"request":"Write the notes","status":"pending","opened_at":"2026-11-22T09:00:00Z"},
          {"id":3,"request":"Pick a date","status":"waiting_for_user","opened_at":"2026-11-22T09:00:00Z"},
          {"id":4,"request":"Announce it","status":"pending","blocked":true,"depends_on":[1],"opened_at":"2026-11-22T09:00:00Z"},
          {"id":5,"request":"Find a route","status":"stopped","opened_at":"2026-11-22T09:00:00Z"},
          {"id":6,"request":"Deliver the report","status":"in_progress","opened_at":"2026-11-22T09:00:00Z","threads":[{"id":"w","title":"Report","state":"finished"}]},
          {"id":7,"request":"Chase the supplier","status":"in_progress","stalled":true,"opened_at":"2026-11-22T09:00:00Z"},
          {"id":8,"request":"Plan the week","status":"in_progress","opened_at":"2026-11-22T09:00:00Z"}
        ],"started":{}}
        """#.utf8))

        let sections = BotTaskSection.sections(response.tasks)

        XCTAssertEqual(sections.map(\.group.title), ["Waiting for you", "In progress", "Queued", "Done", "Stopped"])
        XCTAssertEqual(sections.map { $0.tasks.map(\.id) }, [[3], [1, 6, 7, 8], [2, 4], [99], [5, 100]])
        XCTAssertEqual(
            response.tasks.map(\.task.state.label),
            ["Working", "Not started", "Waiting for you", "Waiting on another task", "Stopped", "Not delivered yet", "Needs follow-up", "In progress", "Done", "Dropped"]
        )
        XCTAssertEqual(
            response.tasks.filter(\.task.state.saysMoreThanGroup).map(\.id),
            [4, 6, 7, 100],
            "A row names its state only when its group does not already say it"
        )
        XCTAssertEqual(sections[3].tasks.first?.closedAt, ISODate.parse("2026-11-22T10:00:00Z"))
        XCTAssertNil(sections[1].tasks.first?.closedAt)
        XCTAssertEqual(response.events.map(\.title), ["Inbox sweep"], "Tasks show under their states alone")

        let open = try JSONDecoder().decode(BotActivityResponse.self, from: Data(#"""
        {"items":[],"owed":[{"id":1,"request":"Ship the build","status":"in_progress","opened_at":"2026-11-22T09:00:00Z"}],"started":{}}
        """#.utf8))
        XCTAssertEqual(BotTaskSection.sections(open.tasks).map(\.group), [.inProgress], "A state with no task is left out")
    }

    func testConnectedThreadsDeduplicatesNestsChildrenAndIncludesFallbackSessions() throws {
        let task = try JSONDecoder().decode(BotTask.self, from: Data(#"""
        {"id":41,"request":"Ship feature","status":"in_progress","opened_at":"2026-11-22T09:00:00Z","threads":[
          {"id":"child-1","title":"Review PR","state":"working"},
          {"id":"worker-1","title":"Implement feature","state":"finished"},
          {"id":"worker-2","title":"Verify staging","state":"gone"},
          {"id":"worker-1","title":"Implement feature","state":"finished"}
        ]}
        """#.utf8))
        let started = try JSONDecoder().decode([String: [BotActivityItem]].self, from: Data(#"""
        {
          "worker-1":[{"kind":"side_chat","at":"2026-11-22T09:05:00Z","title":"Review PR","thread_id":"child-1"}],
          "child-1":[{"kind":"side_chat","at":"2026-11-22T09:06:00Z","title":"Security check","thread_id":"grandchild-1"}]
        }
        """#.utf8))
        let fallbackChild = JazSession(
            id: "fallback-1",
            slug: "staging-check",
            title: "Staging smoke test",
            parentID: "worker-2",
            status: "idle",
            archived: true,
            runtime: "acp",
            createdAt: "2026-11-22T09:10:00Z",
            completedAt: "2026-11-22T09:15:00Z",
            updatedAt: "2026-11-22T09:15:00Z",
            lastAttentionAt: "2026-11-22T09:15:00Z",
            sourceType: "bot_worker"
        )
        let memorySearch = JazSession(
            id: "mem-1",
            slug: "memory-search",
            title: "Memory search",
            parentID: "worker-2",
            status: "idle",
            runtime: "acp",
            createdAt: "2026-11-22T09:11:00Z",
            updatedAt: "2026-11-22T09:11:00Z",
            lastAttentionAt: "2026-11-22T09:11:00Z",
            sourceType: "memory_search"
        )

        let connected = task.connectedThreads(started: started, sessions: [fallbackChild, memorySearch])

        XCTAssertEqual(connected.map(\.id), ["worker-1", "child-1", "grandchild-1", "worker-2", "fallback-1"])
        XCTAssertEqual(connected.map(\.depth), [0, 1, 2, 0, 1])
        if case let .thread(thread) = connected[1].presentation {
            XCTAssertEqual(thread.state, "working", "Direct thread metadata is preserved when nested under its parent")
        } else {
            XCTFail("Expected thread presentation for child-1")
        }
        if case let .thread(fallback) = connected[4].presentation {
            XCTAssertEqual(fallback.state, "gone", "Archived fallback session maps to archived thread state")
        } else {
            XCTFail("Expected thread presentation for fallback-1")
        }
    }

    func testConnectedThreadsHandlesCyclesWithoutDuplicatingOrDroppingThreads() throws {
        let task = try JSONDecoder().decode(BotTask.self, from: Data(#"""
        {"id":42,"request":"Cyclic check","status":"in_progress","opened_at":"2026-11-22T09:00:00Z","threads":[
          {"id":"a","title":"Thread A","state":"working"},
          {"id":"b","title":"Thread B","state":"finished"}
        ]}
        """#.utf8))
        let started = try JSONDecoder().decode([String: [BotActivityItem]].self, from: Data(#"""
        {
          "a":[{"kind":"side_chat","at":"2026-11-22T09:01:00Z","title":"Thread B","thread_id":"b"}],
          "b":[{"kind":"side_chat","at":"2026-11-22T09:02:00Z","title":"Thread A","thread_id":"a"}]
        }
        """#.utf8))

        let connected = task.connectedThreads(started: started)

        XCTAssertEqual(connected.map(\.id), ["a", "b"])
        XCTAssertEqual(connected.map(\.depth), [0, 1])
    }

    func testTaskTitleNormalizesLegacyRequests() throws {
        let named = try JSONDecoder().decode(BotTask.self, from: Data(#"""
        {"id":1,"name":"  Release checklist  ","request":"Long detailed request\nwith extra lines","status":"waiting_for_user","opened_at":"2026-11-22T09:00:00Z"}
        """#.utf8))
        let legacyMultiline = try JSONDecoder().decode(BotTask.self, from: Data(#"""
        {"id":2,"request":"\n  Audit   staging errors; done when all 500s are explained  \nInclude pod logs and traces","status":"in_progress","moving":true,"opened_at":"2026-11-22T09:00:00Z"}
        """#.utf8))

        XCTAssertTrue(named.hasExplicitName)
        XCTAssertEqual(named.displayTitle, "Release checklist")
        XCTAssertFalse(legacyMultiline.hasExplicitName)
        XCTAssertEqual(legacyMultiline.displayTitle, "Audit staging errors")
    }

    func testTaskBriefKeepsACoupleOfLinesAndFullDetailsHoldTheRest() throws {
        func task(request: String, next: String? = nil, name: String? = "Ship it", status: String = "in_progress") -> BotTask {
            BotTask(id: 1, name: name, request: request, next: next, status: status, openedAt: "2026-11-22T09:00:00Z")
        }
        let longRequest = "In the iOS app, redesign the task list so it is calm. Group the tasks by state and leave empty groups out. Keep titles whole and wrapping. Then verify with screenshots, tests and a Release build before reporting a checkpoint to the coordinator."
        let longNote = "Spawn a worker in a fresh worktree to bring the grouped list to the phone; verify with screenshots and tests and a Release build and a strict review and then push the reviewed result upstream once every check has passed"

        let asked = task(request: longRequest)
        XCTAssertEqual(
            asked.brief,
            "In the iOS app, redesign the task list so it is calm. Group the tasks by state and leave empty groups out. Keep titles whole and wrapping.",
            "A long text keeps its whole sentences while they fit"
        )
        XCTAssertEqual(asked.fullDetails, [BotTaskDetail(heading: "Request", text: longRequest)])

        let noted = task(request: longRequest, next: "  Check the\n report  ")
        XCTAssertEqual(noted.brief, "Check the report", "The latest note comes before what was asked")
        XCTAssertEqual(noted.fullDetails.map(\.heading), ["Request", "Next step"], "A note on several lines keeps its lines in the details")

        let wordy = task(request: "Ship it", next: longNote)
        let brief = try XCTUnwrap(wordy.brief)
        XCTAssertTrue(brief.hasSuffix(" the reviewed…"), brief)
        XCTAssertLessThanOrEqual(brief.count, 181)
        XCTAssertTrue(longNote.hasPrefix(brief.dropLast()), "A text with no sentence to stop at keeps its whole words")
        XCTAssertEqual(wordy.fullDetails, [BotTaskDetail(heading: "Next step", text: longNote)], "A request that only repeats the name stays out")

        let stopped = task(request: "Find a usable route", next: "Neither route supports this input.", name: nil, status: "stopped")
        XCTAssertEqual(stopped.brief, "Neither route supports this input.")
        XCTAssertEqual(stopped.fullDetails, [], "Nothing is left to disclose when the brief says it all")
        XCTAssertEqual(task(request: longRequest, next: longNote, status: "cancelled").fullDetails.map(\.heading), ["Request", "Reason"])

        XCTAssertNil(task(request: "Ship it").brief, "A request that only repeats the name is not said twice")
    }
}

/// A bot's panel through the real store over a stubbed backend that keeps
/// file versions and routine runs as the server does.
@MainActor
final class BotPanelTests: XCTestCase {
    private var transport: URLSession!
    private var connection: ConnectionStore!
    private var store: BotStore!
    private var sessions: SessionStore!
    private var file = BotFile(name: .memory, content: "Likes short answers", version: "v1")
    private var saves: [SaveBotFileRequest] = []
    private var savesFail = false
    private var toggleFails = false
    private var routinePaused = false
    private var ran = false
    private var activityJSON = #"{"items":[]}"#
    private var activityFails = false
    private var routinesFail = false

    override func setUp() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        transport = URLSession(configuration: configuration)
        StubBackendURLProtocol.handler = { [unowned self] request in
            try self.respond(to: request)
        }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "BotPanelTests.\(UUID().uuidString)"))
        connection = ConnectionStore(settings: BackendSettings(defaults: defaults), session: transport)
        let error = await connection.connect(rawURL: "https://\(UUID().uuidString.lowercased()).files.invalid/#/connect?key=test-root")
        XCTAssertNil(error)
        sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
        store = BotStore(connection: connection, sessions: sessions, toasts: ToastStore())
    }

    override func tearDown() async throws {
        connection.signOut()
        transport.invalidateAndCancel()
        StubBackendURLProtocol.handler = nil
    }

    func testTasksLoadIndependentlyKeepCachedWorkAndReconcileCompletion() async throws {
        activityJSON = taskActivity
        routinesFail = true
        let panel = store.panel("bot-1")
        await panel.reload()
        let tasks = try XCTUnwrap(panel.activity?.owed)
        XCTAssertEqual(tasks.map(\.status), ["in_progress", "pending", "waiting_for_user"])
        XCTAssertEqual(tasks[1].dependsOn, [41])
        XCTAssertEqual(panel.activity?.started?["worker"]?.first?.threadID, "child")
        XCTAssertTrue(panel.isBusy, "Owned worker motion speeds up polling even when no activity item or routine is running")
        XCTAssertNotNil(panel.loadError)

        routinesFail = false
        activityFails = true
        await panel.reload()
        XCTAssertEqual(panel.activity?.owed, tasks, "A failed refresh preserves the tasks and their workers")
        XCTAssertNotNil(panel.routine("r1"), "An activity failure must not discard a successful routine response")

        activityFails = false
        activityJSON = #"{"items":[{"kind":"commitment","at":"2026-10-24T12:00:00Z","title":"Quote comparison","status":"completed","for":"Planning Bot","thread_id":"worker"}],"owed":[],"started":{}}"#
        await panel.reload()
        XCTAssertEqual(panel.activity?.owed, [])
        XCTAssertFalse(panel.isBusy)
        XCTAssertNil(panel.loadError)
        XCTAssertEqual(panel.activity?.items, [], "Closed tasks from older servers stay out of Activity")
    }

    func testPanelShowsEachResponseBeforeTheOtherFinishes() async throws {
        activityJSON = taskActivity
        for path in ["/v1/loops", "/v1/bots/bot-1/activity"] {
            let panel = BotPanel(botID: "bot-1", connection: connection, toasts: ToastStore(), routineChanged: {})
            let started = expectation(description: "Held \(path)")
            var release: CheckedContinuation<Void, Never>?
            StubBackendURLProtocol.handler = { [unowned self] request in
                if request.url?.path == path {
                    await withCheckedContinuation { continuation in
                        release = continuation
                        started.fulfill()
                    }
                }
                return try self.respond(to: request)
            }
            let loading = Task { await panel.reload() }
            await fulfillment(of: [started], timeout: 3)
            let deadline = ContinuousClock.now.advanced(by: .seconds(1))
            while panel.activity == nil && panel.routines == nil && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            if path == "/v1/loops" {
                XCTAssertEqual(panel.activity?.owed?.count, 3, "Ready tasks must appear while routines are still loading")
                XCTAssertNil(panel.routines)
            } else {
                XCTAssertNotNil(panel.routine("r1"), "Ready routines must appear while activity is still loading")
                XCTAssertNil(panel.activity)
            }
            if path == "/v1/loops" {
                loading.cancel()
            }
            release?.resume()
            await loading.value
            XCTAssertEqual(panel.activity?.owed?.count, 3)
            XCTAssertNil(panel.loadError, "Stopping a refresh must preserve successful data without publishing a cancellation error")
            if path != "/v1/loops" {
                XCTAssertNotNil(panel.routine("r1"))
            }
        }
    }

    func testTasksShowUnderTheirStatesInTheBotPanelAndActivityWhenRoutinesCannotLoad() async throws {
        activityJSON = taskActivity
        routinesFail = true
        await store.refresh()
        let panel = store.panel("bot-1")
        await panel.reload()
        let navigation = NavigationStore(defaults: try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString)))
        let surfaces = [
            AnyView(BotDetailsView(botID: "bot-1", hero: SheetHero()).environment(store).environment(sessions).environment(navigation)),
            AnyView(NavigationStack { BotActivityPage(panel: panel, onOpenThread: { _ in }) }),
        ]
        for (index, surface) in surfaces.enumerated() {
            let (window, _) = try showInWindow(surface, size: CGSize(width: 390, height: 844))
            defer {
                window.isHidden = true
                window.rootViewController = nil
            }
            let rendered = try await renderedText(window, containing: "Queued")
            capture(window, name: "Grouped Tasks \(index) — Phone")
            let headings = ["Waiting for you", "In progress", "Queued"].compactMap { rendered.range(of: $0)?.lowerBound }
            XCTAssertEqual(headings.count, 3, rendered)
            XCTAssertEqual(headings, headings.sorted(), "The states show in their order: \(rendered)")
            XCTAssertTrue(rendered.contains("customer discussion"), "A task's whole name shows, wrapping: \(rendered)")
            XCTAssertTrue(rendered.contains("Waiting on another task"), rendered)
            XCTAssertFalse(rendered.contains("Check the report"), "The task body stays out of the list")
            XCTAssertFalse(rendered.contains("Stopped"), "A state with no task is left out: \(rendered)")
            let list = try XCTUnwrap(window.descendants(of: UICollectionView.self).first)
            let first = index == 0 ? 1 : 0
            XCTAssertEqual((first..<first + 3).map(list.numberOfItems(inSection:)), [1, 1, 1])
            let sections = list.numberOfSections
            activityJSON = #"{"items":[],"owed":[],"started":{}}"#
            await panel.reload()
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while list.numberOfSections != sections - 3 && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            let empty = try await renderedText(window, containing: "Activity")
            XCTAssertFalse(empty.contains("In progress"), empty)
            XCTAssertFalse(empty.contains("No open tasks"), empty)
            XCTAssertEqual(list.numberOfSections, sections - 3)
            activityJSON = taskActivity
            await panel.reload()
        }
    }

    func testThePanelShortensALongListOfDoneTasksAndActivityShowsThemAll() async throws {
        let done = (1...5).map { id in
            #"{"kind":"task","at":"2026-11-2\#(id)T10:00:00Z","title":"Audit \#(id)","status":"completed","task":{"id":\#(id),"name":"Audit \#(id)","request":"Audit","status":"completed","opened_at":"2026-11-20T09:00:00Z"}}"#
        }
        activityJSON = #"{"items":[\#(done.joined(separator: ","))],"owed":[{"id":9,"name":"Ship the build","request":"Ship","status":"in_progress","opened_at":"2026-11-22T09:00:00Z"}],"started":{}}"#
        await store.refresh()
        let panel = store.panel("bot-1")
        await panel.reload()
        let navigation = NavigationStore(defaults: try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString)))
        let surfaces = [
            AnyView(BotDetailsView(botID: "bot-1", hero: SheetHero()).environment(store).environment(sessions).environment(navigation)),
            AnyView(NavigationStack { BotActivityPage(panel: panel, onOpenThread: { _ in }) }),
        ]
        for (index, surface) in surfaces.enumerated() {
            let (window, _) = try showInWindow(surface, size: CGSize(width: 390, height: 844))
            defer {
                window.isHidden = true
                window.rootViewController = nil
            }
            let rendered = try await renderedText(window, containing: "Audit 1")
            capture(window, name: "Done Tasks \(index) — Phone")
            XCTAssertTrue(rendered.contains("Ship the build"), rendered)
            let list = try XCTUnwrap(window.descendants(of: UICollectionView.self).first)
            if index == 0 {
                XCTAssertEqual(list.numberOfItems(inSection: 2), 4, "Three done tasks and the way to all of them")
                XCTAssertTrue(rendered.contains("Show all"), rendered)
                XCTAssertFalse(rendered.contains("Audit 4"), rendered)
            } else {
                XCTAssertEqual(list.numberOfItems(inSection: 1), 5)
                XCTAssertFalse(rendered.contains("Show all"), rendered)
                XCTAssertTrue(rendered.contains("Audit 5"), rendered)
            }
        }
    }

    func testOpenTaskDetailsRefreshAndCloseWithTheTask() async throws {
        activityJSON = taskActivity
        let panel = store.panel("bot-1")
        await panel.reload()
        var opened: [String] = []
        let (window, _) = try showInWindow(
            NavigationStack {
                BotTaskPage(panel: panel, taskID: 41, onOpenThread: { opened.append($0) })
            },
            size: CGSize(width: 390, height: 844)
        )
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        var rendered = try await renderedText(window, containing: "Check the report")
        capture(window, name: "Task Details — Phone")
        XCTAssertTrue(rendered.contains("Check the report"), rendered)
        XCTAssertTrue(rendered.contains("Working"), rendered)
        XCTAssertFalse(rendered.contains("Opened"), "Dates stay behind Full details: \(rendered)")
        XCTAssertTrue(rendered.contains("Quote comparison"))
        XCTAssertTrue(rendered.contains("Review supplier terms"))
        let list = try XCTUnwrap(window.descendants(of: UICollectionView.self).first)
        list.delegate?.collectionView?(list, performPrimaryActionForItemAt: IndexPath(item: 0, section: 1))
        XCTAssertEqual(opened, ["worker"], "Opening a parent must not activate its descendants")
        XCTAssertEqual(list.numberOfItems(inSection: 1), 3, "Every worker needs its own native list action")
        if list.numberOfItems(inSection: 1) == 3 {
            list.delegate?.collectionView?(list, performPrimaryActionForItemAt: IndexPath(item: 1, section: 1))
            XCTAssertEqual(opened, ["worker", "child"], "Opening a descendant must open only its thread")
            list.delegate?.collectionView?(list, performPrimaryActionForItemAt: IndexPath(item: 2, section: 1))
            XCTAssertEqual(opened, ["worker", "child", "grandchild"])
        }
        activityJSON = activityJSON.replacingOccurrences(of: "Check the report", with: "Deliver the verified result")
        await panel.reload()
        rendered = try await renderedText(window, containing: "Deliver the verified result")
        XCTAssertTrue(rendered.contains("Deliver the verified result"), "The open details follow the current task record: \(rendered)")
        XCTAssertFalse(rendered.contains("Check the report"))
        activityJSON = activityJSON.replacingOccurrences(of: "in_progress", with: "waiting_for_user")
        await panel.reload()
        rendered = try await renderedText(window, containing: "Waiting for you")
        capture(window, name: "Task Waiting — Phone")
        XCTAssertTrue(rendered.contains("Waiting for you"), rendered)
        XCTAssertTrue(rendered.contains("Deliver the verified result"), rendered)
        activityJSON = #"{"items":[],"owed":[],"started":{}}"#
        await panel.reload()
        rendered = try await renderedText(window, containing: "This task is closed")
        capture(window, name: "Task Closed — Phone")
        XCTAssertTrue(rendered.contains("This task is closed"), "A completed task must not leave stale details on screen: \(rendered)")
    }

    func testTaskDetailsShowsAllConnectedThreadsAndEachNavigatesToItsThread() async throws {
        activityJSON = #"""
        {"items":[],"owed":[
          {"id":51,"name":"Release prep","request":"Prepare the release notes and verify staging","next":"Verify staging smoke test","status":"in_progress","moving":true,"opened_at":"2026-11-22T10:00:00Z","threads":[
            {"id":"w1","title":"Draft release notes","state":"finished"},
            {"id":"c1","title":"Proofread draft","state":"working"},
            {"id":"w2","title":"Staging deploy","state":"gone"}
          ]}
        ],"started":{
          "w1":[{"kind":"side_chat","at":"2026-11-22T10:05:00Z","title":"Proofread draft","running":true,"status":"running","thread_id":"c1"}],
          "c1":[{"kind":"side_chat","at":"2026-11-22T10:06:00Z","title":"Check links","thread_id":"g1"}]
        }}
        """#
        let fallbackSession = JazSession(
            id: "s2",
            slug: "smoke-test",
            title: "Smoke test run",
            parentID: "w2",
            status: "idle",
            runtime: "acp",
            createdAt: "2026-11-22T10:08:00Z",
            completedAt: "2026-11-22T10:09:00Z",
            updatedAt: "2026-11-22T10:09:00Z",
            lastAttentionAt: "2026-11-22T10:09:00Z",
            sourceType: "bot_worker"
        )
        let panel = store.panel("bot-1")
        await panel.reload()
        var opened: [String] = []
        let (window, _) = try showInWindow(
            NavigationStack {
                BotTaskPage(panel: panel, taskID: 51, sessions: [fallbackSession], onOpenThread: { opened.append($0) })
            },
            size: CGSize(width: 390, height: 844)
        )
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        let rendered = try await renderedText(window, containing: "Smoke test run")
        XCTAssertTrue(rendered.contains("Draft release notes"), rendered)
        XCTAssertTrue(rendered.contains("Proofread draft"), rendered)
        XCTAssertTrue(rendered.contains("Check links"), rendered)
        XCTAssertTrue(rendered.contains("Staging deploy"), rendered)
        XCTAssertTrue(rendered.contains("Smoke test run"), rendered)

        let list = try XCTUnwrap(window.descendants(of: UICollectionView.self).first)
        XCTAssertEqual(list.numberOfItems(inSection: 1), 5, "All five unique connected threads must appear without duplicates")
        for item in 0..<5 {
            list.delegate?.collectionView?(list, performPrimaryActionForItemAt: IndexPath(item: item, section: 1))
        }
        XCTAssertEqual(opened, ["w1", "c1", "g1", "w2", "s2"])
    }

    func testClosedTaskDetailsDisplaysItsConnectedThreads() async throws {
        activityJSON = #"""
        {"items":[
          {"kind":"task","at":"2026-11-22T12:00:00Z","title":"Release audit","status":"completed","task":{
            "id":99,"name":"Release audit","request":"Audit the release checklist","status":"completed","opened_at":"2026-11-22T09:00:00Z",
            "threads":[
              {"id":"t-a","title":"Build check","state":"finished"},
              {"id":"t-b","title":"Sign-off","state":"finished"}
            ]
          }}
        ],"owed":[],"started":{}}
        """#
        let panel = store.panel("bot-1")
        await panel.reload()
        var opened: [String] = []
        let (window, _) = try showInWindow(
            NavigationStack {
                BotTaskPage(panel: panel, taskID: 99, onOpenThread: { opened.append($0) })
            },
            size: CGSize(width: 390, height: 844)
        )
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        let rendered = try await renderedText(window, containing: "Sign-off")
        XCTAssertTrue(rendered.contains("Release audit"), rendered)
        XCTAssertTrue(rendered.contains("Done"), rendered)
        XCTAssertTrue(rendered.contains("Build check"), rendered)
        XCTAssertTrue(rendered.contains("Sign-off"), rendered)

        let list = try XCTUnwrap(window.descendants(of: UICollectionView.self).first)
        XCTAssertEqual(list.numberOfItems(inSection: 1), 2)
        list.delegate?.collectionView?(list, performPrimaryActionForItemAt: IndexPath(item: 0, section: 1))
        list.delegate?.collectionView?(list, performPrimaryActionForItemAt: IndexPath(item: 1, section: 1))
        XCTAssertEqual(opened, ["t-a", "t-b"])
    }

    func testStoppedTaskShowsReasonAndKeepsDormantEvidence() async throws {
        activityJSON = #"{"items":[],"owed":[{"id":44,"request":"Find a usable route","status":"stopped","next":"Checked both routes; neither supports this input. No useful retry condition is known.","opened_at":"2026-10-24T10:00:00Z","threads":[{"id":"worker","title":"Route analysis","state":"finished"}]}]}"#
        let panel = store.panel("bot-1")
        await panel.reload()
        XCTAssertFalse(panel.isBusy)
        let surfaces = [
            AnyView(NavigationStack { BotActivityPage(panel: panel, onOpenThread: { _ in }) }),
            AnyView(NavigationStack { BotTaskPage(panel: panel, taskID: 44, onOpenThread: { _ in }) }),
        ]
        for (index, surface) in surfaces.enumerated() {
            let (window, _) = try showInWindow(surface, size: CGSize(width: 390, height: 844))
            defer {
                window.isHidden = true
                window.rootViewController = nil
            }
            let rendered = try await renderedText(window, containing: "Stopped")
            capture(window, name: "Stopped Task \(index) — Phone")
            XCTAssertTrue(rendered.contains("Stopped"), rendered)
            XCTAssertFalse(rendered.contains("Active"), rendered)
            if index == 0 {
                XCTAssertFalse(rendered.contains("Checked both routes"), "The reason stays out of the list: \(rendered)")
            } else {
                XCTAssertTrue(rendered.contains("Checked both routes"), rendered)
                XCTAssertTrue(rendered.contains("Route analysis"), rendered)
            }
        }
    }

    private var taskActivity: String {
        #"""
        {"items":[],"owed":[
          {"id":41,"request":"Compare supplier quotations and explain the material, tooling and delivery differences before the next customer discussion","next":"Check the report","status":"in_progress","moving":true,"opened_at":"2026-10-24T10:00:00Z","threads":[{"id":"worker","title":"Quote comparison","state":"finished"}]},
          {"id":42,"request":"Prepare the purchasing plan","status":"pending","blocked":true,"depends_on":[41],"opened_at":"2026-10-24T10:01:00Z"},
          {"id":43,"request":"Confirm the delivery destination","status":"waiting_for_user","opened_at":"2026-10-24T10:02:00Z"}
        ],"started":{"worker":[{"kind":"side_chat","at":"2026-10-24T10:03:00Z","title":"Review supplier terms","running":true,"status":"running","thread_id":"child"}],"child":[{"kind":"side_chat","at":"2026-10-24T10:04:00Z","title":"Verify freight","thread_id":"grandchild"}]}}
        """#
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

    func testIdentityPanelReflectsDraftSaveFailuresAndOptimisticRoutineToggleRollsBack() async throws {
        let panel = store.panel("bot-1")
        await panel.reload()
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

    func testTaskDetailsKeepTheFullRequestAndNoteBehindFullDetails() async throws {
        let request = "Fix the iOS bot header transition so the zoom respects Reduce Motion and the name lands where the bar draws it. Include regression tests for BotDetailsView and attach screenshots of both appearances."
        let note = "Run simulator verification on the rebased branch.\\nThen send the checkpoint with the screenshots."
        activityJSON = #"""
        {"items":[],"owed":[
          {"id":61,"name":"Fix bot header transition","request":"\#(request)","next":"\#(note)","status":"in_progress","moving":true,"check_at":"2026-11-22T12:00:00Z","opened_at":"2026-11-22T10:00:00Z","threads":[{"id":"w1","title":"Header transition","state":"working"}]}
        ],"started":{
          "w1":[{"kind":"side_chat","at":"2026-11-22T10:06:00Z","title":"Reduce motion check","thread_id":"c1"}]
        }}
        """#
        await store.refresh()
        let panel = store.panel("bot-1")
        await panel.reload()

        var opened: [String] = []
        let (window, _) = try showInWindow(
            NavigationStack { BotTaskPage(panel: panel, taskID: 61, onOpenThread: { opened.append($0) }) },
            size: CGSize(width: 390, height: 844)
        )
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        var rendered = try await renderedText(window, containing: "Full details")
        capture(window, name: "Task Brief — Phone")
        XCTAssertTrue(rendered.contains("Fix bot header transition"), rendered)
        XCTAssertTrue(rendered.contains("Run simulator verification"), "The latest note shows in brief: \(rendered)")
        XCTAssertFalse(rendered.contains("Include regression tests"), "The full request waits behind Full details: \(rendered)")
        XCTAssertFalse(rendered.contains("Next step"), rendered)
        XCTAssertFalse(rendered.contains("Opened"), rendered)
        XCTAssertTrue(rendered.contains("Header transition"), rendered)
        XCTAssertTrue(rendered.contains("Reduce motion check"), rendered)
        let list = try XCTUnwrap(window.descendants(of: UICollectionView.self).first)
        XCTAssertEqual(list.numberOfItems(inSection: 1), 2)
        list.delegate?.collectionView?(list, performPrimaryActionForItemAt: IndexPath(item: 0, section: 1))
        list.delegate?.collectionView?(list, performPrimaryActionForItemAt: IndexPath(item: 1, section: 1))
        XCTAssertEqual(opened, ["w1", "c1"])

        XCTAssertEqual(list.numberOfItems(inSection: 2), 1, "Full details start closed")
        list.delegate?.collectionView?(list, performPrimaryActionForItemAt: IndexPath(item: 0, section: 2))
        rendered = try await renderedText(window, containing: "Include regression tests")
        capture(window, name: "Task Full Details — Phone")
        XCTAssertTrue(rendered.contains("Include regression tests"), "Full details hold the whole request: \(rendered)")
        XCTAssertTrue(rendered.contains("Request"), rendered)
        XCTAssertTrue(rendered.contains("Next step"), rendered)
        list.scrollToItem(at: IndexPath(item: list.numberOfItems(inSection: 2) - 1, section: 2), at: .bottom, animated: false)
        rendered = try await renderedText(window, containing: "Next check")
        XCTAssertTrue(rendered.contains("Opened"), rendered)
        XCTAssertTrue(rendered.contains("Next check"), rendered)
    }

    func testBotChatHeaderTransitionSourceRendersInNavigationStack() async throws {
        await store.refresh()
        let streams = StreamCoordinator(connection: connection, sessionStore: sessions, toastStore: ToastStore())
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "BotHeaderTest.\(UUID().uuidString)"))
        let navigation = NavigationStore(defaults: defaults)
        let (window, _) = try showInWindow(
            NavigationStack {
                BotChatView(botID: "bot-1")
            }
            .environment(connection)
            .environment(store)
            .environment(sessions)
            .environment(sessions.uploads)
            .environment(streams)
            .environment(navigation)
            .environment(AppPreferences(defaults: defaults))
            .environment(WorkspaceFileStore(connection: connection))
            .environment(ThreadContextStore(connection: connection))
            .environment(SkillCatalogStore(connection: connection)),
            size: CGSize(width: 390, height: 844)
        )
        defer {
            streams.clear()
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
        file = BotFile(name: .memory, content: content, version: "v\(Int(file.version.dropFirst())! + 1)")
    }

    private func respond(to request: URLRequest) throws -> (Int, Data) {
        let encoder = JSONEncoder()
        switch (request.httpMethod ?? "GET", request.url?.path) {
        case ("GET", "/v1/bots/bot-1/activity"):
            return (activityFails ? 503 : 200, Data(activityJSON.utf8))
        case ("GET", "/v1/bots"):
            return (200, Data(#"{"bots":[{"id":"bot-1","kind":"bot","name":"Planning Bot","avatar":{"shape":"circle","color":"gray"},"unread":false,"status":"idle","updated_at":"2026-10-24T10:00:00Z"}]}"#.utf8))
        case ("GET", "/v1/loops"):
            if routinesFail {
                return (503, Data(#"{"error":"Unavailable"}"#.utf8))
            }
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
