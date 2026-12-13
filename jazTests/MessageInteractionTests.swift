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

    func testPressingAndHoldingAMessageLiftsItOnlyWhereItHasActions() async throws {
        let botActions = BotMessageActions(
            threadID: "thread", canReply: true, canReact: true, reactionStore: MessageReactionStore()
        ) { _, _, _, _ in }
        let state = MessageInteractionState()
        let context = MessageInteractionContext(state: state, botActions: botActions)
        // Messages lift where a transcript scrolls them.
        let root = ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Check the link")
                    .frame(width: 200, height: 60)
                    .messageInteractions(
                        MessageInteractionTarget(
                            address: MessageAddress(replyAnchor: "m3", reactionID: "3"), role: .assistant, text: "Check the link"
                        ),
                        lift: .bubble
                    )
                Color.clear
                    .frame(width: 200, height: 60)
                    .messageInteractions(MessageInteractionTarget(role: .assistant, text: ""))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .environment(\.messageInteractions, context)
        let (window, host) = try showInWindow(root, size: CGSize(width: 393, height: 852))
        defer { window.isHidden = true }
        let ready = await layoutSettles(host.view) { host.view.safeAreaInsets.top > 0 }
        XCTAssertTrue(ready)
        let top = host.view.safeAreaInsets.top

        let heldWords = await SyntheticFinger.hold(CGPoint(x: 100, y: top + 30), in: window)
        XCTAssertTrue(heldWords)
        let lift = try XCTUnwrap(state.lift, "A message with text has actions")
        XCTAssertEqual(lift.target.text, "Check the link")
        XCTAssertEqual(lift.actions.map(\.title), ["Reply", "Copy", "Select Text"])
        XCTAssertEqual(lift.origin, CGRect(x: 0, y: top, width: 200, height: 60), "It lifts from where its row drew it")

        state.lift = nil
        let heldNothing = await SyntheticFinger.hold(CGPoint(x: 100, y: top + 90), in: window)
        XCTAssertTrue(heldNothing)
        XCTAssertNil(state.lift, "A message with neither text nor reactions has none")

        // A finger that slides on is scrolling the chat, not holding the message.
        let finger = try XCTUnwrap(SyntheticFinger(downAt: CGPoint(x: 100, y: top + 30), in: window))
        try await Task.sleep(for: .milliseconds(100))
        finger.move(to: CGPoint(x: 100, y: top + 10))
        finger.move(to: CGPoint(x: 100, y: top - 20))
        try await Task.sleep(for: .milliseconds(800))
        finger.lift()
        XCTAssertNil(state.lift, "A finger sliding over a message does not lift it")
    }

    func testALiftedMessageStaysInItsRowWhenItsBarAndMenuFitAroundIt() {
        let area = CGRect(x: 0, y: 62, width: 402, height: 778)
        let bar = CGSize(width: 274, height: 54)
        let menu = CGSize(width: 250, height: 144)

        let received = MessageLiftLayout(
            home: CGRect(x: 16, y: 400, width: 300, height: 80), trailing: false, area: area, bar: bar, menu: menu
        )
        XCTAssertEqual(received.message, CGRect(x: 16, y: 400, width: 300, height: 80))
        XCTAssertEqual(received.bar, CGRect(x: 16, y: 336, width: 274, height: 54))
        XCTAssertEqual(received.menu, CGRect(x: 16, y: 490, width: 250, height: 144))

        let sent = MessageLiftLayout(
            home: CGRect(x: 186, y: 400, width: 200, height: 44), trailing: true, area: area, bar: bar, menu: menu
        )
        XCTAssertEqual(sent.bar?.maxX, 386, "A sent message keeps its bar on its trailing edge")
        XCTAssertEqual(sent.menu?.maxX, 386)

        let thread = MessageLiftLayout(
            home: CGRect(x: 4, y: 400, width: 394, height: 80), trailing: false, area: area, bar: nil, menu: menu
        )
        XCTAssertNil(thread.bar)
        XCTAssertEqual(thread.menu?.minX, 12, "The menu keeps the screen's margin")
    }

    func testALiftedMessageMovesOnlyAsFarAsItsBarAndMenuNeed() {
        let area = CGRect(x: 0, y: 62, width: 402, height: 778)
        let bar = CGSize(width: 274, height: 54)
        let menu = CGSize(width: 250, height: 144)
        func layout(y: CGFloat, height: CGFloat) -> MessageLiftLayout {
            MessageLiftLayout(
                home: CGRect(x: 16, y: y, width: 300, height: height), trailing: false, area: area, bar: bar, menu: menu
            )
        }

        let underTheTitle = layout(y: 70, height: 80)
        XCTAssertEqual(underTheTitle.bar?.minY, 74, "The bar clears the top of the safe area")
        XCTAssertEqual(underTheTitle.message.minY, 138)

        let aboveTheComposer = layout(y: 800, height: 80)
        XCTAssertEqual(aboveTheComposer.menu?.maxY, 828, "The menu clears the bottom of the safe area")
        XCTAssertEqual(aboveTheComposer.message, CGRect(x: 16, y: 594, width: 300, height: 80))
        XCTAssertEqual(aboveTheComposer.whole, aboveTheComposer.message, "A message that fits is shown whole")
    }

    func testAMessageTooTallForItsRoomFillsItAndKeepsWhatWasOnScreen() {
        let area = CGRect(x: 0, y: 62, width: 402, height: 778)
        func layout(y: CGFloat) -> MessageLiftLayout {
            MessageLiftLayout(
                home: CGRect(x: 16, y: y, width: 300, height: 2_000),
                trailing: false,
                area: area,
                bar: CGSize(width: 274, height: 54),
                menu: CGSize(width: 250, height: 144)
            )
        }

        let pastBothEdges = layout(y: -500)
        XCTAssertEqual(pastBothEdges.message, CGRect(x: 16, y: 138, width: 300, height: 536))
        XCTAssertEqual(pastBothEdges.bar?.minY, 74, "The bar keeps clear of the top of the safe area")
        XCTAssertEqual(pastBothEdges.menu?.maxY, 828, "The menu keeps clear of the bottom of the safe area")
        XCTAssertEqual(pastBothEdges.whole.minY, -500, "What was on screen stays where it was")

        let fromItsOpening = layout(y: 400)
        XCTAssertEqual(fromItsOpening.message, pastBothEdges.message, "A tall message always fills the same room")
        XCTAssertEqual(fromItsOpening.whole.minY, 138, "Its opening moves up to the top of the room")

        let toItsEnd = layout(y: -1_700)
        XCTAssertEqual(toItsEnd.message, pastBothEdges.message)
        XCTAssertEqual(toItsEnd.whole.maxY, 674, "Its end moves down to the bottom of the room")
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
        try await withChat(.thread) { window, lift, requests in
            let offered = try await lift()
            XCTAssertEqual(offered, ["Copy", "Select Text"])
            XCTAssertFalse(window.containsAccessibilityElement("👍, 2 reactions"))
            XCTAssertFalse(window.containsAccessibilityElement("Cancel reply"))
            XCTAssertFalse(window.containsAccessibilityElement("In reply to Older quote"))
            XCTAssertEqual(requests.reactionCount, 0)

            UIPasteboard.general.string = ""
            let copied = await window.activate("Copy")
            XCTAssertTrue(copied)
            let settled = await settlesBack(in: window)
            XCTAssertTrue(settled, "The message settles back once an action is chosen")
            XCTAssertEqual(UIPasteboard.general.string, "Check with @Planner")

            _ = try await lift()
            let selecting = await window.activate("Select Text")
            XCTAssertTrue(selecting)
            let opened = await settles {
                window.descendants(of: UITextView.self).contains {
                    $0.accessibilityIdentifier == "message-selection-text" && $0.text == "Check with @Planner"
                }
            }
            XCTAssertTrue(opened, "The selection sheet opens after the lifted message has left")
        }
    }

    func testOneToOneBotChatOffersReactionsAndOpensTheReplyBar() async throws {
        try await withChat(.bot) { window, lift, requests in
            try await reactAndReply(in: window, lift: lift, requests: requests)
            let cancelled = await window.activate("Cancel reply")
            XCTAssertTrue(cancelled)
        }
    }

    func testGroupChatOffersReactionsAndSendsTheSelectedReplyQuote() async throws {
        try await withChat(.group) { window, lift, requests in
            try await reactAndReply(in: window, lift: lift, requests: requests)
            let sent = await window.activate("Send message")
            XCTAssertTrue(sent)
            let delivered = await settles { requests.groupPost != nil }
            XCTAssertTrue(delivered)
            XCTAssertEqual(requests.groupPost, "> Check with &#64;Planner\n\nReady to test")
        }
    }

    func testATallBotMessageLiftsBetweenItsBarAndMenuInsideTheSafeArea() async throws {
        let report = (1...180).map { "Finding \($0) holds." }.joined(separator: " ")
        try await withChat(.group, botSaying: report) { window, lift, _ in
            let offered = try await lift()
            XCTAssertEqual(offered, Set(Self.offers))
            let safe = window.bounds.inset(by: window.safeAreaInsets)
            XCTAssertGreaterThan(safe.minY, 0, "The screen keeps room for its camera housing")
            XCTAssertLessThan(safe.maxY, window.bounds.maxY, "The screen keeps room for its home indicator")
            let heart = await window.accessibilityFrame(of: "❤️")
            let selectText = await window.accessibilityFrame(of: "Select Text")
            let bar = try XCTUnwrap(heart)
            let menu = try XCTUnwrap(selectText)
            XCTAssertGreaterThanOrEqual(
                bar.minY, safe.minY + MessageLiftLayout.margin, "The reactions stay clear of the top safe area"
            )
            XCTAssertLessThanOrEqual(
                menu.maxY, safe.maxY - MessageLiftLayout.margin, "The actions stay clear of the bottom safe area"
            )
            XCTAssertGreaterThan(menu.minY - bar.maxY, 2 * MessageLiftLayout.gap, "The message keeps the room between them")
        }
    }

    /// The copy returns as its row draws the message at rest. One still
    /// sunk under the finger, or drawn any other way, gives way to the row
    /// with a jump, and one drawn over the chat's bars leaves them bare.
    func testADismissedMessageSettlesIntoItsRowAtItsRowsSize() async throws {
        func findings(_ count: Int) -> String {
            (1...count).map { "Finding \($0) holds." }.joined(separator: " ")
        }
        let said = [
            ("of a word", "Done."),
            ("of a few lines", "The press line ran its second shift and the scrap rate held steady. The next audit is on Tuesday morning."),
            ("that moves to make room for its menu", findings(48)),
            ("taller than the screen", findings(180)),
            ("of many paragraphs", (1...12).map { "Part \($0). " + findings(30) }.joined(separator: "\n\n")),
            ("of one paragraph drawn in pieces", findings(400)),
        ]
        for (size, text) in said {
            try await withChat(.group, botSaying: text) { window, lift, _ in
                let rising = LiftedMessageFrames(in: window, drawing: text)
                rising.start()
                _ = try await lift()
                // The message has finished rising.
                try await Task.sleep(for: .milliseconds(600))
                rising.stop()
                let frames = LiftedMessageFrames(in: window, drawing: text)
                frames.start()
                let dismissed = await window.activate("Dismiss")
                XCTAssertTrue(dismissed)
                let settled = await settlesBack(in: window)
                frames.stop()
                XCTAssertTrue(settled)
                XCTAssertGreaterThan(frames.samples.count, 8, "A message \(size) is watched all the way back")
                XCTAssertEqual(frames.missed, 0, "A message \(size) is drawn lifted in every frame")
                XCTAssertLessThanOrEqual(
                    frames.samples.map(\.resize).max() ?? .infinity, 0.5, "A message \(size) keeps its row's size on the way back"
                )
                XCTAssertLessThanOrEqual(
                    frames.samples.last?.offset ?? .infinity, 0.5, "A message \(size) is in its row when its copy leaves"
                )
                XCTAssertLessThanOrEqual(
                    (rising.samples + frames.samples).map(\.overdraw).max() ?? .infinity, 0.5,
                    "A message \(size) is not drawn over the chat's bars, rising or returning"
                )
            }
        }
    }

    /// Everything a lifted message can offer: the bar's reactions and the menu's actions.
    private static let offers = ["❤️", "👍", "👎", "😂", "‼️", "✅", "Reply", "Copy", "Select Text"]

    private func reactAndReply(
        in window: UIWindow, lift: () async throws -> Set<String>, requests: ChatMenuRequests
    ) async throws {
        let offered = try await lift()
        XCTAssertEqual(offered, Set(Self.offers))
        let bar = await window.accessibilityFrame(of: "👍")
        let menu = await window.accessibilityFrame(of: "Reply")
        let between = try XCTUnwrap(menu).minY - XCTUnwrap(bar).maxY
        XCTAssertGreaterThan(between, 2 * MessageLiftLayout.gap, "The message sits between its reactions and its actions")
        let reacted = await window.activate("👍")
        XCTAssertTrue(reacted)
        let sent = await settles { requests.reactionCount == 1 }
        XCTAssertTrue(sent)
        let settled = await settlesBack(in: window)
        XCTAssertTrue(settled, "The message settles back once a reaction is given")

        _ = try await lift()
        let replying = await window.activate("Reply")
        XCTAssertTrue(replying)
        let quoted = await settles { window.containsAccessibilityElement("In reply to Check with @Planner") }
        XCTAssertTrue(quoted)
        XCTAssertTrue(window.containsAccessibilityElement("Cancel reply"))
        let words = window.descendants(of: UITextView.self).filter { $0.text == "Check with @Planner" }
        XCTAssertFalse(words.isEmpty)
        XCTAssertTrue(words.allSatisfy { $0.selectedRange.length == 0 }, "Holding a message again selects none of its words")
    }

    /// The lifted message has returned to its row and its overlay has left.
    private func settlesBack(in window: UIWindow) async -> Bool {
        await settles { window.rootViewController?.presentedViewController == nil }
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

    /// Opens the chat with one message in it, on the whole screen: the
    /// person's, or in a group what a bot said. `check` is handed a press and
    /// hold on that message, which answers what the lifted message offers.
    private func withChat(
        _ surface: ChatSurface,
        botSaying said: String? = nil,
        check: (UIWindow, () async throws -> Set<String>, ChatMenuRequests) async throws -> Void
    ) async throws {
        let text = said ?? "Check with @Planner"
        let reactions = #""reactions":[{"emoji":"👍","count":2,"reacted_by_me":false}]"#
        let legacyQuote = surface == .thread ? #","blocks":[{"type":"reply","id":"m2","role":"assistant","text":"Older quote"}]"# : ""
        let savedMessage = #"{"seq":3,"role":"user","content":"\#(text)","created_at":"\#(at)",\#(reactions)\#(legacyQuote)}"#
        let speaker = said == nil ? #""speaker":"user","name":"You""# : #""speaker":"bot","bot_id":"thread","name":"Inspection""#
        let spoken = try String(decoding: JSONEncoder().encode(said ?? "Check with [@Planner](bot:planner)"), as: UTF8.self)
        let roomMessage = #"{"seq":3,"session_id":"thread","type":"room_message","at":"\#(at)","room_message":{\#(speaker),"text":\#(spoken)},\#(reactions)}"#
        let messageID = surface == .group ? "ethread:3" : "3"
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
        let (window, host) = try showInWindow(root, size: UIScreen.main.bounds.size)
        defer {
            window.isHidden = true
            AccessibilityAutomation.restore()
        }
        XCTAssertTrue(AccessibilityAutomation.turnOn())
        // A message is pressed once the thread has opened and a finger on it
        // lands on it.
        func onScreen() -> UITextView? {
            host.view.descendants(of: UITextView.self).first {
                $0.draws(partOf: text) && $0.bounds.width > 0 && Self.receivesTouches($0, in: window)
            }
        }
        let ready = await layoutSettles(host.view) { onScreen() != nil }
        XCTAssertTrue(ready)
        let message = try XCTUnwrap(onScreen())
        try await check(window, {
            let held = await SyntheticFinger.hold(Self.pressPoint(on: message, in: window), in: window)
            XCTAssertTrue(held)
            let lifted = await settles { window.containsAccessibilityElement("Copy") }
            XCTAssertTrue(lifted, "Pressing and holding the message lifts it with its actions")
            return Set(Self.offers.filter(window.containsAccessibilityElement))
        }, requests)
    }

    private static func receivesTouches(_ view: UIView, in window: UIWindow) -> Bool {
        window.hitTest(pressPoint(on: view, in: window), with: nil)?.isDescendant(of: view) == true
    }

    /// Where a finger presses a view: its middle, or the screen's middle
    /// when the view runs past the screen.
    private static func pressPoint(on view: UIView, in window: UIWindow) -> CGPoint {
        let frame = view.convert(view.bounds, to: window)
        return CGPoint(x: frame.midX, y: frame.height > window.bounds.height ? window.bounds.midY : frame.midY)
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
