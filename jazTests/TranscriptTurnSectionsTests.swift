import XCTest
@testable import jaz

final class TranscriptTurnSectionsTests: XCTestCase {
    func testPrependingHistoryPreservesExistingTurnAndWorkIdentity() throws {
        let messages = try JSONDecoder().decode([ChatMessage].self, from: Data(#"""
        [
          {"seq":10,"role":"user","content":"Earlier question","blocks":[],"created_at":"2026-09-14T12:00:10Z"},
          {"seq":20,"role":"user","content":"Inspect the robot controller","blocks":[],"created_at":"2026-09-14T12:00:20Z"},
          {"seq":22,"role":"assistant","content":"The controller is ready.","blocks":[],"created_at":"2026-09-14T12:00:22Z"}
        ]
        """#.utf8))
        let events = try JSONDecoder().decode([SessionEvent].self, from: Data(#"""
        [{
          "seq":21,"session_id":"session","type":"acp_tool","at":"2026-09-14T12:00:21Z",
          "acp":{
            "id":"session","slug":"session","agent":"codex","session_id":"native","state":"completed",
            "tool_calls":[{"id":"inspect-controller","title":"Read controller","kind":"read","status":"completed"}]
          }
        }]
        """#.utf8))
        let recent = TimelineBuilder.build(
            messages: Array(messages.dropFirst()),
            events: events,
            sessionID: "session"
        )
        let expanded = TimelineBuilder.build(
            messages: messages,
            events: events,
            sessionID: "session"
        )
        let originalTurn = try XCTUnwrap(recent.turns.last)
        let retainedTurn = try XCTUnwrap(expanded.turns.last)

        XCTAssertNotEqual(originalTurn.index, retainedTurn.index)
        XCTAssertEqual(originalTurn.id, retainedTurn.id)
        let originalSections = TranscriptTurnSections.inactiveSections(for: originalTurn, timeline: recent)
        let retainedSections = TranscriptTurnSections.inactiveSections(for: retainedTurn, timeline: expanded)
        XCTAssertEqual(originalSections.map(\.id), retainedSections.map(\.id))
        XCTAssertEqual(originalSections.filter(isWork).count, 1)
        XCTAssertEqual(retainedSections.filter(isWork).count, 1)
    }

    private func isWork(_ section: TurnSection) -> Bool {
        if case .work = section {
            return true
        }
        return false
    }
}
