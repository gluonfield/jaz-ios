import SwiftUI
import UIKit
import XCTest
@testable import jaz

@MainActor
final class MessageInteractionTests: XCTestCase {
    private let at = "2026-11-29T06:00:00Z"
    private var transport: URLSession!
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() async throws {
        suite = "MessageInteractionTests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CloudParityURLProtocol.self]
        transport = URLSession(configuration: configuration)
    }

    override func tearDown() async throws {
        transport.invalidateAndCancel()
        CloudParityURLProtocol.handler = nil
        defaults.removePersistentDomain(forName: suite)
    }

    func testLocalThreadReplySurvivesAdmissionAndHistoryReload() async throws {
        try await verifyReply(cloud: false, bot: false)
    }

    func testLocalBotReplyToAnEventSurvivesAdmissionAndHistoryReload() async throws {
        try await verifyReply(cloud: false, bot: true)
    }

    func testCloudThreadReplySurvivesAdmissionAndHistoryReload() async throws {
        try await verifyReply(cloud: true, bot: false)
    }

    func testCloudBotReplySurvivesAdmissionAndHistoryReload() async throws {
        try await verifyReply(cloud: true, bot: true)
    }

    private func verifyReply(cloud: Bool, bot: Bool) async throws {
        let threadPath = cloud ? "/v1/threads/thread" : "/v1/sessions/thread"
        let sendPath = "/v1/threads/thread/turns"
        let parentID = bot ? "ethread:3" : "m3"
        let parentText = "The motor arrived on Tuesday."
        let quote = MessageReply(id: parentID, role: .assistant, text: parentText)
        var accepted = false
        let connection = try await connect(cloud: cloud) { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", threadPath + "/messages"):
                let parent = #"{"seq":3,"role":"assistant","content":"\#(parentText)","created_at":"\#(self.at)"}"#
                let room = #"{"seq":3,"session_id":"thread","type":"room_message","at":"\#(self.at)","room_message":{"speaker":"bot","name":"Bot","text":"\#(parentText)"}}"#
                let user = #"{"seq":4,"role":"user","content":"Was it tested?","created_at":"2026-11-29T06:00:05Z","blocks":[{"type":"reply","id":"\#(parentID)","role":"assistant","text":"\#(parentText)"},{"type":"text","text":"Was it tested?"}]}"#
                let messages = (bot && !cloud ? [] : [parent]) + (accepted ? [user] : [])
                return self.json(self.history(bot: bot, messages: messages, events: bot ? [room] : []))
            case ("POST", sendPath):
                let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: request.bodyData()) as? [String: Any])
                XCTAssertEqual(payload["mode"] as? String, "steer")
                XCTAssertEqual(payload["text"] as? String, "Was it tested?")
                XCTAssertEqual(payload["contexts"] as? [[String: String]], [
                    ["type": "reply", "id": parentID, "role": "assistant", "text": parentText]
                ])
                accepted = true
                let id = try XCTUnwrap(payload["client_request_id"] as? String)
                return self.json(ThreadWireFixture.admission(request: id))
            case ("GET", "/v1/sessions"):
                return self.json(#"{"sessions":[]}"#)
            case ("GET", "/v1/threads"):
                return self.json(#"{"threads":[]}"#)
            case ("GET", "/v1/threads/thread/queue"):
                return self.json(ThreadWireFixture.queue())
            default:
                throw URLError(.unsupportedURL)
            }
        }
        defer { connection.signOut() }
        XCTAssertTrue(connection.supportsMessageReplies)
        let sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
        let streams = StreamCoordinator(connection: connection, sessionStore: sessions, toastStore: ToastStore())
        defer { streams.clear() }

        let originalLoaded = await sessions.loadThread(id: "thread")
        XCTAssertTrue(originalLoaded)
        let parentFound = await sessions.findReplyParent(parentID, in: "thread")
        XCTAssertTrue(parentFound)
        let send = streams.sendMessage(sessionID: "thread", text: "Was it tested?", planRequested: false, reply: quote)
        XCTAssertEqual(streams.liveTurn(for: "thread")?.reply, quote)
        let error = await send.value
        XCTAssertNil(error)
        XCTAssertTrue(accepted)

        let detail = try XCTUnwrap(sessions.details["thread"])
        let stored = try XCTUnwrap(detail.messages.last)
        XCTAssertEqual(stored.displayText, "Was it tested?")
        XCTAssertEqual(stored.reply, quote)
        XCTAssertEqual(stored.messageAddress.replyAnchor, "m4")
        XCTAssertTrue(streams.sends(for: "thread").isEmpty)
        if bot {
            let log = BotChatBuilder.build(messages: detail.messages, events: detail.events)
            XCTAssertEqual(log.entries.last?.reply, quote)
            XCTAssertEqual(log.entries.first?.address.replyAnchor, parentID)
            XCTAssertEqual(log.entries.first?.address.reactionID, "ethread:3")
        }
    }

    func testLocalRoomReactionUsesAuthoritativeHistoryIDAndSendsAddAndRemove() async throws {
        try await verifyReaction(cloud: false, room: true)
    }

    func testLocalRoomReactionUsesAnEventProjectionKey() async throws {
        try await verifyReaction(cloud: false, room: true, projected: true)
    }

    func testCloudCheckpointedReactionEventUpdatesSavedMessage() async throws {
        try await verifyReaction(cloud: true, room: false)
    }

    func testCloudRoomReactionUsesTheEventID() async throws {
        try await verifyReaction(cloud: true, room: true)
    }

    private func verifyReaction(cloud: Bool, room isRoom: Bool, projected: Bool = false) async throws {
        let threadPath = cloud ? "/v1/threads/thread" : "/v1/sessions/thread"
        let messageID = if projected {
            "eacp_text:thread:reply"
        } else if isRoom {
            cloud ? "ethread:3" : "ethread:11"
        } else {
            "3"
        }
        let projection = projected ? #""projection_key":"acp_text:thread:reply","# : ""
        let storedReaction = #"{"emoji":"👍","count":1,"reacted_by_me":false}"#
        let selectedReaction = #"{"emoji":"❤️","count":2,"reacted_by_me":true}"#
        let liveReaction = MessageReaction(emoji: "❤️", count: 2, reactedByMe: true)
        var emitted = false
        var mutations: [[String: String]] = []
        let connection = try await connect(cloud: cloud, reactions: true) { request in
            switch (request.httpMethod, request.url?.path) {
            case ("POST", "/v1/threads/thread/messages/\(messageID)/reactions"):
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.bodyData()) as? [String: String])
                mutations.append(body)
                let reactions = body["action"] == "remove" ? "" : selectedReaction
                return self.json(#"{"message_id":"\#(messageID)","reactions":[\#(reactions)]}"#)
            case ("GET", threadPath + "/messages"):
                let snapshot = emitted ? selectedReaction : storedReaction
                let message = #"{"seq":3,"role":"user","content":"Check the link","created_at":"\#(self.at)","reactions":[\#(snapshot)]}"#
                // The source event can be absent from a compacted page. The server's
                // message_id remains authoritative even when the row uses another seq.
                let roomReactions = projected && !emitted ? "" : #","message_id":"\#(messageID)","reactions":[\#(snapshot)]"#
                let room = #"{"seq":3,\#(projection)"session_id":"thread","type":"room_message","at":"\#(self.at)","room_message":{"speaker":"bot","name":"Bot","text":"Check the link"}\#(roomReactions)}"#
                return self.json(self.history(bot: true, messages: isRoom ? [] : [message], events: isRoom ? [room] : []))
            case ("GET", cloud ? "/v1/threads/thread/events" : "/v1/sessions/thread/events"):
                if emitted { return (200, "text/event-stream", ": connected\n\n") }
                emitted = true
                let sequence = cloud ? #""seq":21,"# : ""
                let frame = #"{\#(sequence)"session_id":"thread","type":"message_reactions_updated","at":"\#(self.at)","message_id":"\#(messageID)","reactions":[\#(selectedReaction)]}"#
                return self.sse(frame, id: cloud ? 21 : nil)
            case ("GET", threadPath):
                return self.json("{}")
            case ("GET", "/v1/sessions"):
                return self.json(#"{"sessions":[]}"#)
            case ("GET", "/v1/threads/thread/queue"):
                return self.json(ThreadWireFixture.queue())
            default:
                throw URLError(.unsupportedURL)
            }
        }
        defer { connection.signOut() }
        XCTAssertTrue(connection.supportsMessageReactions)
        let sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
        let streams = StreamCoordinator(connection: connection, sessionStore: sessions, toastStore: ToastStore())
        defer { streams.clear() }

        let loaded = await sessions.loadThread(id: "thread")
        XCTAssertTrue(loaded)
        let detail = try XCTUnwrap(sessions.details["thread"])
        let log = BotChatBuilder.build(messages: detail.messages, events: detail.events)
        let address = try XCTUnwrap(log.entries.first?.address)
        XCTAssertEqual(address.reactionID, messageID)
        if isRoom { XCTAssertEqual(address.replyAnchor, messageID) }
        XCTAssertEqual(address.reactions, projected ? [] : [MessageReaction(emoji: "👍", count: 1, reactedByMe: false)])

        let target = MessageInteractionTarget(address: address, role: .assistant, text: "Check the link")
        var mutation: Task<Void, Error>?
        let context = BotMessageActions(
            threadID: "thread", canReply: true, canReact: true, reactionStore: sessions.messageReactions
        ) { id, emoji, action, snapshot in
            mutation = Task {
                try await sessions.messageReactions.set(
                    threadID: "thread", messageID: id, emoji: emoji, action: action, snapshot: snapshot, connection: connection
                )
            }
        }
        XCTAssertEqual(context.reactions(for: target), address.reactions)
        await streams.openThread("thread")
        for _ in 0..<100 {
            if context.reactions(for: target) == [liveReaction] { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(context.reactions(for: target), [liveReaction])
        XCTAssertTrue(streams.events(for: "thread").isEmpty, "The update must stay out of the transcript")
        streams.disconnectEvents(for: "thread")

        context.toggle(target, "❤️")
        try await mutation?.value
        XCTAssertEqual(context.reactions(for: target), [])
        context.toggle(target, "❤️")
        try await mutation?.value
        XCTAssertEqual(context.reactions(for: target), [liveReaction])
        XCTAssertEqual(mutations, [["emoji": "❤️", "action": "remove"], ["emoji": "❤️", "action": "add"]])
    }

    func testRefreshingTheLatestPageRetainsAnEarlierMessageReaction() async throws {
        var eventSent = false
        let connection = try await connect(cloud: true, reactions: true) { request in
            switch request.url?.path {
            case "/v1/threads/thread/messages":
                if request.url?.query?.contains("before_seq=19") == true {
                    let earlier = #"{"seq":3,"role":"assistant","content":"Earlier message","created_at":"\#(self.at)","reactions":[{"emoji":"👍","count":1,"reacted_by_me":true}]}"#
                    return self.json(self.history(bot: false, messages: [earlier], events: []))
                }
                let latest = #"{"seq":20,"role":"user","content":"Latest message","created_at":"\#(self.at)"}"#
                return self.json(self.history(bot: false, messages: [latest], events: [], cursor: eventSent ? 22 : 20, earlier: true))
            case "/v1/threads/thread/events":
                eventSent = true
                return self.sse(#"{"seq":21,"session_id":"thread","type":"message_reactions_updated","at":"\#(self.at)","message_id":"3","reactions":[]}"#, id: 21)
            default:
                throw URLError(.unsupportedURL)
            }
        }
        defer { connection.signOut() }
        let sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
        let streams = StreamCoordinator(connection: connection, sessionStore: sessions, toastStore: ToastStore())
        defer { streams.clear() }
        let loaded = await sessions.loadThread(id: "thread")
        XCTAssertTrue(loaded)
        await sessions.loadEarlierMessages(id: "thread")
        let original = try XCTUnwrap(sessions.details["thread"]?.messages.first)
        XCTAssertEqual(original.seq, 3)
        let snapshot = try XCTUnwrap(original.reactions)
        XCTAssertEqual(snapshot.count, 1)
        func visibleReactions() -> [MessageReaction] {
            sessions.messageReactions.reactions(threadID: "thread", messageID: "3", snapshot: snapshot)
        }

        await streams.openThread("thread")
        for _ in 0..<100 {
            if visibleReactions().isEmpty { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(visibleReactions().isEmpty)
        let refreshed = await sessions.loadThread(id: "thread", force: true)
        XCTAssertTrue(refreshed)
        XCTAssertEqual(sessions.details["thread"]?.resumeSeq, 22)
        XCTAssertEqual(sessions.details["thread"]?.messages.first?.seq, 3)
        XCTAssertTrue(visibleReactions().isEmpty)
    }

    func testCloudUserSSERefreshDecodesTheReplyAndRevealsAnOlderPage() async throws {
        var eventDelivered = false
        let quote = MessageReply(id: "m3", role: .assistant, text: "Older motor report")
        let connection = try await connect(cloud: true) { request in
            switch request.url?.path {
            case "/v1/threads/thread/messages":
                if request.url?.query?.contains("before_seq=19") == true {
                    let parent = #"{"seq":3,"role":"assistant","content":"Older motor report","created_at":"\#(self.at)"}"#
                    return self.json(self.history(bot: false, messages: [parent], events: []))
                }
                let reply = #"{"seq":21,"role":"user","content":"What changed?","created_at":"\#(self.at)","blocks":[{"type":"reply","role":"assistant","id":"m3","text":"Older motor report"}]}"#
                let messages = eventDelivered ? [reply] : []
                return self.json(self.history(
                    bot: false, messages: messages, events: [], cursor: eventDelivered ? 21 : 20, earlier: true
                ))
            case "/v1/threads/thread/events":
                eventDelivered = true
                return self.sse(#"{"seq":21,"session_id":"thread","type":"session","at":"\#(self.at)"}"#, id: 21)
            default:
                throw URLError(.unsupportedURL)
            }
        }
        defer { connection.signOut() }
        let sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
        let streams = StreamCoordinator(connection: connection, sessionStore: sessions, toastStore: ToastStore())
        defer { streams.clear() }

        await streams.openThread("thread")
        for _ in 0..<100 {
            if sessions.details["thread"]?.messages.last?.reply == quote { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(sessions.details["thread"]?.messages.last?.reply, quote)
        let found = await sessions.findReplyParent(quote.id, in: "thread")
        XCTAssertTrue(found)
        XCTAssertEqual(sessions.details["thread"]?.messages.map(\.seq), [3, 21])
        XCTAssertEqual(sessions.details["thread"]?.resumeSeq, 21)
    }

    func testUnsupportedReactionDoesNotSendARequest() async throws {
        let connection = try await connect(cloud: true) { request in
            XCTFail("Reaction should not call \(request.url?.path ?? "the server")")
            throw URLError(.unsupportedURL)
        }
        defer { connection.signOut() }
        XCTAssertFalse(connection.supportsMessageReactions)
        try await MessageReactionStore().set(
            threadID: "thread", messageID: "3", emoji: "👍", action: .add, snapshot: [], connection: connection
        )
    }

    func testASavedLocalServerOffersReactionsAfterRelaunch() async throws {
        let connection = try await connect(cloud: false, reactions: true) { _ in throw URLError(.unsupportedURL) }
        defer { connection.signOut() }
        XCTAssertTrue(connection.supportsMessageReactions)
        let relaunched = ConnectionStore(settings: BackendSettings(defaults: defaults), session: transport)
        await relaunched.finishSavedConnectionVerification()
        XCTAssertEqual(relaunched.status, .connected)
        XCTAssertTrue(relaunched.supportsMessageReactions)
    }

    func testAServerUpdatedWhileTheAppIsOpenGainsReactionsOnReturn() async throws {
        for cloud in [false, true] {
            var updated = false
            let connection = try await connect(cloud: cloud, reactions: updated) { _ in throw URLError(.unsupportedURL) }
            XCTAssertFalse(connection.supportsMessageReactions)
            updated = true
            await connection.refreshCapabilities()
            XCTAssertTrue(connection.supportsMessageReactions, cloud ? "Cloud" : "Local")
            connection.signOut()
        }
    }

    func testAReactionShowsBeforeTheServerAnswersAndIsTakenBackWhenItRefuses() async throws {
        let answer = AsyncStream<Bool>.makeStream()
        var asked = 0
        let connection = try await connect(cloud: false, reactions: true) { request in
            guard request.url?.path == "/v1/threads/thread/messages/3/reactions" else { throw URLError(.unsupportedURL) }
            asked += 1
            var answers = answer.stream.makeAsyncIterator()
            guard await answers.next() == true else { return (500, "application/json", #"{"error":"unavailable"}"#) }
            return self.json(#"{"message_id":"3","reactions":[{"emoji":"👍","count":1,"reacted_by_me":false},{"emoji":"❤️","count":1,"reacted_by_me":true}]}"#)
        }
        defer { connection.signOut() }
        let store = MessageReactionStore()
        let snapshot = [MessageReaction(emoji: "👍", count: 1, reactedByMe: false)]
        let given = snapshot + [MessageReaction(emoji: "❤️", count: 1, reactedByMe: true)]
        func shown() -> [MessageReaction] {
            store.reactions(threadID: "thread", messageID: "3", snapshot: snapshot)
        }
        func give() -> Task<Void, Error> {
            Task {
                try await store.set(
                    threadID: "thread", messageID: "3", emoji: "❤️", action: .add, snapshot: snapshot, connection: connection
                )
            }
        }

        let refused = give()
        for _ in 0..<100 where asked < 1 {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(shown(), given, "The reaction waits on the server")
        answer.continuation.yield(false)
        do {
            try await refused.value
            XCTFail("A refused reaction must report its failure")
        } catch {}
        XCTAssertEqual(shown(), snapshot)

        let accepted = give()
        for _ in 0..<100 where asked < 2 {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(shown(), given)
        answer.continuation.yield(true)
        try await accepted.value
        XCTAssertEqual(shown(), given)
    }

    func testSelectionSheetUsesOneNativeSelectableTextViewForTheWholeMessage() async throws {
        let text = "First paragraph.\n\nSecond paragraph with emoji 🧑🏽‍🔧."
        let (window, host) = try showInWindow(MessageSelectionSheet(text: text), size: CGSize(width: 393, height: 852))
        defer { window.isHidden = true }
        let ready = await layoutSettles(host.view) {
            host.view.descendants(of: UITextView.self).contains { $0.text == text }
        }
        XCTAssertTrue(ready)
        let view = try XCTUnwrap(host.view.descendants(of: UITextView.self).first { $0.text == text })
        XCTAssertTrue(view.isSelectable)
        XCTAssertFalse(view.isEditable)
        let range = (text as NSString).range(of: "with emoji 🧑🏽‍🔧")
        view.selectedRange = range
        let start = try XCTUnwrap(view.selectedTextRange)
        XCTAssertEqual(view.text(in: start), "with emoji 🧑🏽‍🔧")
    }

    func testRegularThreadOffersCopyAndSelectionWithoutRepliesOrReactions() async throws {
        try await withChat(.thread) { window, message, requests in
            let offered = try await menu(at: Self.pressPoint(on: message, in: window), in: window)
            XCTAssertEqual(offered, ["Copy", "Select Text"])
            XCTAssertEqual(Self.menuWords(in: window), ["Copy", "Select Text"])
            XCTAssertFalse(window.containsAccessibilityElement("👍, 2 reactions"))
            XCTAssertFalse(window.containsAccessibilityElement("Cancel reply"))
            XCTAssertFalse(window.containsAccessibilityElement("In reply to Older quote"))
            XCTAssertEqual(requests.reactionCount, 0)

            UIPasteboard.general.string = ""
            try await tap("Copy", in: window)
            let settled = await settlesBack(in: window)
            XCTAssertTrue(settled, "The message settles back once an action is chosen")
            XCTAssertEqual(UIPasteboard.general.string, "Check with @Planner")

            _ = try await menu(at: Self.pressPoint(on: message, in: window), in: window)
            try await tap("Select Text", in: window)
            let opened = await settles {
                window.descendants(of: UITextView.self).contains {
                    $0.accessibilityIdentifier == "message-selection-text" && $0.text == "Check with @Planner"
                }
            }
            XCTAssertTrue(opened, "The selection sheet opens after the lifted message has left")
        }
    }

    func testOneToOneBotChatOffersReactionsAndOpensTheReplyBar() async throws {
        try await withChat(.bot) { window, message, requests in
            try await reactAndReply(in: window, message: message, requests: requests)
            let cancelled = await window.activate("Cancel reply")
            XCTAssertTrue(cancelled)
        }
    }

    func testGroupChatOffersReactionsAndSendsTheSelectedReplyQuote() async throws {
        try await withChat(.group) { window, message, requests in
            try await reactAndReply(in: window, message: message, requests: requests)
            let sent = await window.activate("Send message")
            XCTAssertTrue(sent)
            let delivered = await settles { requests.groupPost != nil }
            XCTAssertTrue(delivered)
            XCTAssertEqual(requests.groupPost, "> Check with &#64;Planner\n\nReady to test")
        }
    }

    func testBotChatMenusSayWhenTheMessageWasSentAboveTheirActions() async throws {
        let sent = MessageSentTime.string(try XCTUnwrap(ISODate.parse(at)))
        let chats: [(surface: ChatSurface, botSaying: String?)] = [(.bot, nil), (.bot, "Done."), (.group, nil), (.group, "Done.")]
        for chat in chats {
            try await withChat(chat.surface, botSaying: chat.botSaying) { window, message, _ in
                let offered = try await menu(at: Self.pressPoint(on: message, in: window), in: window)
                let all = try await allOffers(in: window, initial: offered)
                XCTAssertEqual(all, Set(Self.offers), "\(chat)")
                XCTAssertEqual(Self.menuWords(in: window), [sent, "Reply", "Copy", "Select Text"], "\(chat)")
                try await dismissMenu(in: window)
            }
        }
    }

    func testAMessageWithoutWordsShowsItsTimeAloneAndOneWithoutATimeShowsNone() async throws {
        let sentAt = try XCTUnwrap(ISODate.parse(at))
        let actions = BotMessageActions(
            threadID: "thread", canReply: true, canReact: true, reactionStore: MessageReactionStore()
        ) { _, _, _, _ in }
        let root = ScrollView {
            SelectableText(text: AttributedString("Undated"))
                .messageBubble(.received)
                .messageInteractions(MessageInteractionTarget(
                    address: MessageAddress(replyAnchor: "m1", reactionID: "1"), role: .assistant, text: "Undated"
                ))
                .padding(.top, 100)
            Color.clear
                .frame(width: 200, height: 80)
                .messageInteractions(MessageInteractionTarget(
                    address: MessageAddress(reactionID: "2"), role: .user, text: "", sentAt: sentAt
                ))
        }
        .environment(\.messageInteractions, .init(state: MessageInteractionState(), botActions: actions))
        let (window, host) = try showInWindow(root)
        defer {
            window.isHidden = true
            AccessibilityAutomation.restore()
        }
        XCTAssertTrue(AccessibilityAutomation.turnOn())
        let ready = await layoutSettles(host.view) {
            window.descendants(of: UITextView.self).first?.text == "Undated"
        }
        XCTAssertTrue(ready)
        let text = try XCTUnwrap(window.descendants(of: UITextView.self).first)
        let point = Self.pressPoint(on: text, in: window)

        let offered = try await menu(at: point, in: window)
        XCTAssertEqual(offered, Set(Self.offers))
        XCTAssertEqual(Self.menuWords(in: window), ["Reply", "Copy", "Select Text"])
        try await dismissMenu(in: window)

        let held = await SyntheticFinger.hold(CGPoint(x: point.x, y: point.y + 65), in: window)
        XCTAssertTrue(held)
        // The menu opens over the rows of the one before it, then draws its own.
        let sent = MessageSentTime.string(sentAt)
        let opened = await settles { Self.menuWords(in: window) == [sent] }
        XCTAssertTrue(opened, "\(Self.menuWords(in: window))")
        XCTAssertTrue(window.containsAccessibilityElement("👍"))
    }

    func testSentTimeGainsTheDateBeforeTodayAndTheYearBeforeThisYear() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_GB")
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let now = try XCTUnwrap(ISODate.parse("2027-01-02T00:10:00+09:00"))
        func sent(_ at: String) throws -> String {
            MessageSentTime.string(try XCTUnwrap(ISODate.parse(at)), now: now, calendar: calendar)
        }
        XCTAssertEqual(try sent("2027-01-02T00:05:00+09:00"), "00:05")
        // The day before in Tokyo, and the same day in UTC.
        let yesterday = try sent("2027-01-01T23:50:00+09:00")
        XCTAssertTrue(yesterday.hasPrefix("1 Jan") && yesterday.hasSuffix("23:50") && !yesterday.contains("2027"), yesterday)
        let lastYear = try sent("2026-12-31T23:50:00+09:00")
        XCTAssertTrue(lastYear.hasPrefix("31 Dec 2026") && lastYear.hasSuffix("23:50"), lastYear)
    }

    private func findings(_ count: Int) -> String {
        (1...count).map { "Finding \($0) holds." }.joined(separator: " ")
    }

    func testRepeatedHoldsOnBotMessageTextAndPaddingKeepTheReadingPosition() async throws {
        for text in ["Done.", findings(6), findings(160), findings(630)] {
            try await withChat(.group, botSaying: text) { window, message, _ in
                let transcript = try XCTUnwrap(message.superview?.enclosingScrollView)
                let offset = transcript.contentOffset.y
                let frame = message.convert(message.bounds, to: window)
                let point = Self.pressPoint(on: message, in: window)
                let padding = CGPoint(x: frame.minX - 6, y: point.y)
                for location in [point, padding] {
                    let offered = try await menu(at: location, in: window)
                    let all = try await allOffers(in: window, initial: offered)
                    XCTAssertEqual(all, Set(Self.offers))
                    let safe = window.bounds.inset(by: window.safeAreaInsets)
                    for label in ["😂", "Select Text"] {
                        let frame = try await menuFrame(of: label, in: window)
                        XCTAssertTrue(safe.contains(frame), label)
                    }
                    try await dismissMenu(in: window)
                    XCTAssertEqual(transcript.contentOffset.y, offset, accuracy: 1)
                    XCTAssertEqual(message.layer.frameDrawn(in: window).maxY, frame.maxY, accuracy: 1)
                    XCTAssertEqual(message.selectedRange.length, 0)
                }
            }
        }
    }

    func testCopyIncludesTheWholeBotMessageAcrossTextViews() async throws {
        let text = findings(630)
        XCTAssertGreaterThan(text.utf8.count, TranscriptTextBudget.inlineBytes)
        try await withChat(.group, botSaying: text) { window, message, _ in
            UIPasteboard.general.string = ""
            _ = try await menu(at: Self.pressPoint(on: message, in: window), in: window)
            try await tap("Copy", in: window)
            let copied = await settles { UIPasteboard.general.string == text }
            XCTAssertTrue(copied)
        }
    }

    func testDraggingAfterRestingOnALongBotMessageTracksTheFinger() async throws {
        let text = String(repeating: "A line of text in a long post. ", count: 300)
        try await withChat(.group, botSaying: text) { window, message, _ in
            let scroll = try XCTUnwrap(message.superview?.enclosingScrollView)
            let start = Self.pressPoint(on: message, in: window)
            let bottom = scroll.contentOffset.y
            let home = message.layer.frameDrawn(in: window).maxY
            let finger = try XCTUnwrap(SyntheticFinger(downAt: start, in: window))
            try await Task.sleep(for: .milliseconds(270))
            XCTAssertEqual(message.layer.frameDrawn(in: window).maxY, home, accuracy: 1,
                           "A resting finger must not pull a tall message out from under it")
            try await finger.drag(by: CGVector(dx: 0, dy: 144), steps: 12)
            XCTAssertTrue(scroll.isDragging)
            let distance = bottom - scroll.contentOffset.y
            XCTAssertEqual(distance, 144, accuracy: 24)
            XCTAssertEqual(message.layer.frameDrawn(in: window).maxY - home, distance, accuracy: 24)
            finger.lift()
            try await Task.sleep(for: .milliseconds(380))
            XCTAssertFalse(window.containsAccessibilityElement("Copy"))
            XCTAssertGreaterThanOrEqual(bottom - scroll.contentOffset.y, distance - 1)
            let offered = try await menu(at: start, in: window)
            XCTAssertTrue(offered.isSuperset(of: ["👍", "Reply", "Copy", "Select Text"]), "The first hold after a drag opens the menu")
            try await dismissMenu(in: window)
        }
    }

    func testHoldingALinkOpensTheMessageMenuAndTappingStillOpensTheLink() async throws {
        var opened: URL?
        let state = MessageInteractionState()
        let words = "Open the report"
        let link = try XCTUnwrap(URL(string: "jaz://threads/abc"))
        var attributed = AttributedString(words)
        attributed.link = link
        let root = ScrollView {
            SelectableText(text: attributed)
                .messageBubble(.received)
                .messageInteractions(MessageInteractionTarget(role: .assistant, text: words))
                .padding(.top, 100)
            Color.clear
                .frame(width: 200, height: 80)
                .messageInteractions(MessageInteractionTarget(role: .assistant, text: ""))
        }
        .environment(\.messageInteractions, .init(state: state, botActions: nil))
        .environment(\.openURL, OpenURLAction { url in
            opened = url
            return .handled
        })
        let (window, host) = try showInWindow(root)
        defer {
            window.isHidden = true
            AccessibilityAutomation.restore()
        }
        XCTAssertTrue(AccessibilityAutomation.turnOn())
        let ready = await layoutSettles(host.view) {
            window.descendants(of: UITextView.self).first?.text == words
        }
        XCTAssertTrue(ready)
        let text = try XCTUnwrap(window.descendants(of: UITextView.self).first)
        let point = Self.pressPoint(on: text, in: window)
        let empty = CGPoint(x: point.x, y: point.y + 65)
        let held = await SyntheticFinger.hold(empty, in: window)
        XCTAssertTrue(held)
        XCTAssertFalse(window.containsAccessibilityElement("Copy"))
        XCTAssertNil(window.rootViewController?.presentedViewController)
        for _ in 0..<2 {
            let offered = try await menu(at: point, in: window)
            XCTAssertEqual(offered, ["Copy", "Select Text"])
            XCTAssertNil(opened)
            XCTAssertEqual(text.selectedRange.length, 0)
            try await dismissMenu(in: window)
        }
        let tapped = await SyntheticFinger.tap(point, in: window)
        XCTAssertTrue(tapped)
        let activated = await settles { opened == link }
        XCTAssertTrue(activated)
    }

    private static let offers = ["❤️", "👍", "👎", "😂", "‼️", "✅", "Reply", "Copy", "Select Text"]

    private func reactAndReply(
        in window: UIWindow, message: UITextView, requests: ChatMenuRequests
    ) async throws {
        let offered = try await menu(at: Self.pressPoint(on: message, in: window), in: window)
        XCTAssertTrue(offered.isSuperset(of: ["👍", "Reply", "Copy", "Select Text"]))
        try await tap("👍", in: window)
        let sent = await settles { requests.reactionCount == 1 }
        XCTAssertTrue(sent)
        let settled = await settlesBack(in: window)
        XCTAssertTrue(settled, "The message settles back once a reaction is given")

        _ = try await menu(at: Self.pressPoint(on: message, in: window), in: window)
        try await tap("Reply", in: window)
        let quoted = await settles { window.containsAccessibilityElement("In reply to Check with @Planner") }
        XCTAssertTrue(quoted)
        XCTAssertTrue(window.containsAccessibilityElement("Cancel reply"))
        let words = window.descendants(of: UITextView.self).filter { $0.text == "Check with @Planner" }
        XCTAssertFalse(words.isEmpty)
        XCTAssertTrue(words.allSatisfy { $0.selectedRange.length == 0 }, "Holding a message again selects none of its words")
    }

    private func menu(at point: CGPoint, in window: UIWindow) async throws -> Set<String> {
        let held = await SyntheticFinger.hold(point, in: window)
        XCTAssertTrue(held)
        let opened = await settles { window.containsAccessibilityElement("Copy") }
        XCTAssertTrue(opened, "Missing menu at \(point)")
        return Set(Self.offers.filter(window.containsAccessibilityElement))
    }

    /// What the open menu says in words, from its top down: a heading, then its rows.
    /// A menu keeps the rows of the one before it, hidden, to use again.
    private static func menuWords(in window: UIWindow) -> [String] {
        let labels = window.descendants(of: UILabel.self).filter { label in
            let ancestors = sequence(first: label as UIView, next: \.superview)
            return ancestors.contains { String(describing: type(of: $0)).contains("ContextMenu") }
                && ancestors.allSatisfy { !$0.isHidden && $0.alpha > 0 }
        }
        let sorted = labels.sorted { $0.convert($0.bounds, to: window).minY < $1.convert($1.bounds, to: window).minY }
        return sorted.compactMap(\.text).reduce(into: []) { words, word in
            if words.last != word { words.append(word) }
        }
    }

    private func allOffers(in window: UIWindow, initial: Set<String>) async throws -> Set<String> {
        var offered = initial
        // With larger text the native palette scrolls horizontally.
        if offered.contains("❤️"), !offered.contains("✅") {
            let frame = try await menuFrame(of: "👎", in: window)
            let start = CGPoint(x: frame.midX, y: frame.midY)
            let finger = try XCTUnwrap(SyntheticFinger(downAt: start, in: window))
            try await finger.drag(by: CGVector(dx: -96, dy: 0), steps: 8)
            finger.lift()
            let revealed = await settles { window.containsAccessibilityElement("✅") }
            XCTAssertTrue(revealed)
            offered.formUnion(Self.offers.filter(window.containsAccessibilityElement))
        }
        return offered
    }

    private func dismissMenu(in window: UIWindow) async throws {
        let dismissed = await SyntheticFinger.tap(CGPoint(x: 4, y: window.bounds.midY), in: window)
        XCTAssertTrue(dismissed)
        let closed = await settlesBack(in: window)
        XCTAssertTrue(closed)
    }

    private func menuFrame(of label: String, in window: UIWindow) async throws -> CGRect {
        let frame = await window.accessibilityFrame(of: label)
        return window.convert(try XCTUnwrap(frame, label), from: nil)
    }

    private func tap(_ label: String, in window: UIWindow) async throws {
        let rect = try await menuFrame(of: label, in: window)
        let point = CGPoint(x: rect.midX, y: rect.midY)
        let tapped = await SyntheticFinger.tap(point, in: window)
        XCTAssertTrue(tapped, label)
    }

    private func settlesBack(in window: UIWindow) async -> Bool {
        await settles {
            !window.containsAccessibilityElement("Copy") && window.rootViewController?.presentedViewController == nil
        }
    }

    private enum ChatSurface: String {
        case thread
        case bot
        case group
    }

    private final class ChatMenuRequests {
        var reactionCount = 0
        var groupPost: String?
    }

    /// Opens a chat on the whole screen and finds the visible text of its message.
    private func withChat(
        _ surface: ChatSurface,
        botSaying said: String? = nil,
        check: (UIWindow, UITextView, ChatMenuRequests) async throws -> Void
    ) async throws {
        let text = said ?? "Check with @Planner"
        let reactions = #""reactions":[{"emoji":"👍","count":2,"reacted_by_me":false}]"#
        let legacyQuote = surface == .thread ? #","blocks":[{"type":"reply","id":"m2","role":"assistant","text":"Older quote"}]"# : ""
        let savedMessage = #"{"seq":3,"role":"user","content":"\#(text)","created_at":"\#(at)",\#(reactions)\#(legacyQuote)}"#
        let speaker = said == nil ? #""speaker":"user","name":"You""# : #""speaker":"bot","bot_id":"thread","name":"Inspection""#
        let spoken = try String(decoding: JSONEncoder().encode(said ?? "Check with [@Planner](bot:planner)"), as: UTF8.self)
        let roomMessage = #"{"seq":3,"session_id":"thread","type":"room_message","at":"\#(at)","room_message":{\#(speaker),"text":\#(spoken)},\#(reactions)}"#
        // A bot's chat draws what the bot said, and all of a group's posts, from its room.
        let fromRoom = surface == .group || (surface == .bot && said != nil)
        let messageID = fromRoom ? "ethread:3" : "3"
        let bot = Bot(id: "thread", kind: surface.rawValue, name: "Inspection", avatar: BotAvatar(shape: .blob, color: .teal),
            unread: false, status: "idle", updatedAt: at)
        let botsResponse = try JSONEncoder().encode(["bots": surface == .thread ? [] : [bot]])
        let requests = ChatMenuRequests()
        let connection = try await connect(cloud: false, reactions: true) { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/v1/bots"):
                return self.json(String(decoding: botsResponse, as: UTF8.self))
            case ("GET", "/v1/threads/thread/queue"):
                return self.json(ThreadWireFixture.queue())
            case ("GET", "/v1/sessions/thread/messages"):
                return self.json(self.history(
                    bot: surface != .thread,
                    messages: fromRoom ? [] : [savedMessage],
                    events: fromRoom ? [roomMessage] : []
                ))
            case ("POST", "/v1/threads/thread/messages/\(messageID)/reactions"):
                requests.reactionCount += 1
                return self.json(#"{"message_id":"\#(messageID)","reactions":[{"emoji":"👍","count":3,"reacted_by_me":true}]}"#)
            case ("POST", "/v1/bots/thread/messages"):
                let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: request.bodyData()) as? [String: Any])
                requests.groupPost = payload["text"] as? String
                return (202, "application/json", "{}")
            default:
                return self.json("{}")
            }
        }
        defer { connection.signOut() }
        let toasts = ToastStore()
        let sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
        let streams = StreamCoordinator(connection: connection, sessionStore: sessions, toastStore: toasts)
        let bots = BotStore(connection: connection, sessions: sessions, toasts: toasts)
        let preferences = AppPreferences(defaults: defaults)
        preferences.setDraft(ComposerDraft(text: "Ready to test", tokens: [:]), for: "thread")
        defer { streams.clear() }
        if surface != .thread { await bots.refresh() }

        let root = NavigationStack {
            if surface == .thread {
                ChatView(sessionID: "thread")
            } else {
                BotChatView(botID: "thread")
            }
        }
        .environment(connection)
        .environment(sessions)
        .environment(sessions.uploads)
        .environment(streams)
        .environment(bots)
        .environment(toasts)
        .environment(preferences)
        .environment(NavigationStore(defaults: defaults))
        .environment(WorkspaceFileStore(connection: connection))
        .environment(SkillCatalogStore(connection: connection))
        .environment(ThreadContextStore(connection: connection))
        let (window, host) = try showInWindow(root)
        defer {
            window.isHidden = true
            AccessibilityAutomation.restore()
        }
        XCTAssertTrue(AccessibilityAutomation.turnOn())
        func onScreen() -> UITextView? {
            host.view.descendants(of: UITextView.self).first {
                $0.draws(partOf: text) && !Self.visibleFrame(of: $0, in: window).isEmpty
            }
        }
        let ready = await layoutSettles(host.view) {
            guard let message = onScreen() else { return false }
            let frame = message.convert(message.bounds, to: window)
            return abs(message.layer.frameDrawn(in: window).maxY - frame.maxY) < 1
        }
        XCTAssertTrue(ready)
        try await check(window, XCTUnwrap(onScreen()), requests)
    }

    private static func visibleFrame(of view: UIView, in window: UIWindow) -> CGRect {
        let frame = view.convert(view.bounds, to: window)
        guard let scroll = view.superview?.enclosingScrollView else { return frame.intersection(window.bounds) }
        let visible = scroll.bounds.inset(by: scroll.adjustedContentInset)
        return frame.intersection(scroll.convert(visible, to: window))
    }

    private static func pressPoint(on view: UIView, in window: UIWindow) -> CGPoint {
        let visible = visibleFrame(of: view, in: window)
        return CGPoint(x: visible.midX, y: visible.midY)
    }

    /// The server answers as a real one does: only discovery lists what it can
    /// do with messages, and a Local server's health names file reading alone.
    /// `reactions` is read at each discovery request, so a test can change it.
    private func connect(
        cloud: Bool,
        reactions: @autoclosure @escaping () -> Bool = false,
        handler: @escaping @MainActor (URLRequest) async throws -> (Int, String, String)
    ) async throws -> ConnectionStore {
        CloudParityURLProtocol.handler = { request in
            switch request.url?.path {
            case "/.well-known/jaz-server":
                let mode = cloud ? "cloud" : "local"
                return self.json(#"{"mode":"\#(mode)","auth":"bearer","capabilities":{"pagination":true,"sse_resume":true,"message_replies":true,"message_reactions":\#(reactions())}}"#)
            case "/health":
                return self.json(#"{"ok":true,"auth_required":true,"capabilities":{"session_file_read":true}}"#)
            case "/v1/auth/check":
                return self.json(#"{"ok":true,"auth_kind":"bearer"}"#)
            case "/v1/auth/me":
                return self.json(#"{"role":"member"}"#)
            case "/v1/auth/logout":
                return self.json("{}")
            default:
                return try await handler(request)
            }
        }
        let connection = ConnectionStore(settings: BackendSettings(defaults: defaults), session: transport)
        let endpoint = "https://\(UUID().uuidString.lowercased()).interactions.invalid"
        let error = await connection.connect(rawURL: endpoint, bearerToken: "fixture")
        XCTAssertNil(error)
        XCTAssertEqual(connection.isCloud, cloud)
        return connection
    }

    private func history(
        bot: Bool, messages: [String], events: [String], cursor: Int = 20, earlier: Bool = false
    ) -> String {
        #"""
        {"session":{"id":"thread","slug":"thread","status":"idle","runtime":"acp","source_type":"\#(bot ? "bot" : "")",
        "created_at":"\#(at)","updated_at":"\#(at)"},"messages":[\#(messages.joined(separator: ","))],
        "events":[\#(events.joined(separator: ","))],"latest_event_seq":\#(cursor),"replay_cursor":\#(cursor),
        "oldest_seq":\#(earlier ? 19 : 1),"has_earlier":\#(earlier),"history_revision":0}
        """#
    }

    private func json(_ body: String) -> (Int, String, String) {
        (200, "application/json", body)
    }

    private func sse(_ body: String, id: Int? = nil) -> (Int, String, String) {
        let prefix = id.map { "id: \($0)\n" } ?? ""
        return (200, "text/event-stream", prefix + "data: " + body + "\n\n")
    }
}
