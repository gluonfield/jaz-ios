import SwiftUI
import UIKit
import XCTest
@testable import jaz

// The hosted test reads the system's menu through its Objective-C getter.
// UIKit exposes the configuration publicly but keeps this getter private.
@MainActor
@objc private protocol ConfiguredMessageMenu {
    var actionProvider: UIContextMenuActionProvider? { get }
}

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
        let sendPath = threadPath + (cloud ? "/turns" : "/messages:stream")
        let parentID = bot && !cloud ? "ethread:3" : "m3"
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
                return self.json(self.history(bot: bot, messages: messages, events: bot && !cloud ? [room] : []))
            case ("POST", sendPath):
                let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: request.bodyData()) as? [String: Any])
                XCTAssertEqual(payload[cloud ? "text" : "message"] as? String, "Was it tested?")
                XCTAssertEqual(payload["contexts"] as? [[String: String]], [
                    ["type": "reply", "id": parentID, "role": "assistant", "text": parentText]
                ])
                accepted = true
                if cloud {
                    return self.json(#"{"turn":{"id":"turn","thread_id":"thread","turn_epoch":1,"status":"completed"},"replayed":true}"#)
                }
                return self.sse(#"{"type":"accepted"}"#)
            case ("GET", "/v1/sessions"):
                return self.json(#"{"sessions":[]}"#)
            case ("GET", "/v1/threads"):
                return self.json(#"{"threads":[]}"#)
            case ("GET", "/v1/threads/thread/queue"):
                return self.json(#"{"queue":[]}"#)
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
        let send = try XCTUnwrap(streams.sendMessage(sessionID: "thread", text: "Was it tested?", planRequested: false, reply: quote))
        XCTAssertEqual(streams.liveTurn(for: "thread")?.reply, quote)
        await send.value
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
            XCTAssertEqual(log.entries.first?.address.reactionID, cloud ? "3" : "ethread:3")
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
                let message = #"{"seq":3,"role":"assistant","content":"Check the link","created_at":"\#(self.at)","reactions":[\#(snapshot)]}"#
                // The source event can be absent from a compacted page. The server's
                // message_id remains authoritative even when the row uses another seq.
                let roomReactions = projected && !emitted ? "" : #","message_id":"\#(messageID)","reactions":[\#(snapshot)]"#
                let room = #"{"seq":3,\#(projection)"session_id":"thread","type":"room_message","at":"\#(self.at)","room_message":{"speaker":"bot","name":"Bot","text":"Check the link"}\#(roomReactions)}"#
                return self.json(self.history(bot: true, messages: isRoom ? [] : [message], events: isRoom ? [room] : []))
            case ("GET", threadPath + "/events"):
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
                return self.json(#"{"queue":[]}"#)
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

    func testPressingAndHoldingAMessageOpensTheSystemMenuOnlyWhereItHasActions() async throws {
        let botActions = BotMessageActions(
            threadID: "thread", canReply: true, canReact: true, reactionStore: MessageReactionStore()
        ) { _, _, _, _ in }
        let context = MessageInteractionContext(state: MessageInteractionState(), botActions: botActions)
        let root = VStack(alignment: .leading, spacing: 0) {
            Text("Check the link")
                .frame(width: 200, height: 60)
                .messageInteractions(
                    MessageInteractionTarget(
                        address: MessageAddress(replyAnchor: "m3", reactionID: "3"), role: .assistant, text: "Check the link"
                    ),
                    lift: .bubble(.received)
                )
            Color.clear
                .frame(width: 200, height: 60)
                .messageInteractions(MessageInteractionTarget(role: .assistant, text: ""))
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.messageInteractions, context)
        let (window, host) = try showInWindow(root, size: CGSize(width: 393, height: 852))
        defer { window.isHidden = true }
        let ready = await layoutSettles(host.view) {
            host.view.interactions.contains { $0 is UIContextMenuInteraction }
        }
        XCTAssertTrue(ready)
        let interaction = try XCTUnwrap(host.view.interactions.compactMap { $0 as? UIContextMenuInteraction }.first)
        let delegate = try XCTUnwrap(interaction.delegate)
        let top = host.view.safeAreaInsets.top
        func menu(at y: CGFloat) -> UIContextMenuConfiguration? {
            delegate.contextMenuInteraction(interaction, configurationForMenuAtLocation: CGPoint(x: 100, y: top + y))
        }
        XCTAssertNotNil(menu(at: 30), "A message with text has actions")
        XCTAssertNil(menu(at: 90), "A message with neither text nor reactions has none")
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
        try await withChatMenu(.thread) { window, actions, requests in
            XCTAssertEqual(Set(actions.map(\.title)), ["Copy", "Select Text"])
            let composerLoaded = await settles { window.containsAccessibilityElement("Composer options") }
            XCTAssertTrue(composerLoaded)
            XCTAssertFalse(window.containsAccessibilityElement("👍, 2 reactions"))
            XCTAssertFalse(window.containsAccessibilityElement("Cancel reply"))
            XCTAssertFalse(window.containsAccessibilityElement("In reply to Older quote"))
            XCTAssertEqual(requests.reactionCount, 0)
        }
    }

    func testOneToOneBotChatOffersReactionsAndOpensTheReplyBar() async throws {
        try await withChatMenu(.bot) { window, actions, requests in
            try await openBotReply(in: window, actions: actions, requests: requests)
            let cancelled = await window.activate("Cancel reply")
            XCTAssertTrue(cancelled)
        }
    }

    func testGroupChatOffersReactionsAndSendsTheSelectedReplyQuote() async throws {
        try await withChatMenu(.group) { window, actions, requests in
            try await openBotReply(in: window, actions: actions, requests: requests)
            let sent = await window.activate("Send message")
            XCTAssertTrue(sent)
            let delivered = await settles { requests.groupPost != nil }
            XCTAssertTrue(delivered)
            XCTAssertEqual(requests.groupPost, "> Check with &#64;Planner\n\nReady to test")
        }
    }

    private func openBotReply(in window: UIWindow, actions: [UIMenuElement], requests: ChatMenuRequests) async throws {
        let expected: Set = ["❤️", "👍", "👎", "‼️", "😂", "✅", "Reply", "Copy", "Select Text"]
        XCTAssertEqual(Set(actions.map(\.title)), expected)
        let toggled = await window.activate("👍, 2 reactions")
        XCTAssertTrue(toggled)
        let reacted = await settles { requests.reactionCount == 1 }
        XCTAssertTrue(reacted)
        let reply = try XCTUnwrap(actions.first { $0.title == "Reply" } as? UIAction)
        UIButton(primaryAction: reply).sendActions(for: .primaryActionTriggered)
        let quoted = await settles { window.containsAccessibilityElement("In reply to Check with @Planner") }
        XCTAssertTrue(quoted)
        XCTAssertTrue(window.containsAccessibilityElement("Cancel reply"))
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

    private func withChatMenu(
        _ surface: ChatSurface,
        check: (UIWindow, [UIMenuElement], ChatMenuRequests) async throws -> Void
    ) async throws {
        let text = "Check with @Planner"
        let reactions = #""reactions":[{"emoji":"👍","count":2,"reacted_by_me":false}]"#
        let legacyQuote = surface == .thread ? #","blocks":[{"type":"reply","id":"m2","role":"assistant","text":"Older quote"}]"# : ""
        let savedMessage = #"{"seq":3,"role":"user","content":"\#(text)","created_at":"\#(at)",\#(reactions)\#(legacyQuote)}"#
        let roomMessage = #"{"seq":3,"session_id":"thread","type":"room_message","at":"\#(at)","room_message":{"speaker":"user","name":"You","text":"Check with [@Planner](bot:planner)"},\#(reactions)}"#
        let messageID = surface == .group ? "ethread:3" : "3"
        let bot = Bot(id: "thread", kind: surface.rawValue, name: "Inspection", avatar: BotAvatar(shape: .blob, color: .teal),
            unread: false, status: "idle", updatedAt: at)
        let botsResponse = try JSONEncoder().encode(["bots": surface == .thread ? [] : [bot]])
        let requests = ChatMenuRequests()
        let connection = try await connect(cloud: false, reactions: true) { request in
            switch (request.httpMethod, request.url?.path) {
            case ("GET", "/v1/bots"):
                return self.json(String(decoding: botsResponse, as: UTF8.self))
            case ("GET", "/v1/sessions/thread/messages"):
                return self.json(self.history(
                    bot: surface != .thread,
                    messages: surface == .group ? [] : [savedMessage],
                    events: surface == .group ? [roomMessage] : []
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
        let (window, host) = try showInWindow(root, size: CGSize(width: 402, height: 874))
        defer {
            window.isHidden = true
            AccessibilityAutomation.restore()
        }
        XCTAssertTrue(AccessibilityAutomation.turnOn())
        // A message is pressed once the thread has opened and a finger on it
        // lands on it.
        let ready = await layoutSettles(host.view) {
            host.view.descendants(of: UITextView.self).contains { $0.text == text && $0.bounds.width > 0 && Self.receivesTouches($0, in: window) }
        }
        XCTAssertTrue(ready)
        let message = try XCTUnwrap(host.view.descendants(of: UITextView.self).first { $0.text == text })
        try await check(window, nativeMessageActions(at: message), requests)
    }

    private static func receivesTouches(_ view: UIView, in window: UIWindow) -> Bool {
        let center = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: window)
        return window.hitTest(center, with: nil)?.isDescendant(of: view) == true
    }

    private func nativeMessageActions(at view: UIView) throws -> [UIMenuElement] {
        let parent = try XCTUnwrap(view.superview)
        for ancestor in sequence(first: parent, next: \.superview) {
            for interaction in ancestor.interactions.compactMap({ $0 as? UIContextMenuInteraction }) {
                let center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
                let point = view.convert(center, to: ancestor)
                guard let configuration = interaction.delegate?.contextMenuInteraction(interaction, configurationForMenuAtLocation: point) else {
                    continue
                }
                let native = configuration as AnyObject
                let provider = try XCTUnwrap(native.actionProvider ?? nil, "UIKit's context menu action provider is unavailable")
                let menu = try XCTUnwrap(provider([]))
                return leafActions(in: menu)
            }
        }
        XCTFail("The message did not expose a native context menu")
        return []
    }

    private func leafActions(in menu: UIMenu) -> [UIMenuElement] {
        menu.children.flatMap { child in
            if let submenu = child as? UIMenu { return leafActions(in: submenu) }
            return [child]
        }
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
