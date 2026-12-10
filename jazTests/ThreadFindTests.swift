import SwiftUI
import XCTest
@testable import jaz

final class ThreadFindTests: XCTestCase {
    func testMatchingUsesWholeUnicodeGraphemesAndNonoverlappingRanges() {
        let source = "CAFÉ Cafe\u{301} café 👩🏽‍🔧 👩🏽‍🔧 banana"
        XCTAssertEqual(FindQuery("  café\n").ranges(in: source).map { String(source[$0]) }, ["CAFÉ", "Cafe\u{301}", "café"])
        XCTAssertEqual(FindQuery("👩🏽‍🔧").ranges(in: source).count, 2)
        XCTAssertEqual(FindQuery("👩🏽").ranges(in: source).map { String(source[$0]) }, ["👩🏽‍🔧", "👩🏽‍🔧"])
        XCTAssertTrue(FindQuery("\u{200d}").ranges(in: source).isEmpty)
        XCTAssertEqual(FindQuery("ana").ranges(in: source).count, 1)
        XCTAssertTrue(FindQuery(" \n ").ranges(in: source).isEmpty)
        XCTAssertTrue(FindQuery("\u{301}").ranges(in: source).isEmpty)
    }

    func testMarkdownDiscoveryFollowsDisplayOrderAndSkipsSyntaxAndLinkTargets() {
        let source = """
        # **Café** [station](https://example.com/private-cafe)

        Hello **world**.

        ```swift
        let cafe = 1
        ```

        | Café | Next |
        | --- | --- |
        | x | CAFe |
        """
        XCTAssertEqual(MarkdownFindSource.count(in: source, query: FindQuery("cafe")), 4)
        XCTAssertEqual(MarkdownFindSource.count(in: source, query: FindQuery("café station")), 1)
        XCTAssertEqual(MarkdownFindSource.count(in: source, query: FindQuery("hello world")), 1)
        XCTAssertEqual(MarkdownFindSource.count(in: source, query: FindQuery("private-cafe")), 0)
        XCTAssertEqual(MarkdownFindSource.count(in: source, query: FindQuery("café next")), 0)
        XCTAssertEqual(MarkdownFindSource.count(in: source, query: FindQuery("---")), 0)
    }

    func testArtifactFenceIndexesTheSourceDrawnInAThread() {
        let source = """
        ```jaz-artifact Test panel
        <section data-marker="source token"></section>
        ```
        """
        XCTAssertEqual(MarkdownFindSource.count(in: source, query: FindQuery("source token")), 1)
        XCTAssertEqual(MarkdownFindSource.count(in: source, query: FindQuery("test panel")), 1)
    }

    func testEventIndexesTheSurfaceDrawnInsteadOfHiddenPayloadFields() throws {
        let event = try JSONDecoder().decode(SessionEvent.self, from: Data(#"""
        {
          "seq":2, "session_id":"thread", "type":"acp_message", "at":"2026-12-09T16:00:01Z",
          "content":"Displayed **response**",
          "acp":{
            "id":"thread", "slug":"thread", "agent":"codex", "session_id":"native", "state":"completed",
            "assistant":"Hidden response", "thought":"Hidden thought",
            "tool_calls":[{"id":"tool","title":"Hidden tool","status":"completed"}]
          }
        }
        """#.utf8))
        let item = TimelineItem.event(event, index: 0)
        let timeline = TimelineBuilder.build(messages: [], events: [event], sessionID: "thread")
        let source = TranscriptFindContent(item: item, timeline: timeline, sessionID: "thread")

        XCTAssertEqual(source.count(query: FindQuery("displayed response")), 1)
        XCTAssertEqual(source.count(query: FindQuery("hidden")), 0)
    }

    func testFullMessageCountAndExcerptAgreePastTheDisplayBudget() throws {
        let source = "café start\n\n" + String(repeating: "An unrelated line.\n\n", count: 1_000) + "Cafe\u{301} end"
        let query = FindQuery("CAFÉ")
        let blocks = MarkdownBlockParser.cachedParse(source)
        XCTAssertGreaterThan(source.utf8.count, TranscriptTextBudget.documentBytes)
        XCTAssertEqual(MarkdownFindSource.count(in: source, query: query), 2)

        let match = FindMatch(id: "message:1", occurrence: 1)
        let target = ThreadFindTarget(query: query, match: match, revision: UUID())
        let highlight = TextFindHighlight(query: query.text, active: true, activeOccurrence: 1, target: target)
        let excerpt = try XCTUnwrap(FindExcerpt.make(in: blocks.flatMap { MarkdownFindSource.passages(of: $0.kind) }, highlight: highlight))
        let attributed = excerpt.attributed(fontSize: 16)
        XCTAssertEqual(String(attributed.characters), "Cafe\u{301} end")
        XCTAssertEqual(attributed.runs.compactMap { $0[ThreadFindAttribute.self] }, [target])
    }

    func testActiveColorMarksOnlyItsOwnOccurrenceAcrossStyleRuns() {
        let query = FindQuery("needle")
        let target = ThreadFindTarget(query: query, match: FindMatch(id: "a", occurrence: 1), revision: UUID())
        var value = MarkdownInlineStyle.attributedString("needle · **NEE**DLE · needle", fontSize: 16)
        TextFindHighlighter.apply(
            to: &value,
            highlight: TextFindHighlight(query: query.text, active: true, activeOccurrence: 1, target: target)
        )
        let active = value.runs.filter { $0[ThreadFindAttribute.self] == target }
        XCTAssertEqual(active.map { String(value[$0.range].characters) }.joined(), "NEEDLE")
        let passive = value.runs.filter { $0.backgroundColor == TextFindHighlighter.backgroundColor(active: false) }
        XCTAssertEqual(passive.map { String(value[$0.range].characters) }, ["needle", "needle"])
    }

    func testSelectionWrapsAndStaysOnSameOccurrenceWhenHistoryArrives() {
        let row = ThreadFindMatches.Row(id: "a", count: 2)
        let earlier = ThreadFindMatches.Row(id: "earlier", count: 1)
        let original = ThreadFindMatches([row])
        let expanded = ThreadFindMatches([earlier, row])
        var selection = ThreadFindSelection()
        XCTAssertEqual(selection.index(in: original), 0)
        selection.move(by: -1, in: original)
        XCTAssertEqual(selection.index(in: original), 1)
        XCTAssertEqual(selection.index(in: expanded), 2)
        selection.move(by: 1, in: expanded)
        XCTAssertEqual(selection.index(in: expanded), 0)
        XCTAssertNil(selection.index(in: ThreadFindMatches()))
    }
}
