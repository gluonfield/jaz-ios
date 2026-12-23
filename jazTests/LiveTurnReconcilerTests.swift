import XCTest
@testable import jaz

final class LiveTurnReconcilerTests: XCTestCase {
    private let turnDate = Date(timeIntervalSince1970: 1_750_000_000)

    func testRejectedPlanRemainsRetryableAfterSettlementAndReload() throws {
        let data = Data(#"""
        {
          "session":{"id":"thread","slug":"thread","title":"Plan","status":"idle","runtime":"acp",
                     "created_at":"2026-12-14T16:38:05Z","updated_at":"2026-12-14T16:38:06Z","last_attention_at":"2026-12-14T16:38:06Z"},
          "outbox":[{"client_request_id":"7DBE7A82-FE2A-4D89-B4D6-1F89FCE18D52","text":"design it",
                     "created_at":"2026-12-14T16:38:05.128Z","error":"agent rejected Plan mode"}],
          "messages":[{"seq":1,"role":"user","content":"design it","created_at":"2026-12-14T16:38:05.128Z",
                       "client_message_id":"7DBE7A82-FE2A-4D89-B4D6-1F89FCE18D52"}],
          "events":[],"has_earlier":false,"history_revision":1,"latest_event_seq":4
        }
        """#.utf8)
        var payload = try JSONDecoder().decode(SessionMessagesPayload.self, from: data)
        var detail = ThreadDetail(payload: payload)
        let id = try XCTUnwrap(detail.messages.first?.clientMessageID)
        var send = LiveTurn(sessionID: "thread", user: "design it")
        send.sendID = try XCTUnwrap(UUID(uuidString: id))
        send.accept()
        send.end()
        var outbox = SentMessageOutbox()
        outbox.add(send, payload: SendPayload(attachments: [], planRequested: true, route: .steer))
        XCTAssertTrue(outbox.settle("thread", against: detail.messages))
        var second = userMessage(seq: 2, text: send.user, date: turnDate)
        second.clientMessageID = "normal"
        for identities in [outbox.identities["thread"] ?? [:], [:]] {
            let result = LiveTurnReconciler.reconcile(
                messages: detail.messages + [second], sends: [], sentIdentities: identities
            )
            XCTAssertEqual(result.messages.count, 2)
            let deliveries = SentMessageDeliveries(device: result.deliveries, rejected: detail.rejections)
            XCTAssertEqual(result.messages.map { deliveries[$0] }, [
                SentMessageDelivery(target: .outbox(id), state: .failed("agent rejected Plan mode")), nil,
            ])
        }
        detail.messages = [second]
        let cached = try JSONDecoder().decode(ThreadDetail.self, from: JSONEncoder().encode(detail))
        let warm = entry(messages: cached.messages, detail: cached)
        let rows = warm.timeline.items.compactMap { item -> ChatMessage? in
            guard case let .message(message) = item else { return nil }
            return message
        }
        XCTAssertEqual(rows.map(\.clientMessageID), ["normal", id])
        let marks = SentMessageDeliveries(rejected: cached.rejections)
        XCTAssertEqual(rows.map { marks[$0]?.target }, [nil, .outbox(id)])
        var paged = SentMessageOutbox()
        paged.add(send, payload: SendPayload(attachments: [], planRequested: true, route: .steer))
        XCTAssertTrue(paged.settle("thread", against: [second], deliveries: detail.outbox ?? []))
        detail.prependHistory(payload)
        let expanded = entry(messages: detail.messages, detail: detail)
        XCTAssertEqual(expanded.timeline.items.count, 2, "Loading the original replaces the placeholder")
        payload.messages = []
        payload.outbox = nil
        detail.applyDeltaPayload(payload, requestedAfterSeq: 4)
        XCTAssertNil(detail.outbox)
    }

    func testInFlightAdmissionNeedsTheRequestIDAndActor() {
        let turn = LiveTurn(sessionID: "thread", user: "Again", actorUserID: "me")
        var outbox = SentMessageOutbox()
        outbox.add(turn, payload: SendPayload(attachments: [], planRequested: false, route: .steer))
        var message = userMessage(seq: 12, text: turn.user, date: turnDate)
        let queued = QueuedMessage(id: "turn", text: turn.user, clientRequestID: turn.sendID.uuidString, actorUserID: "other")
        outbox.settle("thread", against: [message], waiting: [queued])
        XCTAssertEqual(outbox.turns(in: "thread").first?.delivery, .sending)
        message.clientMessageID = turn.sendID.uuidString
        message.actorUserID = "other"
        outbox.settle("thread", against: [message])
        XCTAssertEqual(outbox.turns(in: "thread").first?.delivery, .sending)
        message.actorUserID = "me"
        outbox.settle("thread", against: [message])
        XCTAssertEqual(outbox.turns(in: "thread").first?.delivery, .accepted)
    }

    func testFailedSendDoesNotMarkAnotherActorsMessageWithTheSameRequestID() {
        var mine = LiveTurn(sessionID: "thread", user: "Again", actorUserID: "me")
        mine.end(failure: "Offline")
        var theirs = userMessage(seq: 1, text: "Again", date: turnDate)
        theirs.actorUserID = "other"
        theirs.clientMessageID = mine.sendID.uuidString
        let result = LiveTurnReconciler.reconcile(messages: [theirs], sends: [mine])
        let deliveries = SentMessageDeliveries(device: result.deliveries)
        XCTAssertEqual(result.messages.map { deliveries[$0]?.state }, [nil, .failed("Offline")])
    }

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
            sends: [live]
        )

        XCTAssertEqual(result.messages.map(\.content), [oldMessage.content, live.user])
        XCTAssertEqual(result.sentUsers.first?.isProvisional, true)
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
            sends: [live]
        )

        XCTAssertEqual(result.messages.count, 2)
        XCTAssertEqual(result.messages[0], oldMessage)
        XCTAssertEqual(result.messages[1].seq, oldMessage.seq + 1)
    }

    func testPersistedCurrentPromptSuppressesProvisionalDuplicate() {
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
            sends: [live]
        )

        XCTAssertEqual(result.sentUsers.map(\.isProvisional), [false])
        XCTAssertEqual(result.messages.count, 1)
    }

    func testSavedCopyKeepsItsCanonicalContentAndTheSendIdentity() {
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
        var currentMessage = userMessage(seq: 7, text: "Edited while queued", date: turnDate.addingTimeInterval(1))
        currentMessage.clientMessageID = live.sendID.uuidString
        currentMessage.blocks.append(MessageBlock(type: "attachment", id: "attachment", name: "renamed.txt"))

        let result = LiveTurnReconciler.reconcile(
            messages: [currentMessage],
            sends: [live]
        )

        currentMessage.displaySendID = live.sendID
        XCTAssertEqual(result.messages, [currentMessage])
        XCTAssertEqual(result.sentUsers, [currentMessage])
    }

    /// Every message sent stays in the thread, in the order sent: the one
    /// the thread has stored in its place, the rest after it, each marked
    /// until the thread stores it.
    func testEverySendShowsInOrderAndOnlyThoseNotStoredAreMarked() {
        let stored = userMessage(seq: 5, text: "First", date: turnDate)
        var first = LiveTurn(sessionID: "thread", user: "First", persistedThroughSequence: 4, at: turnDate)
        // The connection dropped after the server took it.
        first.end(failure: "The network connection was lost.")
        var second = LiveTurn(sessionID: "thread", user: "Second", persistedThroughSequence: 4, at: turnDate.addingTimeInterval(1))
        second.end(failure: "Backend unavailable")
        let third = LiveTurn(sessionID: "thread", user: "Third", persistedThroughSequence: 4, at: turnDate.addingTimeInterval(2))
        var fourth = LiveTurn(sessionID: "thread", user: "Fourth", persistedThroughSequence: 4, at: turnDate.addingTimeInterval(3))
        fourth.accept()

        let grouped = LiveTurnReconciler.reconcile(messages: [stored], sends: [first, second, third, fourth])

        XCTAssertEqual(grouped.messages.map(\.seq), [5, 6, 7, 8])
        XCTAssertEqual(grouped.messages.map(\.content), ["First", "Second", "Third", "Fourth"])
        XCTAssertEqual(grouped.deliveries, [
            second.sendID: SentMessageDelivery(target: .device(second.sendID), state: .failed("Backend unavailable")),
            third.sendID: SentMessageDelivery(target: .device(third.sendID), state: .sending),
        ], "A stored message was delivered whatever its send heard, and one the server took carries no mark")
    }

    @MainActor
    func testFourthCopyArrivingFirstDoesNotJumpAheadOfEarlierSends() throws {
        let sends = ["First", "Second", "Third", "Fourth"].map { LiveTurn(sessionID: "thread", user: $0) }
        let ids = sends.map(\.sendID)
        var last = userMessage(seq: 1053, text: "Fourth", date: turnDate)
        last.clientMessageID = ids[3].uuidString
        let thread = LiveTurnReconciler.reconcile(messages: [last], sends: sends)
        XCTAssertEqual(thread.messages.compactMap(\.displaySendID), ids)
        XCTAssertEqual(thread.messages.last?.seq, last.seq)
        XCTAssertEqual(Set(thread.deliveries.keys), Set(ids.prefix(3)))
        let bot = BotChatBuilder.build(messages: [last], events: [], sends: sends)
        XCTAssertEqual(bot.entries.map(\.id), ids.map(BotChatBuilder.sentEntryID))
        XCTAssertEqual(bot.entries.map(\.delivery?.state), [.sending, .sending, .sending, nil])
    }

    @MainActor
    func testEarlierSendKeepsItsPlaceWhenALaterReceiptLeavesAndReentersHistory() throws {
        let first = LiveTurn(sessionID: "thread", user: "First")
        var second = LiveTurn(sessionID: "thread", user: "Second")
        second.end()
        var stored = userMessage(seq: 7, text: second.user, date: turnDate)
        stored.clientMessageID = second.sendID.uuidString
        let payload = SendPayload(attachments: [], planRequested: false, route: .steer)
        var outbox = SentMessageOutbox()
        outbox.add(first, payload: payload)
        outbox.add(second, payload: payload)
        outbox.settle("thread", against: [stored])
        XCTAssertEqual(outbox.turns(in: "thread").map(\.sendID), [first.sendID])

        // A new latest page can omit the receipt until earlier history loads.
        for page in [[], [stored]] {
            outbox.settle("thread", against: page)
            let sends = outbox.turns(in: "thread")
            let identities = try XCTUnwrap(outbox.identities["thread"])
            let ids = page.isEmpty ? [first.sendID] : [first.sendID, second.sendID]
            let thread = LiveTurnReconciler.reconcile(messages: page, sends: sends, sentIdentities: identities)
            XCTAssertEqual(thread.messages.compactMap(\.displaySendID), ids)
            let bot = BotChatBuilder.build(messages: page, events: [], sends: sends, sentIdentities: identities)
            XCTAssertEqual(bot.entries.map(\.id), ids.map(BotChatBuilder.sentEntryID))
        }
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
        let sent = LiveTurnReconciler.reconcile(messages: [earlier], sends: [live])
        let optimistic = try XCTUnwrap(missingTurns(in: shown, for: sent.sentUsers).first)

        // The background rebuild adopts the optimistic turn in place.
        let rebuilt = entry(messages: sent.messages, detail: detail)
        XCTAssertEqual(rebuilt.timeline.turns.last?.id, optimistic.id)
        XCTAssertTrue(missingTurns(in: rebuilt, for: sent.sentUsers).isEmpty)

        // The backend persists the message under the thread's next sequence.
        let persisted = userMessage(seq: 5, text: "Release latest", date: turnDate.addingTimeInterval(0.4))
        let echoed = LiveTurnReconciler.reconcile(messages: [earlier, persisted], sends: [live])
        XCTAssertEqual(entry(messages: echoed.messages, detail: detail).timeline.turns.map(\.id), rebuilt.timeline.turns.map(\.id))

        // After the live turn ends only the persisted message remains.
        let settledInput = LiveTurnReconciler.reconcile(
            messages: [earlier, persisted], sends: [], sentIdentities: [persisted.seq: live.sendID]
        )
        let settled = entry(messages: settledInput.messages, detail: detail)
        XCTAssertEqual(settled.timeline.turns.map(\.id), rebuilt.timeline.turns.map(\.id))
    }

    func testCloudSendStaysVisibleWhileTheStoredCopyWaitsForTheTimelineBuild() throws {
        let detail = try emptyDetail()
        let earlier = userMessage(seq: 4, text: "Earlier", date: turnDate.addingTimeInterval(-60))
        let stored = userMessage(seq: 12, text: "Check the press line", date: turnDate)
        var live = LiveTurn(sessionID: "thread", user: stored.content, persistedThroughSequence: 4, at: turnDate)
        let staleEntry = entry(messages: [earlier], detail: detail)

        let sent = LiveTurnReconciler.reconcile(messages: [earlier], sends: [live])
        let first = try XCTUnwrap(missingTurns(in: staleEntry, for: sent.sentUsers).first)
        live.accept()
        let accepted = LiveTurnReconciler.reconcile(messages: [earlier], sends: [live])
        XCTAssertEqual(missingTurns(in: staleEntry, for: accepted.sentUsers).map(\.id), [first.id])

        // The session SSE reload finds the durable copy before the background build.
        // In Cloud the event sequences between those messages belong to other events.
        let echoed = LiveTurnReconciler.reconcile(messages: [earlier, stored], sends: [live])
        XCTAssertEqual(missingTurns(in: staleEntry, for: echoed.sentUsers).map(\.id), [first.id])

        var outbox = SentMessageOutbox()
        live.end()
        outbox.add(live, payload: SendPayload(attachments: [], planRequested: false, route: .steer))
        XCTAssertTrue(outbox.settle(live.sessionID, against: [earlier, stored]))
        let settled = LiveTurnReconciler.reconcile(
            messages: [earlier, stored],
            sends: outbox.turns(in: live.sessionID),
            sentIdentities: outbox.identities[live.sessionID] ?? [:]
        )
        let waitingForBuild = staleEntry.timeline.turns + missingTurns(in: staleEntry, for: settled.sentUsers)
        let rebuilt = entry(messages: settled.messages, detail: detail)
        XCTAssertEqual(waitingForBuild.map(\.id), [staleEntry.timeline.turns[0].id, first.id])
        XCTAssertEqual(rebuilt.timeline.turns.map(\.id), waitingForBuild.map(\.id))

        // If the build already included the provisional send with its old
        // sequence, neither the echo nor settlement adds a second row.
        let builtBeforeEcho = entry(messages: sent.messages, detail: detail)
        XCTAssertTrue(missingTurns(in: builtBeforeEcho, for: echoed.sentUsers).isEmpty)
        XCTAssertTrue(missingTurns(in: builtBeforeEcho, for: settled.sentUsers).isEmpty)
        let flatWhileWaiting = staleEntry.timeline.items + staleEntry.missingSentItems(for: settled.sentUsers)
        XCTAssertEqual(flatWhileWaiting.map(\.id), rebuilt.timeline.items.map(\.id))
        XCTAssertEqual(settled.sentUsers.first?.messageAddress.replyAnchor, "m12")
    }

    func testCloudEchoOfTheSameTextOnlySettlesItsOwnSend() throws {
        var first = LiveTurn(sessionID: "thread", user: "Again", at: turnDate)
        var second = LiveTurn(sessionID: "thread", user: "Again", at: turnDate)
        first.end()
        second.end()
        var foreign = userMessage(seq: 12, text: "Again", date: turnDate)
        foreign.clientMessageID = "different-client"
        var stored = userMessage(seq: 23, text: "Again", date: turnDate)
        stored.clientMessageID = second.sendID.uuidString.lowercased()
        var outbox = SentMessageOutbox()
        let payload = SendPayload(attachments: [], planRequested: false, route: .steer)
        outbox.add(first, payload: payload)
        outbox.add(second, payload: payload)

        XCTAssertTrue(outbox.settle(first.sessionID, against: [foreign, stored]))
        XCTAssertEqual(outbox.turns(in: first.sessionID).map(\.sendID), [first.sendID])
        let rendered = LiveTurnReconciler.reconcile(
            messages: [foreign, stored],
            sends: outbox.turns(in: first.sessionID),
            sentIdentities: outbox.identities[first.sessionID] ?? [:]
        )
        XCTAssertEqual(rendered.messages.map(\.displaySendID), [nil, first.sendID, second.sendID])
        XCTAssertEqual(rendered.messages.map(\.isProvisional), [false, true, false])
    }

    private func missingTurns(in entry: ChatTimelineEntry, for users: [ChatMessage]) -> [TimelineTurn] {
        ChatTranscript(entry: entry, grouped: true, running: true, sentUsers: users).missingTurns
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
