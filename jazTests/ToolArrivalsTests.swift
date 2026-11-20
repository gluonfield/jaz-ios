import XCTest
@testable import jaz

/// Which tool calls sweep in: those delivered live during the turn, the
/// first time the thread shows them.
@MainActor
final class ToolArrivalsTests: XCTestCase {
    func testOnlyCallsDeliveredLiveDuringTheTurnArrive() throws {
        let messages = try JSONDecoder().decode([ChatMessage].self, from: Data(#"""
        [
          {"seq":1,"role":"user","content":"Check the old controller","blocks":[],"created_at":"2026-11-20T08:00:05Z"},
          {"seq":3,"role":"assistant","content":"It is fine.","blocks":[],"created_at":"2026-11-20T08:00:15Z"},
          {"seq":4,"role":"user","content":"Inspect the new controller","blocks":[],"created_at":"2026-11-20T08:00:20Z"}
        ]
        """#.utf8))
        let stored = try toolEvents([(2, "read-old", "completed"), (5, "inspect", "in_progress")])
        let arrivals = ToolArrivals()

        // The thread opens mid-turn: what it shows renders as it is.
        let opened = try currentTurnTools(TimelineBuilder.build(messages: messages, events: stored, sessionID: "session"))
        XCTAssertEqual(opened, ["inspect"])
        XCTAssertEqual(arrivals.arrived(shown: opened, live: [], sessionID: "session"), [])
        arrivals.commit(shown: opened, sessionID: "session")

        // The stream finishes the call already shown and delivers a new one.
        let live = try toolEvents([(6, "inspect", "completed"), (7, "run-tests", "in_progress")])
        let liveIDs: Set<String> = ["inspect", "run-tests"]
        let streamed = try currentTurnTools(TimelineBuilder.build(messages: messages, events: stored, liveEvents: live, sessionID: "session"))
        XCTAssertEqual(arrivals.arrived(shown: streamed, live: liveIDs, sessionID: "session"), ["run-tests"])
        arrivals.commit(shown: streamed, sessionID: "session")

        // Once shown, the new call's updates do not bring it in again.
        XCTAssertEqual(arrivals.arrived(shown: streamed, live: liveIDs, sessionID: "session"), [])

        // A call that comes with a refreshed record was not delivered live.
        let recorded = try toolEvents([(8, "lint", "completed")])
        let refreshed = try currentTurnTools(TimelineBuilder.build(messages: messages, events: stored + live + recorded, sessionID: "session"))
        XCTAssertEqual(refreshed, ["inspect", "run-tests", "lint"])
        XCTAssertEqual(arrivals.arrived(shown: refreshed, live: liveIDs, sessionID: "session"), [])

        // Another thread starts over: what it shows on opening renders as it is.
        XCTAssertEqual(arrivals.arrived(shown: ["probe"], live: ["probe"], sessionID: "other"), [])
    }

    private func currentTurnTools(_ timeline: TimelineBuild) throws -> Set<String> {
        try XCTUnwrap(timeline.turns.last).toolCallIDs
    }

    private func toolEvents(_ calls: [(seq: Int, id: String, status: String)]) throws -> [SessionEvent] {
        let events = calls.map { call in
            #"""
            {"seq":\#(call.seq),"session_id":"session","type":"acp_tool","at":"2026-11-20T08:00:\#(call.seq * 5)Z",
             "acp":{"id":"session","slug":"session","agent":"codex","session_id":"native","state":"running",
                    "tool_calls":[{"id":"\#(call.id)","title":"Run \#(call.id)","kind":"execute","status":"\#(call.status)"}]}}
            """#
        }
        return try JSONDecoder().decode([SessionEvent].self, from: Data("[\(events.joined(separator: ","))]".utf8))
    }
}
