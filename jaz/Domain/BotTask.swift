import Foundation

nonisolated struct BotTask: Decodable, Identifiable, Hashable, Sendable {
    var id: Int
    var request: String
    var recipient: String?
    var next: String?
    var status: String
    var dependsOn: [Int]?
    var blocked: Bool?
    var moving: Bool?
    var stalled: Bool?
    var checkAt: String?
    var openedAt: String
    var threads: [BotTaskThread]?

    enum CodingKeys: String, CodingKey {
        case id, request, next, status, blocked, moving, stalled, threads
        case recipient = "for"
        case dependsOn = "depends_on"
        case checkAt = "check_at"
        case openedAt = "opened_at"
    }

    var isRunning: Bool {
        moving == true || threads?.contains { $0.state == "working" || $0.state == "background" } == true
    }

    var standing: String? {
        status == "stopped" ? "Stopped" : status == "waiting_for_user" ? "Blocked by Human" : nil
    }
}

nonisolated struct BotTaskThread: Decodable, Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var state: String

    var label: String {
        switch state {
        case "working": "Working"
        case "background": "Working in the background"
        case "finished": "Finished"
        case "failed": "Failed"
        case "idle": "Not started"
        case "gone": "Archived"
        default: state
        }
    }
}
