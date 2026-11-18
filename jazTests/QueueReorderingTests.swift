import XCTest
@testable import jaz

final class QueueReorderingTests: XCTestCase {
    func testNormalizationPreservesBackendVoiceAndBrowserContextMetadata() throws {
        let data = Data(#"{"id":"q1","text":"","contexts":[{"type":"voice","id":"voice-1","request_id":"request-1"},{"type":"browser_annotation","browser_annotation":{"url":"https://example.com","selector":"main","node_position":{"x":12,"y":24},"requested_changes":"Narrow this column"}}],"goal_requested":true}"#.utf8)
        let decoded = try JSONDecoder().decode(QueuedMessage.self, from: data)
        let normalized = try XCTUnwrap(decoded.normalized)
        XCTAssertEqual(normalized.id, "q1")
        XCTAssertEqual(normalized.text, "")
        XCTAssertEqual(normalized.contexts, decoded.contexts)
        XCTAssertEqual(normalized.goalRequested, true)
        let encoded = try JSONEncoder().encode(normalized)
        let roundTrip = try JSONDecoder().decode(QueuedMessage.self, from: encoded)
        XCTAssertEqual(roundTrip, decoded)
    }

    func testNormalizationKeepsLegacySelectionAndOnlyDropsEmptyPrompt() throws {
        let data = Data(#"[{"id":"selection","text":"","quotes":["Selected paragraph"]},{"id":"empty","text":"  "},{"id":"image","text":"","attachment_ids":["image-1"]},{"id":"compact","text":"","action":"compact"}]"#.utf8)
        let queue = try JSONDecoder().decode([QueuedMessage].self, from: data)
        let normalized = QueuedMessage.normalized(queue)
        XCTAssertEqual(normalized.compactMap(\.id), ["selection", "image", "compact"])
        XCTAssertEqual(normalized.first?.quotes, ["Selected paragraph"])
        XCTAssertEqual(normalized.last?.text, "", "Action labels belong to presentation")
    }

    func testReorderWireContainsOnlyTheFullOrderedIDs() throws {
        let data = try JSONEncoder().encode(QueueMutationRequest.reorder(ids: ["third", "first", "second"]))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["op", "ids"])
        XCTAssertEqual(body["op"] as? String, "reorder")
        XCTAssertEqual(body["ids"] as? [String], ["third", "first", "second"])
    }

    func testQueuedRowKeepsItsIdentityWhenTheBackendAssignsAnID() throws {
        let first = QueuedMessage(id: "q1", text: "First")
        let syncing = QueuedMessage(id: nil, text: "Second")
        let optimistic = QueuedPromptRow.rows([first, syncing])

        var stored = syncing
        stored.id = "q2"
        let confirmed = QueuedPromptRow.rows([first, stored], reusing: optimistic)

        XCTAssertEqual(confirmed.map(\.id), optimistic.map(\.id))
        XCTAssertEqual(confirmed.last?.prompt.id, "q2")
    }

    func testQueuedRowsKeepIdentityAcrossReorderAndTellApartIdenticalText() throws {
        let rows = QueuedPromptRow.rows([
            QueuedMessage(id: "a", text: "Same"),
            QueuedMessage(id: "b", text: "Same"),
            QueuedMessage(id: nil, text: "Same")
        ])
        let reordered = QueuedPromptRow.rows([
            QueuedMessage(id: "b", text: "Same"),
            QueuedMessage(id: "c", text: "Same"),
            QueuedMessage(id: "a", text: "Same")
        ], reusing: rows)

        XCTAssertEqual(reordered.map(\.id), [rows[1].id, rows[2].id, rows[0].id])
        XCTAssertEqual(Set(reordered.map(\.id)).count, 3)
    }
}
