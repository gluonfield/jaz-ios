import XCTest
@testable import jaz

final class ToolDisplayFindTests: XCTestCase {
    func testPersistedAndLiveDocumentsIncludeOnlyRenderedGroupSummaries() throws {
        let message = try fixtureMessage()
        let live = fixtureLive(message: message)
        let expected = ["Read files", "Read", "Read", "Read chart", "html", "<div>Read data</div>", "Read a file", "Read", "Read result"]
        let saved = TranscriptFindContent(message: message)
        let running = TranscriptFindContent(live: live)

        XCTAssertEqual(saved.details, expected)
        XCTAssertEqual(running.details, expected + ["Read error"])
        XCTAssertEqual(saved.count(query: FindQuery("Read")), 10)
        XCTAssertEqual(running.count(query: FindQuery("Read")), 11)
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

        XCTAssertEqual(TranscriptFindContent(live: live).details, ["Read a file", "Read"])
        live.tools.append(LiveTool(id: "second", name: "read"))
        let content = TranscriptFindContent(live: live)
        XCTAssertEqual(content.details, ["Read files", "Read", "Read"])
        XCTAssertEqual(content.count(query: FindQuery("Read")), 3)
    }

    func testInvalidArtifactIndexesItsVisibleErrorInsteadOfHiddenArguments() {
        let groups = ToolRendering.displayGroups(tools: [
            LiveTool(id: "invalid", name: "show_artifact", arguments: "Read hidden"),
            LiveTool(id: "next", name: "read")
        ])

        XCTAssertEqual(groups.map(\.id), ["artifact:invalid", "run:next"])
        XCTAssertEqual(
            ToolRendering.searchableText(groups: groups),
            "Could not render artifact: invalid show_artifact input. Read a file Read"
        )
    }

    func testOnlyKnownArtifactGuideNamesAreHidden() {
        let guideNames = [
            "artifact_guide", "mcp_jaztools_artifact_guide",
            "visualise_read_me", "mcp_jaztools_visualise_read_me",
            "visualize_read_me", "mcp_jaztools_visualize_read_me", "visualize:read_me"
        ]
        let names = guideNames + ["mcp_other_artifact_guide", "read"]
        let tools = names.map { LiveTool(id: $0, name: $0) }
        let groups = ToolRendering.displayGroups(tools: tools)

        guard case let .run(_, visibleTools)? = groups.first else {
            return XCTFail("Expected one tool run")
        }
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(visibleTools.map(\.toolName), ["mcp_other_artifact_guide", "read"])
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
            {"type": "tool", "id": "guide", "name": "artifact_guide", "input_json": "Read hidden"},
            {"type": "tool", "id": "second", "name": "read"},
            {
              "type": "tool",
              "id": "chart",
              "name": "show_artifact",
              "input_json": "{\"title\":\"Read chart\",\"html\":\"<div>Read data</div>\"}"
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
