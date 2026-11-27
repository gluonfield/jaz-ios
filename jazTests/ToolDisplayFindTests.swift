import XCTest
@testable import jaz

final class ToolDisplayFindTests: XCTestCase {
    func testPersistedAndLiveDocumentsIncludeOnlyRenderedGroupSummaries() throws {
        let message = try fixtureMessage()
        let live = fixtureLive(message: message)
        let expected = "Read reasoning Read assistant Read files Read Read Read chart html <div>Read data</div> Read a file Read Read result"

        XCTAssertEqual(TimelineItem.message(message).searchableText, expected)
        XCTAssertEqual(live.assistantSearchableText, expected + " Read error")
        XCTAssertEqual(TextFindHighlighter.occurrenceCount(in: expected, query: "Read"), 10)
        XCTAssertFalse(expected.contains("Read hidden"))
    }

    func testRunAndArtifactOffsetsIncludeTheSummaryExactlyOnce() throws {
        let message = try fixtureMessage()
        let groups = ToolRendering.displayGroups(blocks: message.blocks)
        let liveGroups = ToolRendering.displayGroups(tools: fixtureLive(message: message).tools)
        let highlight = TextFindHighlight(query: "Read", active: true, activeOccurrence: 7, occurrenceOffset: 2)
        let highlights = toolFindHighlights(
            groups.map { ($0.id, ToolRendering.searchableText(group: $0)) },
            startingAt: highlight
        )

        XCTAssertEqual(groups.map(\.id), ["run:first", "artifact:chart", "run:last"])
        XCTAssertEqual(groups.map { ToolRendering.searchableText(group: $0) }, [
            "Read files Read Read",
            "Read chart html <div>Read data</div>",
            "Read a file Read Read result"
        ])
        XCTAssertEqual(highlights["run:first"]?.occurrenceOffset, 2)
        XCTAssertEqual(highlights["artifact:chart"]?.occurrenceOffset, 5)
        XCTAssertEqual(highlights["run:last"]?.occurrenceOffset, 7)
        XCTAssertEqual(
            ToolRendering.searchableText(groups: liveGroups),
            ToolRendering.searchableText(groups: groups)
        )
        let errorOffset = highlight.offset(by: TextFindHighlighter.occurrenceCount(
            in: ToolRendering.searchableText(groups: liveGroups),
            highlight: highlight
        ))
        XCTAssertEqual(errorOffset.occurrenceOffset, 10)
    }

    func testAppendingASecondLiveToolGrowsTheSummaryInPlace() {
        var live = LiveTurn(sessionID: "session", user: "", tools: [
            LiveTool(id: "first", name: "read")
        ])

        XCTAssertEqual(live.assistantSearchableText, "Read a file Read")
        live.tools.append(LiveTool(id: "second", name: "read"))
        XCTAssertEqual(live.assistantSearchableText, "Read files Read Read")
        XCTAssertEqual(TextFindHighlighter.occurrenceCount(in: live.assistantSearchableText, query: "Read"), 3)
    }

    func testInvalidArtifactIndexesItsVisibleErrorInsteadOfHiddenArguments() {
        let groups = ToolRendering.displayGroups(tools: [
            LiveTool(id: "invalid", name: "visualize_show_widget", arguments: "Read hidden"),
            LiveTool(id: "next", name: "read")
        ])

        XCTAssertEqual(groups.map(\.id), ["artifact:invalid", "run:next"])
        XCTAssertEqual(
            ToolRendering.searchableText(groups: groups),
            "Could not render artifact: invalid visualize:show_widget input. Read a file Read"
        )
    }

    private func fixtureMessage() throws -> ChatMessage {
        try JSONDecoder().decode(ChatMessage.self, from: Data(#"""
        {
          "seq": 1,
          "role": "assistant",
          "content": "Read assistant",
          "reasoning": "Read reasoning",
          "created_at": "2026-09-14T12:00:00Z",
          "blocks": [
            {"type": "tool", "id": "first", "name": "read"},
            {"type": "tool", "id": "hidden", "name": "update_plan", "input_json": "Read hidden"},
            {"type": "tool", "id": "second", "name": "read"},
            {
              "type": "tool",
              "id": "chart",
              "name": "visualize_show_widget",
              "input_json": "{\"title\":\"Read chart\",\"widget_code\":\"<div>Read data</div>\",\"artifact_type\":\"html\"}"
            },
            {"type": "tool", "id": "last", "name": "read", "result": "Read result"}
          ]
        }
        """#.utf8))
    }

    private func fixtureLive(message: ChatMessage) -> LiveTurn {
        LiveTurn(
            sessionID: "session",
            user: "",
            assistant: message.content,
            reasoning: message.reasoning ?? "",
            tools: message.blocks.map { block in
                LiveTool(
                    id: block.stableID,
                    name: block.name ?? "tool",
                    arguments: block.inputJSON,
                    result: block.result
                )
            },
            responseError: "Read error"
        )
    }
}
