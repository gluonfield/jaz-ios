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
            sends: [live],
            grouped: false
        )

        XCTAssertEqual(result.separate.map(\.showsUser), [true])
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
            sends: [live],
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
            sends: [live],
            grouped: false
        )

        XCTAssertEqual(result.separate.map(\.showsUser), [false])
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
            sends: [live],
            grouped: true
        )

        XCTAssertEqual(result.messages.count, 1)
        XCTAssertEqual(result.messages[0].seq, currentMessage.seq)
        XCTAssertEqual(result.messages[0].blocks.map(\.type), ["text", "attachment"])
        XCTAssertEqual(result.syntheticUserSignatures.first?.sequence, result.messages[0].seq)
    }

    func testAssistantChangesDoNotChangeSyntheticUserIdentity() {
        var live = LiveTurn(
            sessionID: "thread",
            user: "Current",
            persistedThroughSequence: 7,
            at: turnDate
        )
        let before = LiveTurnReconciler.reconcile(messages: [], sends: [live], grouped: true)

        live.appendAssistant("Response")
        live.appendReasoning("Thinking")
        let after = LiveTurnReconciler.reconcile(messages: [], sends: [live], grouped: true)

        XCTAssertEqual(before.syntheticUserSignatures, after.syntheticUserSignatures)
        XCTAssertEqual(before.messages, after.messages)
    }

    /// Every message sent stays in the thread, in the order sent: the one
    /// the thread has stored in its place, the rest after it, each marked
    /// until the thread stores it.
    func testEverySendShowsInOrderAndOnlyThoseNotStoredAreMarked() {
        let stored = userMessage(seq: 5, text: "First", date: turnDate)
        var first = LiveTurn(sessionID: "thread", user: "First", persistedThroughSequence: 4, at: turnDate)
        // The connection dropped after the server took it.
        first.delivery = .failed("The network connection was lost.")
        var second = LiveTurn(sessionID: "thread", user: "Second", persistedThroughSequence: 4, at: turnDate.addingTimeInterval(1))
        second.delivery = .failed("Backend unavailable")
        let third = LiveTurn(sessionID: "thread", user: "Third", persistedThroughSequence: 4, at: turnDate.addingTimeInterval(2))
        var fourth = LiveTurn(sessionID: "thread", user: "Fourth", persistedThroughSequence: 4, at: turnDate.addingTimeInterval(3))
        fourth.delivery = .accepted

        let grouped = LiveTurnReconciler.reconcile(messages: [stored], sends: [first, second, third, fourth], grouped: true)

        XCTAssertEqual(grouped.messages.map(\.seq), [5, 6, 7, 8])
        XCTAssertEqual(grouped.messages.map(\.content), ["First", "Second", "Third", "Fourth"])
        XCTAssertEqual(grouped.deliveries, [
            6: SentMessageDelivery(id: second.sendID, state: .failed("Backend unavailable")),
            7: SentMessageDelivery(id: third.sendID, state: .sending),
        ], "A stored message was delivered whatever its send heard, and one the server took carries no mark")

        let separate = LiveTurnReconciler.reconcile(messages: [stored], sends: [first, second, third, fourth], grouped: false)
        XCTAssertEqual(separate.separate.map(\.turn.sendID), [first, second, third, fourth].map(\.sendID))
        XCTAssertEqual(separate.separate.map(\.showsUser), [false, true, true, true])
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
        let sent = LiveTurnReconciler.reconcile(messages: [earlier], sends: [live], grouped: true)
        let optimistic = try XCTUnwrap(shown.optimisticTurns(for: sent.optimisticUsers).first)

        // The background rebuild adopts the optimistic turn in place.
        let rebuilt = entry(messages: sent.messages, detail: detail)
        XCTAssertEqual(rebuilt.timeline.turns.last?.id, optimistic.id)
        XCTAssertTrue(rebuilt.optimisticTurns(for: sent.optimisticUsers).isEmpty)

        // The backend persists the message under the thread's next sequence.
        let persisted = userMessage(seq: 5, text: "Release latest", date: turnDate.addingTimeInterval(0.4))
        let echoed = LiveTurnReconciler.reconcile(messages: [earlier, persisted], sends: [live], grouped: true)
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
                liveEventRevision: 0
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
