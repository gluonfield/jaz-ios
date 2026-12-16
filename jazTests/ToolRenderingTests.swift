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

    func testNativePluginAndShellHaveIndependentLabelsAndSearchText() throws {
        let groups = ToolRendering.displayGroups(blocks: [
            MessageBlock(type: "tool", id: "legacy", name: "mcp",
                         inputJSON: #"{"server":"jaz_mcp","tool":"mcp_wolfram_main_WolframAlpha","arguments":{}}"#),
            MessageBlock(type: "tool", id: "shell", name: "exec_command", inputJSON: #"{"cmd":"git status"}"#)
        ])
        XCTAssertEqual(groups.map(\.id), ["run:legacy", "run:shell"])
        let plugin = ToolRendering.searchableText(group: try XCTUnwrap(groups.first))
        let shell = ToolRendering.searchableText(group: try XCTUnwrap(groups.last))
        XCTAssertTrue(plugin.hasPrefix("Wolfram Alpha"))
        XCTAssertFalse(plugin.contains("git status"))
        XCTAssertTrue(shell.hasPrefix("git status"))
    }

    func testDisplayGroupsKeepArtifactsOutsideToolRuns() {
        let artifactNames = [
            "show_widget", "mcp_jaztools_show_widget", "mcp__jaztools__show_widget", "mcp.jaztools.show_widget",
            "show_artifact", "mcp_jaztools_show_artifact",
            "visualise_show_widget", "mcp_jaztools_visualise_show_widget",
            "visualize_show_widget", "mcp_jaztools_visualize_show_widget", "visualize:show_widget"
        ]
        for name in artifactNames {
            let names = ["read", "exec_command", name, "edit", "write"]
            let groups = ToolRendering.displayGroups(blocks: names.map { MessageBlock(type: "tool", id: $0, name: $0) })

            XCTAssertEqual(groups.map(\.id), ["run:read", "artifact:\(name)", "run:edit"])
            guard groups.count == 3,
                  case let .run(_, leadingRun) = groups[0],
                  case let .artifact(_, artifact) = groups[1],
                  case let .run(_, trailingRun) = groups[2]
            else {
                XCTFail("Expected run, artifact, run segmentation for \(name)")
                continue
            }
            XCTAssertEqual(leadingRun.map(\.id), ["read", "exec_command"])
            XCTAssertEqual(artifact.id, name)
            XCTAssertEqual(trailingRun.map(\.id), ["edit", "write"])
        }
    }

    func testArtifactArgumentsPreferHTMLAndFallBackForLegacyTranscripts() throws {
        let html = #"{"title":" Clock ","html":" <svg></svg> ","widget_code":"<p>Old</p>","loading_messages":["Rendering"]}"#
        let artifact = try XCTUnwrap(ToolRendering.artifact(fromArguments: html))
        XCTAssertEqual(artifact.title, "Clock")
        XCTAssertEqual(artifact.widgetCode, " <svg></svg> ")
        XCTAssertEqual(artifact.loadingMessages, ["Rendering"])

        let legacy = #"{"title":"Clock","widget_code":"<svg></svg>"}"#
        let nullHTML = #"{"title":"Clock","html":null,"widget_code":"<svg></svg>"}"#
        XCTAssertEqual(ToolRendering.artifact(fromArguments: legacy)?.widgetCode, "<svg></svg>")
        XCTAssertEqual(ToolRendering.artifact(fromArguments: nullHTML)?.widgetCode, "<svg></svg>")
    }

    func testInvalidHTMLIsRejectedEvenWithLegacyCode() {
        let invalidInputs = [
            #"{"title":"Clock","html":" ","widget_code":"<svg></svg>"}"#,
            #"{"title":"Clock","html":123,"widget_code":"<svg></svg>"}"#,
            #"{"title":"Clock"}"#
        ]
        for arguments in invalidInputs {
            XCTAssertNil(ToolRendering.artifact(fromArguments: arguments), arguments)
        }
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
                XCTAssertEqual(ToolRendering.presentation(for: call).label, expected)
                XCTAssertEqual(ToolRendering.presentation(for: call).meta, "")
                XCTAssertEqual(ToolRendering.category(for: call), .agent)
            }
        }
        let completed = ACPToolCall(id: "done", toolName: "codex.completed")
        XCTAssertEqual(ToolRendering.presentation(for: completed).label, "Agent finished")
        let failed = ACPToolCall(id: "done", status: "failed", toolName: "codex.completed")
        XCTAssertEqual(ToolRendering.presentation(for: failed).label, "Agent failed")
        XCTAssertEqual(ToolRendering.presentation(for: failed).meta, "")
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
        XCTAssertEqual(ToolRendering.presentation(for: agents).label, "Waited for 2 agents")
    }

    func testAgentActionsJoinTheRunAroundThem() {
        let calls = [
            ACPToolCall(id: "command", toolName: "exec_command"),
            ACPToolCall(id: "agent", toolName: "codex.spawnAgent"),
            ACPToolCall(id: "wait", toolName: "codex.wait"),
            ACPToolCall(id: "read", status: "in_progress", toolName: "read")
        ]
        XCTAssertFalse(ToolRendering.showsRunSummary([calls[1]]))
        XCTAssertEqual(ToolRendering.toolRunLabel(calls), "Ran a command, worked with agents, read a file")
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
        XCTAssertEqual(ToolRendering.toolRunLabel([call]), "Check working tree")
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
        XCTAssertEqual(ToolRendering.toolRunLabel([first]), "git status")
        XCTAssertEqual(ToolRendering.toolRunLabel([first, second]), "Ran commands")
        XCTAssertEqual(ToolRendering.toolRunLabel([first, second, read]), "Ran commands, read a file")
        XCTAssertFalse(ToolRendering.showsRunSummary([first]))
    }

    func testFindIndexReadsTheRunSummaryOnceThenEachCall() {
        let calls = [
            ACPToolCall(id: "one", title: "Read first", kind: "read"),
            ACPToolCall(id: "agent", toolName: "codex.spawnAgent"),
            ACPToolCall(id: "two", title: "Read second", kind: "read")
        ]
        XCTAssertEqual(
            ToolRendering.searchableText(calls: calls),
            "Read files, worked with an agent Read first Created an agent Read second"
        )
    }

}
