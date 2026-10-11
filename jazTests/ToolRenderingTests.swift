import XCTest
@testable import jaz

final class ToolRenderingTests: XCTestCase {
    func testDecodesRichToolPayloadUsedByDesktopPresentation() throws {
        let data = Data(
            """
            {
              "id": "search-1",
              "title": "typed tool presentation",
              "status": "completed",
              "kind": "fetch",
              "tool_name": "WebSearch",
              "content": [
                {"type": "link", "uri": "https://one.example/result", "title": "One"}
              ],
              "locations": [{"path": "results.json", "line": 3}],
              "raw_input": {"query": "typed tool presentation"},
              "raw_output": {"ok": true},
              "runtime": {"elapsed_time_seconds": 1.25, "terminal_exit_code": 0},
              "started_at": "2026-07-20T12:00:00Z",
              "updated_at": "2026-07-20T12:00:01Z"
            }
            """.utf8
        )

        let call = try JSONDecoder().decode(ACPToolCall.self, from: data)

        XCTAssertEqual(call.toolName, "WebSearch")
        XCTAssertEqual(call.content?.first?.uri, "https://one.example/result")
        XCTAssertEqual(call.locations?.first?.line, 3)
        XCTAssertEqual(call.rawInput, .object(["query": .string("typed tool presentation")]))
        XCTAssertEqual(call.rawOutput, .object(["ok": .bool(true)]))
        XCTAssertEqual(call.runtime?.elapsedTimeSeconds, 1.25)
        XCTAssertEqual(call.runtime?.terminalExitCode, 0)
    }

    func testCanonicalToolNamesDriveNaturalRunSummary() {
        let calls = [
            ACPToolCall(id: "read", toolName: "read"),
            ACPToolCall(id: "command", toolName: "exec_command"),
            ACPToolCall(id: "failed", status: "failed", toolName: "apply_patch")
        ]

        XCTAssertEqual(ToolRendering.category(for: calls[0]), .read)
        XCTAssertEqual(ToolRendering.category(for: calls[1]), .command)
        XCTAssertEqual(ToolRendering.category(for: calls[2]), .edit)
        XCTAssertEqual(
            ToolRendering.toolRunLabel(calls),
            "Read a file, ran a command, edited a file, 1 failed"
        )
    }

    func testCommandArrayBecomesReadableLabel() {
        let call = ACPToolCall(
            id: "command",
            toolName: "exec_command",
            rawInput: .object([
                "command": .array([.string("git"), .string("status"), .string("--short")])
            ])
        )

        let presentation = ToolRendering.presentation(for: call)

        XCTAssertEqual(presentation.command, "git status --short")
        XCTAssertEqual(presentation.label, "git status --short")
    }

    func testWebResultCountStaysTruthfulWhilePreviewIsBounded() {
        let content = (0..<5).map { index in
            ACPToolContent(
                type: "link",
                text: nil,
                uri: "https://\(index).example/result",
                title: "Result \(index)",
                path: nil,
                oldText: nil,
                newText: nil
            )
        }
        let call = ACPToolCall(
            id: "search",
            title: "tool presentation",
            toolName: "WebSearch",
            content: content
        )

        let presentation = ToolRendering.presentation(for: call)

        XCTAssertEqual(presentation.meta, "5 results")
        guard case let .webResults(total, items) = presentation.preview else {
            return XCTFail("Expected a web-results preview")
        }
        XCTAssertEqual(total, 5)
        XCTAssertEqual(items.count, 3)
        XCTAssertEqual(items.first?.title, "Result 0")
    }

    func testDisplayGroupsKeepArtifactsOutsideToolRuns() {
        let names = ["read", "exec_command", "visualize_show_widget", "edit", "write"]
        let groups = ToolRendering.displayGroups(names, id: { $0 }, toolName: { $0 })

        XCTAssertEqual(groups.map(\.id), [
            "run:read",
            "artifact:visualize_show_widget",
            "run:edit"
        ])
        guard case let .run(_, leadingRun) = groups[0],
              case let .artifact(_, artifact) = groups[1],
              case let .run(_, trailingRun) = groups[2]
        else {
            return XCTFail("Expected run, artifact, run segmentation")
        }
        XCTAssertEqual(leadingRun, ["read", "exec_command"])
        XCTAssertEqual(artifact, "visualize_show_widget")
        XCTAssertEqual(trailingRun, ["edit", "write"])
    }
    func testRunSummariesKeepDesktopCategoryOrderAndPluralization() {
        let calls = [
            ACPToolCall(id: "edit", toolName: "apply_patch"),
            ACPToolCall(id: "read-1", toolName: "read"),
            ACPToolCall(id: "read-2", toolName: "read"),
            ACPToolCall(id: "command-1", status: "failed", toolName: "exec_command"),
            ACPToolCall(id: "command-2", toolName: "exec_command")
        ]
        XCTAssertEqual(ToolRendering.toolRunLabel(calls), "Edited a file, read files, ran commands, 1 failed")
    }

    func testRunningWireStatusesStayOutOfVisibleMetadata() {
        for status in ["pending", "in_progress", "in-progress", "running"] {
            let call = ACPToolCall(id: "tool", status: status, toolName: "memory_search")
            XCTAssertTrue(ToolRendering.isRunningToolStatus(status))
            XCTAssertEqual(ToolRendering.presentation(for: call).meta, "")
        }
        let failed = ACPToolCall(id: "tool", status: "failed", toolName: "memory_search")
        XCTAssertFalse(ToolRendering.isRunningToolStatus(failed.status))
        XCTAssertEqual(ToolRendering.presentation(for: failed).meta, "failed")
    }

    func testBothNativeAgentEventFormatsMatchDesktop() throws {
        // Exact mapped payloads from desktop fixtures/codexAgentCalls.json,
        // sourced there from the Codex ACP provider snapshot tests.
        let calls = try JSONDecoder().decode([ACPToolCall].self, from: Data("""
        [
          {
            "id": "call-spawn-weather",
            "title": "spawnAgent",
            "status": "completed",
            "raw_input": {
              "prompt": "Find the current weather in Paris.",
              "senderThreadId": "thread-main",
              "receiverThreadIds": ["thread-paris"],
              "agentsStates": {"thread-paris": {"status": "completed", "message": null}},
              "model": null,
              "reasoningEffort": null,
              "status": "completed"
            }
          },
          {
            "id": "call-spawn-weather",
            "title": "Start subagent weather_research",
            "status": "completed",
            "raw_input": {
              "agentThreadId": "thread-paris",
              "agentPath": "/root/weather_research",
              "activityKind": "started"
            }
          }
        ]
        """.utf8))
        for call in calls {
            XCTAssertEqual(ToolRendering.category(for: call), .agent)
            XCTAssertEqual(ToolRendering.presentation(for: call).label, "Created an agent")
            XCTAssertEqual(ToolRendering.toolRunLabel([call]), "Created an agent")
        }
    }

    func testAgentLifecycleUsesProviderIdentityWhenDetailsAreOmitted() {
        let actions = [
            ("spawnAgent", "Created an agent", "Creating an agent", "Failed to create an agent"),
            ("resumeAgent", "Resumed an agent", "Resuming an agent", "Failed to resume an agent"),
            ("sendInput", "Messaged an agent", "Messaging an agent", "Failed to message an agent"),
            ("wait", "Waited for an agent", "Waiting for an agent", "Failed to wait for an agent"),
            ("closeAgent", "Closed an agent", "Closing an agent", "Failed to close an agent"),
            ("interacted", "Interacted with an agent", "Interacting with an agent", "Failed to interact with an agent"),
            ("interrupted", "Interrupted an agent", "Interrupting an agent", "Failed to interrupt an agent")
        ]
        for (action, completed, running, failed) in actions {
            for (status, expected) in [("completed", completed), ("in_progress", running), ("failed", failed)] {
                let call = ACPToolCall(id: action, status: status, toolName: "codex.\(action)")
                XCTAssertEqual(ToolRendering.toolRunLabel([call]), expected)
                XCTAssertEqual(ToolRendering.category(for: call), .agent)
            }
        }
        let completed = ACPToolCall(id: "done", toolName: "codex.completed")
        XCTAssertEqual(ToolRendering.toolRunLabel([completed]), "Agent finished")
    }

    func testAgentRecognitionKeepsUnrelatedWaitsAndExecutionToolsOrdinary() {
        let wait = ACPToolCall(id: "wait", title: "wait", rawInput: .object(["cell_id": .string("42")]))
        let command = ACPToolCall(id: "command", kind: "execute", rawInput: .object(["activityKind": .string("started")]))
        XCTAssertEqual(ToolRendering.category(for: wait), .tool)
        XCTAssertEqual(ToolRendering.category(for: command), .command)

        let agents = ACPToolCall(id: "agents", title: "wait", status: "completed", rawInput: .object([
            "senderThreadId": .string("main"),
            "receiverThreadIds": .array([.string("first"), .string("second")])
        ]))
        XCTAssertEqual(ToolRendering.toolRunLabel([agents]), "Waited for 2 agents")
    }

    func testActivityGroupsSeparateAgentActionsAndPreserveCompleteCalls() {
        let read = ACPToolCall(id: "read", toolName: "read", rawOutput: .string("file contents"))
        let command = ACPToolCall(id: "command", toolName: "exec_command", rawOutput: .string("command output"))
        let agent = ACPToolCall(id: "agent", toolName: "codex.spawnAgent")
        let wait = ACPToolCall(id: "wait", toolName: "codex.wait")
        let search = ACPToolCall(id: "search", toolName: "WebSearch")
        let calls = [read, command, agent, wait, search]
        let groups = ToolRendering.activityGroups(calls)
        XCTAssertEqual(groups.map(\.id), ["read", "agent", "wait", "search"])
        XCTAssertEqual(groups.map { $0.calls.count }, [2, 1, 1, 1])
        XCTAssertEqual(groups.flatMap(\.calls), calls)

        let appended = ToolRendering.activityGroups(calls + [ACPToolCall(id: "fetch", toolName: "WebFetch")])
        XCTAssertEqual(appended.map(\.id), groups.map(\.id))
        XCTAssertEqual(appended.last?.calls.count, 2)
    }

    func testJSONStringInputsProduceDesktopLabelsAndKeepRawPayload() {
        let raw = #"{"cmd":"git status","description":"Check working tree"}"#
        let call = ACPToolCall(id: "command", toolName: "exec_command", rawInput: .string(raw))
        let presentation = ToolRendering.presentation(for: call)
        XCTAssertEqual(presentation.label, "Check working tree")
        XCTAssertEqual(presentation.command, "git status")
        XCTAssertEqual(call.rawInput, .string(raw))
    }

    func testTitleOnlyMobileCallShowsItsActionWithoutAnEmptyDisclosure() throws {
        let call = try JSONDecoder().decode(ACPToolCall.self, from: Data("""
        {"id":"call-1","title":"mcp.jaztools.memory_search","status":"completed"}
        """.utf8))

        XCTAssertEqual(ToolRendering.toolRunLabel([call]), "mcp.jaztools.memory_search")
        XCTAssertEqual(ToolRendering.searchableText(calls: [call]), "mcp.jaztools.memory_search")
        XCTAssertFalse(ToolRendering.hasRawDetails(call))
        XCTAssertNil(ToolRendering.presentation(for: call).preview)
    }

    func testCodexEventWithoutToolNameKeepsItsKindAndRawDetails() throws {
        // Captured Codex wire shape: no tool_name; kind and raw_input carry
        // presentation data. The command/output values are sanitized.
        let event = try JSONDecoder().decode(SessionEvent.self, from: Data("""
        {
          "seq": 1, "session_id": "session", "type": "acp_tool",
          "at": "2026-09-14T12:00:00Z",
          "acp": {
            "id": "session", "slug": "session", "agent": "codex",
            "session_id": "native", "state": "running",
            "tool_calls": [{
              "id": "call-1", "title": "Bash", "kind": "execute", "status": "completed",
              "raw_input": {"command": "git status --short", "description": "Check working tree"},
              "raw_output": "working tree clean"
            }]
          }
        }
        """.utf8))
        let coalesced = SessionEventLogic.coalesce([event])
        let call = try XCTUnwrap(coalesced.first?.acp?.toolCalls?.first)
        XCTAssertNil(call.toolName)
        XCTAssertEqual(ToolRendering.category(for: call), .command)
        XCTAssertEqual(ToolRendering.toolRunLabel([call]), "Ran a command")
        XCTAssertEqual(ToolRendering.presentation(for: call).label, "Check working tree")
        XCTAssertEqual(ToolRendering.presentation(for: call).command, "git status --short")
        XCTAssertEqual(ToolRendering.presentation(for: call).output, .string("working tree clean"))
        XCTAssertTrue(ToolRendering.hasRawDetails(call))
    }

    func testUnknownToolsAreCountedAndALoneOneNamesItsAction() {
        let calls = [
            ACPToolCall(id: "one", title: "Look up a contact"),
            ACPToolCall(id: "two", title: "Inspect the conversation")
        ]
        XCTAssertEqual(ToolRendering.toolRunLabel(calls), "Used 2 tools")
        XCTAssertEqual(
            ToolRendering.searchableText(calls: calls),
            "Used 2 tools Look up a contact Inspect the conversation"
        )
        XCTAssertEqual(ToolRendering.toolRunLabel([calls[0]]), "Look up a contact")
        XCTAssertFalse(ToolRendering.showsRunSummary([calls[0]]))
    }

    func testRunSummaryGrowsInPlaceAsCallsArrive() {
        let first = ACPToolCall(id: "first", title: "git status", kind: "execute")
        let second = ACPToolCall(id: "second", title: "git log", kind: "execute")
        let read = ACPToolCall(id: "read", title: "Read ChatView.swift", kind: "read")
        XCTAssertEqual(ToolRendering.toolRunLabel([first]), "Ran a command")
        XCTAssertEqual(ToolRendering.toolRunLabel([first, second]), "Ran commands")
        XCTAssertEqual(ToolRendering.toolRunLabel([first, second, read]), "Ran commands, read a file")
        XCTAssertEqual(ToolRendering.activityGroups([first, second, read]).map(\.id), ["first"])
        XCTAssertTrue(ToolRendering.showsRunSummary([first]))
    }

    func testFindIndexCountsEachRunSummaryOnce() {
        let calls = [
            ACPToolCall(id: "one", title: "Read first", kind: "read"),
            ACPToolCall(id: "two", title: "Read second", kind: "read"),
            ACPToolCall(id: "agent", toolName: "codex.spawnAgent"),
            ACPToolCall(id: "three", title: "Read third", kind: "read")
        ]
        let groups = ToolRendering.activityGroups(calls)
        let highlight = TextFindHighlight(query: "Read", active: true, activeOccurrence: 3)
        let offsets = toolFindHighlights(
            groups.map { ($0.id, ToolRendering.searchableText(calls: $0.calls)) },
            startingAt: highlight
        )
        XCTAssertEqual(
            ToolRendering.searchableText(calls: calls),
            "Read files Read first Read second Created an agent Created an agent Read a file Read third"
        )
        XCTAssertEqual(offsets["three"]?.occurrenceOffset, 3)
    }

    func testSearchIndexFollowsSeparateAgentSummariesAndDetailRows() {
        let calls = [
            ACPToolCall(id: "read-1", title: "Read one", toolName: "read"),
            ACPToolCall(id: "agent", toolName: "codex.spawnAgent"),
            ACPToolCall(id: "read-2", title: "Read two", toolName: "read")
        ]
        XCTAssertEqual(
            ToolRendering.searchableText(calls: calls),
            "Read a file Read one Created an agent Created an agent Read a file Read two"
        )

        let groups = ToolRendering.activityGroups(calls)
        let highlight = TextFindHighlight(query: "Read", active: true, activeOccurrence: 3)
        let offsets = toolFindHighlights(
            groups.map { ($0.id, ToolRendering.searchableText(calls: $0.calls)) },
            startingAt: highlight
        )
        XCTAssertEqual(offsets["read-1"]?.occurrenceOffset, 0)
        XCTAssertEqual(offsets["agent"]?.occurrenceOffset, 2)
        XCTAssertEqual(offsets["read-2"]?.occurrenceOffset, 2)

        // The run's detail rows continue after its summary line.
        let detailOffsets = toolFindHighlights(
            [("read-2", ToolRendering.searchableText(call: calls[2]))],
            startingAt: offsets["read-2"]?.offset(by: TextFindHighlighter.occurrenceCount(
                in: ToolRendering.toolRunLabel([calls[2]]),
                highlight: highlight
            ))
        )
        XCTAssertEqual(detailOffsets["read-2"]?.occurrenceOffset, 3)
        XCTAssertEqual(detailOffsets["read-2"]?.activeOccurrence, 3)
    }

}
