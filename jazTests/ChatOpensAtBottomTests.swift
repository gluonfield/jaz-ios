import SwiftUI
import UIKit
import XCTest
@testable import jaz

/// Opens long chats from Home through the real shell: a bot chat and a
/// thread each land on their latest message and stay there while history
/// and new messages arrive.
@MainActor
final class ChatOpensAtBottomTests: XCTestCase {
    private var transport: URLSession!
    private var services: AppServices!
    private var defaults: UserDefaults!
    private var window: UIWindow?
    private var counts: [String: Int] = [:]
    private var delays: [String: Duration] = [:]
    private var served: [String: Int] = [:]
    private var runningBot: String?
    private var directTurn: SubmitTurn?

    override func setUp() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        transport = URLSession(configuration: configuration)
        defaults = try XCTUnwrap(UserDefaults(suiteName: "ChatOpensAtBottomTests.\(UUID().uuidString)"))
        counts = ["bot-a": 60, "bot-b": 45, "thread-a": 40, "thread-b": 30]
        delays = [:]
        served = [:]
        StubBackendURLProtocol.handler = { [unowned self] request in
            let path = request.url?.path ?? ""
            if path == "/v1/bots" {
                return (200, Data(#"{"bots":[\#(botSummary("bot-a", "Planner")),\#(botSummary("bot-b", "Scout"))]}"#.utf8))
            }
            if path == "/v1/sessions" {
                return (200, Data(#"{"sessions":[\#(threadSummary("thread-a")),\#(threadSummary("thread-b"))]}"#.utf8))
            }
            if let runningBot, path == "/v1/threads/\(runningBot)/turns" {
                XCTAssertEqual(request.httpMethod, "POST")
                directTurn = try JSONDecoder().decode(SubmitTurn.self, from: request.bodyData())
                return (503, Data(#"{"error":"Backend unavailable"}"#.utf8))
            }
            if counts.keys.contains(where: { path == "/v1/threads/\($0)/queue" }) {
                XCTAssertFalse(path.contains("/bot-"), "A bot opened from a thread link has no queue")
                return (200, Data(ThreadWireFixture.queue().utf8))
            }
            for id in counts.keys where path == "/v1/sessions/\(id)/messages" {
                if let delay = delays[id] {
                    try? await Task.sleep(for: delay)
                }
                served[id, default: 0] += 1
                let count = counts[id] ?? 0
                if id.hasPrefix("bot") {
                    let history = try longBotHistory(id: id, count: count, status: id == runningBot ? "running" : "idle")
                    return (200, Data(history.utf8))
                }
                return (200, Data(try longThreadHistory(id: id, exchanges: count).utf8))
            }
            return (200, Data("{}".utf8))
        }
        services = AppServices(defaults: defaults, session: transport)
        let error = await services.connection.connect(rawURL: "https://\(UUID().uuidString.lowercased()).open.invalid/#/connect?key=test-root")
        XCTAssertNil(error)
    }

    override func tearDown() async throws {
        services.streams.clear()
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        services.sessions.reset()
        services.connection.signOut()
        transport.invalidateAndCancel()
        StubBackendURLProtocol.handler = nil
    }

    func testALongBotChatOpensAtItsLatestMessage() async throws {
        delays["bot-a"] = .milliseconds(350)
        try await showShell(home: .bots)
        try await open(.bot("bot-a"), named: "Long bot chat opened from Home")
    }

    func testThreadLinkToWorkingBotUsesDirectComposer() async throws {
        defer { AccessibilityAutomation.restore() }
        runningBot = "bot-a"
        services.preferences.setDraft(ComposerDraft(text: "Keep going", tokens: [:]), for: "bot-a")
        try await showShell(home: .chats)
        let window = try XCTUnwrap(window)
        await services.openURL(try XCTUnwrap(URL(string: "jaz://threads/bot-a")))
        let running = await settles { self.services.sessions.details["bot-a"]?.session.status == "running" }
        XCTAssertTrue(running)
        let send = await window.accessibilityFrame(of: "Send message", within: .seconds(2))
        let frame = try XCTUnwrap(send)
        let finger = try XCTUnwrap(SyntheticFinger(downAt: CGPoint(x: frame.midX, y: frame.midY), in: window))
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertFalse(window.descendants(of: UILabel.self).contains { $0.text == "Add to queue" })
        finger.lift()
        let refused = await settles {
            self.services.streams.sends(for: "bot-a").first?.delivery == .failed("Backend unavailable")
        }
        XCTAssertTrue(refused)
        XCTAssertEqual(directTurn?.mode, "steer")
        XCTAssertEqual(directTurn?.text, "Keep going")
    }

    func testALongThreadOpensAtItsLatestMessage() async throws {
        delays["thread-a"] = .milliseconds(350)
        try await showShell(home: .chats)
        try await open(.session("thread-a"), named: "Long thread opened from Home")
    }

    /// The saved chat is drawn with the push, and the newer messages land
    /// while the page is still sliding in.
    func testASavedBotChatHoldsItsBottomAsNewMessagesLand() async throws {
        _ = await services.sessions.loadThread(id: "bot-a")
        counts["bot-a"] = 64
        delays["bot-a"] = .milliseconds(150)
        try await showShell(home: .bots)
        try await open(.bot("bot-a"), named: "Saved bot chat with new messages", refreshOf: "bot-a")
    }

    func testASavedThreadHoldsItsBottomAsNewMessagesLand() async throws {
        _ = await services.sessions.loadThread(id: "thread-a")
        counts["thread-a"] = 43
        delays["thread-a"] = .milliseconds(150)
        try await showShell(home: .chats)
        try await open(.session("thread-a"), named: "Saved thread with new messages", refreshOf: "thread-a")
    }

    func testReturningToABotChatAndSwitchingBotsOpensEachAtItsBottom() async throws {
        try await showShell(home: .bots)
        try await open(.bot("bot-a"), named: "Bot chat, first visit")
        counts["bot-a"] = 63
        try await returnHome()
        try await open(.bot("bot-a"), named: "Bot chat, second visit")
        try await returnHome()
        try await open(.bot("bot-b"), named: "Another bot chat")
        // The reader leaves this chat scrolled up, and goes straight to the other.
        let transcript = try XCTUnwrap(window?.topTranscript)
        transcript.setContentOffset(CGPoint(x: 0, y: transcript.contentOffset.y - 200), animated: false)
        try await Task.sleep(for: .milliseconds(500))
        try await open(.bot("bot-a"), named: "Bot chat switched in place")
    }

    func testReturningToAThreadAndSwitchingThreadsOpensEachAtItsBottom() async throws {
        try await showShell(home: .chats)
        try await open(.session("thread-a"), named: "Thread, first visit")
        counts["thread-a"] = 42
        try await returnHome()
        try await open(.session("thread-a"), named: "Thread, second visit")
        try await returnHome()
        try await open(.session("thread-b"), named: "Another thread")
        let transcript = try XCTUnwrap(window?.topTranscript)
        transcript.setContentOffset(CGPoint(x: 0, y: transcript.contentOffset.y - 900), animated: false)
        try await Task.sleep(for: .milliseconds(500))
        try await open(.session("thread-a"), named: "Thread switched in place")
    }

    private func showShell(home: NavigationStore.Home) async throws {
        services.navigation.showHome(home)
        await services.bots.refresh()
        let view = AppShellView()
            .environment(services: services)
            .tint(JazTheme.primary)
            .font(JazFont.ui(15))
            .preferredColorScheme(.dark)
        let shown = try showInWindow(view, size: CGSize(width: 402, height: 874))
        window = shown.window
        try await Task.sleep(for: .milliseconds(800))
    }

    private func returnHome() async throws {
        services.navigation.route = nil
        try await Task.sleep(for: .milliseconds(900))
    }

    /// Opens a chat the way a tap on Home does, and checks that its
    /// transcript lands on its last message and is still there once the
    /// push and every late arrival are over. Nothing here lays the page out:
    /// it must get there on its own.
    private func open(
        _ route: NavigationStore.Route,
        named name: String,
        refreshOf refreshed: String? = nil,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let window = try XCTUnwrap(window, file: file, line: line)
        let servedBefore = refreshed.map { served[$0, default: 0] }
        services.navigation.route = route
        let landed = await settles(within: .seconds(5)) {
            guard let transcript = window.topTranscript else { return false }
            return transcript.contentSize.height > transcript.bounds.height && transcript.isAtBottom
        }
        XCTAssertTrue(landed, "\(name): \(window.topTranscript?.geometryDescription ?? "no transcript")", file: file, line: line)
        if let refreshed, let servedBefore {
            let arrived = await settles(within: .seconds(5)) { served[refreshed, default: 0] > servedBefore }
            XCTAssertTrue(arrived, "\(name): the newer messages were never fetched", file: file, line: line)
        }
        try await Task.sleep(for: .milliseconds(1_200))
        let transcript = try XCTUnwrap(window.topTranscript, file: file, line: line)
        XCTAssertTrue(transcript.isAtBottom, "\(name): \(transcript.geometryDescription)", file: file, line: line)
        attachPicture(of: window, named: name)
    }

}

private extension UIWindow {
    /// The transcript of the page on top: its outermost scroll view.
    var topTranscript: UIScrollView? {
        descendants(of: UIScrollView.self).last { scroll in
            guard !(scroll is UITextView), !(scroll is UICollectionView), !(scroll is UITableView) else { return false }
            var parent = scroll.superview
            while let current = parent {
                if current is UIScrollView, !(current is UICollectionView) { return false }
                parent = current.superview
            }
            return true
        }
    }
}

private func botSummary(_ id: String, _ name: String) -> String {
    #"{"id":"\#(id)","kind":"bot","name":"\#(name)","avatar":{"shape":"blob","color":"teal"},"unread":false,"status":"idle","updated_at":"2026-10-18T10:00:00Z"}"#
}

private func threadSummary(_ id: String) -> String {
    #"{"id":"\#(id)","slug":"\#(id)","title":"Thread \#(id)","status":"idle","runtime":"acp","created_at":"2026-10-18T08:00:00Z","updated_at":"2026-10-18T10:00:00Z","last_attention_at":"2026-10-18T10:00:00Z"}"#
}

private let longAnswer = """
## Findings

The press line ran its second shift and the **scrap rate** held steady. See `tools/press/clamp.py` and [the report](https://example.com/report).

- First point about the die change on station four
- Second point about the clamp sensor fault
  - Nested detail on the first retry
- Third point about throughput

```swift
struct PressLine {
    var station: Int
    var scrapRate: Double
}
```

| Station | Shift | Parts | Scrap | Note |
| --- | --- | ---: | ---: | --- |
| 1 | Day | 1,204 | 2.1% | Steady |
| 2 | Day | 1,180 | 2.4% | Clamp fault twice |

The die change on station four took longer than planned because the clamp sensor reported a fault twice before clearing.

Closing line.
"""

private func longBotHistory(id: String, count: Int, status: String) throws -> String {
    let formatter = ISO8601DateFormatter()
    let events: [[String: Any]] = (1...count).map { seq in
        let text = seq.isMultiple(of: 3) ? "Update \(seq).\n\n\(longAnswer)" : "Update \(seq). The press line ran its second shift."
        let speaker = seq.isMultiple(of: 4) ? "user" : "bot"
        return [
            "seq": seq, "session_id": id, "type": "room_message",
            "at": formatter.string(from: Date(timeIntervalSince1970: 1_792_310_400 + Double(seq) * 30)),
            "room_message": ["speaker": speaker, "bot_id": id, "name": speaker == "user" ? "You" : "Planner", "text": text],
        ]
    }
    let payload: [String: Any] = [
        "session": ["id": id, "slug": id, "title": id, "status": status, "runtime": "acp", "source_type": "bot", "created_at": "2026-10-18T08:00:00Z", "updated_at": "2026-10-18T10:00:00Z", "last_attention_at": "2026-10-18T10:00:00Z"],
        "messages": [], "events": events, "latest_event_seq": count,
        "history_revision": 7, "has_earlier": false, "before_event_seq": 0, "before_message_seq": 0,
    ]
    return String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
}

private func longThreadHistory(id: String, exchanges: Int) throws -> String {
    let formatter = ISO8601DateFormatter()
    var messages: [[String: Any]] = []
    for index in 1...exchanges {
        let asked = Date(timeIntervalSince1970: 1_792_310_400 + Double(index) * 60)
        messages.append(["seq": index * 2 - 1, "role": "user", "content": "Question \(index). How is the press line doing?", "blocks": [], "created_at": formatter.string(from: asked)])
        let body = index.isMultiple(of: 2) ? "Answer \(index).\n\n\(longAnswer)" : "Answer \(index). Steady."
        messages.append(["seq": index * 2, "role": "assistant", "content": body, "blocks": [], "created_at": formatter.string(from: asked.addingTimeInterval(30))])
    }
    let payload: [String: Any] = [
        "session": ["id": id, "slug": id, "title": "Thread \(id)", "status": "idle", "runtime": "acp", "created_at": "2026-10-18T08:00:00Z", "updated_at": "2026-10-18T10:00:00Z", "last_attention_at": "2026-10-18T10:00:00Z"],
        "messages": messages, "events": [], "latest_event_seq": 0,
        "history_revision": 1, "has_earlier": false, "before_event_seq": 0, "before_message_seq": 0,
    ]
    return String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
}


/// Scratch probe over real transcript pages saved under `runs/real`.
