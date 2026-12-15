import SwiftUI
import UIKit
import XCTest
@testable import jaz

/// Drives the real toolbar and search field, inspects the painted TextKit
/// ranges, and checks their positions against the actual scroll view clips.
@MainActor
final class ThreadFindUITests: XCTestCase {
    private var transport: URLSession!
    private var services: AppServices!
    private var defaults: UserDefaults!
    private var window: UIWindow?
    private var requestedEarlier = false

    override func setUp() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [EventStreamURLProtocol.self, StubBackendURLProtocol.self]
        transport = URLSession(configuration: configuration)
        defaults = try XCTUnwrap(UserDefaults(suiteName: "ThreadFindUITests.\(UUID().uuidString)"))
        StubBackendURLProtocol.handler = { [unowned self] request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/queue") {
                return (200, Data(ThreadWireFixture.queue().utf8))
            }
            guard path.hasSuffix("/messages") else { return (200, Data("{}".utf8)) }
            let earlier = request.url?.query?.contains("before_") == true
            if earlier { requestedEarlier = true }
            let id = request.url?.deletingLastPathComponent().lastPathComponent ?? ""
            return (200, try Self.payload(id: id, earlier: earlier))
        }
        services = AppServices(defaults: defaults, session: transport)
        let error = await services.connection.connect(rawURL: "https://\(UUID().uuidString.lowercased()).find.invalid/#/connect?key=test-root")
        XCTAssertNil(error)
    }

    override func tearDown() async throws {
        AccessibilityAutomation.restore()
        window?.isHidden = true
        window?.rootViewController = nil
        services.streams.clear()
        EventStreamURLProtocol.close()
        services.sessions.reset()
        services.connection.signOut()
        transport.invalidateAndCancel()
        StubBackendURLProtocol.handler = nil
    }

    func testFindNavigatesExactHitsInOneParagraphCodeAndWideTable() async throws {
        let window = try await open("thread")
        let field = try await openFind(in: window)
        field.insertText("  nEeDlE  ")

        try await expectHit("1/6", context: "first needle", in: window)
        let first = try XCTUnwrap(active(in: window))
        let firstOffset = first.scroll.contentOffset.y
        assertPassiveHit(in: first.text)
        try await press("Next match", in: window)
        try await expectHit("2/6", context: "last needle", in: window)
        let last = try XCTUnwrap(active(in: window))
        XCTAssertGreaterThan(last.scroll.contentOffset.y, firstOffset + 100)

        try await press("Next match", in: window)
        try await expectHit("3/6", context: "code needle", in: window)
        try await press("Next match", in: window)
        try await expectHit("4/6", context: "late code needle", in: window)
        try await press("Next match", in: window)
        try await expectHit("5/6", context: "table needle", in: window)
        let tableHit = try XCTUnwrap(active(in: window))
        let panes = sequence(first: tableHit.text.superview, next: { $0?.superview }).compactMap { $0 as? UIScrollView }
        XCTAssertTrue(panes.contains { $0.contentOffset.x > 20 })
        try await press("Next match", in: window)
        try await expectHit("6/6", context: "late table needle", in: window)

        try await press("Next match", in: window)
        try await expectHit("1/6", context: "first needle", in: window)
        try await press("Previous match", in: window)
        try await expectHit("6/6", context: "late table needle", in: window)
    }

    func testOversizedAssistantAndUserRevealLateUnicodeHitsAndReset() async throws {
        let window = try await open("thread")
        let field = try await openFind(in: window)
        field.insertText("CAFÉ")

        try await expectHit("1/2", context: "assistant Cafe\u{301}", in: window)
        XCTAssertTrue(window.containsAccessibilityElement("Read full message"))
        try await press("Next match", in: window)
        try await expectHit("2/2", context: "user café", in: window)

        replaceText(in: field, with: "no such result")
        let noResults = await settles { window.containsAccessibilityElement("0/0") && self.active(in: window) == nil }
        XCTAssertTrue(noResults)
        replaceText(in: field, with: "  ")
        let cleared = await settles { !window.containsAccessibilityElement("0/0") && self.active(in: window) == nil }
        XCTAssertTrue(cleared)
        try await press("Close thread search", in: window)
        let closed = await settles {
            !window.descendants(of: UITextField.self).contains { $0.placeholder == "Find in thread" }
        }
        XCTAssertTrue(closed)
        let reopened = try await openFind(in: window)
        XCTAssertTrue(reopened.text?.isEmpty == true)
    }

    func testFindFetchesEarlierHistoryAndRevealsAnOffscreenTurn() async throws {
        let window = try await open("paged")
        let field = try await openFind(in: window)
        field.insertText("previous page")
        try await expectHit("1/1", context: "previous page", in: window)
        XCTAssertTrue(requestedEarlier)
    }

    func testFindRevealsAnOffscreenRowInTheFlatTranscript() async throws {
        let window = try await open("flat")
        let field = try await openFind(in: window)
        field.insertText("target row")
        try await expectHit("1/2", context: "first target row", in: window)
        try await press("Next match", in: window)
        try await expectHit("2/2", context: "final target row", in: window)
        try await press("Previous match", in: window)
        try await expectHit("1/2", context: "first target row", in: window)
    }

    func testFindOpensFoldedWorkAndFollowsItsDisplayOrder() async throws {
        let window = try await open("work")
        let field = try await openFind(in: window)
        field.insertText("context")
        try await expectHit("1/2", context: "internal context", in: window)
        try await press("Next match", in: window)
        try await expectHit("2/2", context: "answer context", in: window)
    }

    func testFindUpdatesAsNewMarkdownArrivesInTheLiveReply() async throws {
        let window = try await open("live")
        let field = try await openFind(in: window)
        field.insertText("streamed needle")
        let waiting = await settles { EventStreamURLProtocol.isOpen && window.containsAccessibilityElement("0/0") }
        XCTAssertTrue(waiting)

        try receive("first **streamed needle**", seq: 901)
        try await expectHit("1/1", context: "first streamed needle", in: window)
        try receive("\n\nsecond streamed needle", seq: 902)
        try await expectHit("1/2", context: "first streamed needle", in: window)
        try await press("Next match", in: window)
        try await expectHit("2/2", context: "second streamed needle", in: window)
    }

    private func receive(_ text: String, seq: Int) throws {
        let event: [String: Any] = [
            "seq": seq, "session_id": "live", "type": "acp_message", "at": ISO8601DateFormatter().string(from: .now),
            "content": text,
            "acp": ["id": "live", "slug": "live", "agent": "codex", "session_id": "native", "state": "running", "assistant": text]
        ]
        let data = try JSONSerialization.data(withJSONObject: event)
        EventStreamURLProtocol.send(String(decoding: data, as: UTF8.self))
        EventStreamURLProtocol.heartbeat()
    }

    private func open(_ id: String) async throws -> UIWindow {
        _ = await services.sessions.loadThread(id: id)
        let shown = try showInWindow(
            NavigationStack {
                chatView(
                    sessionID: id, connection: services.connection, sessions: services.sessions,
                    streams: services.streams, toasts: services.toasts, defaults: defaults
                )
            },
            size: CGSize(width: 402, height: 874)
        )
        window = shown.window
        let opened = await settles(within: .seconds(8)) {
            shown.window.descendants(of: TranscriptTextView.self).contains { $0.text == "Newest prompt" }
        }
        XCTAssertTrue(opened)
        return shown.window
    }

    private func openFind(in window: UIWindow) async throws -> UITextField {
        func field() -> UITextField? {
            window.descendants(of: UITextField.self).first { $0.placeholder == "Find in thread" }
        }
        for _ in 0..<3 {
            if let field = field() { return field }
            if !window.containsAccessibilityElement("Find") {
                try await tap("More thread actions", in: window)
            }
            let menuReady = await settles(within: .seconds(2)) { window.containsAccessibilityElement("Find") }
            if menuReady { try await press("Find", in: window) }
            if await settles(within: .seconds(2), until: { field() != nil }), let field = field() {
                return field
            }
        }
        return try XCTUnwrap(field(), "The toolbar's Find action did not present its search field")
    }

    private func press(_ label: String, in window: UIWindow) async throws {
        let activated = await window.activate(label, within: .seconds(1))
        if !activated { try await tap(label, in: window) }
    }

    private func tap(_ label: String, in window: UIWindow) async throws {
        let frame = await window.accessibilityFrame(of: label)
        let rect = try XCTUnwrap(frame, label)
        let point = window.convert(CGPoint(x: rect.midX, y: rect.midY), from: nil)
        let tapped = await SyntheticFinger.tap(point, in: window)
        XCTAssertTrue(tapped, label)
    }

    private func replaceText(in field: UITextField, with value: String) {
        field.selectedTextRange = field.textRange(from: field.beginningOfDocument, to: field.endOfDocument)
        field.insertText(value)
    }

    private func active(in window: UIWindow) -> (text: TranscriptTextView, range: NSRange, scroll: UIScrollView)? {
        for view in window.descendants(of: TranscriptTextView.self) {
            guard let range = view.findRange, view.findTarget != nil else { continue }
            let scrolls = sequence(first: view.superview, next: { $0?.superview }).compactMap { $0 as? UIScrollView }
            if let scroll = scrolls.last { return (view, range, scroll) }
        }
        return nil
    }

    private func expectHit(_ count: String, context: String, in window: UIWindow, line: UInt = #line) async throws {
        let visible = await settles(within: .seconds(8)) {
            guard window.containsAccessibilityElement(count), let hit = self.active(in: window),
                  let start = hit.text.position(from: hit.text.beginningOfDocument, offset: hit.range.location),
                  let end = hit.text.position(from: start, offset: hit.range.length),
                  let range = hit.text.textRange(from: start, to: end) else { return false }
            let source = hit.text.text as NSString
            let before = max(0, hit.range.location - context.utf16.count)
            let contextAtHit = source.substring(with: NSRange(location: before, length: NSMaxRange(hit.range) - before))
            guard contextAtHit.hasSuffix(context) else { return false }
            let rect = hit.text.firstRect(for: range)
            guard !rect.isEmpty else { return false }
            return sequence(first: hit.text.superview, next: { $0?.superview })
                .compactMap { $0 as? UIScrollView }
                .allSatisfy {
                    let local = hit.text.convert(rect, to: $0)
                    return $0.bounds.inset(by: $0.adjustedContentInset).contains(CGPoint(x: local.midX, y: local.midY))
                }
        }
        let hit = active(in: window)
        XCTAssertTrue(visible, "Expected \(count) at \(context), got \(String(describing: hit?.text.findTarget)); \(hit?.scroll.geometryDescription ?? "")", line: line)
    }

    private func assertPassiveHit(in view: TranscriptTextView, line: UInt = #line) {
        let active = try? XCTUnwrap(view.findRange)
        guard let active else { return }
        let color = view.attributedText.attribute(.backgroundColor, at: active.location, effectiveRange: nil) as? UIColor
        var passive = false
        view.attributedText.enumerateAttribute(.backgroundColor, in: NSRange(location: 0, length: view.attributedText.length)) { value, _, _ in
            if let background = value as? UIColor, background != color { passive = true }
        }
        XCTAssertNotNil(color, line: line)
        XCTAssertTrue(passive, line: line)
    }

    private static func payload(id: String, earlier: Bool) throws -> Data {
        let paginated = id == "paged"
        let flat = id == "flat"
        let work = id == "work"
        let live = id == "live"
        let date = live ? ISO8601DateFormatter().string(from: .now) : "2026-12-09T16:00:00Z"
        func message(_ seq: Int, _ role: String, _ text: String) -> [String: Any] {
            ["seq": seq, "role": role, "content": text, "blocks": [], "created_at": date]
        }
        let paragraph = "first **needle** " + String(repeating: "Filler wraps on a phone. ", count: 120) + "last needle"
        let code = "```swift\n// code needle\n" + String(repeating: "// unrelated\n", count: 14) + "// late code needle\n```"
        let table = "| WWWWWWWWWWWWWWWWWWWWWWWW | MMMMMMMMMMMMMMMMMMMMMMMM | OOOOOOOOOOOOOOOOOOOOOOOO | End |\n| --- | --- | --- | --- |\n" +
            "| Padding | Padding | Padding | table needle |\n" +
            String(repeating: "| Padding | Padding | Padding | other |\n", count: 34) +
            "| Padding | Padding | Padding | late table needle |"
        let large = String(repeating: "Space reserved for archived text.\n\n", count: 510)
        var messages = paginated || flat || work || live ? [] : [
            message(1, "user", "First prompt"),
            message(2, "assistant", [paragraph, code, table].joined(separator: "\n\n")),
            message(3, "user", "Large prompt"),
            message(4, "assistant", large + "assistant Cafe\u{301}"),
            message(5, "user", large + "user café")
        ]
        if paginated && !earlier {
            for index in 0..<45 {
                messages.append(message(100 + index * 2, "user", "Question \(index)"))
                messages.append(message(101 + index * 2, "assistant", "An answer with no keywords \(index)."))
            }
        }
        if flat {
            messages.append(message(1, "assistant", "The first target row"))
            for index in 2...150 {
                messages.append(message(index, "user", "Prompt \(index) without a hit."))
            }
            messages.append(message(151, "assistant", "The final target row"))
        }
        var events: [[String: Any]] = []
        if work {
            messages = [
                message(1, "user", "First prompt"),
                message(2, "assistant", "The answer context"),
                ["seq": 900, "role": "user", "content": "Newest prompt", "blocks": [], "created_at": "2026-12-09T16:00:05Z"]
            ]
            events = [[
                "seq": 3, "session_id": id, "type": "acp_thought", "at": "2026-12-09T16:00:03Z",
                "acp": ["id": id, "slug": id, "agent": "codex", "session_id": "native", "state": "completed", "thought": "The internal **context**"]
            ]]
        } else {
            messages.append(earlier ? message(2, "assistant", "From the previous page") : message(900, "user", "Newest prompt"))
        }
        let hasEarlier = paginated && !earlier
        let payload: [String: Any] = [
            "session": ["id": id, "slug": id, "title": "Find test", "status": live ? "running" : "idle", "runtime": flat ? "legacy" : "acp", "created_at": date, "updated_at": date, "last_attention_at": date],
            "messages": messages, "events": events, "latest_event_seq": work ? 3 : 0, "history_revision": 1,
            "server_head_seq": 900, "replay_cursor": earlier ? 99 : 900,
            "has_earlier": hasEarlier, "oldest_seq": hasEarlier ? 100 : 0
        ]
        return try JSONSerialization.data(withJSONObject: payload)
    }
}
