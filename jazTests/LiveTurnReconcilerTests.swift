import XCTest
@testable import jaz

final class LiveTurnReconcilerTests: XCTestCase {
    private let turnDate = Date(timeIntervalSince1970: 1_750_000_000)

    func testEarlierIdenticalPromptDoesNotHideCurrentLiveUser() {
        let oldMessage = userMessage(
            seq: 1,
            text: "Repeat this",
            date: turnDate.addingTimeInterval(-1)
        )
        let live = LiveTurn(
            sessionID: "thread",
            user: "Repeat this",
            persistedThroughSequence: oldMessage.seq,
            at: turnDate
        )

        let result = LiveTurnReconciler.reconcile(
            messages: [oldMessage],
            liveTurn: live,
            grouped: false
        )

        XCTAssertTrue(result.showsSeparateUser)
        XCTAssertEqual(result.messages, [oldMessage])
    }

    func testGroupedRapidRepeatAppendsInsteadOfReplacingEarlierPrompt() {
        let oldMessage = userMessage(seq: 4, text: "Repeat this", date: turnDate.addingTimeInterval(-1))
        let live = LiveTurn(
            sessionID: "thread",
            user: "Repeat this",
            persistedThroughSequence: oldMessage.seq,
            at: turnDate
        )

        let result = LiveTurnReconciler.reconcile(
            messages: [oldMessage],
            liveTurn: live,
            grouped: true
        )

        XCTAssertEqual(result.messages.count, 2)
        XCTAssertEqual(result.messages[0], oldMessage)
        XCTAssertEqual(result.messages[1].seq, oldMessage.seq + 1)
    }

    func testPersistedCurrentPromptSuppressesSeparateLiveDuplicate() {
        let currentMessage = userMessage(
            seq: 2,
            text: "Current",
            date: turnDate.addingTimeInterval(-1)
        )
        let live = LiveTurn(
            sessionID: "thread",
            user: "Current",
            persistedThroughSequence: 1,
            at: turnDate
        )

        let result = LiveTurnReconciler.reconcile(
            messages: [currentMessage],
            liveTurn: live,
            grouped: false
        )

        XCTAssertFalse(result.showsSeparateUser)
        XCTAssertEqual(result.messages.count, 1)
    }

    func testGroupedTurnReplacesMatchingUserInsteadOfAppending() {
        let currentMessage = userMessage(seq: 7, text: "Current", date: turnDate)
        let live = LiveTurn(
            sessionID: "thread",
            user: "Current",
            persistedThroughSequence: 6,
            attachments: [
                LiveAttachment(
                    id: "attachment",
                    name: "notes.txt",
                    uri: nil,
                    mimeType: "text/plain",
                    size: 12,
                    serverPath: "/tmp/notes.txt",
                    uploading: false
                )
            ],
            at: turnDate
        )

        let result = LiveTurnReconciler.reconcile(
            messages: [currentMessage],
            liveTurn: live,
            grouped: true
        )

        XCTAssertEqual(result.messages.count, 1)
        XCTAssertEqual(result.messages[0].seq, currentMessage.seq)
        XCTAssertEqual(result.messages[0].blocks.map(\.type), ["text", "attachment"])
        XCTAssertEqual(result.syntheticUserSignature?.sequence, result.messages[0].seq)
    }

    func testAssistantChangesDoNotChangeSyntheticUserIdentity() {
        var live = LiveTurn(
            sessionID: "thread",
            user: "Current",
            persistedThroughSequence: 7,
            at: turnDate
        )
        let before = LiveTurnReconciler.reconcile(messages: [], liveTurn: live, grouped: true)

        live.appendAssistant("Response")
        live.appendReasoning("Thinking")
        let after = LiveTurnReconciler.reconcile(messages: [], liveTurn: live, grouped: true)

        XCTAssertEqual(before.syntheticUserSignature, after.syntheticUserSignature)
        XCTAssertEqual(before.messages, after.messages)
    }

    func testSentMessageKeepsOneTimelineIdentityFromTapToPersistence() throws {
        let earlier = userMessage(seq: 4, text: "Release", date: turnDate.addingTimeInterval(-60))
        let live = LiveTurn(
            sessionID: "thread",
            user: "Release latest",
            persistedThroughSequence: earlier.seq,
            at: turnDate
        )
        let detail = try emptyDetail()

        // On tap the displayed timeline predates the send.
        let shown = entry(messages: [earlier], detail: detail)
        let sent = LiveTurnReconciler.reconcile(messages: [earlier], liveTurn: live, grouped: true)
        let optimistic = try XCTUnwrap(shown.optimisticTurn(for: sent.optimisticUser))

        // The background rebuild adopts the optimistic turn in place.
        let rebuilt = entry(messages: sent.messages, detail: detail)
        XCTAssertEqual(rebuilt.timeline.turns.last?.id, optimistic.id)
        XCTAssertNil(rebuilt.optimisticTurn(for: sent.optimisticUser))

        // The backend persists the message under the thread's next sequence.
        let persisted = userMessage(seq: 5, text: "Release latest", date: turnDate.addingTimeInterval(0.4))
        let echoed = LiveTurnReconciler.reconcile(messages: [earlier, persisted], liveTurn: live, grouped: true)
        XCTAssertEqual(entry(messages: echoed.messages, detail: detail).timeline.turns.map(\.id), rebuilt.timeline.turns.map(\.id))

        // After the live turn ends only the persisted message remains.
        let settled = entry(messages: [earlier, persisted], detail: detail)
        XCTAssertEqual(settled.timeline.turns.map(\.id), rebuilt.timeline.turns.map(\.id))
    }

    private func entry(messages: [ChatMessage], detail: ThreadDetail) -> ChatTimelineEntry {
        ChatTimelineCache.buildEntry(
            messages: messages,
            detail: detail,
            liveEvents: [],
            sessionID: "thread",
            signature: ChatTimelineSignature(
                sessionID: "thread",
                detailRevision: 0,
                liveEventRevision: 0,
                syntheticUserSignature: nil
            )
        )
    }

    private func emptyDetail() throws -> ThreadDetail {
        let payload: [String: Any] = [
            "session": [
                "id": "thread", "slug": "thread", "status": "idle", "runtime": "acp",
                "created_at": "2026-09-12T12:00:00Z", "updated_at": "2026-09-12T12:00:00Z",
                "last_attention_at": "2026-09-12T12:00:00Z",
            ],
            "messages": [],
            "events": [],
            "has_earlier": false,
            "history_revision": 1,
            "latest_event_seq": 0,
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        return ThreadDetail(payload: try JSONDecoder().decode(SessionMessagesPayload.self, from: data))
    }

    private func userMessage(seq: Int, text: String, date: Date) -> ChatMessage {
        ChatMessage(
            seq: seq,
            role: "user",
            content: text,
            reasoning: nil,
            blocks: [],
            createdAt: ISODate.format(date)
        )
    }
}
