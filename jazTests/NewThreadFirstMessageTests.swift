import SwiftUI
import UIKit
import XCTest
@testable import jaz

/// A new thread's first message from the tap to its stored copy: the thread
/// opens with it in place and keeps drawing it as the same row while the
/// backend's copy arrives. Read frame by frame from the real chat view and
/// stores against a stub Jaz Cloud that creates a thread with its opening turn.
@MainActor
final class NewThreadFirstMessageTests: XCTestCase {
    private let message = "Plan the press line changeover"
    private var transport: URLSession!
    private var defaults: UserDefaults!
    private var suite: String!
    private var endpoint: String!
    private var connection: ConnectionStore!
    private var sessions: SessionStore!
    private var streams: StreamCoordinator!
    private var window: UIWindow?
    /// Whether the thread's stored messages hold the first message yet.
    private var stored = false
    private var clientMessageID: String?

    override func setUp() async throws {
        suite = "NewThreadFirstMessageTests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        endpoint = "https://\(UUID().uuidString.lowercased()).newthread.invalid"
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CloudParityURLProtocol.self]
        transport = URLSession(configuration: configuration)
        CloudParityURLProtocol.handler = { [unowned self] request in
            try respond(to: request)
        }
        connection = ConnectionStore(settings: BackendSettings(defaults: defaults), session: transport)
        let error = await connection.connect(rawURL: endpoint, bearerToken: "fixture")
        XCTAssertNil(error)
        XCTAssertTrue(connection.supportsOpeningTurn)
        sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
        _ = try await XCTUnwrap(connection.repository).agentSettings()
    }

    override func tearDown() async throws {
        streams?.clear()
        window?.isHidden = true
        window?.rootViewController = nil
        sessions.reset()
        BackendSettings(defaults: defaults).setToken(nil, for: endpoint)
        connection.signOut()
        defaults.removePersistentDomain(forName: suite)
        transport.invalidateAndCancel()
        CloudParityURLProtocol.handler = nil
    }

    /// Jaz Cloud stores the first message with the thread, so the thread's
    /// first load already holds it.
    func testAThreadCreatedWithItsFirstMessageOpensShowingIt() async throws {
        stored = true
        let frames = try await openCreatedThread()
        try await Task.sleep(for: .milliseconds(700))
        frames.stop()

        assertTheMessageNeverLeft(frames)
        XCTAssertEqual(sessions.details[threadID]?.messages.map(\.content), [message])
    }

    /// The first load can come before the backend has recorded the message.
    /// The thread shows the sent copy from its first frame, and the stored
    /// one takes its place as the same row.
    func testTheSentCopyBecomesTheStoredMessageInPlace() async throws {
        let frames = try await openCreatedThread()
        let sent = try XCTUnwrap(sessions.initialTurn(for: threadID))
        XCTAssertTrue(sent.isShown)
        XCTAssertEqual(sessions.details[threadID]?.messages.count, 0)
        try await Task.sleep(for: .milliseconds(300))

        stored = true
        await sessions.loadThread(id: threadID)
        let recorded = try XCTUnwrap(sessions.details[threadID]?.messages.first)
        XCTAssertEqual(recorded.clientMessageID, clientMessageID)
        // Long enough for the background timeline rebuild to replace the copy.
        try await Task.sleep(for: .milliseconds(900))
        frames.stop()

        assertTheMessageNeverLeft(frames)
        let settled = try XCTUnwrap(sessions.initialTurn(for: threadID))
        XCTAssertFalse(settled.isShown)
        let shown = try XCTUnwrap(LiveTurnReconciler.reconcile(messages: [], sends: [sent]).sentUsers.first)
        let kept = try XCTUnwrap(LiveTurnReconciler.reconcile(messages: [recorded], sends: [settled]).sentUsers.first)
        XCTAssertFalse(kept.isProvisional)
        XCTAssertEqual(TimelineItem.message(kept).id, TimelineItem.message(shown).id)
    }

    /// Sends the first message as New Chat does, then opens the thread as
    /// New Chat hands over to it, sampling from the frame it appears in.
    private func openCreatedThread() async throws -> MessageFrames {
        let launch = NewChatLaunch(submission: NewChatSubmission(
            agent: "codex", project: nil, worktree: false, model: "fixture-model", reasoningEffort: "",
            prompt: message, mentionTokens: [:], attachments: [], planRequested: false,
            intent: .message(message)
        ), route: nil)
        let failure = await launch.perform(store: sessions)
        XCTAssertNil(failure)
        XCTAssertEqual(launch.sessionID, threadID)

        let toasts = ToastStore()
        streams = StreamCoordinator(connection: connection, sessionStore: sessions, toastStore: toasts)
        let shown = try showInWindow(
            chatView(sessionID: threadID, connection: connection, sessions: sessions, streams: streams, toasts: toasts, defaults: defaults),
            size: CGSize(width: 402, height: 874)
        )
        window = shown.window
        shown.host.view.layoutIfNeeded()
        let frames = MessageFrames(text: message, window: shown.window)
        frames.start()
        return frames
    }

    private func assertTheMessageNeverLeft(_ frames: MessageFrames, line: UInt = #line) {
        let samples = frames.samples
        XCTAssertGreaterThan(samples.count, 20, "Too few frames to tell", line: line)
        let missing = samples.indices.filter { samples[$0].view == nil }
        XCTAssertTrue(missing.isEmpty, "The message was off screen in frames \(missing) of \(samples.count)", line: line)
        let faint = samples.filter { $0.alpha < 0.99 }.map(\.alpha)
        XCTAssertTrue(faint.isEmpty, "The message faded: \(faint)", line: line)
        let rows = Set(samples.compactMap(\.view))
        XCTAssertEqual(rows.count, 1, "The message was drawn again as another row", line: line)
        let tops = samples.map(\.y)
        XCTAssertLessThanOrEqual((tops.max() ?? 0) - (tops.min() ?? 0), 0.5, "The message moved: \(tops)", line: line)
    }

    private func respond(to request: URLRequest) throws -> (Int, String, String) {
        func json(_ body: String) -> (Int, String, String) {
            (200, "application/json", body)
        }
        switch (request.httpMethod, request.url?.path) {
        case (_, "/.well-known/jaz-server"):
            return json(#"{"mode":"cloud","auth":"bearer","capabilities":{"create_with_initial_message":true,"pagination":true,"sse_resume":true}}"#)
        case (_, "/v1/auth/me"):
            return json(#"{"role":"member"}"#)
        case (_, "/v1/models"):
            return json(#"{"models":[{"profile_id":"fixture-profile","agent":"codex","provider":"openai","models":["fixture-model"]}]}"#)
        case ("POST", "/v1/threads"):
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.bodyData()) as? [String: Any])
            let opening = try XCTUnwrap(body["initial_message"] as? [String: Any])
            XCTAssertEqual(opening["text"] as? String, message)
            clientMessageID = try XCTUnwrap(body["client_message_id"] as? String)
            return json(#"{"id":"\#(threadID)","status":"queued","opening_turn_id":"turn-1","created_at":"\#(now)","updated_at":"\#(now)"}"#)
        case ("GET", "/v1/threads/\(threadID)/messages"):
            return json(history())
        case ("GET", "/v1/threads/\(threadID)/events"):
            return (200, "text/event-stream", ": connected\r\n\r\n")
        default:
            return json("{}")
        }
    }

    private var now: String {
        ISO8601DateFormatter().string(from: .now)
    }

    private func history() -> String {
        let recorded = #"{"seq":3,"role":"user","content":"\#(message)","client_message_id":"\#(clientMessageID ?? "")","created_at":"\#(now)"}"#
        let head = stored ? 3 : 1
        return #"""
        {"session":{"id":"\#(threadID)","slug":"\#(threadID)","status":"running","runtime":"acp","backend":"cloud",
        "created_at":"\#(now)","updated_at":"\#(now)"},
        "messages":[\#(stored ? recorded : "")],"events":[],"queue":[],"has_earlier":false,"oldest_seq":0,
        "server_head_seq":\#(head),"replay_cursor":\#(head),"last_seq":\#(head),"latest_event_seq":\#(head),
        "acp_state":"starting"}
        """#
    }
}

private let threadID = "created"

/// Samples the text view that draws a message on every display frame: which
/// view it is, where it sits and how opaque it is drawn.
@MainActor
private final class MessageFrames: NSObject {
    struct Sample {
        var view: ObjectIdentifier?
        var y: CGFloat = 0
        var alpha: Float = 0
    }

    private let text: String
    private let window: UIWindow
    private var link: CADisplayLink?
    private(set) var samples: [Sample] = []

    init(text: String, window: UIWindow) {
        self.text = text
        self.window = window
    }

    /// Takes the frame on screen now, then every frame after it.
    func start() {
        sample()
        link = CADisplayLink(target: self, selector: #selector(sample))
        link?.add(to: .main, forMode: .common)
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func sample() {
        guard let view = window.descendants(of: UITextView.self).first(where: { $0.attributedText.string == text }) else {
            samples.append(Sample())
            return
        }
        let layer = view.layer.presentation() ?? view.layer
        let windowLayer = window.layer.presentation() ?? window.layer
        var alpha: Float = 1
        var node: UIView? = view
        while let current = node {
            alpha *= (current.layer.presentation() ?? current.layer).opacity
            node = current.superview
        }
        samples.append(Sample(
            view: ObjectIdentifier(view),
            y: layer.convert(layer.bounds, to: windowLayer).minY,
            alpha: alpha
        ))
    }
}
