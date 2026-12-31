import XCTest
@testable import jaz

@MainActor
final class BackendCompatibilityTests: XCTestCase {
    func testCloudAnswerSurvivesActivityAndStatusUntilRepresentedByMessagesOrStream() throws {
        let json = #"""
        {"session":{"id":"session","slug":"session","backend":"cloud","runtime":"acp","status":"idle",
                    "updated_at":"2026-09-12T12:00:00Z"},"acp_assistant":"One result"}
        """#
        let payload = try JSONDecoder().decode(SessionMessagesPayload.self, from: Data(json.utf8))
        var detail = ThreadDetail(payload: payload)
        var activity = try event(sequence: 1, text: "", operation: "replace")
        activity.projectionKey = nil
        var idle = activity
        idle.type = "acp"
        idle.seq = 2
        idle.acp?.state = "idle"
        let signature = ChatTimelineSignature(sessionID: "session", detailRevision: 1, liveEventRevision: 1)
        func answers(_ live: [SessionEvent]) -> [String] {
            let entry = ChatTimelineCache.buildEntry(messages: detail.messages, detail: detail, liveEvents: live,
                                                     sessionID: "session", signature: signature)
            let transcript = ChatTranscript(entry: entry, grouped: true, running: false, sentUsers: [])
            return entry.timeline.turns.flatMap { transcript.sections(for: $0) }.compactMap { section in
                switch section {
                case let .item(.event(row, _)): return row.acpAnswer
                case let .item(.message(row)): return row.content
                default: return nil
                }
            }
        }
        for type in ["acp_tool", "acp_thought"] {
            activity.type = type
            detail.events = [activity]
            XCTAssertEqual(answers([idle]), ["One result"])
            detail.events = []
            XCTAssertEqual(answers([activity, idle]), ["One result"])
        }
        var live = try event(sequence: 3, text: "Newer finding", operation: "append")
        live.acp?.assistantPhase = .partialAnswer
        XCTAssertEqual(answers([live]), ["Newer finding"])
        detail.messages = [ChatMessage(seq: 4, role: "assistant", content: "One result", createdAt: live.at)]
        XCTAssertEqual(answers([]), ["One result"])
        detail.messages = []
        detail.session.backend = nil
        XCTAssertNil(detail.ownACPSnapshot(liveEvents: [activity])?.assistant)
    }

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
        XCTAssertEqual(detail.historyCursor?.oldestSeq, 30)
        XCTAssertEqual(detail.latestEventSeq, 100)
        detail.prependHistory(try page(sequences: [10, 11], before: 10, revision: 7))
        XCTAssertEqual(detail.messages.map(\.seq), [10, 11, 30, 31])
        XCTAssertEqual(detail.historyCursor?.oldestSeq, 10)

        var refresh = ThreadDetail(payload: try page(sequences: [30, 31, 32], before: 30, revision: 7))
        refresh.preserveHistory(from: detail)
        XCTAssertEqual(refresh.messages.map(\.seq), [10, 11, 30, 31, 32])
        XCTAssertEqual(refresh.historyCursor?.oldestSeq, 10)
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
            XCTAssertEqual(refreshed.historyCursor?.oldestSeq, 10)
            previous = refreshed
        }
    }

    func testDisjointPageUsesFreshHistoryCursor() throws {
        var previous = ThreadDetail(payload: try page(sequences: [10, 11], before: 10, revision: 7))
        previous.replayCursor = 11
        var current = ThreadDetail(payload: try page(sequences: [30, 31], before: 30, revision: 7))

        current.preserveHistory(from: previous)

        XCTAssertEqual(current.messages.map(\.seq), [30, 31])
        XCTAssertEqual(current.historyCursor?.oldestSeq, 30)
    }

    func testBotEventOnlyRefreshKeepsEarlierPagesAndLatestRecordWins() throws {
        var payload = try page(sequences: [], before: 60, revision: 7)
        payload.session.sourceType = "bot"
        payload.events = [try chatEvent(sequence: 60, text: "sixty"),
                          try chatEvent(sequence: 61, text: "old")]
        var previous = ThreadDetail(payload: payload)
        var earlier = payload
        earlier.oldestSeq = 40
        earlier.events = [try XCTUnwrap(payload.events?.first)]
        earlier.events?[0].seq = 40
        previous.prependHistory(earlier)
        payload.oldestSeq = 61
        payload.events?.removeFirst()
        payload.events?[0].roomMessage?.text = "current"
        var arrived = try XCTUnwrap(payload.events?.first)
        arrived.seq = 62
        payload.events?.append(arrived)
        var refreshed = ThreadDetail(payload: payload)

        refreshed.preserveHistory(from: previous)

        XCTAssertEqual(refreshed.events.compactMap(\.seq), [40, 60, 61, 62])
        XCTAssertEqual(refreshed.events.first { $0.seq == 61 }?.roomMessage?.text, "current")
        XCTAssertEqual(refreshed.historyCursor?.oldestSeq, 40)

        var gap = payload
        gap.oldestSeq = 190
        gap.replayCursor = 200
        gap.serverHead = 200
        gap.events = [try chatEvent(sequence: 190, text: "after a gap")]
        var disconnected = ThreadDetail(payload: gap)
        disconnected.preserveHistory(from: previous)
        XCTAssertEqual(disconnected.events.compactMap(\.seq), [190], "A gap needs the fresh cursor, not a silently incomplete merge")

        payload.historyRevision = 8
        var compacted = ThreadDetail(payload: payload)
        compacted.preserveHistory(from: previous)
        XCTAssertEqual(compacted.events.compactMap(\.seq), [61, 62])
        XCTAssertEqual(compacted.historyCursor?.oldestSeq, 61)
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
        XCTAssertFalse(policy.running)
    }

    private func chatEvent(sequence: Int, text: String) throws -> SessionEvent {
        let object: [String: Any] = [
            "seq": sequence, "session_id": "session", "type": "room_message",
            "at": "2026-09-12T12:00:00Z",
            "room_message": ["speaker": "bot", "bot_id": "session", "name": "Planner", "text": text],
        ]
        return try JSONDecoder().decode(SessionEvent.self, from: JSONSerialization.data(withJSONObject: object))
    }

    /// The backend wraps what it presents in a kind. A thread holding any
    /// of them used to fail to open with "the data is missing".
    func testAPageOpensWithEveryKindOfPresentation() throws {
        let widget: [String: Any] = ["title": "Delivery flow", "widget_code": "<svg/>"]
        let payload = try page(events: [
            presented(sequence: 1, ["kind": "artifact", "presented": true, "artifact": widget]),
            presented(sequence: 2, ["kind": "plugin-view", "view": ["reference": "tenders/status", "title": "Tender queries", "widget_code": "<div/>", "file": "queries.json"]]),
            presented(sequence: 3, ["kind": "canvas"]),
            presented(sequence: 4, widget),
            presented(sequence: 5, ["title": "Old queries", "widget_code": "<p/>", "file": "old.json"]),
            presented(sequence: 6, ["kind": "artifact", "artifact": ["title": "Tender card", "widget_code": "<b/>", "data": ["points": [1, 2]]]]),
            presented(sequence: 7, ["kind": "map", "presented": true, "map": ["title": "Coffee", "places": [["name": "Caravan", "latitude": 51.5357, "longitude": -0.125]]]]),
        ])
        let events = try XCTUnwrap(payload.events)

        let drawn = events.map { event in
            switch event.presentation?.surface {
            case let .artifact(artifact): "artifact \(artifact.title) \(artifact.widgetCode) \(artifact.data?.text ?? "")"
            case let .view(view): "view \(view.reference ?? "unowned") \(view.title) \(view.widgetCode) \(view.file)"
            case .canvas: "canvas"
            case let .map(map): "map \(map.title) \(map.places.map(\.name).joined(separator: ","))"
            case nil: "nothing"
            }
        }
        XCTAssertEqual(drawn, [
            "artifact Delivery flow <svg/> ",
            "view tenders/status Tender queries <div/> queries.json",
            "canvas",
            "artifact Delivery flow <svg/> ",
            "view unowned Old queries <p/> old.json",
            #"artifact Tender card <b/> {"points":[1,2]}"#,
            "map Coffee Caravan",
        ], "An older backend's bare artifact and plugin view still draw, and a plugin's card keeps its data")

        let timeline = TimelineBuilder.build(messages: [], events: events, sessionID: "session")
        XCTAssertEqual(timeline.items.count, 7, "Each presentation has a row, as on desktop")
    }

    func testAnEventThisBuildCannotReadCostsOnlyItsOwnRow() throws {
        let payload = try page(events: [
            presented(sequence: 1, ["kind": "artifact", "artifact": ["title": "Delivery flow", "widget_code": "<svg/>"]]),
            ["seq": 2, "session_id": "session", "type": "acp", "acp": ["id": "session"], "at": "2026-09-12T12:00:00Z"],
            presented(sequence: 3, ["kind": "canvas"]),
        ])

        XCTAssertEqual(payload.events?.map(\.seq), [1, 3])
    }

    func testAnUnreadableResponseNamesTheFieldAtFault() throws {
        let page = Data(#"{"session":{"id":"session"},"messages":[{"seq":1,"role":"user"}]}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(SessionMessagesPayload.self, from: page)) { error in
            XCTAssertEqual(APIError.unreadable(error).localizedDescription, "Could not read backend response: session.status is missing")
        }
    }

    private func presented(sequence: Int, _ presentation: [String: Any]) -> [String: Any] {
        ["seq": sequence, "session_id": "session", "type": "artifact", "artifact": presentation, "at": "2026-09-12T12:00:00Z"]
    }

    private func page(events: [[String: Any]]) throws -> SessionMessagesPayload {
        let object: [String: Any] = [
            "session": [
                "id": "session", "slug": "session", "status": "idle", "runtime": "acp",
                "created_at": "2026-09-12T12:00:00Z", "updated_at": "2026-09-12T12:00:00Z", "last_attention_at": "2026-09-12T12:00:00Z",
            ],
            "messages": [],
            "events": events,
        ]
        return try JSONDecoder().decode(SessionMessagesPayload.self, from: JSONSerialization.data(withJSONObject: object))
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
            "oldest_seq": before,
            "server_head_seq": 100,
            "replay_cursor": 100,
            "history_revision": revision,
            "latest_event_seq": 100,
        ]
        object["acp_active_operation"] = activeOperation
        return try JSONDecoder().decode(SessionMessagesPayload.self, from: JSONSerialization.data(withJSONObject: object))
    }
}
