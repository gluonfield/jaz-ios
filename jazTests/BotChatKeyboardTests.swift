import Combine
import SwiftUI
import UIKit
import XCTest
@testable import jaz

/// A bot chat read through the real stores and drawn by the real log inside
/// the transcript's scroll container.
@MainActor
final class BotChatKeyboardTests: XCTestCase {
    private var transport: URLSession!
    private var connection: ConnectionStore!
    private var sessions: SessionStore!
    private var window: UIWindow?
    /// How many messages the bot's history holds.
    private var botChatEvents = 0

    override func setUp() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        transport = URLSession(configuration: configuration)
        botChatEvents = 80
        StubBackendURLProtocol.handler = { [unowned self] request in
            guard request.url?.path == "/v1/sessions/\(botChatID)/messages" else { return (200, Data("{}".utf8)) }
            return (200, Data(botChatHistory(count: botChatEvents).utf8))
        }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "BotChatKeyboardTests.\(UUID().uuidString)"))
        connection = ConnectionStore(settings: BackendSettings(defaults: defaults), identity: DeviceIdentity(), session: transport)
        let error = await connection.connect(rawURL: "https://\(UUID().uuidString.lowercased()).botchat.invalid/#/connect?key=test-root")
        XCTAssertNil(error)
        sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        sessions.reset()
        connection.signOut()
        transport.invalidateAndCancel()
        StubBackendURLProtocol.handler = nil
    }

    func testTheKeyboardAndNewMessagesLeaveTheTextAboveTheComposerInPlaceWhileReading() async throws {
        await sessions.loadThread(id: botChatID)
        let toasts = ToastStore()
        let model = BotChatHarnessModel()
        let root = BotChatHarness(model: model)
            .environment(connection!)
            .environment(sessions!)
            .environment(BotStore(connection: connection, sessions: sessions, toasts: toasts))
            .environment(StreamCoordinator(connection: connection, sessionStore: sessions, toastStore: toasts))
            .environment(SkillCatalogStore(connection: connection))
        let host = UIHostingController(rootView: root)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        self.window = window
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.rootViewController = host
        window.isHidden = false

        let opened = await layoutSettles(host.view) {
            host.view.transcriptScrollView.map { $0.isAtBottom && $0.contentSize.height > 2_000 } == true
        }
        let scrollView = try XCTUnwrap(host.view.transcriptScrollView)
        XCTAssertTrue(opened, scrollView.geometryDescription)

        // A busy bot posts many messages; the chat keeps every one it showed.
        let openedHeight = scrollView.contentSize.height
        botChatEvents = 130
        await sessions.loadThread(id: botChatID)
        let grew = await layoutSettles(host.view) {
            scrollView.isAtBottom && scrollView.contentSize.height > openedHeight * 2
        }
        XCTAssertTrue(grew, scrollView.geometryDescription)

        model.policy.stopFollowing()
        model.position.scrollTo(y: scrollView.contentOffset.y - 900)
        let reading = await layoutSettles(host.view) { !scrollView.isAtBottom }
        XCTAssertTrue(reading, scrollView.geometryDescription)
        let edge = try XCTUnwrap(lowestTextView(in: window, above: scrollView.visibleBottom(in: window)))
        var lastEdge = edge.frame(in: window)
        let edgeStill = await layoutSettles(host.view) {
            defer { lastEdge = edge.frame(in: window) }
            return edge.frame(in: window) == lastEdge
        }
        XCTAssertTrue(edgeStill, "The text kept moving while nothing changed: \(lastEdge)")
        let gap = { scrollView.visibleBottom(in: window) - edge.frame(in: window).maxY }
        let edgeGap = gap()

        // Like the keyboard opening: the text just above the composer stays there.
        model.viewportHeight = 300
        let keptEdge = await layoutSettles(host.view) {
            abs(scrollView.visibleHeight - 300) <= 1 &&
                edge.window != nil &&
                abs(gap() - edgeGap) <= 2
        }
        XCTAssertTrue(keptEdge, "gap \(edgeGap) became \(gap()); " + scrollView.geometryDescription)

        // A bot's new message arrives below; what the reader sees does not move.
        let readingTop = edge.frame(in: window).minY
        botChatEvents = 131
        await sessions.loadThread(id: botChatID)
        let stayed = await layoutSettles(host.view) {
            edge.window != nil && abs(edge.frame(in: window).minY - readingTop) <= 2
        }
        XCTAssertTrue(stayed, "top \(readingTop) became \(edge.frame(in: window).minY); " + scrollView.geometryDescription)

        // Like the keyboard closing.
        model.viewportHeight = 600
        let restored = await layoutSettles(host.view) {
            abs(scrollView.visibleHeight - 600) <= 1 &&
                abs(gap() - edgeGap) <= 2
        }
        XCTAssertTrue(restored, "gap \(edgeGap) became \(gap()); " + scrollView.geometryDescription)
    }

    private func lowestTextView(in window: UIWindow, above bottom: CGFloat) -> UITextView? {
        window.descendants(of: UITextView.self)
            .filter { $0.frame(in: window).maxY <= bottom - 4 }
            .max { $0.frame(in: window).maxY < $1.frame(in: window).maxY }
    }
}

@MainActor
private final class BotChatHarnessModel: ObservableObject {
    @Published var policy = TranscriptScrollPolicy()
    @Published var position = ScrollPosition(idType: String.self)
    @Published var viewportHeight: CGFloat = 600
}

private struct BotChatHarness: View {
    @ObservedObject var model: BotChatHarnessModel
    @State private var isNearBottom = true

    private let bot = Bot(
        id: botChatID,
        kind: "bot",
        name: "Planner",
        avatar: BotAvatar(shape: .blob, color: .teal),
        unread: false,
        status: "idle",
        updatedAt: "2026-10-18T10:00:00Z"
    )

    var body: some View {
        TranscriptScrollContainer(
            position: $model.position,
            isNearBottom: $isNearBottom,
            sizeChangeAnchor: model.policy.sizeChangeAnchor,
            onUserInteraction: { model.policy.stopFollowing() },
            onTap: {}
        ) {
            BotChatLogView(bot: bot, onOpenURL: { _ in }, onOpenRoutines: {}, onStarter: { _ in })
                .padding(.horizontal, 14)
        }
        .frame(height: model.viewportHeight, alignment: .top)
        .frame(maxHeight: .infinity, alignment: .top)
    }
}

private let botChatID = "bot-1"

/// One bot's history page, its messages ranging from one line to many
/// paragraphs, as real chats do.
private func botChatHistory(count: Int) -> String {
    let events = (1...count).map { seq in
        let sentence = "The press line ran its second shift and the scrap rate held steady. "
        let text = "Update \(seq). " + String(repeating: sentence, count: seq.isMultiple(of: 5) ? 40 : 1 + seq % 2)
        let at = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: 1_792_310_400 + Double(seq) * 30))
        return #"{"seq":\#(seq),"session_id":"\#(botChatID)","type":"room_message","at":"\#(at)","room_message":{"speaker":"bot","bot_id":"\#(botChatID)","name":"Planner","text":"\#(text)"}}"#
    }
    return """
    {"session":{"id":"\(botChatID)","slug":"planner","title":"Planner","status":"idle","runtime":"acp","source_type":"bot","created_at":"2026-10-18T08:00:00Z","updated_at":"2026-10-18T10:00:00Z","last_attention_at":"2026-10-18T10:00:00Z"},
     "messages":[],"events":[\(events.joined(separator: ","))],"latest_event_seq":\(count)}
    """
}

private extension UIView {
    var transcriptScrollView: UIScrollView? {
        descendants(of: UIScrollView.self).first { !($0 is UITextView) }
    }

    /// Where the view sits, regardless of its own scroll offset (a text view
    /// is a scroll view).
    func frame(in window: UIWindow) -> CGRect {
        superview?.convert(frame, to: window) ?? frame
    }
}

private extension UIScrollView {
    var visibleHeight: CGFloat {
        bounds.height - adjustedContentInset.top - adjustedContentInset.bottom
    }

    func visibleBottom(in window: UIWindow) -> CGFloat {
        convert(bounds, to: window).maxY - adjustedContentInset.bottom
    }
}
