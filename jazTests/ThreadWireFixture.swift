import Foundation
@testable import jaz

enum ThreadWireFixture {
    static func admission(
        _ id: String = "turn", thread: String = "thread", request: String = "send", queued: Bool = false
    ) -> String {
        #"""
        {"turn":{"id":"\#(id)","thread_id":"\#(thread)","actor_user_id":"user","client_request_id":"\#(request)",
         "turn_epoch":\#(queued ? 0 : 1),"status":"\#(queued ? "queued" : "running")","created_at":"2026-11-29T01:00:00Z"},
         "queued":\#(queued),"replayed":false}
        """#
    }

    nonisolated static func row(
        _ id: String, message: String, request: String? = nil,
        thread: String = "thread", pending: Bool = false, actor: String = "user"
    ) -> String {
        #"""
        {"id":"\#(id)","thread_id":"\#(thread)","actor_user_id":"\#(actor)","client_request_id":"\#(request ?? id)",
         "turn_epoch":0,"status":"\#(pending ? "steered" : "queued")","created_at":"2026-11-29T01:00:00Z","message":\#(message)}
        """#
    }

    static func queue(_ rows: [String] = [], pending: [String] = []) -> String {
        #"""
        {"queue":[\#(rows.joined(separator: ","))],"pending_steers":[\#(pending.joined(separator: ","))],
         "allowed_actions":["edit","reorder","steer","delete"],"revision":"\#(UUID().uuidString)"}
        """#
    }
}
