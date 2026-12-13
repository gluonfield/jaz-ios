import SwiftUI
import UIKit
import XCTest
@testable import jaz

/// A bot's chat on a local server while the bot's side chats work: the line
/// under the log names them, their reports arrive several times a second,
/// and the person reads back through the chat and holds a message.
@MainActor
final class BotChatLiveWorkTests: XCTestCase {
    private var transport: URLSession!
    private var connection: ConnectionStore!
    private var sessions: SessionStore!
    private var streams: StreamCoordinator!
    private var defaults: UserDefaults!
    private var window: UIWindow?
    private var server = DesktopEvents()

    private static let workingLine = "Planner is working on Overlay polish, Protocol waves…"

    override func setUp() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [EventStreamURLProtocol.self, StubBackendURLProtocol.self]
        transport = URLSession(configuration: configuration)
        server = DesktopEvents()
        StubBackendURLProtocol.handler = { [unowned self] request in
            switch request.url?.path {
            case "/v1/bots":
                return (200, try JSONEncoder().encode(["bots": [liveWorkBot]]))
            case "/v1/sessions/\(liveWorkBotID)/messages":
                return (200, Data(server.page.utf8))
            case "/v1/sessions" where request.url?.query == "parent_id=\(liveWorkBotID)&source_type=bot_worker":
                return (200, Data(DesktopEvents.sideChats.utf8))
            default:
                return (200, Data("{}".utf8))
            }
        }
        defaults = try XCTUnwrap(UserDefaults(suiteName: "BotChatLiveWorkTests.\(UUID().uuidString)"))
        connection = ConnectionStore(settings: BackendSettings(defaults: defaults), session: transport)
        let error = await connection.connect(rawURL: "https://\(UUID().uuidString.lowercased()).livework.invalid/#/connect?key=test-root")
        XCTAssertNil(error)
        sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
    }

    override func tearDown() async throws {
        streams?.clear()
        EventStreamURLProtocol.close()
        AccessibilityAutomation.restore()
        window?.isHidden = true
        window?.rootViewController = nil
        sessions.reset()
        connection.signOut()
        transport.invalidateAndCancel()
        StubBackendURLProtocol.handler = nil
    }

    /// Desktop counts a thread's events twice over: within the thread, for
    /// `/v1/sessions/{id}/messages` and `/v1/sessions/{id}/events`, and
    /// across the server, for `/v1/threads/{id}/events`. A cursor read from
    /// one and sent to the other asks for the thread's whole record again.
    func testALocalChatFollowsItsThreadFromWhereThePageItReadEnds() async throws {
        _ = try await openChat()

        let request = try XCTUnwrap(EventStreamURLProtocol.request)
        XCTAssertEqual(request.url?.path, "/v1/sessions/\(liveWorkBotID)/events")
        XCTAssertEqual(request.url?.query, "after_seq=\(server.pageEnd)")
    }

    func testTheWorkingLineHoldsStillWhileSideChatsReportIn() async throws {
        let (window, scroll) = try await openChat()
        let line = WorkingLineFrames(window: window, transcript: scroll)
        line.start()
        defer { line.stop() }

        var gone = 0
        for _ in 0..<40 {
            server.report()
            try await Task.sleep(for: .milliseconds(50))
            if !window.containsAccessibilityElement(Self.workingLine) {
                gone += 1
            }
        }
        line.stop()

        XCTAssertEqual(gone, 0, "The line names the same side chats after every report")
        XCTAssertGreaterThan(line.samples.count, 60)
        let tops = line.samples.map(\.top)
        XCTAssertLessThanOrEqual(try XCTUnwrap(tops.max()) - XCTUnwrap(tops.min()), 1, "The line stays where it is drawn")
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(line.samples.map(\.alpha).min()), 0.99, "The line is never faded or redrawn in")
        XCTAssertEqual(line.missed, 0, "The line is drawn in every frame")
        XCTAssertTrue(scroll.isAtBottom, scroll.geometryDescription)
    }

    func testAFingerScrollsTheChatAndAHeldMessageLiftsWhileSideChatsReportIn() async throws {
        let (window, scroll) = try await openChat()
        let bottom = scroll.contentOffset.y
        let start = try messagePoint(in: window, transcript: scroll)
        let finger = try XCTUnwrap(SyntheticFinger(downAt: start, in: window))
        let steps = 20
        let step: CGFloat = 16
        for index in 1...steps {
            finger.move(to: CGPoint(x: start.x, y: start.y + CGFloat(index) * step))
            if index.isMultiple(of: 4) {
                server.report()
            }
            try await Task.sleep(for: .milliseconds(16))
        }
        let dragged = bottom - scroll.contentOffset.y
        // The finger rests before it lifts, so the chat stops where it was put.
        try await Task.sleep(for: .milliseconds(250))
        finger.lift()
        XCTAssertGreaterThanOrEqual(dragged, CGFloat(steps) * step - 40, "The chat follows the finger: \(scroll.geometryDescription)")

        for _ in 0..<12 {
            server.report()
            try await Task.sleep(for: .milliseconds(50))
        }
        // A finger laid on a chat that still glides only stops it.
        let rests = await settles { !scroll.isDragging && !scroll.isDecelerating }
        XCTAssertTrue(rests)
        let rested = scroll.contentOffset.y
        XCTAssertGreaterThanOrEqual(bottom - rested, CGFloat(steps) * step - 40, "Reports leave the chat where the reader put it")
        XCTAssertNil(window.rootViewController?.presentedViewController, "A scroll lifts no message")

        let point = try messagePoint(in: window, transcript: scroll)
        let press = try XCTUnwrap(SyntheticFinger(downAt: point, in: window))
        let oldHeight = scroll.contentSize.height
        server.postUpdate()
        for _ in 0..<18 {
            server.report()
            try await Task.sleep(for: .milliseconds(50))
        }
        press.lift()
        XCTAssertGreaterThan(scroll.contentSize.height, oldHeight, "A new bot message arrived during the hold")
        let opened = await settles { window.containsAccessibilityElement("Copy") }
        XCTAssertTrue(opened, "The message menu opens while the stream updates")
        let dismissed = await SyntheticFinger.tap(CGPoint(x: 4, y: window.bounds.midY), in: window)
        XCTAssertTrue(dismissed)
        let closed = await settles { !window.containsAccessibilityElement("Copy") }
        XCTAssertTrue(closed)
        XCTAssertEqual(scroll.contentOffset.y, rested, accuracy: 1, "Holding and dismissing leaves the chat where it is")
    }

    /// Opens the bot's chat on the whole screen and answers its event stream
    /// as Desktop does, once the line under the log names the side chats.
    private func openChat() async throws -> (window: UIWindow, scroll: UIScrollView) {
        let toasts = ToastStore()
        let bots = BotStore(connection: connection, sessions: sessions, toasts: toasts)
        await bots.refresh()
        streams = StreamCoordinator(connection: connection, sessionStore: sessions, toastStore: toasts)
        let root = NavigationStack {
            BotChatView(botID: liveWorkBotID)
        }
        .environment(connection!)
        .environment(sessions!)
        .environment(sessions!.uploads)
        .environment(bots)
        .environment(streams!)
        .environment(toasts)
        .environment(NavigationStore(defaults: defaults))
        .environment(AppPreferences(defaults: defaults))
        .environment(WorkspaceFileStore(connection: connection))
        .environment(ThreadContextStore(connection: connection))
        .environment(SkillCatalogStore(connection: connection))
        // The chat reads its bot's side chats while the app is in front.
        .environment(\.scenePhase, .active)
        let (window, host) = try showInWindow(root, size: UIScreen.main.bounds.size)
        self.window = window
        XCTAssertTrue(AccessibilityAutomation.turnOn())
        let opened = await layoutSettles(host.view, within: .seconds(6)) {
            EventStreamURLProtocol.isOpen && window.containsAccessibilityElement(Self.workingLine)
                && host.view.transcript.map { $0.isAtBottom && $0.contentSize.height > $0.bounds.height + 400 } == true
        }
        XCTAssertTrue(
            opened,
            "The chat opens on its latest message with its working line: stream \(EventStreamURLProtocol.isOpen), line \(window.containsAccessibilityElement(Self.workingLine)), \(host.view.transcript?.geometryDescription ?? "no transcript")"
        )
        let scroll = try XCTUnwrap(host.view.transcript)
        server.connect(try XCTUnwrap(EventStreamURLProtocol.request))
        // What the server sent on connecting is read, and the line has faded in.
        try await Task.sleep(for: .milliseconds(900))
        return (window, scroll)
    }

    /// A point on a bot's message in the upper part of the transcript, with
    /// room below it for a finger to travel.
    private func messagePoint(in window: UIWindow, transcript: UIScrollView) throws -> CGPoint {
        let frame = transcript.convert(transcript.bounds, to: window)
        let points = stride(from: frame.minY + 80, to: frame.minY + 280, by: 10).map { CGPoint(x: 90, y: $0) }
        let onMessage = points.first { point in
            guard let touched = window.hitTest(point, with: nil) else { return false }
            return sequence(first: touched, next: \.superview).contains { $0 is UITextView }
        }
        return try XCTUnwrap(onMessage, "No bot message is under the finger")
    }
}

private let liveWorkBotID = "bot-1"

private let liveWorkBot = Bot(
    id: liveWorkBotID,
    kind: "bot",
    name: "Planner",
    avatar: BotAvatar(shape: .blob, color: .teal),
    unread: false,
    status: "idle",
    updatedAt: "2026-10-18T10:00:00Z"
)

/// A bot thread's events as Desktop serves them, shaped as its real pages
/// and streams are: the bot at rest, two side chats running.
@MainActor
private struct DesktopEvents {
    private static let posts = 40
    private static let children = ["side-overlay", "side-waves"]
    /// Where the server-wide count stood when the thread began.
    private static let serverWideStart = 2_000_000

    /// The server-wide count for the stream that was opened, or the thread's own.
    private var serverWide = false
    private var sent = 0

    /// The last event of the page the chat reads, counted within the thread.
    var pageEnd: Int { Self.posts + Self.children.count }

    /// The bot's threads, both running.
    static var sideChats: String {
        let at = ISO8601DateFormatter().string(from: Date(timeIntervalSinceNow: -120))
        func thread(_ id: String, _ title: String) -> String {
            #"{"id":"\#(id)","slug":"\#(id)","title":"\#(title)","parent_id":"\#(liveWorkBotID)","status":"running","runtime":"acp","source_type":"bot_worker","created_at":"\#(at)","updated_at":"\#(at)","last_attention_at":"\#(at)"}"#
        }
        return #"{"sessions":[\#(thread(children[0], "Overlay polish")),\#(thread(children[1], "Protocol waves"))]}"#
    }

    /// The chat's latest page: what the person asked, what the bot posted
    /// since, then each side chat's newest report.
    var page: String {
        let posts = (1...Self.posts).map { Self.post($0, seq: $0) }
        let reports = Self.children.enumerated().map { index, child in
            Self.report(child, state: "running", seq: Self.posts + index + 1, at: Date(timeIntervalSinceNow: -60))
        }
        return """
        {"session":{"id":"\(liveWorkBotID)","slug":"planner","title":"Planner","status":"idle","runtime":"acp","source_type":"bot","created_at":"2026-10-18T08:00:00Z","updated_at":"2026-10-18T10:00:00Z","last_attention_at":"2026-10-18T10:00:00Z"},
         "messages":[{"seq":1,"role":"user","content":"Keep me posted.","created_at":"2026-10-18T08:00:00Z","blocks":[]}],"events":[\((posts + reports).joined(separator: ","))],"latest_event_seq":\(pageEnd),
         "acp_state":"idle","history_revision":7,"has_earlier":false,"before_event_seq":0,"before_message_seq":0}
        """
    }

    /// Answers a newly opened stream with every stored event past its cursor.
    mutating func connect(_ request: URLRequest) {
        let url = request.url
        let query = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems
        let cursor = query?.first { $0.name == "after_seq" }?.value.flatMap(Int.init) ?? 0
        serverWide = url?.path.hasPrefix("/v1/threads/") == true
        sent = 0
        guard serverWide else {
            // The page's own events are all at or before a cursor read from it.
            XCTAssertEqual(cursor, pageEnd)
            return
        }
        let record = Self.record
        for event in record.enumerated() where Self.serverWideStart + event.offset + 1 > cursor {
            EventStreamURLProtocol.send(event.element(Self.serverWideStart + event.offset + 1))
        }
        sent = record.count
        // Stored messages were among them, so the reader is told to read the thread again.
        EventStreamURLProtocol.send(#"{"seq":0,"session_id":"\#(liveWorkBotID)","type":"assistant","at":"0001-01-01T00:00:00Z"}"#)
    }

    mutating func postUpdate() {
        sent += 1
        let seq = serverWide ? Self.serverWideStart + sent : pageEnd + sent
        EventStreamURLProtocol.send(Self.post(Self.posts + 1, seq: seq))
    }

    /// Each running side chat reports that it is still at work.
    mutating func report() {
        for child in Self.children {
            sent += 1
            let seq = serverWide ? Self.serverWideStart + sent : pageEnd + sent
            EventStreamURLProtocol.send(Self.report(child, state: "running", seq: seq, at: .now))
        }
    }

    /// The thread's whole record, each event awaiting its number: for every
    /// post, the bot's own turn around it and a side chat of that time that
    /// came and went.
    private static var record: [(Int) -> String] {
        (1...posts).flatMap { index -> [(Int) -> String] in
            let at = postDate(index)
            let past = "past-task-\(index)"
            return [
                { report(liveWorkBotID, state: "running", seq: $0, at: at, parent: false) },
                { report(past, state: "running", seq: $0, at: at) },
                { post(index, seq: $0) },
                { report(past, state: "idle", seq: $0, at: at) },
                { report(liveWorkBotID, state: "idle", seq: $0, at: at, parent: false) },
            ]
        }
    }

    private static func postDate(_ index: Int) -> Date {
        Date(timeIntervalSince1970: 1_792_310_400 + Double(index) * 30)
    }

    /// What the bot said, every fifth post long enough to fill a screen.
    private static func post(_ index: Int, seq: Int) -> String {
        let sentence = "The press line ran its second shift and the scrap rate held steady. "
        let text = "Update \(index). " + String(repeating: sentence, count: index.isMultiple(of: 5) ? 100 : 1 + index % 2)
        let at = ISO8601DateFormatter().string(from: postDate(index))
        return #"{"seq":\#(seq),"session_id":"\#(liveWorkBotID)","type":"room_message","at":"\#(at)","room_message":{"speaker":"bot","bot_id":"\#(liveWorkBotID)","name":"Planner","text":"\#(text)"}}"#
    }

    /// A thread's status as Desktop reports it on the bot's stream: a side
    /// chat's names its parent and carries no title.
    private static func report(_ id: String, state: String, seq: Int, at: Date, parent: Bool = true) -> String {
        let at = at.ISO8601Format(.iso8601.year().month().day().timeZone(separator: .omitted).time(includingFractionalSeconds: true).timeSeparator(.colon))
        let parentID = parent ? #""parent_id":"\#(liveWorkBotID)","# : ""
        return #"{"seq":\#(seq),"session_id":"\#(liveWorkBotID)","type":"acp","acp":{"id":"\#(id)","slug":"\#(id)",\#(parentID)"agent":"codex","session_id":"run-\#(id)","state":"\#(state)","last_event_at":"\#(at)"},"at":"\#(at)","projection_key":"acp_status:\#(id)","projection_op":"replace"}"#
    }
}

/// Samples the line under the log on every display frame. SwiftUI draws its
/// label into a drawing layer of its own, the lowest one in the transcript.
@MainActor
private final class WorkingLineFrames: NSObject {
    struct Sample {
        /// The label's top edge in the window.
        var top: CGFloat
        /// How opaque the label is drawn inside the transcript.
        var alpha: Float
    }

    private let window: UIWindow
    private let transcript: UIScrollView
    private var link: CADisplayLink?
    private(set) var samples: [Sample] = []
    /// Frames in which the transcript drew no label.
    private(set) var missed = 0

    init(window: UIWindow, transcript: UIScrollView) {
        self.window = window
        self.transcript = transcript
    }

    func start() {
        link = CADisplayLink(target: self, selector: #selector(sample))
        link?.add(to: .main, forMode: .common)
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func sample() {
        let windowLayer = window.layer.presentation() ?? window.layer
        var lowest: Sample?
        func visit(_ layer: CALayer, alpha: Float) {
            let drawn = layer.presentation() ?? layer
            let alpha = alpha * drawn.opacity
            if String(describing: type(of: layer)) == "CGDrawingLayer" {
                let top = drawn.convert(drawn.bounds, to: windowLayer).minY
                if top > lowest?.top ?? -.infinity {
                    lowest = Sample(top: top, alpha: alpha)
                }
            }
            for child in layer.sublayers ?? [] {
                visit(child, alpha: alpha)
            }
        }
        visit(transcript.layer, alpha: 1)
        if let lowest {
            samples.append(lowest)
        } else {
            missed += 1
        }
    }
}

private extension UIView {
    /// The chat's scroll view (a message's text view is a scroll view too).
    var transcript: UIScrollView? {
        descendants(of: UIScrollView.self).first { !($0 is UITextView) }
    }
}
