import XCTest
@testable import jaz

final class ToolDisplayFindTests: XCTestCase {
    func testDocumentsIncludeOnlyRenderedGroupSummaries() throws {
        let message = try fixtureMessage()
        let expected = ["Read files", "Read", "Read", "Read chart", "html", "<div>Read data</div>", "Read", "Read result"]
        let saved = TranscriptFindContent(message: message)

        XCTAssertEqual(saved.details, expected)
        XCTAssertEqual(saved.count(query: FindQuery("Read")), 9)
    }

    func testRunAndArtifactOffsetsIncludeTheSummaryExactlyOnce() throws {
        let message = try fixtureMessage()
        let groups = ToolRendering.displayGroups(blocks: message.blocks)
        let highlight = TextFindHighlight(query: "Read", active: true, activeOccurrence: 7, occurrenceOffset: 2)
        let highlights = toolFindHighlights(
            groups.map { ($0.id, ToolRendering.searchableText(group: $0)) },
            startingAt: highlight
        )

        XCTAssertEqual(groups.map(\.id), ["run:first", "artifact:chart", "run:last"])
        XCTAssertEqual(groups.map { ToolRendering.searchableText(group: $0) }, [
            "Read files Read Read",
            "Read chart html <div>Read data</div>",
            "Read Read result"
        ])
        XCTAssertEqual(highlights["run:first"]?.occurrenceOffset, 2)
        XCTAssertEqual(highlights["artifact:chart"]?.occurrenceOffset, 5)
        XCTAssertEqual(highlights["run:last"]?.occurrenceOffset, 7)
        let errorOffset = highlight.offset(by: TextFindHighlighter.occurrenceCount(
            in: ToolRendering.searchableText(groups: groups),
            highlight: highlight
        ))
        XCTAssertEqual(errorOffset.occurrenceOffset, 9)
    }

    func testInvalidArtifactIndexesItsVisibleErrorInsteadOfHiddenArguments() {
        let groups = ToolRendering.displayGroups(blocks: [
            MessageBlock(type: "tool", id: "invalid", name: "show_widget", inputJSON: "Read hidden"),
            MessageBlock(type: "tool", id: "next", name: "read")
        ])

        XCTAssertEqual(groups.map(\.id), ["artifact:invalid", "run:next"])
        XCTAssertEqual(
            ToolRendering.searchableText(groups: groups),
            "Could not render widget: invalid show_widget input. Read"
        )
    }

    func testOnlyKnownWidgetGuideNamesAreHidden() {
        let guideNames = [
            "widget_guide", "mcp_jaztools_widget_guide", "mcp__jaztools__widget_guide", "mcp.jaztools.widget_guide",
            "artifact_guide", "mcp_jaztools_artifact_guide",
            "visualise_read_me", "mcp_jaztools_visualise_read_me",
            "visualize_read_me", "mcp_jaztools_visualize_read_me", "visualize:read_me"
        ]
        let names = guideNames + ["mcp_other_widget_guide", "read"]
        let tools = names.map { MessageBlock(type: "tool", id: $0, name: $0) }
        let groups = ToolRendering.displayGroups(blocks: tools)

        guard case let .run(_, visibleTools)? = groups.first else {
            return XCTFail("Expected one tool run")
        }
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(visibleTools.map(\.toolName), ["mcp_other_widget_guide", "read"])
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
            {"type": "tool", "id": "plan", "name": "update_plan", "input_json": "Read hidden"},
            {"type": "tool", "id": "guide", "name": "widget_guide", "input_json": "Read hidden"},
            {"type": "tool", "id": "second", "name": "read"},
            {
              "type": "tool",
              "id": "chart",
              "name": "show_widget",
              "input_json": "{\"title\":\"Read chart\",\"html\":\"<div>Read data</div>\"}"
            },
            {"type": "tool", "id": "last", "name": "read", "result": "Read result"}
          ]
        }
        """#.utf8))
    }
}
