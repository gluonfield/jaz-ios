import Combine
import SwiftUI
import UIKit
import XCTest
@testable import jaz

/// Where a bot chat read through the real stores sits in the transcript's
/// scroll container as it opens, the keyboard moves and messages arrive.
@MainActor
final class BotChatScrollTests: XCTestCase {
    private var transport: URLSession!
    private var connection: ConnectionStore!
    private var sessions: SessionStore!
    private var defaults: UserDefaults!
    private var window: UIWindow?
    /// How many messages the bot's history holds.
    private var botChatEvents = 0
    private var paged = false
    private var historyRequests: [Int] = []

    override func setUp() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        transport = URLSession(configuration: configuration)
        botChatEvents = 80
        paged = false
        historyRequests = []
        StubBackendURLProtocol.handler = { [unowned self] request in
            switch request.url?.path {
            case "/v1/sessions/\(botChatID)/messages":
                let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
                let before = query?.first { $0.name == "before_event_seq" }?.value.flatMap(Int.init)
                if let before {
                    historyRequests.append(before)
                }
                return (200, Data(botChatHistory(count: botChatEvents, before: before, pageSize: paged ? 14 : nil).utf8))
            case "/v1/bots":
                return (200, try JSONEncoder().encode(["bots": [botChatBot]]))
            default:
                return (200, Data("{}".utf8))
            }
        }
        defaults = try XCTUnwrap(UserDefaults(suiteName: "BotChatScrollTests.\(UUID().uuidString)"))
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
        let model = TranscriptScrollState()
        let (window, host) = try await show(ScrollHarness(state: model) {
            BotChatLogView(bot: botChatBot, onOpenURL: { _ in }, onOpenRoutines: {}, onStarter: { _ in }, onBrowseHistory: { model.policy.stopFollowing() })
                .padding(.horizontal, 14)
        })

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
            scrollView.isAtBottom && scrollView.contentSize.height > openedHeight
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

    func testPushingAChatWithItsHistoryLoadedShowsItsLastMessage() async throws {
        // Opened before: the chat is there before it is pushed.
        await sessions.loadThread(id: botChatID)
        let stack = BotChatStack()
        let (_, host) = try await show(BotChatStackView(stack: stack))
        // The root is on screen before the chat is pushed over it.
        _ = await layoutSettles(host.view) { true }

        stack.path = [botChatID]

        let opened = await layoutSettles(host.view) {
            host.view.transcriptScrollView.map { $0.contentSize.height > 2_000 && $0.isAtBottom } == true
        }
        XCTAssertTrue(opened, host.view.transcriptScrollView?.geometryDescription ?? "no transcript")
        XCTAssertLessThan(host.view.descendants(of: UITextView.self).count, 25,
                          "Opening a long history must lay out only the visible messages")
    }

    func testOpeningAPageOfBotPostsDoesNotFetchOlderPages() async throws {
        paged = true
        let (_, host) = try await show(NavigationStack {
            BotChatView(botID: botChatID)
        })
        let opened = await layoutSettles(host.view) {
            host.view.transcriptScrollView?.isAtBottom == true &&
                sessions.details[botChatID]?.events.count == 14
        }
        XCTAssertTrue(opened)
        XCTAssertTrue(historyRequests.isEmpty, "A visible bot post is already a conversation")
    }

    func testShortRecentWindowSitsAboveTheComposerWhenOlderHistoryExists() async throws {
        paged = true
        botChatEvents = 79
        let (window, host) = try await show(NavigationStack {
            BotChatView(botID: botChatID)
        })
        let aligned = await layoutSettles(host.view) {
            guard let scroll = host.view.transcriptScrollView,
                  let last = window.descendants(of: UITextView.self).first(where: {
                      $0.attributedText.string.hasPrefix("Update 79.")
                  })
            else { return false }
            let gap = scroll.visibleBottom(in: window) - last.frame(in: window).maxY
            return gap >= 0 && gap < 40
        }
        XCTAssertTrue(aligned, "The last message must sit above the composer even when the recent window fits")
    }

    func testPrependingAndRefreshingAnEventOnlyPageKeepsTheReadersMessageInPlace() async throws {
        paged = true
        await sessions.loadThread(id: botChatID)
        XCTAssertEqual(sessions.details[botChatID]?.events.count, 14)
        let model = TranscriptScrollState()
        let (window, host) = try await show(ScrollHarness(state: model) {
            BotChatLogView(bot: botChatBot, onOpenURL: { _ in }, onOpenRoutines: {}, onStarter: { _ in }, onBrowseHistory: { model.policy.stopFollowing() })
                .padding(.horizontal, 14)
        })
        let opened = await layoutSettles(host.view) {
            host.view.transcriptScrollView?.isAtBottom == true
        }
        XCTAssertTrue(opened)
        let scroll = try XCTUnwrap(host.view.transcriptScrollView)
        model.policy.stopFollowing()
        model.position.scrollTo(y: max(0, scroll.contentOffset.y - 700))
        _ = await layoutSettles(host.view) { !scroll.isAtBottom }
        let edge = try XCTUnwrap(lowestTextView(in: window, above: scroll.visibleBottom(in: window)))
        var lastFrame = edge.frame(in: window)
        _ = await layoutSettles(host.view) {
            defer { lastFrame = edge.frame(in: window) }
            return lastFrame == edge.frame(in: window)
        }
        let text = edge.attributedText.string
        let originalY = edge.frame(in: window).minY

        await sessions.loadEarlierMessages(id: botChatID)
        let kept = await layoutSettles(host.view) {
            window.descendants(of: UITextView.self).contains {
                $0.attributedText.string == text && abs($0.frame(in: window).minY - originalY) <= 2
            }
        }
        XCTAssertTrue(kept, "Prepending moved the reading position from \(originalY) to \(edge.frame(in: window).minY); " + scroll.geometryDescription)
        XCTAssertEqual(historyRequests, [67])
        XCTAssertEqual(sessions.details[botChatID]?.events.first?.seq, 53)

        botChatEvents = 81
        await sessions.loadThread(id: botChatID, force: true)
        XCTAssertEqual(sessions.details[botChatID]?.events.first?.seq, 53)
        XCTAssertEqual(sessions.details[botChatID]?.events.last?.seq, 81)
        XCTAssertEqual(sessions.details[botChatID]?.historyCursor?.beforeEventSeq, 53)
        let stayed = await layoutSettles(host.view) {
            window.descendants(of: UITextView.self).contains {
                $0.attributedText.string == text && abs($0.frame(in: window).minY - originalY) <= 2
            }
        }
        XCTAssertTrue(stayed, "Refreshing the latest page moved the reader")
    }

    func testScrollingUpRevealsThenFetchesHistoryWithoutMovingTheVisibleMessage() async throws {
        paged = true
        await sessions.loadThread(id: botChatID)
        let model = TranscriptScrollState()
        let (window, host) = try await show(BotHistoryHarness(state: model))
        _ = await layoutSettles(host.view) {
            host.view.transcriptScrollView?.isAtBottom == true
        }
        let scroll = try XCTUnwrap(host.view.transcriptScrollView)
        model.position.scrollTo(y: 0)
        _ = await layoutSettles(host.view) { scroll.contentOffset.y <= 1 }
        let message = try XCTUnwrap(window.descendants(of: UITextView.self).first {
            $0.attributedText.string.hasPrefix("Update 78.")
        })
        var lastFrame = message.frame(in: window)
        _ = await layoutSettles(host.view) {
            defer { lastFrame = message.frame(in: window) }
            return lastFrame == message.frame(in: window)
        }
        let oldY = message.frame(in: window).minY
        model.policy.stopFollowing()
        let revealed = await layoutSettles(host.view) {
            window.descendants(of: UITextView.self).contains { $0.attributedText.string.hasPrefix("Update 70.") } &&
                abs(message.frame(in: window).minY - oldY) <= 2
        }
        XCTAssertTrue(revealed, "Revealing older loaded messages moved Update 78 from \(oldY) to \(message.frame(in: window).minY)")
        XCTAssertTrue(historyRequests.isEmpty, "Reveal already-loaded messages before fetching")

        for _ in 0..<2 {
            model.position.scrollTo(y: 0)
            _ = await layoutSettles(host.view) { scroll.contentOffset.y > 200 }
        }
        XCTAssertEqual(historyRequests.first, 67)
        XCTAssertEqual(sessions.details[botChatID]?.events.first?.seq, 53)
    }

    /// Shows a view on an iPhone-sized screen with the stores a bot chat
    /// reads, the bot list loaded.
    private func show(_ root: some View) async throws -> (window: UIWindow, host: UIHostingController<some View>) {
        let toasts = ToastStore()
        let bots = BotStore(connection: connection, sessions: sessions, toasts: toasts)
        await bots.refresh()
        let shown = try showInWindow(
            root
                .environment(connection!)
                .environment(sessions!)
                .environment(bots)
                .environment(StreamCoordinator(connection: connection, sessionStore: sessions, toastStore: toasts))
                .environment(NavigationStore(defaults: defaults))
                .environment(AppPreferences(defaults: defaults))
                .environment(WorkspaceFileStore(connection: connection))
                .environment(SkillCatalogStore(connection: connection)),
            size: CGSize(width: 402, height: 874)
        )
        window = shown.window
        return shown
    }

    private func lowestTextView(in window: UIWindow, above bottom: CGFloat) -> UITextView? {
        window.descendants(of: UITextView.self)
            .filter { $0.frame(in: window).minY < bottom - 4 && $0.frame(in: window).maxY > 100 }
            .max { $0.frame(in: window).maxY < $1.frame(in: window).maxY }
    }
}

private let botChatBot = Bot(
    id: botChatID,
    kind: "bot",
    name: "Planner",
    avatar: BotAvatar(shape: .blob, color: .teal),
    unread: false,
    status: "idle",
    updatedAt: "2026-10-18T10:00:00Z"
)

private let botChatID = "bot-1"

/// Pushes a bot's chat as the app's navigation does.
@MainActor
private final class BotChatStack: ObservableObject {
    @Published var path: [String] = []
}

private struct BotChatStackView: View {
    @ObservedObject var stack: BotChatStack

    var body: some View {
        NavigationStack(path: $stack.path) {
            Color.clear
                .navigationDestination(for: String.self) { id in
                    BotChatView(botID: id)
                }
        }
    }
}

private struct BotHistoryHarness: View {
    @ObservedObject var state: TranscriptScrollState

    var body: some View {
        ScrollHarness(state: state) {
            BotChatLogView(
                bot: botChatBot,
                onOpenURL: { _ in },
                onOpenRoutines: {},
                onStarter: { _ in },
                loadsHistoryOnScroll: !state.policy.isFollowing,
                onBrowseHistory: { state.policy.stopFollowing() }
            )
            .padding(.horizontal, 14)
        }
    }
}

/// One bot's history page, its messages ranging from one line to many
/// paragraphs, as real chats do.
private func botChatHistory(count: Int, before: Int? = nil, pageSize: Int? = nil) -> String {
    let end = min(count, (before ?? (count + 1)) - 1)
    let start = max(1, end - (pageSize ?? count) + 1)
    let events = (start...end).map { seq in
        let sentence = "The press line ran its second shift and the scrap rate held steady. "
        let text = "Update \(seq). " + String(repeating: sentence, count: seq.isMultiple(of: 5) ? 40 : 1 + seq % 2)
        let at = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: 1_792_310_400 + Double(seq) * 30))
        return #"{"seq":\#(seq),"session_id":"\#(botChatID)","type":"room_message","at":"\#(at)","room_message":{"speaker":"bot","bot_id":"\#(botChatID)","name":"Planner","text":"\#(text)"}}"#
    }
    return """
    {"session":{"id":"\(botChatID)","slug":"planner","title":"Planner","status":"idle","runtime":"acp","source_type":"bot","created_at":"2026-10-18T08:00:00Z","updated_at":"2026-10-18T10:00:00Z","last_attention_at":"2026-10-18T10:00:00Z"},
     "messages":[],"events":[\(events.joined(separator: ","))],"latest_event_seq":\(count),
     "history_revision":7,"has_earlier":\(start > 1),"before_event_seq":\(start > 1 ? start : 0),"before_message_seq":0}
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
