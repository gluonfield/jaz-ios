import XCTest
@testable import jaz

/// A thread's last turn as desktop draws it while its run is under way,
/// gone quiet, stopped or failed.
@MainActor
final class RunningTurnTests: XCTestCase {
    /// However long a run marked running has been quiet, its last turn stays
    /// open, and only its trailing row is live: a command left running earlier
    /// stops spinning, and the thought after it reads "Thinking".
    func testAStuckRunKeepsItsLastTurnOpenWithOnlyItsTrailingRowLive() throws {
        let timeline = try timeline(events: [
            tool(at: "08:00:05", calls: [call("build", "make dashboard", kind: "execute", status: "in_progress")]),
            thought(at: "08:00:20")
        ])
        let turn = try XCTUnwrap(timeline.turns.last)
        let stuck = policy(status: "running", acpState: "running")
        XCTAssertFalse(stuck.showsCurrentWork, "The run has gone quiet for too long to count as current work")

        let running = try XCTUnwrap(RunningTurn(turns: timeline.turns, policy: stuck))
        XCTAssertEqual(running.id, turn.id)
        guard case let .event(trailing, _) = try XCTUnwrap(turn.items.last) else {
            return XCTFail("The turn should end on its thought")
        }
        XCTAssertEqual(trailing.type, "acp_thought")
        XCTAssertEqual(running.liveRowID, turn.items.last?.id)
        XCTAssertNotEqual(running.liveRowID, turn.items.first?.id, "The earlier command is no longer live")
    }

    func testAStoppedOrFailedRunFoldsItsLastTurn() throws {
        let timeline = try timeline(events: [
            tool(at: "08:00:05", calls: [call("grep", "grep -c scrap press.log", kind: "execute", status: "failed")])
        ])
        XCTAssertNil(RunningTurn(turns: timeline.turns, policy: policy(status: "idle", acpState: "cancelled")))
        XCTAssertNil(RunningTurn(turns: timeline.turns, policy: policy(status: "error", acpState: "failed")))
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

    private func timeline(events: [String]) throws -> TimelineBuild {
        let messages = try JSONDecoder().decode([ChatMessage].self, from: Data(#"""
        [{"seq":1,"role":"user","content":"Rebuild the scrap dashboard.","blocks":[],"created_at":"2026-11-21T08:00:00Z"}]
        """#.utf8))
        let events = try JSONDecoder().decode([SessionEvent].self, from: Data("[\(events.joined(separator: ","))]".utf8))
        return TimelineBuilder.build(messages: messages, events: events, sessionID: "session")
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
