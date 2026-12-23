import XCTest
@testable import jaz

/// A thread's last turn as desktop draws it while its run is under way,
/// gone quiet, stopped or failed.
@MainActor
final class RunningTurnTests: XCTestCase {
    func testQuietRunKeepsTheTrailingThoughtLiveAlongsideRunningTools() throws {
        let timeline = try timeline(events: [
            tool(at: "08:00:05", calls: [call("build", "make dashboard", kind: "execute", status: "in_progress")]),
            thought(at: "08:00:20")
        ])
        let turn = try XCTUnwrap(timeline.turns.last)
        let stuck = policy(status: "running", acpState: "running")
        XCTAssertFalse(stuck.showsCurrentWork, "The run has gone quiet for too long to count as current work")

        let running = try XCTUnwrap(transcript(timeline, policy: stuck).runningTurn)
        XCTAssertEqual(running.id, turn.id)
        guard case let .event(trailing, _) = try XCTUnwrap(turn.items.last) else {
            return XCTFail("The turn should end on its thought")
        }
        XCTAssertEqual(trailing.type, "acp_thought")
        XCTAssertEqual(running.liveRowID, turn.items.last?.id)
        let activity = try XCTUnwrap(running.activity)
        XCTAssertEqual(activity.activeIDs, Set(turn.items.map(\.id)))
        XCTAssertEqual(activity.current?.id, "build")
    }

    func testAStoppedOrFailedRunFoldsItsLastTurn() throws {
        let timeline = try timeline(events: [
            tool(at: "08:00:05", calls: [call("grep", "grep -c scrap press.log", kind: "execute", status: "failed")])
        ])
        XCTAssertNil(transcript(timeline, policy: policy(status: "idle", acpState: "cancelled")).runningTurn)
        XCTAssertNil(transcript(timeline, policy: policy(status: "error", acpState: "failed")).runningTurn)
    }

    func testNewSendFoldsThePreviousTurnForDisplaySearchAndReplyJumpsTogether() throws {
        let answer = ChatMessage(seq: 2, role: "assistant", content: "Found cached data", createdAt: "2026-11-21T08:00:02Z")
        let timeline = try timeline(events: [thought(at: "08:00:20")], answers: [answer])
        let turn = try XCTUnwrap(timeline.turns.last)
        let entry = ChatTimelineEntry(signature: signature, timeline: timeline)
        let cache = ChatTimelineCache()
        let query = FindQuery("cached")
        let anchor = try XCTUnwrap(answer.messageAddress.replyAnchor)
        let active = ChatTranscript(entry: entry, grouped: true, running: true, sentUsers: [])
        let answerID = TimelineItem.message(answer).id
        let thoughtID = try XCTUnwrap(turn.items.last).id

        XCTAssertEqual(active.sections(for: turn).last?.id, "work:\(turn.id)")
        XCTAssertEqual(cache.findMatches(in: active, query: query).match(at: 0)?.id, answerID)
        XCTAssertEqual(active.replyLocation(anchor)?.sectionLimit, 2)

        let send = LiveTurn(sessionID: "session", user: "Use cached data")
        let input = LiveTurnReconciler.reconcile(messages: [answer], sends: [send])
        let pending = ChatTranscript(entry: entry, grouped: true, running: true, sentUsers: input.sentUsers)
        XCTAssertNil(pending.runningTurn)
        XCTAssertEqual(pending.sections(for: turn).last?.id, answerID)
        let matches = cache.findMatches(in: pending, query: query)
        XCTAssertEqual(matches.match(at: 0)?.id, thoughtID)
        XCTAssertEqual(matches.match(at: 1)?.id, answerID)
        XCTAssertEqual(matches.match(at: 2)?.id, try XCTUnwrap(pending.missingItems.first).id)
        XCTAssertEqual(pending.replyLocation(anchor)?.sectionLimit, 1)
    }

    /// Calls made in parallel arrive in one update and read as desktop's
    /// "Read files"; a later update changes a call in place and adds its own.
    func testCallsMadeInParallelJoinOneRun() throws {
        let parallel = tool(at: "08:00:05", calls: [
            call("p1", "Read line1.log", kind: "read", status: "in_progress"),
            call("p2", "Read line2.log", kind: "read", status: "in_progress"),
            call("p3", "Read line4.log", kind: "read", status: "in_progress")
        ])
        let started = try runCalls(try timeline(events: [parallel]))
        XCTAssertEqual(started.map(\.id), ["p1", "p2", "p3"])
        XCTAssertEqual(ToolRendering.toolRunLabel(started), "Read files")

        let progressed = try runCalls(try timeline(events: [
            parallel,
            tool(at: "08:00:09", calls: [
                call("p2", "Read line2.log", kind: "read", status: "completed"),
                call("count", "grep -c scrap press.log", kind: "execute", status: "in_progress")
            ])
        ]))
        XCTAssertEqual(progressed.map(\.id), ["p1", "p2", "p3", "count"])
        XCTAssertEqual(progressed[1].status, "completed")
        XCTAssertEqual(ToolRendering.toolRunLabel(progressed), "Read files, ran a command")
    }

    /// The last turn's only row, which must be one tool run.
    private func runCalls(_ timeline: TimelineBuild) throws -> [ACPToolCall] {
        let items = try XCTUnwrap(timeline.turns.last).items
        XCTAssertEqual(items.count, 1, "The calls make one run")
        guard case let .tools(calls, _, _) = try XCTUnwrap(items.first) else {
            XCTFail("The turn's row should be a tool run")
            return []
        }
        return calls
    }

    /// A Claude thread last heard from ten minutes ago.
    private func policy(status: String, acpState: String) -> ChatRunPolicy {
        ChatRunPolicy.resolve(
            locallyActive: false,
            sessionStatus: status,
            isACP: true,
            acpState: acpState,
            updatedAt: .now.addingTimeInterval(-600),
            lastActivityAt: nil
        )
    }

    private let signature = ChatTimelineSignature(sessionID: "session", detailRevision: 1, liveEventRevision: 0)

    private func transcript(_ timeline: TimelineBuild, policy: ChatRunPolicy) -> ChatTranscript {
        let entry = ChatTimelineEntry(signature: signature, timeline: timeline)
        return ChatTranscript(entry: entry, grouped: true, running: policy.running, sentUsers: [])
    }

    private func timeline(events: [String], answers: [ChatMessage] = []) throws -> TimelineBuild {
        let messages = try JSONDecoder().decode([ChatMessage].self, from: Data(#"""
        [{"seq":1,"role":"user","content":"Rebuild the scrap dashboard.","blocks":[],"created_at":"2026-11-21T08:00:00Z"}]
        """#.utf8))
        let events = try JSONDecoder().decode([SessionEvent].self, from: Data("[\(events.joined(separator: ","))]".utf8))
        return TimelineBuilder.build(messages: messages + answers, events: events, sessionID: "session")
    }

    private func tool(at time: String, calls: [String]) -> String {
        event(at: time, type: "acp_tool", fields: #""tool_calls":[\#(calls.joined(separator: ","))]"#)
    }

    private func thought(at time: String) -> String {
        event(at: time, type: "acp_thought", fields: #""thought":"The build may need the cached data.""#)
    }

    private func call(_ id: String, _ title: String, kind: String, status: String) -> String {
        #"{"id":"\#(id)","title":"\#(title)","kind":"\#(kind)","status":"\#(status)"}"#
    }

    private func event(at time: String, type: String, fields: String) -> String {
        #"{"session_id":"session","type":"\#(type)","at":"2026-11-21T\#(time)Z","acp":{"id":"session","slug":"session","agent":"claude","session_id":"native","state":"running",\#(fields)}}"#
    }
}
