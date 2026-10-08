import XCTest
@testable import jaz

@MainActor
final class BackendCompatibilityTests: XCTestCase {
    func testProjectionReplayReplacesRatherThanRepeatsText() throws {
        let first = try event(sequence: 1, text: "Hello", operation: "append")
        let delta = try event(sequence: 2, text: " world", operation: "append")
        let replacement = try event(sequence: 3, text: "Hello world!", operation: "replace")
        let merged = SessionEventLogic.coalesce([first, delta, replacement])

        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged.first?.content, "Hello world!")
        XCTAssertEqual(SessionEventLogic.merge(merged, with: replacement), merged)
    }

    func testProjectionKeysKeepSeparateTextRunsSeparate() throws {
        let first = try event(sequence: 1, text: "First", operation: "append")
        var second = try event(sequence: 2, text: "Second", operation: "append")
        second.projectionKey = "acp_text:session:agent:run-2"

        XCTAssertEqual(SessionEventLogic.coalesce([first, second]).count, 2)
    }

    func testThinkingUsesCurrentOwnActivityAndIgnoresMetadataAndChildren() throws {
        let payload = try page(sequences: [30], before: 0, revision: 7)
        var thought = try event(sequence: 31, text: "Inspecting", operation: "append")
        thought.type = "acp_thought"
        thought.acp?.thought = "Inspecting"
        var metadata = thought
        metadata.seq = 32
        metadata.type = "acp"
        metadata.projectionKey = nil
        var childTool = metadata
        childTool.seq = 33
        childTool.type = "acp_tool"
        childTool.acp?.id = "child"
        childTool.acp?.parentID = "session"

        let current = TimelineBuilder.build(
            messages: payload.messages ?? [],
            events: [childTool, thought, metadata],
            sessionID: "session"
        )
        XCTAssertTrue(current.isThinking)

        var nextUser = try XCTUnwrap(payload.messages?.first)
        nextUser.createdAt = "2026-09-12T12:00:01Z"
        let nextTurn = TimelineBuilder.build(
            messages: [nextUser],
            events: [thought, metadata, childTool],
            sessionID: "session"
        )
        XCTAssertFalse(nextTurn.isThinking)
    }

    func testStreamedTextCoalescesBeforeThinkingActivityIsDerived() throws {
        let payload = try page(sequences: [30], before: 0, revision: 7)
        var stored = try event(sequence: 31, text: "", operation: "append")
        stored.type = "acp_thought"
        stored.acp?.thought = "Inspecting"
        var streamed = stored
        streamed.seq = 32
        streamed.at = "2026-09-12T12:00:01Z"
        streamed.acp?.thought = " the controller"
        let thinking = TimelineBuilder.build(
            messages: payload.messages ?? [],
            events: [stored],
            liveEvents: [streamed],
            sessionID: "session"
        )
        XCTAssertTrue(thinking.isThinking)
        XCTAssertEqual(thinking.items.filter { item in
            if case let .event(event, _) = item {
                return event.acp?.thought == "Inspecting the controller"
            }
            return false
        }.count, 1)

        for activityType in ["acp_message", "acp_tool"] {
            var activity = try event(sequence: 33, text: "Reading controller", operation: "append")
            activity.type = activityType
            activity.at = "2026-09-12T12:00:02Z"
            activity.projectionKey = nil
            let working = TimelineBuilder.build(
                messages: payload.messages ?? [],
                events: [stored],
                liveEvents: [streamed, activity],
                sessionID: "session"
            )
            XCTAssertFalse(working.isThinking, activityType)
        }
    }

    func testActiveOperationSnapshotDecodesAndRefreshClearsIt() throws {
        let original = try page(sequences: [30], before: 30, revision: 7, activeOperation: "compact")
        let previous = ThreadDetail(payload: original)
        XCTAssertEqual(previous.acpActiveOperation, "compact")

        let clearedOperations: [String?] = ["", nil]
        for clearedOperation in clearedOperations {
            let payload = try page(sequences: [30, 31], before: 30, revision: 7, activeOperation: clearedOperation)
            var refreshed = ThreadDetail(payload: payload)
            refreshed.preserveHistory(from: previous)
            XCTAssertEqual(refreshed.acpActiveOperation, clearedOperation)
        }
    }

    func testThoughtUpdateRemainsLatestAfterProjectionCoalescing() throws {
        let payload = try page(sequences: [30], before: 0, revision: 7)
        var thought = try event(sequence: 31, text: "", operation: "append")
        thought.type = "acp_thought"
        thought.acp?.thought = "Inspecting"
        var tool = try event(sequence: 32, text: "", operation: "append")
        tool.type = "acp_tool"
        tool.projectionKey = "acp_tool:session:controller"
        tool.acp?.toolCalls = [ACPToolCall(id: "controller", title: "Read controller", status: "completed", kind: "read")]
        var thoughtDelta = thought
        thoughtDelta.seq = 33
        thoughtDelta.acp?.thought = " the result"

        let timeline = TimelineBuilder.build(
            messages: payload.messages ?? [],
            events: [thought, tool],
            liveEvents: [thoughtDelta],
            sessionID: "session"
        )

        XCTAssertTrue(timeline.isThinking)
    }

    func testEarlierHistoryDoesNotReplaceCurrentActiveOperation() throws {
        var current = ThreadDetail(payload: try page(sequences: [30], before: 30, revision: 7))
        current.prependHistory(try page(sequences: [10], before: 10, revision: 7, activeOperation: "compact"))

        XCTAssertEqual(current.messages.map(\.seq), [10, 30])
        XCTAssertNil(current.acpActiveOperation)
    }

    func testShorterReplacementWinsAndDuplicateAppendDoesNotLoseText() throws {
        let first = try event(sequence: 1, text: "Hello", operation: "append")
        let delta = try event(sequence: 2, text: " world", operation: "append")
        let merged = SessionEventLogic.coalesce([first, delta, delta])
        XCTAssertEqual(merged.first?.content, "Hello world")

        let replacement = try event(sequence: 2, text: "Hi", operation: "replace")
        XCTAssertEqual(SessionEventLogic.merge(merged, with: replacement).first?.content, "Hi")
    }

    func testHistoryCursorAndRefreshPreserveEarlierPages() throws {
        var detail = ThreadDetail(payload: try page(sequences: [30, 31], before: 30, revision: 7))
        XCTAssertEqual(detail.historyCursor?.beforeMessageSeq, 30)
        XCTAssertEqual(detail.latestEventSeq, 100)
        detail.prependHistory(try page(sequences: [10, 11], before: 10, revision: 7))
        XCTAssertEqual(detail.messages.map(\.seq), [10, 11, 30, 31])
        XCTAssertEqual(detail.historyCursor?.beforeMessageSeq, 10)

        var refresh = ThreadDetail(payload: try page(sequences: [30, 31, 32], before: 30, revision: 7))
        refresh.preserveHistory(from: detail)
        XCTAssertEqual(refresh.messages.map(\.seq), [10, 11, 30, 31, 32])
        XCTAssertEqual(refresh.historyCursor?.beforeMessageSeq, 10)
    }

    func testCompactionRevisionDropsStaleHistory() throws {
        let earlier = ThreadDetail(payload: try page(sequences: [10, 11], before: 10, revision: 7))
        var current = ThreadDetail(payload: try page(sequences: [30, 31], before: 0, revision: 8))
        current.preserveHistory(from: earlier)
        current.prependHistory(try page(sequences: [10, 11], before: 10, revision: 7))

        XCTAssertEqual(current.messages.map(\.seq), [30, 31])
        XCTAssertFalse(current.hasEarlier)
        XCTAssertNil(current.historyCursor)
    }

    func testGrowingHistorySnapshotReplacesPreviousText() throws {
        var original = try page(sequences: [30], before: 30, revision: 7)
        original.events = [try event(sequence: 50, text: "Hello", operation: "append")]
        let previous = ThreadDetail(payload: original)
        var payload = original
        payload.events = [try event(sequence: 51, text: "Hello world", operation: "append")]
        var refreshed = ThreadDetail(payload: payload)

        refreshed.preserveHistory(from: previous)

        XCTAssertEqual(SessionEventLogic.coalesce(refreshed.events).first?.content, "Hello world")
    }

    func testEarlierTextPageSurvivesGrowingLatestSnapshot() throws {
        var latest = try page(sequences: [30], before: 30, revision: 7)
        latest.events = [try event(sequence: 50, text: "latest", operation: "append")]
        var previous = ThreadDetail(payload: latest)
        var earlier = try page(sequences: [10], before: 10, revision: 7)
        earlier.events = [try event(sequence: 20, text: "earlier ", operation: "append")]
        previous.prependHistory(earlier)

        for sequence in [51, 52] {
            latest.events = [try event(sequence: sequence, text: "latest \(sequence)", operation: "append")]
            var refreshed = ThreadDetail(payload: latest)
            refreshed.preserveHistory(from: previous)

            XCTAssertEqual(SessionEventLogic.coalesce(refreshed.events).first?.content, "earlier latest \(sequence)")
            XCTAssertEqual(refreshed.historyCursor?.beforeEventSeq, 10)
            previous = refreshed
        }
    }

    func testChangedEventPageBoundaryUsesFreshHistoryCursor() throws {
        let previous = ThreadDetail(payload: try page(sequences: [10, 30], before: 10, revision: 7))
        var current = ThreadDetail(payload: try page(sequences: [30, 31], before: 30, revision: 7))

        current.preserveHistory(from: previous)

        XCTAssertEqual(current.messages.map(\.seq), [30, 31])
        XCTAssertEqual(current.historyCursor?.beforeEventSeq, 30)
    }

    func testUsageKeepsUnknownContextAndDoesNotDoubleCountCache() {
        let usage = Usage(inputTokens: 100, cachedInputTokens: 150, outputTokens: 20)
        let summary = UsageSummary(usage: usage)

        XCTAssertEqual(summary.total, 120)
        XCTAssertEqual(summary.cached, 150)
        XCTAssertEqual(summary.contextWindow, 0)
        XCTAssertNil(summary.contextPercent)
    }

    func testAutomaticReasoningRetainsBackendClearSentinel() throws {
        let json = """
        {"value":"automatic-model","label":"Automatic model","reasoning":{"status":"ready","automatic":true}}
        """
        let model = try JSONDecoder().decode(ModelCatalogEntry.self, from: Data(json.utf8))
        let availability = NewChatModelCatalog.reasoningAvailability(agentOptions: [], model: model.value, models: [model])

        XCTAssertEqual(availability.options.first?.label, "Automatic")
        XCTAssertEqual(NewChatModelCatalog.inheritedReasoningEffortOverride("high", options: availability.options, defaultEffort: "none"), "none")
    }

    func testInterruptedSessionAcceptsResumeDespiteOldSnapshot() {
        let policy = ChatRunPolicy.resolve(
            locallyActive: false,
            sessionStatus: "interrupted",
            isACP: true,
            acpState: "running",
            updatedAt: .now,
            lastActivityAt: .now
        )

        XCTAssertFalse(policy.showsCurrentWork)
        XCTAssertEqual(policy.messageDisposition, .send)
    }

    private func event(sequence: Int, text: String, operation: String) throws -> SessionEvent {
        let object: [String: Any] = [
            "seq": sequence,
            "session_id": "session",
            "type": "acp_message",
            "content": text,
            "acp": ["id": "session", "slug": "session", "agent": "codex", "session_id": "native", "state": "running"],
            "at": "2026-09-12T12:00:00Z",
            "projection_key": "acp_text:session:agent:run-1",
            "projection_op": operation,
        ]
        return try JSONDecoder().decode(SessionEvent.self, from: JSONSerialization.data(withJSONObject: object))
    }

    private func page(sequences: [Int], before: Int, revision: Int, activeOperation: String? = nil) throws -> SessionMessagesPayload {
        let messages: [[String: Any]] = sequences.map { sequence in
            ["seq": sequence, "role": "user", "content": "Message \(sequence)", "blocks": [], "created_at": "2026-09-12T12:00:00Z"]
        }
        var object: [String: Any] = [
            "session": [
                "id": "session", "slug": "session", "status": "idle", "runtime": "acp",
                "created_at": "2026-09-12T12:00:00Z", "updated_at": "2026-09-12T12:00:00Z", "last_attention_at": "2026-09-12T12:00:00Z",
            ],
            "messages": messages,
            "events": [],
            "has_earlier": before > 0,
            "before_message_seq": before,
            "before_event_seq": before,
            "history_revision": revision,
            "latest_event_seq": 100,
        ]
        object["acp_active_operation"] = activeOperation
        return try JSONDecoder().decode(SessionMessagesPayload.self, from: JSONSerialization.data(withJSONObject: object))
    }
}
