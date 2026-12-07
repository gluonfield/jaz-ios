import SwiftUI
import UIKit
import XCTest
@testable import jaz

/// An answer streaming into the real chat view and stores, its chunks sent
/// over the thread's event stream by a stub backend.
@MainActor
final class StreamingTranscriptTests: XCTestCase {
    private var transport: URLSession!
    private var connection: ConnectionStore!
    private var sessions: SessionStore!
    private var streams: StreamCoordinator!
    private var defaults: UserDefaults!
    private var window: UIWindow?

    override func setUp() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [EventStreamURLProtocol.self, StubBackendURLProtocol.self]
        transport = URLSession(configuration: configuration)
        StubBackendURLProtocol.handler = { request in
            let path = request.url?.pathComponents ?? []
            guard path.count == 5, path[4] == "messages", let thread = Thread(rawValue: path[3]) else {
                return (200, Data("{}".utf8))
            }
            return (200, Data(try thread.history().utf8))
        }
        defaults = try XCTUnwrap(UserDefaults(suiteName: "StreamingTranscriptTests.\(UUID().uuidString)"))
        connection = ConnectionStore(settings: BackendSettings(defaults: defaults), session: transport)
        let error = await connection.connect(rawURL: "https://\(UUID().uuidString.lowercased()).thread.invalid/#/connect?key=test-root")
        XCTAssertNil(error)
        sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
    }

    override func tearDown() async throws {
        EventStreamURLProtocol.close()
        streams?.clear()
        window?.isHidden = true
        window?.rootViewController = nil
        sessions.reset()
        connection.signOut()
        transport.invalidateAndCancel()
        StubBackendURLProtocol.handler = nil
    }

    /// Each streamed chunk redraws the transcript. The turns already there
    /// have not changed, so a long thread must cost about what a short one
    /// does: before unchanged Markdown was skipped it cost six times as much.
    func testStreamingIntoALongThreadCostsAboutWhatAShortOneDoes() async throws {
        let short = try await streamAnswer(into: .short)
        let long = try await streamAnswer(into: .long)
        XCTAssertLessThan(
            long.busy,
            short.busy * 2.5,
            "Main thread busy for \(long.busy) s with 14 turns above the answer, \(short.busy) s with one"
        )
    }

    /// The transcript follows a growing answer by gliding: new lines are
    /// drawn where the content was and rise into place. The glide runs on the
    /// scroll view's layer, not as a per-frame redraw of the transcript.
    func testAGrowingAnswerGlidesIntoPlace() async throws {
        let run = try await streamAnswer(into: .long)
        XCTAssertTrue(run.glided, "The transcript was never drawn below its resting place")
    }

    private struct Run {
        /// Seconds the main run loop spent working while the answer streamed.
        var busy: Double
        var glided: Bool
    }

    /// A reply that streams fades its new words in once: no raw Markdown
    /// shows on the way, the answers already in the thread stay as they are,
    /// and no text that has been shown fades again.
    func testAStreamedAnswerFadesInOnceWithoutRawMarkdown() async throws {
        let window = try await open(.short)
        let history = NSHashTable<UITextView>.weakObjects()
        window.descendants(of: UITextView.self).forEach(history.add)
        let shownThrough = NSMapTable<UITextView, NSNumber>.weakToStrongObjects()
        var faded = false
        for (index, piece) in pieces(of: answer, size: 14).enumerated() {
            EventStreamURLProtocol.send(try Thread.short.eventLine(seq: 1000 + index, text: piece))
            try await Task.sleep(for: .milliseconds(40))
            for view in window.descendants(of: UITextView.self) {
                let text = view.attributedText.string
                XCTAssertNil(text.rangeOfCharacter(from: CharacterSet(charactersIn: "|*`[]#")), "Raw Markdown showed: \(text)")
                guard let start = fading(in: view).first?.range.location else {
                    shownThrough.setObject(text.utf16.count as NSNumber, forKey: view)
                    continue
                }
                faded = true
                XCTAssertFalse(history.contains(view), "An answer already in the thread faded: \(text)")
                XCTAssertGreaterThanOrEqual(start, shownThrough.object(forKey: view)?.intValue ?? 0, "Text already shown faded again: \(text)")
                shownThrough.setObject(start as NSNumber, forKey: view)
            }
        }
        XCTAssertTrue(faded, "The streamed answer never faded in")
        let finished = await settles { self.text(in: window, contains: "Closing line.") }
        XCTAssertTrue(finished, "The answer never finished streaming")
    }

    private func open(_ thread: Thread) async throws -> UIWindow {
        EventStreamURLProtocol.close()
        streams?.clear()
        window?.isHidden = true
        await sessions.loadThread(id: thread.rawValue)
        let toasts = ToastStore()
        streams = StreamCoordinator(connection: connection, sessionStore: sessions, toastStore: toasts)
        let shown = try showInWindow(
            chatView(sessionID: thread.rawValue, connection: connection, sessions: sessions, streams: streams, toasts: toasts, defaults: defaults),
            size: CGSize(width: 402, height: 874)
        )
        window = shown.window
        let opened = await layoutSettles(shown.host.view) {
            self.text(in: shown.window, contains: "And today?") && EventStreamURLProtocol.isOpen
        }
        XCTAssertTrue(opened, "The thread never opened its event stream")
        try await Task.sleep(for: .milliseconds(500))
        return shown.window
    }

    private func streamAnswer(into thread: Thread) async throws -> Run {
        let window = try await open(thread)

        let meter = MainThreadMeter()
        var glided = false
        meter.start()
        for (index, piece) in pieces(of: answer, size: 28).enumerated() {
            EventStreamURLProtocol.send(try thread.eventLine(seq: 1000 + index, text: piece))
            try await Task.sleep(for: .milliseconds(100))
            glided = glided || window.descendants(of: UIScrollView.self).contains { scrollView in
                let drawn = scrollView.layer.presentation()?.bounds.minY ?? scrollView.bounds.minY
                return drawn < scrollView.bounds.minY - 1
            }
        }
        try await Task.sleep(for: .milliseconds(500))
        meter.stop()
        XCTAssertTrue(text(in: window, contains: "Closing line."), "The answer never finished streaming")
        return Run(busy: meter.busy, glided: glided)
    }

    private func text(in window: UIWindow, contains needle: String) -> Bool {
        window.descendants(of: UITextView.self).contains { $0.attributedText.string.contains(needle) }
    }
}

/// Time the main run loop spends working between waits.
@MainActor
private final class MainThreadMeter {
    private var observer: CFRunLoopObserver?
    private var wokeAt: CFAbsoluteTime?
    private(set) var busy: Double = 0

    func start() {
        let activities: CFRunLoopActivity = [.afterWaiting, .beforeWaiting]
        observer = CFRunLoopObserverCreateWithHandler(nil, activities.rawValue, true, 0) { [weak self] _, activity in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = CFAbsoluteTimeGetCurrent()
                if activity == .afterWaiting {
                    self.wokeAt = now
                } else if let woke = self.wokeAt {
                    self.busy += now - woke
                    self.wokeAt = nil
                }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    func stop() {
        if let observer {
            CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
        }
        observer = nil
    }
}

/// The thread's event stream, held open so a test can send it one event at
/// a time.
private final class EventStreamURLProtocol: URLProtocol, @unchecked Sendable {
    @MainActor private static var open: EventStreamURLProtocol?

    @MainActor static var isOpen: Bool { open != nil }

    @MainActor
    static func send(_ line: String) {
        guard let open else { return }
        open.client?.urlProtocol(open, didLoad: Data("data: \(line)\n\n".utf8))
    }

    @MainActor
    static func close() {
        guard let stream = open else { return }
        open = nil
        stream.client?.urlProtocolDidFinishLoading(stream)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host?.hasSuffix(".invalid") == true && request.url?.path.hasSuffix("/events") == true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        Task { @MainActor in
            Self.open = self
        }
    }

    override func stopLoading() {
        Task { @MainActor in
            if Self.open === self {
                Self.open = nil
            }
        }
    }
}

private func pieces(of text: String, size: Int) -> [String] {
    var pieces: [String] = []
    var rest = Substring(text)
    while !rest.isEmpty {
        pieces.append(String(rest.prefix(size)))
        rest = rest.dropFirst(size)
    }
    return pieces
}

/// What an agent's answer usually holds: prose, a list, code and a table.
private let answer = """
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

let lines = (1...8).map { PressLine(station: $0, scrapRate: 0.021) }
```

| Station | Shift | Parts | Scrap | Note |
| --- | --- | ---: | ---: | --- |
| 1 | Day | 1,204 | 2.1% | Steady |
| 2 | Day | 1,180 | 2.4% | Clamp fault twice |
| 3 | Night | 1,090 | 1.9% | Die change ran long |
| 4 | Night | 1,150 | 2.0% | Steady |

The die change on station four took longer than planned because the clamp sensor reported a fault twice before clearing, and the night shift recalibrated it before the next run.

Closing line.
"""

/// A running thread whose earlier answers each hold the same Markdown, with
/// the latest question still waiting for its answer.
private enum Thread: String {
    case short
    case long

    private var exchanges: Int {
        switch self {
        case .short: 1
        case .long: 14
        }
    }

    func history() throws -> String {
        let now = Date()
        let formatter = ISO8601DateFormatter()
        var messages: [[String: Any]] = []
        for index in 1...exchanges {
            let asked = now.addingTimeInterval(Double(index - exchanges) * 60 - 60)
            messages.append(["seq": index * 2 - 1, "role": "user", "content": "Question \(index). How is the press line doing?", "blocks": [], "created_at": formatter.string(from: asked)])
            messages.append(["seq": index * 2, "role": "assistant", "content": "Answer \(index).\n\n\(answer)", "blocks": [], "created_at": formatter.string(from: asked.addingTimeInterval(30))])
        }
        let latest = formatter.string(from: now)
        messages.append(["seq": exchanges * 2 + 1, "role": "user", "content": "And today?", "blocks": [], "created_at": latest])
        let payload: [String: Any] = [
            "session": ["id": rawValue, "slug": rawValue, "title": "Press line", "status": "running", "runtime": "acp", "created_at": "2026-10-18T08:00:00Z", "updated_at": latest, "last_attention_at": latest],
            "messages": messages,
            "events": [],
            "latest_event_seq": 0,
            "history_revision": 1,
            "has_earlier": false,
            "before_event_seq": 0,
            "before_message_seq": 0
        ]
        return try XCTUnwrap(String(data: JSONSerialization.data(withJSONObject: payload), encoding: .utf8))
    }

    /// One streamed piece of this thread's answer, as its event stream sends it.
    func eventLine(seq: Int, text: String) throws -> String {
        let event: [String: Any] = [
            "seq": seq,
            "session_id": rawValue,
            "type": "acp_message",
            "at": ISO8601DateFormatter().string(from: .now),
            "content": text,
            "acp": [
                "id": rawValue,
                "slug": rawValue,
                "agent": "claude",
                "session_id": "native",
                "state": "running",
                "assistant": text
            ]
        ]
        return try XCTUnwrap(String(data: JSONSerialization.data(withJSONObject: event), encoding: .utf8))
    }
}
