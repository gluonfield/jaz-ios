import UserNotifications
import XCTest
@testable import jaz

@MainActor
final class CompletionNotificationsTests: XCTestCase {
    private let finished = "2026-12-31T12:05:00Z"

    private func thread() throws -> JazSession {
        try JSONDecoder().decode(JazSession.self, from: Data(#"{"id":"chat","title":"Report","status":"running","updated_at":"2026-12-31T12:00:00Z"}"#.utf8))
    }

    func testCompletionBetweenPollsAndReplays() throws {
        var prior = try thread()
        prior.status = "idle"
        prior.completedAt = prior.updatedAt
        var next = prior
        next.completedAt = finished
        XCTAssertTrue(ConversationCompletion.threads(previous: [], current: [next]).isEmpty)
        let alerts = ConversationCompletion.threads(previous: [prior], current: [next])
        XCTAssertEqual(alerts.map(\.id), ["chat"])
        XCTAssertTrue(ConversationCompletion.threads(previous: [next], current: [next]).isEmpty)
        XCTAssertTrue(ConversationCompletion.threads(previous: [next], current: [prior]).isEmpty)
        let request = try XCTUnwrap(alerts.first).request(installation: "phone")
        let route = try XCTUnwrap(ConversationNotification(userInfo: request.content.userInfo))
        XCTAssertEqual(route.kind, "chat")
        XCTAssertEqual(route.sessionID, "chat")
        XCTAssertEqual(route.installationID, "phone")
    }

    func testOnlyTopLevelSuccessfulThreadsNotify() throws {
        let running = try thread()
        var done = running
        done.completedAt = finished
        done.status = "idle"
        func count(_ next: JazSession) -> Int {
            ConversationCompletion.threads(previous: [running], current: [next]).count
        }
        XCTAssertEqual(count(done), 1)
        for status in ["running", "interrupted", "error"] {
            var other = done
            other.status = status
            XCTAssertEqual(count(other), 0)
        }
        for source in ["bot", "bot_worker", "swarm_worker", "bot_member"] {
            var other = done
            other.sourceType = source
            XCTAssertEqual(count(other), 0)
        }
        done.parentID = "bot-a"
        XCTAssertEqual(count(done), 0)
        done.parentID = nil
        done.archived = true
        XCTAssertEqual(count(done), 0)
    }

    func testLocalBotNotificationUsesTheReplyWithoutMarkup() throws {
        func body(_ preview: String?, kind: String = "bot") throws -> String {
            let previous = Bot(id: "a", kind: kind, name: "Research", avatar: .defaultCloud, status: "running")
            var next = previous
            next.status = "idle"
            next.completedAt = finished
            next.preview = preview
            let completion = try XCTUnwrap(ConversationCompletion.bots(previous: [previous], current: [next]).first)
            return completion.request(installation: "phone").content.body
        }
        XCTAssertEqual(try body("## **Résumé** [ready](https://example.org)"), "Résumé ready")
        XCTAssertEqual(try body("Ada: **Done**\n\n- All   `checks` passed.", kind: "group"), "Ada: Done All checks passed.")
        XCTAssertEqual(try body("Read the [summary](https://example.org/long…"), "Read the summary…")
        let line = String(repeating: "👩🏽‍💻", count: 140)
        XCTAssertEqual(try body(line), line)
        XCTAssertEqual(try body(line + "more"), line + "…")
        XCTAssertEqual(try body("  \n "), "A reply is ready.")
        XCTAssertEqual(try body(nil), "A reply is ready.")
    }

    func testBotAndGroupCompletionsRouteToTheParentChatOnly() {
        let bot = Bot(id: "a", kind: "bot", name: "Research", avatar: .defaultCloud, status: "running")
        var done = bot
        done.status = "idle"
        done.completedAt = finished
        let alerts = ConversationCompletion.bots(previous: [bot], current: [done])
        XCTAssertEqual(alerts.map(\.kind), ["bot"])
        let group = Bot(id: "g", kind: "group", name: "Team", avatar: .defaultCloud, working: [bot.id])
        var replied = group
        replied.working = []
        replied.completedAt = finished
        let grouped = ConversationCompletion.bots(previous: [bot, group], current: [done, replied])
        XCTAssertEqual(grouped.map(\.id), ["g"])
        XCTAssertEqual(grouped.first?.kind, "group")
        var idleGroup = group
        idleGroup.working = []
        replied.members = [bot.id]
        let missedStart = ConversationCompletion.bots(previous: [bot, idleGroup], current: [done, replied])
        XCTAssertEqual(missedStart.map(\.id), ["g"])
        done.waiting = true
        XCTAssertTrue(ConversationCompletion.bots(previous: [bot], current: [done]).isEmpty)
    }
}
