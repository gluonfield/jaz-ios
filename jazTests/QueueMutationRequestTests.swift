import XCTest
@testable import jaz

final class QueueMutationRequestTests: XCTestCase {
    func testTargetedOperationsMatchTheBackendWireContract() throws {
        for (request, operation) in [
            (QueueMutationRequest.delete(id: "queued-1"), "delete"),
            (QueueMutationRequest.steer(id: "queued-1"), "steer"),
        ] {
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
            XCTAssertEqual(Set(body.keys), ["op", "id"])
            XCTAssertEqual(body["op"] as? String, operation)
            XCTAssertEqual(body["id"] as? String, "queued-1")
        }

        let edit = QueueMutationRequest.edit(id: "queued-2", text: "Keep this exact text")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(edit)) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["op", "id", "message"])
        XCTAssertEqual(body["op"] as? String, "edit")
        XCTAssertEqual(body["id"] as? String, "queued-2")
        let message = try XCTUnwrap(body["message"] as? [String: String])
        XCTAssertEqual(message, ["text": "Keep this exact text"])
    }

    func testAppendPreservesTheDurablePromptPayload() throws {
        let request = SubmitTurn(attachmentIDs: ["attachment-1"], clientRequestID: "send", planRequested: true, text: "Inspect this")

        let data = try JSONEncoder().encode(request)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(body["client_request_id"] as? String, "send")
        XCTAssertEqual(body["text"] as? String, "Inspect this")
        XCTAssertEqual(body["attachment_ids"] as? [String], ["attachment-1"])
        XCTAssertEqual(body["plan_requested"] as? Bool, true)
    }
}
