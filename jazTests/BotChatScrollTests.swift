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
    private var streams: StreamCoordinator!
    private var bots: BotStore!
    private var isGroup = false
    private var heldSends: [CheckedContinuation<Void, Never>] = []
    /// The server takes no message.
    private var refusesSends = false
    private var savedUser: String?
    private var clientMessageID: String?
    private var defaults: UserDefaults!
    private var window: UIWindow?
    /// How many messages the bot's history holds.
    private var botChatEvents = 0
    private var replyTexts: [String]?
    private var firstReplyDate = Date(timeIntervalSince1970: 1_792_310_400)
    private var paged = false
    private var historyRequests: [Int] = []
    /// The chat's pages wait for `releaseHistory`.
    private var holdsHistory = false
    private var heldHistory: [CheckedContinuation<Void, Never>] = []
    private var historyFails = false
    /// The latest page holds only private work, as older backends return.
    private var latestPageIsPrivate = false
    private var heldImage: CheckedContinuation<Void, Never>?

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
                if historyFails {
                    return (503, Data())
                }
                if holdsHistory {
                    await withCheckedContinuation { heldHistory.append($0) }
                }
                let eventCount = replyTexts?.count ?? botChatEvents
                let pageSize = latestPageIsPrivate && before == nil ? 0 : paged ? 14 : nil
                let history = try botChatHistory(count: eventCount, before: before, pageSize: pageSize, replies: replyTexts, starting: firstReplyDate)
                let data = Data(history.utf8)
                guard let savedUser else {
                    return (200, data)
                }
                var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                if isGroup {
                    var events = json["events"] as? [[String: Any]] ?? []
                    events.append(["seq": eventCount + 1, "session_id": botChatID, "type": "room_message", "at": Date().ISO8601Format(), "room_message": ["speaker": "user", "name": "You", "text": savedUser]])
                    json["events"] = events
                    json["latest_event_seq"] = eventCount + 1
                } else {
                    var message: [String: Any] = [
                        "seq": 1, "role": "user", "content": savedUser, "created_at": Date().ISO8601Format(), "blocks": []
                    ]
                    message["client_message_id"] = clientMessageID
                    json["messages"] = [message]
                }
                return (200, try JSONSerialization.data(withJSONObject: json))
            case "/v1/sessions/\(botChatID)/file":
                let path = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?
                    .queryItems?.first { $0.name == "path" }?.value
                if path == "/workspace/late-inline.png" {
                    await withCheckedContinuation { heldImage = $0 }
                    let image = UIGraphicsImageRenderer(size: CGSize(width: 180, height: 300)).pngData { context in
                        UIColor.orange.setFill()
                        context.fill(CGRect(x: 0, y: 0, width: 180, height: 300))
                    }
                    return (200, image)
                }
                XCTAssertEqual(path, "/workspace/inspection.md")
                let content = "## Details\n\nThe inspection record is ready."
                let file = SessionFileRead(path: try XCTUnwrap(path), content: content, size: content.utf8.count)
                return (200, try JSONEncoder().encode(file))
            case "/v1/threads/\(botChatID)/queue":
                XCTFail("Bot chat must not contact the thread queue")
                throw URLError(.unsupportedURL)
            case "/v1/threads/\(botChatID)/turns", "/v1/bots/\(botChatID)/messages":
                if refusesSends {
                    return (503, Data(#"{"error":"Backend unavailable"}"#.utf8))
                }
                if isGroup {
                    await withCheckedContinuation { heldSends.append($0) }
                    return (202, Data())
                }
                XCTAssertEqual(request.url?.lastPathComponent, "turns")
                let turn = try JSONDecoder().decode(SubmitTurn.self, from: request.bodyData())
                XCTAssertEqual(turn.mode, "steer")
                clientMessageID = turn.clientRequestID
                await withCheckedContinuation { heldSends.append($0) }
                return (201, Data(ThreadWireFixture.admission(thread: botChatID, request: turn.clientRequestID).utf8))
            case "/v1/bots":
                var bot = botChatBot
                bot.kind = isGroup ? "group" : "bot"
                return (200, try JSONEncoder().encode(["bots": [bot]]))
            default:
                return (200, Data("{}".utf8))
            }
        }
        defaults = try XCTUnwrap(UserDefaults(suiteName: "BotChatScrollTests.\(UUID().uuidString)"))
        connection = ConnectionStore(settings: BackendSettings(defaults: defaults), session: transport)
        let error = await connection.connect(rawURL: "https://\(UUID().uuidString.lowercased()).botchat.invalid/#/connect?key=test-root")
        XCTAssertNil(error)
        sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
    }

    override func tearDown() async throws {
        for held in heldSends {
            held.resume()
        }
        heldSends = []
        releaseHistory()
        heldImage?.resume()
        heldImage = nil
        TranscriptImageStore.shared.forgetSessionFiles(sessionID: botChatID)
        streams?.clear()
        window?.isHidden = true
        window?.rootViewController = nil
        sessions.reset()
        connection.signOut()
        transport.invalidateAndCancel()
        StubBackendURLProtocol.handler = nil
    }

    func testReopenedFutureDatedGroupHistoryIsVisibleFromItsFirstFrame() async throws {
        isGroup = true
        firstReplyDate = Date.now.addingTimeInterval(86400)
        let text = "Already in the room"
        replyTexts = [text]
        await sessions.loadThread(id: botChatID)
        let stack = BotChatStack()
        let (window, host) = try await show(BotChatStackView(stack: stack))
        let frames = SentBubbleFrames(window: window, text: text)
        frames.start()
        defer { frames.stop() }
        stack.path = [botChatID]
        let opened = await layoutSettles(host.view) { window.showsBotPost(text) }
        XCTAssertTrue(opened)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertGreaterThan(try XCTUnwrap(frames.samples.map(\.opacity).min()), 0.99)
        let scroll = try XCTUnwrap(host.view.transcriptScrollView)
        let message = try XCTUnwrap(window.descendants(of: UITextView.self).first { $0.attributedText.string == text })
        XCTAssertEqual(scroll.visibleBottom(in: window) - message.frame(in: window).maxY, 26, accuracy: 10)
        attachPicture(of: window, named: "Reopened short conversation")
    }

    func testLargeReplyFromASlowServerArrivesOnceAndStaysPinned() async throws {
        isGroup = true
        replyTexts = ["First update"]
        let (window, host) = try await show(NavigationStack {
            BotChatView(botID: botChatID)
        })
        let opened = await layoutSettles(host.view) { window.showsBotPost("First update") }
        XCTAssertTrue(opened)
        let text = String(repeating: "The second shift finished on time. ", count: 80) + "All done."
        let frames = SentBubbleFrames(window: window, text: text)
        frames.start()
        defer { frames.stop() }
        replyTexts?.append(text)
        await sessions.loadThread(id: botChatID, force: true)
        try await Task.sleep(for: .milliseconds(500))
        let scroll = try XCTUnwrap(host.view.transcriptScrollView)
        XCTAssertTrue(scroll.isAtBottom, scroll.geometryDescription)
        let samples = frames.samples
        let last = try XCTUnwrap(samples.last)
        XCTAssertGreaterThan(last.height, scroll.bounds.height)
        XCTAssertEqual(scroll.visibleBottom(in: window) - last.y - last.height, 26, accuracy: 10)
        XCTAssertTrue(samples.contains { $0.opacity > 0 && $0.opacity < 0.98 }, "The complete reply should fade in")
        let rise = try XCTUnwrap(samples.map(\.y).max()) - last.y
        if UIAccessibility.isReduceMotionEnabled {
            XCTAssertLessThan(rise, 1)
        } else {
            XCTAssertGreaterThan(rise, 2)
        }
        await sessions.loadThread(id: botChatID, force: true)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(frames.samples.dropFirst(samples.count).allSatisfy { $0.opacity > 0.99 })
        attachPicture(of: window, named: UIAccessibility.isReduceMotionEnabled ? "Complete reply with Reduce Motion" : "Complete reply above the composer")
    }

    func testSentBubbleAnimatesThroughFastPersistence() async throws {
        try await verifySendEntrance()
    }

    /// The chat keeps every message sent. One on its way carries a small
    /// clock; one the server refused says so, with Retry and Delete; and a
    /// read of the chat that holds neither takes neither away.
    func testTheChatKeepsAMessageOnItsWayAndOneNotSentThroughAReload() async throws {
        try await verifyUnsentMessagesStay()
    }

    func testTheGroupKeepsAPostOnItsWayAndOneNotSentThroughAReload() async throws {
        isGroup = true
        try await verifyUnsentMessagesStay()
    }

    private func verifyUnsentMessagesStay() async throws {
        botChatEvents = 2
        let (window, host) = try await show(NavigationStack {
            BotChatView(botID: botChatID)
        })
        window.overrideUserInterfaceStyle = .light
        let ready = await layoutSettles(host.view) {
            self.sessions.details[botChatID] != nil && host.view.transcriptScrollView != nil
        }
        XCTAssertTrue(ready)

        refusesSends = true
        _ = await send("Check the press schedule").value
        refusesSends = false
        let waiting = send("And the paint shop")
        // The clock waits 400 ms, so a send the server takes at once shows none.
        try await Task.sleep(for: .milliseconds(1_000))

        let shown = ["Check the press schedule", "And the paint shop", "Not sent", "Backend unavailable", "Retry", "Delete"]
        let words = try recognizedText(in: window)
        for expected in shown {
            XCTAssertTrue(words.contains(expected), "\(expected) is missing from: \(words)")
        }
        attachPicture(of: window, named: "\(isGroup ? "Group" : "Bot chat") sending and not sent, light")

        await sessions.loadThread(id: botChatID, force: true)
        try await Task.sleep(for: .milliseconds(300))
        let reloaded = try recognizedText(in: window)
        for expected in shown {
            XCTAssertTrue(reloaded.contains(expected), "\(expected) left the chat when it reloaded: \(reloaded)")
        }

        window.overrideUserInterfaceStyle = .dark
        try await Task.sleep(for: .milliseconds(400))
        attachPicture(of: window, named: "\(isGroup ? "Group" : "Bot chat") sending and not sent, dark")

        for held in heldSends {
            held.resume()
        }
        heldSends = []
        _ = await waiting.value
    }

    private func send(_ text: String) -> Task<String?, Never> {
        guard isGroup else {
            return streams.sendMessage(sessionID: botChatID, text: text, planRequested: false)
        }
        return Task {
            await bots.postToGroup(botChatID, text: text, attachments: [])
            return nil
        }
    }

    func testGroupBubbleAnimatesThroughFastPersistence() async throws {
        isGroup = true
        try await verifySendEntrance()
    }

    func testSentBubbleTravelsWithTheClosingKeyboard() async throws {
        try await verifySendEntrance(withKeyboard: true)
    }

    func testLongReplyLeavesATrailingGutterWithCompactListInsets() async throws {
        try await verifyReplyLayout(at: .large)
    }

    func testReplyReflowsAtAccessibilityTextSize() async throws {
        try await verifyReplyLayout(at: .accessibility2)
    }

    func testReplyReflowsAtLargestAccessibilityTextSize() async throws {
        try await verifyReplyLayout(at: .accessibility5)
    }

    private func verifyReplyLayout(at textSize: DynamicTypeSize) async throws {
        replyTexts = ["All set.", """
        Here is the production update and what the team needs to check before the next shift begins. The press schedule is up to date and the quality review is ready.

        1. **Review the first run.** The first batch is on schedule. Read the [inspection notes](/workspace/inspection.md#details) before signing off on the next run.
           9. Check the press schedule before moving the tooling to the next station.
           10. Compare the readings with the previous batch and record any change.
        2. **Update the handover.** Include the confirmed start time and the name of the person on duty.
        """]
        savedUser = "What's the production update?"
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let (window, host) = try await show(
            NavigationStack { BotChatView(botID: botChatID) }
                .environment(\.dynamicTypeSize, textSize)
                .preferredColorScheme(.dark),
            size: scene.screen.bounds.size
        )
        func textView(_ prefix: String) -> UITextView? {
            window.descendants(of: UITextView.self).first { $0.attributedText.string.hasPrefix(prefix) }
        }
        let settled = await layoutSettles(host.view) {
            textView("Update the handover") != nil && host.view.transcriptScrollView?.isAtBottom == true
        }
        XCTAssertTrue(settled)
        let scroll = try XCTUnwrap(host.view.transcriptScrollView)
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: -scroll.adjustedContentInset.top), animated: false)
        let short = try XCTUnwrap(textView("All set.")).frame(in: window)
        let paragraph = try XCTUnwrap(textView("Here is the production update"))
        let listItem = try XCTUnwrap(textView("Review the first run."))
        let paragraphFrame = paragraph.frame(in: window)
        let listFrame = listItem.frame(in: window)
        let nested = try XCTUnwrap(textView("Check the press schedule")).frame(in: window)
        let nestedNextItem = try XCTUnwrap(textView("Compare the readings"))
        let nestedNext = nestedNextItem.frame(in: window)
        let font = try XCTUnwrap(paragraph.attributedText.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
        let width = window.bounds.width
        let listInset = listFrame.minX - paragraphFrame.minX
        let nestedInset = nested.minX - listFrame.minX
        let textGutter = width - max(paragraphFrame.maxX, listFrame.maxX, nestedNext.maxX)
        print("Reply layout \(textSize), screen \(width): paragraph \(paragraphFrame), list \(listFrame), nested width \(nestedNext.width), short \(short), insets \(listInset)/\(nestedInset), font \(font.pointSize)")
        attachPicture(of: window, named: "Bot reply \(Int(width))pt \(textSize)")

        XCTAssertEqual(short.minX, 30, accuracy: 1)
        XCTAssertLessThan(short.width, width / 2)
        XCTAssertEqual(paragraphFrame.minX, 30, accuracy: 1)
        let minimumTextGutter: CGFloat = textSize.isAccessibilitySize ? 37 : 49
        XCTAssertGreaterThanOrEqual(textGutter, minimumTextGutter)
        XCTAssertLessThan(textGutter, minimumTextGutter + 20)
        XCTAssertEqual(nested.minX, nestedNext.minX, accuracy: 1)
        if textSize.isAccessibilitySize {
            XCTAssertGreaterThan(font.pointSize, JazFont.uiFont(16).pointSize + 10)
            XCTAssertGreaterThan(listInset, 38)
        } else {
            XCTAssertLessThan(listInset, 32)
            XCTAssertEqual(short.width, 54, accuracy: 1)
        }
        if textSize == .accessibility5 {
            let targetY = window.safeAreaInsets.top + 88
            let rowY = nestedNextItem.frame(in: window).minY
            let offsetY = min(scroll.bottomOffset, scroll.contentOffset.y + rowY - targetY)
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: offsetY), animated: false)
            let markerVisible = await layoutSettles(host.view) {
                abs(nestedNextItem.frame(in: window).minY - targetY) < 2
            }
            XCTAssertTrue(markerVisible)
            let start = nestedNextItem.beginningOfDocument
            let end = try XCTUnwrap(nestedNextItem.position(from: start, offset: "Compare".utf16.count))
            let word = try XCTUnwrap(nestedNextItem.textRange(from: start, to: end))
            let lineOrigins = Set(nestedNextItem.selectionRects(for: word).map(\.rect).filter { !$0.isEmpty }.map(\.minY))
            XCTAssertEqual(lineOrigins.count, 1, "The nested item's first word must fit on one line")
            attachPicture(of: window, named: "Bot nested list \(Int(width))pt \(textSize)")
        }
        let linkLabel = (listItem.attributedText.string as NSString).range(of: "inspection notes")
        XCTAssertNotEqual(linkLabel.location, NSNotFound)
        guard linkLabel.location != NSNotFound else { return }
        let url = try XCTUnwrap(listItem.attributedText.attribute(.link, at: linkLabel.location, effectiveRange: nil) as? URL)
        XCTAssertEqual(url.path, "/workspace/inspection.md")
        XCTAssertEqual(url.fragment, "details")
        let coordinator = try XCTUnwrap(listItem.delegate as? SelectableText.Coordinator)
        coordinator.openURL(url)
        let documentOpened = await layoutSettles(host.view) { textView("The inspection record is ready.") != nil }
        XCTAssertTrue(documentOpened)
    }

    private func verifySendEntrance(withKeyboard: Bool = false) async throws {
        let frames = try await recordSend(withKeyboard: withKeyboard)
        let heights = frames.samples.map(\.height)
        let positions = frames.samples.map(\.y)
        if UIAccessibility.isReduceMotionEnabled {
            XCTAssertLessThan(try XCTUnwrap(heights.max()) - XCTUnwrap(heights.min()), 0.5, "Reduce Motion must not scale the bubble")
            if !withKeyboard {
                XCTAssertLessThan(try XCTUnwrap(positions.max()) - XCTUnwrap(positions.min()), 1, "Reduce Motion must not translate the bubble")
            }
        } else {
            let finalHeight = try XCTUnwrap(heights.last)
            XCTAssertLessThan(try XCTUnwrap(heights.min()), finalHeight - 1, "The sent bubble must grow into place, rather than appear at its final size")
            XCTAssertGreaterThan(heights.filter { $0 < finalHeight - 0.2 && $0 > finalHeight * 0.87 }.count, 2, "The entrance needs visible intermediate frames, including while the server copy takes over")
            if withKeyboard {
                // The bubble comes to rest lower as the keyboard closes, so it
                // has nowhere to rise from: it travels down with the keyboard.
                let start = try XCTUnwrap(positions.min())
                let finalY = try XCTUnwrap(positions.last)
                XCTAssertGreaterThan(positions.filter { $0 > start + 1 && $0 < finalY - 1 }.count, 4, "The bubble must travel with the closing keyboard, not jump to rest: \(positions)")
            } else {
                let finalY = try XCTUnwrap(positions.last)
                XCTAssertGreaterThan((positions.max() ?? finalY) - finalY, 20, "The bubble must visibly rise into the conversation, including through a fast server acknowledgement")
            }
        }
    }

    private func recordSend(withKeyboard: Bool) async throws -> SentBubbleFrames {
        botChatEvents = 2
        let (window, host) = try await show(NavigationStack {
            BotChatView(botID: botChatID)
        })
        let ready = await layoutSettles(host.view) {
            self.sessions.details[botChatID] != nil && host.view.transcriptScrollView != nil
        }
        XCTAssertTrue(ready)
        if withKeyboard {
            window.makeKeyAndVisible()
            let editor: UIView? = window.descendants(of: UITextField.self).first
                ?? window.descendants(of: UITextView.self).first(where: \.isEditable)
            let input = try XCTUnwrap(editor, "Use the real bot composer input")
            XCTAssertTrue(input.becomeFirstResponder())
            let raised = await layoutSettles(host.view) {
                input.convert(input.bounds, to: window).maxY < window.bounds.maxY - 150
            }
            XCTAssertTrue(raised, "The real keyboard must open before measuring send")
        }
        let text = "Check the press schedule"
        let frames = SentBubbleFrames(window: window, text: text)
        frames.start()
        defer { frames.stop() }
        let submission = send(text)
        if withKeyboard {
            window.endEditing(true)
        }
        try await Task.sleep(for: .milliseconds(100))
        savedUser = text
        await sessions.loadThread(id: botChatID, force: true)
        try await Task.sleep(for: .milliseconds(500))
        frames.stop()
        XCTAssertGreaterThan(frames.samples.count, 10, "Measure display frames throughout the entrance")
        XCTAssertEqual(window.descendants(of: UITextView.self).filter { $0.attributedText.string == text }.count, 1)
        for held in heldSends {
            held.resume()
        }
        heldSends = []
        _ = await submission.value
        if let output = ProcessInfo.processInfo.environment["JAZ_SEND_MOTION_OUTPUT"] {
            try frames.save(to: URL(fileURLWithPath: output).appending(path: withKeyboard ? "keyboard" : isGroup ? "group" : UIAccessibility.isReduceMotionEnabled ? "reduced-motion" : "standard"))
        }
        return frames
    }

    func testTheKeyboardAndNewMessagesLeaveTheTextAboveTheComposerInPlaceWhileReading() async throws {
        await sessions.loadThread(id: botChatID)
        let model = TranscriptScrollState()
        let (window, host) = try await show(ScrollHarness(state: model) {
            BotChatLogView(bot: botChatBot, onOpenURL: { _ in }, onOpenFile: { _ in }, onOpenRoutines: {}, onStarter: { _ in }, onBrowseHistory: { model.policy.stopFollowing() })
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
        let lastMessage = "Please check those figures against the original notes."
        savedUser = lastMessage
        // Opened before: the chat is there before it is pushed.
        await sessions.loadThread(id: botChatID)
        let stack = BotChatStack()
        let (_, host) = try await show(BotChatStackView(stack: stack))
        // The root is on screen before the chat is pushed over it.
        _ = await layoutSettles(host.view) { true }

        stack.path = [botChatID]

        // Sample presentation geometry through the push. Checking only the
        // settled offset misses a jump when the transition finishes.
        var gaps: [CGFloat] = []
        let end = ContinuousClock.now.advanced(by: .seconds(1))
        while ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(8))
            guard let scroll = host.view.transcriptScrollView,
                  let latest = scroll.descendants(of: UITextView.self).first(where: {
                      $0.attributedText.string == lastMessage
                  }),
                  let transcriptLayer = scroll.layer.presentation(),
                  let messageLayer = latest.layer.presentation()
            else { continue }
            let messageBottom = messageLayer.convert(messageLayer.bounds, to: transcriptLayer).maxY
            let transcriptBottom = transcriptLayer.bounds.maxY
            gaps.append(transcriptBottom - scroll.adjustedContentInset.bottom - messageBottom)
        }

        let opened = await layoutSettles(host.view) {
            host.view.transcriptScrollView.map { $0.contentSize.height > $0.bounds.height && $0.isAtBottom } == true
        }
        XCTAssertTrue(opened, host.view.transcriptScrollView?.geometryDescription ?? "no transcript")
        let smallestGap = try XCTUnwrap(gaps.min())
        let largestGap = try XCTUnwrap(gaps.max())
        XCTAssertGreaterThanOrEqual(smallestGap, 0, "The last message started under the composer")
        XCTAssertLessThan(largestGap, 40, "The last message should sit directly above the composer")
        XCTAssertLessThanOrEqual(largestGap - smallestGap, 2, "The composer gap changed from \(smallestGap) to \(largestGap) points")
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

    func testColdChatFollowsTheBottomWhenAnInlineImageMakesTheHistoryOverflow() async throws {
        isGroup = true
        replyTexts = [
            String(repeating: "The history is ready.\n\n", count: 10),
            "![Late image](/workspace/late-inline.png)\n\nEnd of the latest reply.",
        ]
        holdsHistory = true
        let (window, host) = try await show(NavigationStack {
            BotChatView(botID: botChatID)
        })
        let loading = await layoutSettles(host.view) { window.showsOpeningOutline }
        XCTAssertTrue(loading)
        holdsHistory = false
        releaseHistory()

        let waitingForImage = await layoutSettles(host.view) {
            self.heldImage != nil && window.showsBotPost("End of the latest reply.")
        }
        XCTAssertTrue(waitingForImage)
        let scroll = try XCTUnwrap(host.view.transcriptScrollView)
        let placeholderHeight = scroll.contentSize.height
        XCTAssertEqual(placeholderHeight, scroll.visibleHeight, accuracy: 1, scroll.geometryDescription)
        let image = try XCTUnwrap(heldImage)
        heldImage = nil
        image.resume()

        let resized = await layoutSettles(host.view) {
            scroll.contentSize.height > scroll.visibleHeight && scroll.contentSize.height > placeholderHeight + 80
        }
        XCTAssertTrue(resized, scroll.geometryDescription)
        XCTAssertGreaterThan(scroll.contentSize.height, placeholderHeight + 80)
        XCTAssertTrue(scroll.isAtBottom, scroll.geometryDescription)
        let latest = try XCTUnwrap(window.descendants(of: UITextView.self).first {
            $0.attributedText.string == "End of the latest reply."
        })
        let gap = scroll.visibleBottom(in: window) - latest.frame(in: window).maxY
        XCTAssertTrue((0...48).contains(gap), "The end of the reply should be above the composer: \(gap)")
        XCTAssertTrue(historyRequests.isEmpty)
    }

    func testWarmChatRecoversFromAReplayedOffsetDuringThePush() async throws {
        try await verifyWarmChatRecoversFromAReplayedOffset()
    }

    func testWarmGroupChatRecoversFromAReplayedOffsetDuringThePush() async throws {
        isGroup = true
        try await verifyWarmChatRecoversFromAReplayedOffset()
    }

    private func verifyWarmChatRecoversFromAReplayedOffset() async throws {
        paged = true
        await sessions.loadThread(id: botChatID)
        // Keep the cached page on screen for the whole transition.
        holdsHistory = true
        defer {
            holdsHistory = false
            releaseHistory()
        }
        let stack = BotChatStack()
        let (_, host) = try await show(BotChatStackView(stack: stack))
        _ = await layoutSettles(host.view) { true }
        stack.path = [botChatID]
        let start = ContinuousClock.now
        var replayed = false
        while start.duration(to: .now) < .seconds(2) {
            try await Task.sleep(for: .milliseconds(8))
            guard let scroll = host.view.transcriptScrollView,
                  let duration = scroll.animatedTransitionDuration,
                  scroll.isAtBottom,
                  scroll.bottomOffset > 150,
                  start.duration(to: .now) >= .seconds(duration * 0.75)
            else { continue }
            XCTAssertFalse(scroll.scrollsToTop, "The transcript should ignore status-bar taps during the push")
            // Simulate the offset from the layout before the navigation and
            // home-indicator insets being replayed during the transition.
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: scroll.bottomOffset - 150), animated: false)
            if !scroll.isAtBottom {
                replayed = true
                break
            }
        }
        XCTAssertTrue(replayed, "Cached history should reach the bottom during the push")
        let opened = await layoutSettles(host.view) {
            host.view.transcriptScrollView?.isAtBottom == true
        }
        XCTAssertTrue(opened, host.view.transcriptScrollView?.geometryDescription ?? "no transcript")
        XCTAssertFalse(try XCTUnwrap(host.view.transcriptScrollView).scrollsToTop)
        XCTAssertTrue(historyRequests.isEmpty)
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
            BotChatLogView(bot: botChatBot, onOpenURL: { _ in }, onOpenFile: { _ in }, onOpenRoutines: {}, onStarter: { _ in }, onBrowseHistory: { model.policy.stopFollowing() })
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
            window.showsBotPost("Update 70.") &&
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

    func testABotChatStillLoadingShowsTheOpeningOutlineUntilItsMessagesArrive() async throws {
        try await verifyOpeningOutline()
    }

    func testAGroupChatStillLoadingShowsTheOpeningOutlineUntilItsMessagesArrive() async throws {
        isGroup = true
        try await verifyOpeningOutline()
    }

    func testAChatReadingBackPastPrivateWorkKeepsTheOpeningOutline() async throws {
        latestPageIsPrivate = true
        holdsHistory = true
        let (window, host) = try await show(NavigationStack {
            BotChatView(botID: botChatID)
        })
        let requested = await layoutSettles(host.view) { !heldHistory.isEmpty }
        XCTAssertTrue(requested)
        releaseHistory()

        let outlined = await layoutSettles(host.view) {
            sessions.loadingEarlierMessages.contains(botChatID) && window.showsOpeningOutline
        }
        XCTAssertTrue(outlined, "A first page with nothing to show must keep the outline while earlier pages load")

        holdsHistory = false
        releaseHistory()
        let opened = await layoutSettles(host.view) {
            !window.showsOpeningOutline && window.showsBotPost("Update 80.") &&
                host.view.transcriptScrollView?.isAtBottom == true
        }
        XCTAssertTrue(opened, "The earlier page's messages must replace the outline at the bottom")
    }

    func testAChatThatFailsToLoadDropsTheOpeningOutline() async throws {
        historyFails = true
        let (window, host) = try await show(NavigationStack {
            BotChatView(botID: botChatID)
        })

        let failed = await layoutSettles(host.view) {
            sessions.detailErrors[botChatID] != nil
        }
        XCTAssertTrue(failed)
        // Longer than the outline waits before it shows.
        try await Task.sleep(for: .milliseconds(500))
        host.view.layoutIfNeeded()
        XCTAssertFalse(window.showsOpeningOutline, "Nothing is on its way once the load has failed")
    }

    /// Opens the chat with its first page held back, then lets it arrive.
    private func verifyOpeningOutline() async throws {
        holdsHistory = true
        let (window, host) = try await show(NavigationStack {
            BotChatView(botID: botChatID)
        })

        let outlined = await layoutSettles(host.view) {
            window.showsOpeningOutline
        }
        XCTAssertTrue(outlined, "A chat whose messages have not arrived must show the opening outline")
        XCTAssertNil(sessions.details[botChatID])

        holdsHistory = false
        releaseHistory()
        let opened = await layoutSettles(host.view) {
            !window.showsOpeningOutline &&
                window.showsBotPost("Update 80.") &&
                host.view.transcriptScrollView?.isAtBottom == true
        }
        XCTAssertTrue(opened, "The messages must replace the outline and settle above the composer")
    }

    private func releaseHistory() {
        for held in heldHistory {
            held.resume()
        }
        heldHistory = []
    }

    func testScrollToBottomArrowAppearsPastThresholdAndHidesAtBottom() async throws {
        botChatEvents = 40
        let (window, host) = try await show(NavigationStack {
            BotChatView(botID: botChatID)
        })
        let opened = await layoutSettles(host.view) {
            host.view.transcriptScrollView.map { $0.isAtBottom && $0.contentSize.height > $0.bounds.height + 300 } == true
        }
        XCTAssertTrue(opened, host.view.transcriptScrollView?.geometryDescription ?? "no scroll view")
        let scroll = try XCTUnwrap(host.view.transcriptScrollView)

        // The 40x40 floating down-arrow button sits horizontally centered, 6 pt
        // above the bottom of the transcript scroll area (matching ChatView).
        func scrollButtonLayerVisible() -> Bool {
            let scrollFrame = scroll.convert(scroll.bounds, to: window)
            let expectedCenter = CGPoint(x: scrollFrame.midX, y: scrollFrame.maxY - 26)
            return window.layer.hasVisibleLayer(sized: CGSize(width: 40, height: 40), centeredNear: expectedCenter, in: window.layer)
        }

        // Hidden while at bottom.
        let hiddenAtBottom = await layoutSettles(host.view) {
            !scrollButtonLayerVisible()
        }
        XCTAssertTrue(hiddenAtBottom, "Arrow should stay hidden at the bottom of bot chat")

        // Still hidden within the 80 pt near-bottom threshold.
        scroll.setContentOffset(CGPoint(x: 0, y: max(0, scroll.bottomOffset - 50)), animated: false)
        let hiddenWithinThreshold = await layoutSettles(host.view) {
            !scrollButtonLayerVisible()
        }
        XCTAssertTrue(hiddenWithinThreshold, "Arrow should stay hidden within the 80 pt threshold")

        // Appears once scrolled past 80 pt above the bottom.
        scroll.setContentOffset(CGPoint(x: 0, y: max(0, scroll.bottomOffset - 320)), animated: false)
        let shownWhenScrolledUp = await layoutSettles(host.view) {
            scrollButtonLayerVisible()
        }
        XCTAssertTrue(shownWhenScrolledUp, "Arrow should appear when scrolled up past 80 pt in bot chat: \(scroll.geometryDescription)")

        // Returning to bottom hides the arrow again.
        scroll.setContentOffset(CGPoint(x: 0, y: scroll.bottomOffset), animated: false)
        let hiddenAgain = await layoutSettles(host.view) {
            scroll.isAtBottom && !scrollButtonLayerVisible()
        }
        XCTAssertTrue(hiddenAgain, "Arrow should hide again once bot chat returns to bottom: \(scroll.geometryDescription)")
    }

    /// Shows a view on an iPhone-sized screen with the stores a bot chat
    /// reads, the bot list loaded.
    private func show(
        _ root: some View,
        size: CGSize = CGSize(width: 402, height: 874)
    ) async throws -> (window: UIWindow, host: UIHostingController<some View>) {
        let toasts = ToastStore()
        bots = BotStore(connection: connection, sessions: sessions, toasts: toasts)
        await bots.refresh()
        streams = StreamCoordinator(connection: connection, sessionStore: sessions, toastStore: toasts)
        let shown = try showInWindow(
            root
                .environment(connection!)
                .environment(sessions!)
                .environment(sessions!.uploads)
                .environment(bots)
                .environment(streams!)
                .environment(NavigationStore(defaults: defaults))
                .environment(AppPreferences(defaults: defaults))
                .environment(WorkspaceFileStore(connection: connection))
                .environment(ThreadContextStore(connection: connection))
                .environment(SkillCatalogStore(connection: connection)),
            size: size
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
                onOpenURL: { _ in }, onOpenFile: { _ in },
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
/// paragraphs, as real chats do. A page of no size holds nothing a person
/// sees, with everything still before it.
private func botChatHistory(count: Int, before: Int? = nil, pageSize: Int? = nil, replies: [String]? = nil, starting: Date) throws -> String {
    let end = min(count, (before ?? (count + 1)) - 1)
    let start = max(1, end - (pageSize ?? count) + 1)
    let events = try (start..<end + 1).map { seq in
        let sentence = "The press line ran its second shift and the scrap rate held steady. "
        let text = replies?[seq - 1] ?? "Update \(seq). " + String(repeating: sentence, count: seq.isMultiple(of: 5) ? 40 : 1 + seq % 2)
        let encodedText = String(decoding: try JSONEncoder().encode(text), as: UTF8.self)
        let at = ISO8601DateFormatter().string(from: starting.addingTimeInterval(Double(seq) * 30))
        return #"{"seq":\#(seq),"session_id":"\#(botChatID)","type":"room_message","at":"\#(at)","room_message":{"speaker":"bot","bot_id":"\#(botChatID)","name":"Planner","text":\#(encodedText)}}"#
    }
    return """
    {"session":{"id":"\(botChatID)","slug":"planner","title":"Planner","status":"idle","runtime":"acp","source_type":"bot","created_at":"2026-10-18T08:00:00Z","updated_at":"2026-10-18T10:00:00Z","last_attention_at":"2026-10-18T10:00:00Z"},
     "messages":[],"events":[\(events.joined(separator: ","))],"latest_event_seq":\(count),
     "history_revision":7,"has_earlier":\(start > 1),"before_event_seq":\(start > 1 ? start : 0),"before_message_seq":0}
    """
}

private extension UIView {
    var animatedTransitionDuration: TimeInterval? {
        sequence(first: self as UIResponder, next: \.next)
            .lazy
            .compactMap { ($0 as? UIViewController)?.transitionCoordinator }
            .first(where: \.isAnimated)?
            .transitionDuration
    }

    var transcriptScrollView: UIScrollView? {
        descendants(of: UIScrollView.self).first { !($0 is UITextView) }
    }

    /// Where the view sits, regardless of its own scroll offset (a text view
    /// is a scroll view).
    func frame(in window: UIWindow) -> CGRect {
        superview?.convert(frame, to: window) ?? frame
    }
}

private extension UIWindow {
    /// The opening outline's first question bubble is drawn and has faded in.
    var showsOpeningOutline: Bool {
        layer.hasVisibleLayer(sized: CGSize(width: 210, height: 40), in: layer)
    }

    func showsBotPost(_ prefix: String) -> Bool {
        descendants(of: UITextView.self).contains { $0.attributedText.string.hasPrefix(prefix) }
    }
}

private extension CALayer {
    func hasVisibleLayer(sized target: CGSize, centeredNear center: CGPoint? = nil, in root: CALayer) -> Bool {
        guard !isHidden, opacity > 0.5 else { return false }
        let frame = convert(bounds, to: root)
        let centered = center.map { abs(frame.midX - $0.x) <= 4 && abs(frame.midY - $0.y) <= 4 } ?? true
        if abs(frame.width - target.width) <= 2,
           abs(frame.height - target.height) <= 2,
           centered {
            return true
        }
        for child in sublayers ?? [] {
            if child.hasVisibleLayer(sized: target, centeredNear: center, in: root) {
                return true
            }
        }
        return false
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

/// Samples native presentation geometry rather than only the final SwiftUI state.
@MainActor
private final class SentBubbleFrames: NSObject {
    struct Sample: Codable {
        var time: TimeInterval
        var y: CGFloat
        var height: CGFloat
        var reduceMotion: Bool
        var opacity: Float
    }

    private let window: UIWindow
    private let text: String
    private var link: CADisplayLink?
    private var startTime: TimeInterval = 0
    private var images: [UIImage] = []
    private(set) var samples: [Sample] = []

    init(window: UIWindow, text: String) {
        self.window = window
        self.text = text
    }

    func start() {
        startTime = CACurrentMediaTime()
        link = CADisplayLink(target: self, selector: #selector(sample))
        link?.add(to: .main, forMode: .common)
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func sample() {
        guard let view = window.descendants(of: UITextView.self).first(where: { $0.attributedText.string == text }) else {
            return
        }
        let layer = view.layer.presentation() ?? view.layer
        let frame = layer.convert(layer.bounds, to: window.layer.presentation() ?? window.layer)
        let opacity = sequence(first: layer, next: \.superlayer).reduce(Float(1)) { $0 * $1.opacity }
        samples.append(Sample(time: CACurrentMediaTime() - startTime, y: frame.minY, height: frame.height, reduceMotion: UIAccessibility.isReduceMotionEnabled, opacity: opacity))
        if ProcessInfo.processInfo.environment["JAZ_SEND_MOTION_OUTPUT"] != nil {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            images.append(UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
            })
        }
    }

    func save(to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(samples).write(to: directory.appending(path: "frames.json"))
        for (index, image) in images.enumerated() {
            try image.pngData()?.write(to: directory.appending(path: "frame-\(index).png"))
        }
    }
}
