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
