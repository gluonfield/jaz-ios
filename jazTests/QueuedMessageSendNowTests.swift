import SwiftUI
import UIKit
import XCTest
@testable import jaz

/// Force-sending queued messages from the real chat view while its answer
/// streams: a finger taps a row's ⋯ and then Send now, as a person does.
@MainActor
final class QueuedMessageSendNowTests: XCTestCase {
    private var transport: URLSession!
    private var connection: ConnectionStore!
    private var sessions: SessionStore!
    private var streams: StreamCoordinator!
    private var defaults: UserDefaults!
    private var suite: String!
    private var window: UIWindow?
    private var server: LiveQueueServer!

    override func setUp() async throws {
        suite = "QueuedMessageSendNowTests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LiveQueueURLProtocol.self]
        transport = URLSession(configuration: configuration)
    }

    override func tearDown() async throws {
        LiveQueueURLProtocol.closeEvents()
        LiveQueueURLProtocol.server = nil
        streams?.clear()
        window?.isHidden = true
        window?.rootViewController = nil
        sessions?.reset()
        connection?.signOut()
        transport.invalidateAndCancel()
        defaults.removePersistentDomain(forName: suite)
        AccessibilityAutomation.restore()
    }

    func testLocalSendNowWorksForEveryQueuedRowWhileStreaming() async throws {
        try await verifySendNowWhileStreaming(cloud: false)
    }

    func testCloudSendNowWorksForEveryQueuedRowWhileStreaming() async throws {
        try await verifySendNowWhileStreaming(cloud: true)
    }

    func testGenericChatHidesStaleQueueWhenThreadIsIdentifiedAsBot() async throws {
        let (window, live) = try await openRunningThread(cloud: false, queued: ["Cached change"])
        live.cancel()
        await live.value
        var session = try XCTUnwrap(sessions.details[LiveQueueServer.threadID]?.session)
        XCTAssertEqual(session.queuedMessages?.first?.text, "Cached change")
        XCTAssertEqual(queueButtons(in: window).count, 1)
        session.sourceType = "bot"
        sessions.applySessionUpdate(session)
        let hidden = await settles(within: .seconds(2)) { self.queueButtons(in: window).isEmpty }
        XCTAssertTrue(hidden)
        XCTAssertFalse(window.containsAccessibilityElement("Queued messages, 1"))
    }

    func testLocalComposerSendSteersWhileStreaming() async throws {
        try await verifyComposerSendWhileStreaming(cloud: false)
    }

    func testCloudComposerSendSteersWhileStreaming() async throws {
        try await verifyComposerSendWhileStreaming(cloud: true)
    }

    func testShortHoldStillSendsInsteadOfQueuing() async throws {
        let (window, live) = try await openRunningThread(cloud: true, queued: ["Waiting change"], draft: "Send now")
        defer { live.cancel() }
        let send = await window.accessibilityFrame(of: "Send message")
        let frame = try XCTUnwrap(send)
        let pressed = await SyntheticFinger.tap(CGPoint(x: frame.midX, y: frame.midY), in: window, holding: .milliseconds(250))
        XCTAssertTrue(pressed)
        let submitted = await settles { !self.server.submissions.isEmpty }
        XCTAssertTrue(submitted)
        XCTAssertEqual(server.submissions.map(\.mode), ["steer"])
    }

    func testVoiceOverCanQueueWithoutHoldingSend() async throws {
        let (window, live) = try await openRunningThread(cloud: false, queued: ["Waiting change"], draft: "Later")
        defer { live.cancel() }
        let activated = await window.activate("Add to queue")
        XCTAssertTrue(activated)
        let submitted = await settles { !self.server.submissions.isEmpty }
        XCTAssertTrue(submitted)
        XCTAssertEqual(server.submissions.map(\.mode), ["queue"])
    }

    /// Shows a thread running a turn with prompts waiting, and starts its
    /// answer streaming with the usage reports a run sends.
    private func openRunningThread(cloud: Bool, queued: [String], draft: String? = nil) async throws -> (window: UIWindow, live: Task<Void, Never>) {
        let server = LiveQueueServer(cloud: cloud, queued: queued)
        self.server = server
        LiveQueueURLProtocol.server = server
        connection = ConnectionStore(settings: BackendSettings(defaults: defaults), session: transport)
        let host = "https://\(UUID().uuidString.lowercased()).sendnow.invalid"
        let error = cloud
            ? await connection.connect(rawURL: host, bearerToken: "fixture")
            : await connection.connect(rawURL: host + "/#/connect?key=test-root")
        XCTAssertNil(error)
        XCTAssertEqual(connection.isCloud, cloud)
        if let draft {
            AppPreferences(defaults: defaults).setDraft(ComposerDraft(text: draft, tokens: [:]), for: LiveQueueServer.threadID)
        }
        sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
        let toasts = ToastStore()
        streams = StreamCoordinator(connection: connection, sessionStore: sessions, toastStore: toasts)
        let shown = try showInWindow(
            chatView(sessionID: LiveQueueServer.threadID, connection: connection, sessions: sessions, streams: streams, toasts: toasts, defaults: defaults),
            size: CGSize(width: 402, height: 874)
        )
        window = shown.window
        let opened = await layoutSettles(shown.host.view) {
            self.queueButtons(in: shown.window).count == queued.count && LiveQueueURLProtocol.eventsOpen
        }
        XCTAssertTrue(opened, "The thread never showed its queued messages with live events")

        let live = Task { @MainActor in
            var tokens = 0
            while !Task.isCancelled {
                tokens += 1
                LiveQueueURLProtocol.send(server.tokenEvent())
                if tokens % 8 == 0 {
                    LiveQueueURLProtocol.send(server.sessionEvent())
                }
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        try await Task.sleep(for: .milliseconds(300))
        return (shown.window, live)
    }

    private func verifySendNowWhileStreaming(cloud: Bool) async throws {
        let queued = ["First change", "Second change", "Third change", "Fourth change"]
        let (window, live) = try await openRunningThread(cloud: cloud, queued: queued)
        defer { live.cancel() }
        var failures: [String] = []
        for expected in queued {
            XCTAssertEqual(rowTexts.first, expected)
            guard let button = queueButtons(in: window).first else {
                failures.append("No ⋯ for \(expected)")
                continue
            }
            let pressed = await SyntheticFinger.tap(center(of: button, in: window), in: window)
            XCTAssertTrue(pressed)
            guard await menuItem("Send now", in: window) != nil else {
                failures.append("⋯ for \(expected) did not open its menu")
                continue
            }
            // The person reads the menu while the answer streams.
            let rebuilds = await menuRebuilds(in: window)
            if rebuilds > 0 {
                failures.append("The open menu for \(expected) was rebuilt \(rebuilds) times while the answer streamed")
            }
            guard let item = await menuItem("Send now", in: window) else {
                failures.append("The menu for \(expected) closed by itself")
                continue
            }
            let steersBefore = server.steered.count
            let chosen = await SyntheticFinger.tap(center(of: item, in: window), in: window)
            XCTAssertTrue(chosen)
            if !(await settles(within: .seconds(2)) { self.server.steered.count > steersBefore }) {
                failures.append("Send now for \(expected) never reached the server")
            }
            if !(await settles(within: .seconds(1)) { self.rowTexts.first != expected }) {
                failures.append("\(expected) stayed in the queue after Send now")
            }
            // A person moves on to the next row as soon as the menu has gone.
            _ = await settles(within: .seconds(1)) { self.menuCells(in: window, title: "Send now").isEmpty }
        }
        XCTAssertEqual(failures, [])
        XCTAssertEqual(server.steered, queued)
        let emptied = await settles(within: .seconds(3)) { self.rowTexts.isEmpty }
        XCTAssertTrue(emptied, "The queue still shows \(rowTexts)")
    }

    private func verifyComposerSendWhileStreaming(cloud: Bool) async throws {
        let (window, live) = try await openRunningThread(cloud: cloud, queued: ["Waiting change"], draft: "Change course now")
        defer { live.cancel() }
        server.historyDelay = .zero
        let send = await window.accessibilityFrame(of: "Send message", within: .seconds(2))
        let frame = try XCTUnwrap(send)
        let sent = await SyntheticFinger.tap(CGPoint(x: frame.midX, y: frame.midY), in: window)
        XCTAssertTrue(sent)
        let accepted = await settles(within: .seconds(2)) {
            self.streams.sends(for: LiveQueueServer.threadID).first?.delivery == .accepted
        }
        XCTAssertTrue(accepted)
        XCTAssertEqual(server.submissions.map(\.mode), ["steer"])
        XCTAssertEqual(server.submissions.map(\.text), ["Change course now"])
        XCTAssertEqual(server.steered, [])
        XCTAssertEqual(rowTexts, ["Waiting change"])
        live.cancel()
        await live.value
        let turn = try XCTUnwrap(server.submissions.first)
        server.inFlight = turn
        LiveQueueURLProtocol.send(server.queueUpdatedEvent())
        let updated = await settles(within: .seconds(3)) {
            self.sessions.details[LiveQueueServer.threadID]?.session.pendingSteers?.first?.clientRequestID == turn.clientRequestID
        }
        XCTAssertTrue(updated)
        XCTAssertEqual(rowTexts, ["Waiting change"])
        XCTAssertTrue(sessions.visibleQueue(for: LiveQueueServer.threadID).pending.isEmpty)
        XCTAssertEqual(queueButtons(in: window).count, 1)
        XCTAssertEqual(streams.sends(for: LiveQueueServer.threadID).map { $0.sendID.uuidString }, [turn.clientRequestID])

        server.persisted = turn
        await sessions.loadThread(id: LiveQueueServer.threadID, force: true)
        let settled = await settles(within: .seconds(2)) {
            self.streams.sends(for: LiveQueueServer.threadID).isEmpty
        }
        XCTAssertTrue(settled)
        XCTAssertEqual(sessions.details[LiveQueueServer.threadID]?.messages.last?.clientMessageID, turn.clientRequestID)
        XCTAssertEqual(rowTexts, ["Waiting change"])
        XCTAssertTrue(sessions.visibleQueue(for: LiveQueueServer.threadID).pending.isEmpty)
    }

    func testCloudHoldQueuesOnceWithoutDismissingTheKeyboard() async throws {
        try await verifyHoldToQueue(cloud: true)
    }

    func testLocalHoldQueuesOnceWithoutDismissingTheKeyboard() async throws {
        try await verifyHoldToQueue(cloud: false)
    }

    private func verifyHoldToQueue(cloud: Bool) async throws {
        let (window, live) = try await openRunningThread(cloud: cloud, queued: ["Waiting change"])
        defer { live.cancel() }
        window.makeKeyAndVisible()
        let field = await window.accessibilityFrame(of: "Reply to jaz")
        let input = try XCTUnwrap(field)
        let tapped = await SyntheticFinger.tap(CGPoint(x: input.midX, y: input.midY), in: window)
        XCTAssertTrue(tapped)
        let focused = await settles { window.descendants(of: UITextView.self).contains(where: \.isFirstResponder) }
        XCTAssertTrue(focused)
        let editor = try XCTUnwrap(window.descendants(of: UITextView.self).first(where: \.isFirstResponder))
        try await Task.sleep(for: .milliseconds(350)) // Measure once the keyboard has settled.
        let oneLine = editor.bounds.height
        XCTAssertGreaterThan(oneLine, 0)
        let message = "After this run finishes, review the outstanding changes and summarize the next steps for the team."
        editor.insertText(message)
        let expanded = await settles { editor.bounds.height > oneLine + 1 }
        XCTAssertTrue(expanded, "The draft must wrap before testing its reset")
        let send = await window.accessibilityFrame(of: "Send message")
        let frame = try XCTUnwrap(send)
        let finger = try XCTUnwrap(SyntheticFinger(downAt: CGPoint(x: frame.midX, y: frame.midY), in: window))
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertTrue(editor.isFirstResponder)
        XCTAssertTrue(menuCells(in: window, title: "Add to queue").isEmpty)
        finger.lift()
        let queued = await settles(within: .seconds(3)) { self.rowTexts == ["Waiting change", message] }
        XCTAssertTrue(queued)
        XCTAssertEqual(server.submissions.map(\.mode), ["queue"])
        XCTAssertEqual(server.steered, [])
        let collapsed = await settles {
            editor.isFirstResponder && editor.text.isEmpty && abs(editor.bounds.height - oneLine) < 1
        }
        XCTAssertTrue(collapsed, "Queue must restore the focused field to one line")
        editor.insertText("Next draft")
        let ready = await window.accessibilityFrame(of: "Send message")
        XCTAssertNotNil(ready)
        XCTAssertEqual(editor.text, "Next draft")
        XCTAssertEqual(editor.bounds.height, oneLine, accuracy: 1)
        editor.insertText("\nSecond line\nThird line")
        let grewAgain = await settles { editor.isFirstResponder && editor.bounds.height > oneLine + 1 }
        XCTAssertTrue(grewAgain, "A new multiline draft must grow in the same editor")
    }

    private var rowTexts: [String] {
        sessions.queuedMessages(for: LiveQueueServer.threadID).map(\.text)
    }

    /// The ⋯ buttons of the queue's rows, top first.
    private func queueButtons(in window: UIWindow) -> [UIView] {
        window.descendants(of: UIView.self)
            .filter { String(describing: type(of: $0)) == "HostingUIButton" }
            .filter { button in
                sequence(first: button, next: \.superview).contains { $0 is UICollectionViewCell } && button.window != nil
            }
            .sorted { center(of: $0, in: window).y < center(of: $1, in: window).y }
    }

    private func menuItem(_ title: String, in window: UIWindow) async -> UIView? {
        var label: UIView?
        _ = await settles(within: .seconds(1)) {
            label = window.descendants(of: UILabel.self).first { $0.text == title && $0.window != nil && !$0.isHidden }
            return label != nil
        }
        return label
    }

    /// How often the open menu is rebuilt while a person reads it. SwiftUI
    /// swaps in its own copy of a menu once, as the menu lands; any other
    /// rebuild replaces the row under the finger, and the press
    /// already on it is lost.
    private func menuRebuilds(in window: UIWindow, over duration: Duration = .milliseconds(1600)) async -> Int {
        let title = "Send now"
        var seen = menuCells(in: window, title: title)
        var rebuilds = 0
        var lastRebuild: ContinuousClock.Instant?
        let deadline = ContinuousClock.now.advanced(by: duration)
        while ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
            let fresh = menuCells(in: window, title: title).filter { cell in !seen.contains { $0 === cell } }
            guard !fresh.isEmpty else { continue }
            seen += fresh
            // One rebuild lays out its rows over a few frames.
            if let lastRebuild, ContinuousClock.now - lastRebuild < .milliseconds(100) { continue }
            rebuilds += 1
            lastRebuild = .now
        }
        return max(rebuilds - 1, 0)
    }

    /// The open menu's matching rows, more than one while a menu replaces
    /// another.
    private func menuCells(in window: UIWindow, title: String) -> [UIView] {
        window.descendants(of: UILabel.self)
            .filter { $0.text == title && $0.window != nil && !$0.isHidden }
            .compactMap { label in
                sequence(first: label as UIView, next: \.superview).first { String(describing: type(of: $0)) == "_UIContextMenuCell" }
            }
    }

    private func center(of view: UIView, in window: UIWindow) -> CGPoint {
        view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: window)
    }
}

/// A thread running a turn, with prompts waiting in its queue, on a Local
/// server or Jaz Cloud.
@MainActor
private final class LiveQueueServer {
    static let threadID = "steer-thread"

    let cloud: Bool
    private(set) var queue: [(id: String, text: String, requestID: String?)]
    private(set) var submissions: [SubmitTurn] = []
    var inFlight: SubmitTurn?
    var persisted: SubmitTurn?
    private(set) var steered: [String] = []
    private(set) var pendingSteer: String?
    private var updated = Date()
    /// The thread's last live event.
    private var seq = 1000
    /// How long a full history read takes: a long thread over a phone link.
    var historyDelay: Duration = .milliseconds(1500)
    private var historyReads = 0

    init(cloud: Bool, queued: [String]) {
        self.cloud = cloud
        queue = queued.enumerated().map { ("q\($0.offset + 1)", $0.element, nil) }
    }

    func respond(to request: URLRequest) async throws -> (Int, String) {
        let path = request.url?.path ?? ""
        switch (request.httpMethod ?? "GET", path) {
        case (_, "/.well-known/jaz-server"):
            return cloud
                ? (200, #"{"mode":"cloud","auth":"bearer","capabilities":{"queue_mutations":true}}"#)
                : (200, #"{"ok":true,"mode":"local","auth":"bearer","capabilities":{"queue_mutations":true,"pagination":true}}"#)
        case (_, "/health"):
            return (200, #"{"ok":true,"auth_required":true}"#)
        case (_, "/v1/auth/check"):
            return (200, #"{"ok":true,"auth_kind":"bearer"}"#)
        case (_, "/v1/auth/me"):
            return (200, #"{"role":"member"}"#)
        case ("GET", "/v1/threads/\(Self.threadID)/messages"):
            historyReads += 1
            if historyReads > 1 {
                try await Task.sleep(for: historyDelay)
            }
            return (200, history())
        case ("GET", "/v1/threads/\(Self.threadID)"):
            try await Task.sleep(for: .milliseconds(60))
            return (200, cloud ? cloudThread() : localSession())
        case ("GET", "/v1/threads/\(Self.threadID)/queue"):
            try await Task.sleep(for: .milliseconds(60))
            return (200, queueSnapshot())
        case ("POST", "/v1/threads/\(Self.threadID)/turns"):
            let turn = try JSONDecoder().decode(SubmitTurn.self, from: request.bodyData())
            submissions.append(turn)
            if turn.mode == "steer" {
                return (202, ThreadWireFixture.admission("active", thread: Self.threadID, request: turn.clientRequestID))
            }
            guard turn.mode == "queue" else { return (400, "{}") }
            let id = "q\(queue.count + steered.count + 1)"
            queue.append((id, turn.text, turn.clientRequestID))
            updated = Date()
            return (202, ThreadWireFixture.admission(id, thread: Self.threadID, request: turn.clientRequestID, queued: true))
        case ("POST", "/v1/threads/\(Self.threadID)/queue"):
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.bodyData()) as? [String: Any])
            if body["op"] as? String == "steer", let id = body["id"] as? String, let index = queue.firstIndex(where: { $0.id == id }) {
                let prompt = queue.remove(at: index)
                steered.append(prompt.text)
                pendingSteer = prompt.text
                // The running workflow takes the prompt a moment after 202.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(700))
                    self.pendingSteer = nil
                    self.updated = Date()
                    LiveQueueURLProtocol.send(self.queueUpdatedEvent())
                }
                return (202, queueSnapshot())
            }
            return (200, queueSnapshot())
        default:
            return (200, "{}")
        }
    }

    private var stamp: String {
        ISO8601DateFormatter.withFractions.string(from: updated)
    }

    private func queueJSON() -> String {
        queue.map { #"{"id":"\#($0.id)","text":"\#($0.text)"}"# }.joined(separator: ",")
    }

    private func localSession() -> String {
        let steer = pendingSteer.map { #","pending_steer_message":{"id":"steer","text":"\#($0)"}"# } ?? ""
        return #"{"id":"\#(Self.threadID)","slug":"\#(Self.threadID)","title":"Press line","status":"running","runtime":"acp","created_at":"2026-11-30T01:00:00Z","updated_at":"\#(stamp)","last_attention_at":"\#(stamp)","queued_messages":[\#(queueJSON())]\#(steer)}"#
    }

    private func cloudThread() -> String {
        #"{"id":"\#(Self.threadID)","title":"Press line","status":"running","latest_event_seq":1,"created_at":"2026-11-30T01:00:00Z","updated_at":"\#(stamp)"}"#
    }

    private func queueSnapshot() -> String {
        let items = queue.map { item in
            ThreadWireFixture.row(
                item.id, message: #"{"text":"\#(item.text)"}"#, request: item.requestID, thread: Self.threadID
            )
        }
        if let inFlight {
            let row = ThreadWireFixture.row(
                "stale", message: #"{"text":"\#(inFlight.text)"}"#, request: inFlight.clientRequestID, thread: Self.threadID
            )
            let steer = ThreadWireFixture.row(
                "steering", message: #"{"text":"\#(inFlight.text)"}"#, request: inFlight.clientRequestID,
                thread: Self.threadID, pending: true
            )
            return ThreadWireFixture.queue(items + [row], pending: [steer])
        }
        let pending = pendingSteer.map {
            ThreadWireFixture.row("steer", message: #"{"text":"\#($0)"}"#, thread: Self.threadID, pending: true)
        }
        return ThreadWireFixture.queue(items, pending: pending.map { [$0] } ?? [])
    }

    private func history() -> String {
        let session = cloud
            ? #"{"id":"\#(Self.threadID)","slug":"\#(Self.threadID)","title":"Press line","status":"running","runtime":"acp","backend":"cloud","created_at":"2026-11-30T01:00:00Z","updated_at":"\#(stamp)"}"#
            : localSession()
        let sent = persisted.map {
            #",{"seq":2,"role":"user","content":"\#($0.text)","client_message_id":"\#($0.clientRequestID)","created_at":"2026-11-30T01:00:01Z"}"#
        } ?? ""
        return #"{"session":\#(session),"messages":[{"seq":1,"role":"user","content":"Check the press line","created_at":"2026-11-30T01:00:00Z"}\#(sent)],"events":[],"latest_event_seq":1,"history_revision":1,"has_earlier":false,"oldest_seq":0,"acp_state":"running"}"#
    }

    func tokenEvent() -> String {
        seq += 1
        let event: [String: Any] = [
            "seq": seq, "session_id": Self.threadID, "type": "acp_message",
            "projection_key": "acp_message:\(Self.threadID):1:answer", "projection_op": "append",
            "at": ISO8601DateFormatter().string(from: .now), "content": "word \(seq) ",
            "acp": ["id": Self.threadID, "slug": Self.threadID, "agent": "claude", "session_id": "native", "state": "running", "assistant": "word \(seq) "]
        ]
        return Self.frame(seq: seq, type: "acp_message", event: event)
    }

    /// The usage report a run sends many times a minute.
    func sessionEvent() -> String {
        seq += 1
        return Self.frame(seq: seq, type: "session", event: ["seq": seq, "session_id": Self.threadID, "type": "session", "at": ISO8601DateFormatter().string(from: .now)])
    }

    func queueUpdatedEvent() -> String {
        seq += 1
        return Self.frame(seq: seq, type: "queue_updated", event: ["seq": seq, "session_id": Self.threadID, "type": "queue_updated", "at": ISO8601DateFormatter().string(from: .now)])
    }

    private static func frame(seq: Int, type: String, event: [String: Any]) -> String {
        let json = (try? JSONSerialization.data(withJSONObject: event)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return "id: \(seq)\nevent: \(type)\ndata: \(json)\n\n"
    }
}

private extension ISO8601DateFormatter {
    static let withFractions: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
}

/// The `LiveQueueServer` behind every `*.invalid` request, with the thread's
/// event stream held open for the test to write to.
private final class LiveQueueURLProtocol: URLProtocol, @unchecked Sendable {
    @MainActor static var server: LiveQueueServer?
    @MainActor private static var events: LiveQueueURLProtocol?

    @MainActor static var eventsOpen: Bool { events != nil }

    @MainActor static func send(_ frame: String) {
        guard let events else { return }
        events.client?.urlProtocol(events, didLoad: Data(frame.utf8))
    }

    @MainActor static func closeEvents() {
        guard let stream = events else { return }
        events = nil
        stream.client?.urlProtocolDidFinishLoading(stream)
    }

    nonisolated override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host?.hasSuffix(".invalid") == true
    }

    nonisolated override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    nonisolated override func startLoading() {
        let request = self.request
        Task { @MainActor in
            guard let url = request.url else { return }
            if url.path.hasSuffix("/events") {
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/event-stream"])!
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                Self.events = self
                return
            }
            // A request left over from a test that has finished.
            guard let server = Self.server else {
                self.client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
                return
            }
            do {
                let (status, body) = try await server.respond(to: request)
                let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                self.client?.urlProtocol(self, didLoad: Data(body.utf8))
                self.client?.urlProtocolDidFinishLoading(self)
            } catch {
                self.client?.urlProtocol(self, didFailWithError: error)
            }
        }
    }

    nonisolated override func stopLoading() {
        Task { @MainActor in
            if Self.events === self {
                Self.events = nil
            }
        }
    }
}
