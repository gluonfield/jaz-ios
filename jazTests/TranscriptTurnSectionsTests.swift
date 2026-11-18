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

    func testCodexCompactionStandsApartFromToolRunsAndStaysVisibleAfterTheTurn() throws {
        let messages = try JSONDecoder().decode([ChatMessage].self, from: Data(#"""
        [{"seq":10,"role":"user","content":"Find the fair dates","blocks":[],"created_at":"2026-11-18T04:50:00Z"}]
        """#.utf8))
        let running = TimelineBuilder.build(
            messages: messages,
            events: try compactionEvents(status: "in_progress", includesLaterTool: false),
            sessionID: "session"
        )
        XCTAssertTrue(running.isCompacting)
        XCTAssertEqual(running.items.last.flatMap(compaction), .running)

        let finished = TimelineBuilder.build(
            messages: messages,
            events: try compactionEvents(status: "completed", includesLaterTool: true),
            sessionID: "session"
        )
        XCTAssertFalse(finished.isCompacting)
        let turn = try XCTUnwrap(finished.turns.last)
        XCTAssertEqual(turn.items.map(compaction), [nil, .completed, nil])
        XCTAssertEqual(turn.items.map(\.id), ["tools-search", "compaction-compact", "tools-transcript"])

        let sections = TranscriptTurnSections.inactiveSections(for: turn, timeline: finished)
        let shown = sections.compactMap { section -> TimelineItem? in
            if case let .item(item) = section { return item }
            return nil
        }
        XCTAssertEqual(shown.compactMap(compaction), [.completed])
        XCTAssertEqual(sections.filter(isWork).count, 1)
    }

    func testClaudeCompactionTextIsRecognisedButOrdinaryProseIsNot() {
        XCTAssertEqual(ContextCompaction.phase(ofText: "Compacting..."), .running)
        XCTAssertEqual(ContextCompaction.phase(ofText: "Compacting...\n\nCompacting completed."), .completed)
        XCTAssertEqual(ContextCompaction.phase(ofText: "Compacting...\n\nCompacting failed: prompt too long"), .failed)
        XCTAssertNil(ContextCompaction.phase(ofText: "Compacting the T3 layout now: I'm moving the column in."))
        XCTAssertNil(ContextCompaction.phase(ofText: "Compacting...\n\nCompacting completed.\n\nThe build passes."))
    }

    private func compactionEvents(status: String, includesLaterTool: Bool) throws -> [SessionEvent] {
        let later = includesLaterTool ? #"""
        ,{
          "seq":14,"session_id":"session","type":"acp_tool","at":"2026-11-18T04:51:20Z",
          "acp":{
            "id":"session","slug":"session","agent":"codex","session_id":"native","state":"running",
            "tool_calls":[{"id":"transcript","title":"mcp.granola.get_meeting_transcript","kind":"other","status":"completed"}]
          }
        }
        """# : ""
        return try JSONDecoder().decode([SessionEvent].self, from: Data((#"""
        [{
          "seq":11,"session_id":"session","type":"acp_tool","at":"2026-11-18T04:50:05Z",
          "acp":{
            "id":"session","slug":"session","agent":"codex","session_id":"native","state":"running",
            "tool_calls":[{"id":"search","title":"Web search: fair dates","kind":"fetch","status":"completed"}]
          }
        },{
          "seq":12,"session_id":"session","type":"acp_tool","at":"2026-11-18T04:50:14Z",
          "acp":{
            "id":"session","slug":"session","agent":"codex","session_id":"native","state":"running",
            "tool_calls":[{"id":"compact","title":"Compact conversation","kind":"think","status":"\#(status)"}]
          }
        }
        """# + later + "]").utf8))
    }

    private func compaction(_ item: TimelineItem) -> ContextCompaction? {
        if case let .compaction(compaction, _, _) = item {
            return compaction
        }
        return nil
    }

    private func isWork(_ section: TurnSection) -> Bool {
        if case .work = section {
            return true
        }
        return false
    }
}
