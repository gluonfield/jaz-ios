import CryptoKit
import XCTest
@testable import jaz

final class ProtocolReplayTests: XCTestCase {
    func testPinnedProtocolReplay() throws {
        for name in [
            "assistant-phases", "bot-chat", "bot-group", "metadata-rename", "multi-chunk-media", "reconnect", "streaming", "voice-tail",
        ] {
            try XCTContext.runActivity(named: name) { _ in
                let trace = try loadTrace(name)
                XCTAssertEqual(trace.live.count, trace.prefix.count)
                for index in trace.live.indices {
                    let prefix = Array(trace.live[...index])
                    let projected = SessionEventLogic.coalesce(prefix)
                    XCTAssertEqual(visibleText(projected), trace.prefix[index])
                }
                if let expected = trace.projected {
                    let projected = SessionEventLogic.coalesce(trace.live).sorted { ($0.seq ?? 0) < ($1.seq ?? 0) }
                    XCTAssertEqual(projected, expected)
                }
                if let resume = trace.resumeAfter {
                    let prefix = trace.live.filter { ($0.seq ?? 0) <= resume }
                    let tail = trace.live.filter { ($0.seq ?? 0) > resume }
                    let replayed = prefix + tail + Array(prefix.prefix(1))
                    XCTAssertEqual(visibleText(SessionEventLogic.coalesce(replayed)), trace.prefix.last)
                }
                for page in trace.pages {
                    let encoded = try JSONEncoder.sorted.encode(page.want.session)
                    let digest = SHA256.hash(data: encoded).map { String(format: "%02x", $0) }.joined()
                    XCTAssertEqual(page.want.validators.metadataETag, "\"\(digest)\"")
                    XCTAssertEqual(page.want.validators.historyView, "\(page.want.cursor.historyRevision)-\(digest)")
                    XCTAssertLessThanOrEqual(page.want.cursor.replayCursor, page.want.cursor.serverHead)
                    for event in page.want.events {
                        XCTAssertLessThanOrEqual(event.seq ?? 0, page.want.cursor.replayCursor)
                    }
                }
            }
        }
    }

    func testUnkeyedAnswersKeepTheirOwnPhasesAcrossLiveReplayAndCompletion() throws {
        let trace = try loadTrace("assistant-phases")
        let phases: [AssistantPhase?] = [.partialAnswer, .partialAnswer, .commentary, nil, .finalAnswer]
        let rows = phases.enumerated().map { index, phase in
            var row = trace.live[0]
            row.seq = index + 1
            row.content = "row \(index)"
            row.projectionKey = index.isMultiple(of: 2) ? nil : ""
            row.acp?.assistantPhase = phase
            return row
        }
        let replay = rows + rows
        let incremental = replay.reduce([SessionEvent]()) { SessionEventLogic.merge($0, with: $1) }
        XCTAssertEqual(incremental, rows)
        XCTAssertEqual(SessionEventLogic.coalesce(replay), rows)
        let timeline = TimelineBuilder.build(messages: [], events: rows, liveEvents: incremental, sessionID: "assistant-phases")
        let turn = try XCTUnwrap(timeline.turns.first)
        XCTAssertEqual(inlineText(RunningTurn(turn).sections), rows.compactMap(\.content))
        let completed = TranscriptTurnSections.inactiveSections(for: turn, timeline: timeline)
        XCTAssertEqual(inlineText(completed), ["row 0", "row 1", "row 3", "row 4"])
    }

    @MainActor
    func testMixedAnswerAndToolBothRenderAndOnlyTheToolFolds() throws {
        let trace = try loadTrace("assistant-phases")
        var status = try XCTUnwrap(trace.live.last)
        status.projectionKey = nil
        for type in ["acp", "acp_tool", "acp_message"] {
            var mixed = try XCTUnwrap(trace.live.first { $0.type == "acp_tool" })
            mixed.type = type
            mixed.content = "One finding"
            mixed.acp?.assistantPhase = .partialAnswer
            mixed.projectionKey = nil
            let timeline = TimelineBuilder.build(messages: [], events: [mixed, status], sessionID: mixed.sessionID)
            let turn = try XCTUnwrap(timeline.turns.first)
            guard turn.items.count == 2, case let .event(answer, _) = turn.items[0],
                  case let .assistant(text) = TranscriptEventPresentation(event: answer, sessionID: mixed.sessionID),
                  case let .tools(calls, _, _) = turn.items[1] else {
                return XCTFail("Expected separate answer and tool rows for \(type)")
            }
            XCTAssertEqual(text, "One finding")
            XCTAssertEqual(calls.map(\.id), ["tool"])
            XCTAssertEqual(inlineText(RunningTurn(turn).sections), [text])
            XCTAssertEqual(inlineText(TranscriptTurnSections.inactiveSections(for: turn, timeline: timeline)), [text])
        }
    }

    func testKeyedToolCompletionKeepsNestedAnswerOnceWithStableIdentity() throws {
        let trace = try loadTrace("assistant-phases")
        let tool = try XCTUnwrap(trace.live.first { $0.type == "acp_tool" })
        var mixed = tool
        mixed.acp?.assistant = "Finding"
        var update = tool
        update.seq = 9
        var nested = mixed
        nested.type = "acp"
        nested.seq = 10
        nested.projectionKey = nil
        nested.acp?.assistant = "Next"
        nested.acp?.toolCalls = nil
        let initial = TimelineBuilder.build(messages: [], events: [mixed], sessionID: tool.sessionID)
        let refreshed = TimelineBuilder.build(messages: [], events: [trace.live[0], mixed, update, nested], sessionID: tool.sessionID)
        let turn = try XCTUnwrap(refreshed.turns.first)
        XCTAssertEqual(inlineText(RunningTurn(turn).sections), ["I will check.", "Finding", "Next"])
        XCTAssertEqual(initial.items.first?.id, refreshed.items.dropFirst().first?.id)
        XCTAssertEqual(refreshed.items.count, 4)
        XCTAssertEqual(Set(refreshed.items.map(\.id)).count, 4)
    }

    func testLiveCommentaryAndAnswersStayInlineAcrossCorrectionsAndReconnect() throws {
        let trace = try loadTrace("assistant-phases")
        for index in trace.live.indices where trace.live[index].type == "acp_message" {
            let timeline = TimelineBuilder.build(
                messages: [], events: [], liveEvents: Array(trace.live[...index]), sessionID: "assistant-phases"
            )
            let running = RunningTurn(try XCTUnwrap(timeline.turns.first))
            XCTAssertEqual(inlineText(running.sections), trace.prefix[index])
            XCTAssertEqual(running.liveRowID, running.sections.last?.id)
        }

        let initial = try XCTUnwrap(trace.pages.first).want.events
        let resumed = try XCTUnwrap(trace.pages.dropFirst().first).want.events
        let beforeFinal = Array(resumed.prefix { $0.acp?.assistantPhase != .finalAnswer })
        let timeline = TimelineBuilder.build(
            messages: [], events: initial + beforeFinal, liveEvents: beforeFinal, sessionID: "assistant-phases"
        )
        let sections = RunningTurn(try XCTUnwrap(timeline.turns.first)).sections
        XCTAssertEqual(inlineText(sections), ["I will check the source.", "One result."])
        guard sections.count == 3, case let .work(work, _, _) = sections[1],
              work.count == 1, case .tools = work[0] else {
            return XCTFail("Only the tool should fold between the two live messages")
        }
    }

    func testAssistantPhasesKeepPartialAndFinalAnswersInlineAfterReloadAndStop() throws {
        let trace = try loadTrace("assistant-phases")
        for events in [trace.live, try XCTUnwrap(trace.pages.last).want.events, trace.live.filter { $0.acp?.assistantPhase != .finalAnswer }] {
            let timeline = TimelineBuilder.build(
                messages: [], events: SessionEventLogic.coalesce(events), sessionID: "assistant-phases"
            )
            let turn = try XCTUnwrap(timeline.turns.first)
            let sections = TranscriptTurnSections.inactiveSections(for: turn, timeline: timeline)
            guard case let .work(work, _, _) = sections.first,
                  case let .event(commentary, _) = work.first else {
                return XCTFail("Expected a commentary row inside the work disclosure")
            }
            XCTAssertEqual(commentary.content, "I will check the source.")
            let hasFinal = events.contains { $0.acp?.assistantPhase == .finalAnswer }
            XCTAssertEqual(inlineText(sections), hasFinal ? ["One result.", "Finished."] : ["One result."])
        }
    }

    private func inlineText(_ sections: [TurnSection]) -> [String] {
        sections.compactMap { section in
            guard case let .item(.event(event, _)) = section else { return nil }
            return event.content
        }
    }

    func testLateCorrectionKeepsItsPositionAndAdvancesTheCursor() throws {
        let trace = try loadTrace("assistant-phases")
        let original = trace.live[0]
        let tool = try XCTUnwrap(trace.live.first { $0.type == "acp_tool" })
        var correction = trace.live[1]
        correction.seq = 8
        correction.at = "2026-12-07T12:01:00Z"
        var suffix = original
        suffix.seq = 9
        suffix.at = "2026-12-07T12:02:00Z"
        suffix.content = " Done."
        let live = SessionEventLogic.merge([original, tool], with: correction)
        let projected = SessionEventLogic.merge(live, with: suffix)
        XCTAssertEqual(projected.first?.seq, 9)
        XCTAssertEqual(projected.first?.firstSeq, original.seq)
        XCTAssertEqual(projected.first?.at, original.at)
        for events in [[suffix, tool, original, correction], Array(projected.reversed())] {
            let timeline = TimelineBuilder.build(messages: [], events: events, sessionID: original.sessionID)
            guard case let .event(answer, _) = timeline.items.first else {
                return XCTFail("The corrected answer must stay before the tool")
            }
            XCTAssertEqual(answer.content, "I will check the source. Done.")
            XCTAssertEqual(answer.seq, 9)
        }
    }

    func testUnlabelledShortAnswersStayVisibleBeforeTools() throws {
        let trace = try loadTrace("assistant-phases")
        var answer = try XCTUnwrap(trace.live.first { $0.acp?.assistantPhase == .commentary })
        answer.acp?.assistantPhase = nil
        let tool = try XCTUnwrap(trace.live.first { $0.type == "acp_tool" })
        for text in ["Three invoices are overdue", "已完成。"] {
            answer.content = text
            let timeline = TimelineBuilder.build(messages: [], events: [answer, tool], sessionID: "assistant-phases")
            let turn = try XCTUnwrap(timeline.turns.first)
            let active = RunningTurn(turn).sections
            let completed = TranscriptTurnSections.inactiveSections(for: turn, timeline: timeline)
            guard case let .item(.event(live, _)) = active.first,
                  case .work = completed.first,
                  case let .item(.event(result, _)) = completed.last else {
                return XCTFail("Expected the unlabelled answer to stay visible when the tool folds")
            }
            XCTAssertEqual(live.content, text)
            XCTAssertEqual(result.content, text)
        }
    }

    func testPinnedSwarmOverviewDecodesPlanRosterAndScreenshots() throws {
        let bundle = Bundle(for: Self.self)
        let url = try XCTUnwrap(
            bundle.url(forResource: "swarm-overview", withExtension: "json", subdirectory: "ProtocolReplay")
                ?? bundle.url(forResource: "swarm-overview", withExtension: "json")
        )
        let overview = try JSONDecoder().decode(SwarmOverview.self, from: Data(contentsOf: url))
        XCTAssertEqual(overview.threadID, "root")
        XCTAssertEqual(overview.plan?.goal.title, "Verify changes")
        XCTAssertEqual(overview.plan?.groups?.first?.tasks.first?.member, "review")
        XCTAssertEqual(overview.members.map(\.state), [.working, .waiting])
        XCTAssertEqual(overview.members.last?.model, "neon")
        XCTAssertEqual(overview.members.last?.lastReadSeq, 0)
        XCTAssertEqual(overview.messages.first?.mentions, ["review"])
        XCTAssertEqual(overview.messages.first?.screenshots, ["runs/result.png"])
        XCTAssertEqual(overview.headSeq, overview.messages.last?.seq)
    }

    func testDelayedAppendKeepsTheProjectedSnapshotAndItsCursor() throws {
        let trace = try loadTrace("streaming")
        let prefix = try XCTUnwrap(trace.live.first)
        let suffix = trace.live[1]
        var snapshot = try XCTUnwrap(SessionEventLogic.coalesce([prefix, suffix]).first)
        snapshot.projectionOp = "replace"

        XCTAssertEqual(SessionEventLogic.merge([snapshot], with: prefix), [snapshot])
        XCTAssertEqual(SessionEventLogic.coalesce([snapshot, prefix]), [snapshot])
        XCTAssertEqual(SessionEventLogic.merge([snapshot], with: suffix), [snapshot])
    }

    private func loadTrace(_ name: String) throws -> Trace {
        let bundle = Bundle(for: Self.self)
        let url = try XCTUnwrap(
            bundle.url(forResource: name, withExtension: "json", subdirectory: "ProtocolReplay")
                ?? bundle.url(forResource: name, withExtension: "json")
        )
        return try JSONDecoder().decode(Trace.self, from: Data(contentsOf: url))
    }

    private func visibleText(_ events: [SessionEvent]) -> [String] {
        events.sorted { ($0.seq ?? 0) < ($1.seq ?? 0) }.compactMap { event in
            if let room = event.roomMessage { return room.text }
            if let voice = event.voice { return voice.text }
            if event.type == "acp_thought" { return event.acp?.thought }
            let text = event.content ?? ""
            return text.isEmpty ? nil : text
        }
    }

    private struct Trace: Decodable {
        var live: [SessionEvent]
        var prefix: [[String]]
        var projected: [SessionEvent]?
        var resumeAfter: Int?
        var pages: [Page]

        enum CodingKeys: String, CodingKey {
            case live, prefix, projected, pages
            case resumeAfter = "resume_after"
        }
    }

    private struct Page: Decodable {
        var want: Expected
    }

    private struct Expected: Decodable {
        let cursor: HistoryCursor
        let validators: HistoryValidators
        let session: [String: String]
        let events: [SessionEvent]

        enum CodingKeys: String, CodingKey { case session, events }

        init(from decoder: Decoder) throws {
            cursor = try HistoryCursor(from: decoder)
            validators = try HistoryValidators(from: decoder)
            let container = try decoder.container(keyedBy: CodingKeys.self)
            session = try container.decode([String: String].self, forKey: .session)
            events = try container.decode([SessionEvent].self, forKey: .events)
        }
    }
}

private extension JSONEncoder {
    static var sorted: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}
