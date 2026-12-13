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

    func testImageOnlyPromptRetainsItsServerIDInReorder() throws {
        let item = ThreadWireFixture.row("photo", message: #"{"text":"","images":[{"url":"https://example.com/part.png"}]}"#)
        let next = ThreadWireFixture.row("next", message: #"{"text":"Next"}"#)
        let snapshot = try JSONDecoder().decode(Queue.self, from: Data(ThreadWireFixture.queue([item, next]).utf8))
        var session = JazSession(id: "thread", slug: "thread", status: "running", runtime: "acp", createdAt: "", updatedAt: "", lastAttentionAt: "")
        session.apply(snapshot)
        let queue = try XCTUnwrap(session.queuedMessages)
        let request = QueueMutationRequest.reorder(ids: ["next", "photo"])
        guard case let .update(prompts) = request.preview(in: queue) else {
            return XCTFail("An image-only row must stay in the complete server queue")
        }
        XCTAssertEqual(prompts.map(\.id), ["next", "photo"])
        XCTAssertEqual(prompts.last?.imageCount, 1)
    }

    func testReorderWireContainsOnlyTheFullOrderedIDs() throws {
        let data = try JSONEncoder().encode(QueueMutationRequest.reorder(ids: ["third", "first", "second"]))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["op", "ids"])
        XCTAssertEqual(body["op"] as? String, "reorder")
        XCTAssertEqual(body["ids"] as? [String], ["third", "first", "second"])
    }
}
