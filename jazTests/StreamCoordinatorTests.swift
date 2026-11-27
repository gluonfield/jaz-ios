import UIKit
import XCTest
@testable import jaz

/// Sending through the real stream coordinator over a stubbed backend that
/// holds each send's stream, and on request each reload, until the test lets
/// it go.
@MainActor
final class StreamCoordinatorTests: XCTestCase {
    private struct TimedOut: Error {}

    private var transport: URLSession!
    private var connection: ConnectionStore!
    private var sessions: SessionStore!
    private var streams: StreamCoordinator!
    private var toasts: ToastStore!
    /// Each send's stream, waiting to be let go, in the order sent.
    private var openStreams: [CheckedContinuation<Void, Never>] = []
    private var holdsReloads = false
    /// Sends are refused rather than streamed.
    private var refusesSends = false
    private var uploads: [String] = []
    /// Photos never finish arriving, as over a link too slow for them.
    private var uploadsTimeOut = false
    /// Each upload waits here until the test lets it arrive.
    private var holdsUploads = false
    private var heldUploads: [CheckedContinuation<Void, Never>] = []
    private var sentAttachmentIDs: [String] = []
    private var storedAttachmentIDs: [String] = []
    private var storesAcceptedImages = true
    private var acceptedMessages: [String] = []
    private var sendFrames = "data: {\"type\":\"accepted\"}\n\ndata: {\"type\":\"done\"}\n\n"
    private var heldReloads: [CheckedContinuation<Void, Never>] = []
    private var heldCancels: [CheckedContinuation<Void, Never>] = []
    private var reloads: [String] = []
    /// Each fetch of a thread's own record.
    private var records: [String] = []
    /// The types of the events the first event stream carries; later
    /// streams stay open until the test ends.
    private var eventTypes: [String] = []
    private var heldEventStreams: [CheckedContinuation<Void, Never>] = []

    override func setUp() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubBackendURLProtocol.self]
        transport = URLSession(configuration: configuration)
        StubBackendURLProtocol.handler = { [unowned self] request in
            try await self.respond(to: request)
        }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "StreamCoordinatorTests.\(UUID().uuidString)"))
        connection = ConnectionStore(settings: BackendSettings(defaults: defaults), session: transport)
        let error = await connection.connect(rawURL: "https://\(UUID().uuidString.lowercased()).streams.invalid/#/connect?key=test-root")
        XCTAssertNil(error)
        sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
        toasts = ToastStore()
        streams = StreamCoordinator(connection: connection, sessionStore: sessions, toastStore: toasts)
    }

    override func tearDown() async throws {
        for waiting in openStreams + heldReloads + heldCancels + heldEventStreams + heldUploads {
            waiting.resume()
        }
        heldUploads = []
        heldEventStreams = []
        openStreams = []
        heldReloads = []
        heldCancels = []
        streams.clear()
        connection.signOut()
        transport.invalidateAndCancel()
        StubBackendURLProtocol.handler = nil
    }

    func testACancelledChatLoadCannotStartAnEventSubscription() async throws {
        holdsReloads = true
        let load = Task {
            await sessions.loadThread(id: "thread-1")
            streams.subscribeEvents(for: "thread-1", afterSeq: nil)
        }
        try await waitUntil { self.heldReloads.count == 1 }
        load.cancel()
        await load.value

        streams.disconnectEvents(for: "thread-1")
        XCTAssertEqual(streams.liveEventRevision(for: "thread-1"), 0,
                       "A cancelled chat load must leave no subscription to disconnect")
    }

    func testAMessageSentWhileTheLastIsStillSendingKeepsItsTurn() async throws {
        let first = streams.sendMessage(sessionID: "thread-1", text: "Check the press line", planRequested: false)
        try await waitUntil { self.openStreams.count == 1 }

        streams.sendMessage(sessionID: "thread-1", text: "And the paint shop", planRequested: false)
        openStreams.removeFirst().resume()
        try await waitUntil { self.openStreams.count == 1 }
        await first?.value

        XCTAssertEqual(streams.liveTurn(for: "thread-1")?.user, "And the paint shop", "The first send's ending leaves the second message in place")
        XCTAssertTrue(streams.isStreaming(sessionID: "thread-1"), "The second send is still under way")
        XCTAssertEqual(reloads, ["thread-1"], "The thread reloads, so the first message shows as stored")
    }

    /// As on desktop, a send that fails ends this device's part in the run:
    /// its turn stays only to show the error, and the next message sends.
    func testAFailedSendNoLongerHoldsTheThreadRunning() async throws {
        refusesSends = true
        let send = streams.sendMessage(sessionID: "thread-1", text: "Check the press line", planRequested: false)
        await send?.value

        XCTAssertEqual(streams.liveTurn(for: "thread-1")?.error, "Backend unavailable", "The failed turn stays to show the error the backend names")
        XCTAssertFalse(streams.isStreaming(sessionID: "thread-1"))
        let policy = ChatRunPolicy.current(sessionID: "thread-1", session: nil, detail: nil, streams: streams)
        XCTAssertFalse(policy.running)
        XCTAssertEqual(policy.messageDisposition, .send)
    }

    func testTwoImageUploadsStayVisibleWhenTheServerNeverAcknowledgesTheMessage() async throws {
        sendFrames = ""
        storedAttachmentIDs = ["unrelated-image"]
        let send = try sendTwoImages()
        try await waitUntil { self.openStreams.count == 1 }
        openStreams.removeFirst().resume()
        await send.value

        XCTAssertEqual(uploads, ["front.jpeg", "back.jpeg"])
        XCTAssertEqual(sentAttachmentIDs, ["image-1", "image-2"])
        let live = try XCTUnwrap(streams.liveTurn(for: "thread-1"))
        XCTAssertEqual(live.attachments.map(\.id), sentAttachmentIDs)
        XCTAssertEqual(live.error, "The server didn’t confirm this message.")
        XCTAssertEqual(try attachmentsShownInBotChat(for: live).map(\.id), sentAttachmentIDs)
        XCTAssertFalse(streams.isStreaming(sessionID: "thread-1"))
    }

    /// A photo goes to the thread when it is attached, so the send that
    /// follows carries the stored file instead of sending it again.
    func testASendReusesThePhotoUploadedWhenItWasAttached() async throws {
        let photo = attachPhoto()
        try await waitUntil {
            if case .uploaded? = self.sessions.uploads.transfer(for: photo.id)?.state { return true }
            return false
        }
        XCTAssertEqual(uploads, ["front.jpeg"], "The photo uploads before anything is sent")

        let send = try sendDraft()
        try await waitUntil { self.openStreams.count == 1 }
        openStreams.removeFirst().resume()
        await send.value

        XCTAssertEqual(sentAttachmentIDs, ["image-1"])
        XCTAssertEqual(uploads, ["front.jpeg"], "The send must not upload the photo a second time")
        XCTAssertNil(sessions.uploads.transfer(for: photo.id), "A sent photo's upload is let go")
    }

    /// A message sent while its photo is still on its way shows at once and
    /// is posted when the photo has arrived, by the upload already under way.
    func testASendWaitsForThePhotoStillUploading() async throws {
        holdsUploads = true
        attachPhoto()
        try await waitUntil { self.heldUploads.count == 1 }

        let send = try sendDraft()
        XCTAssertEqual(streams.liveTurn(for: "thread-1")?.attachments.map(\.uploading), [true])
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(openStreams.isEmpty, "The message is not posted before its photo is stored")

        heldUploads.removeFirst().resume()
        try await waitUntil { self.openStreams.count == 1 }
        openStreams.removeFirst().resume()
        await send.value

        XCTAssertEqual(sentAttachmentIDs, ["image-1"])
        XCTAssertEqual(heldUploads.count, 0, "The send waits on the one upload instead of starting another")
    }

    @discardableResult
    private func attachPhoto() -> AttachmentUpload {
        let photo = AttachmentUpload(name: "front.jpeg", mimeType: "image/jpeg", size: 3, data: Data([1, 2, 3]))
        sessions.uploads.attach(photo, to: "thread-1", sessionID: "thread-1")
        return photo
    }

    /// Sends what the composer holds, as its send button does.
    private func sendDraft() throws -> Task<Void, Never> {
        try XCTUnwrap(streams.sendMessage(
            sessionID: "thread-1", text: "Look", planRequested: false, attachments: sessions.uploads.take("thread-1")
        ))
    }

    /// Nothing of a photo that times out on its way is stored, so the
    /// message is never sent; it stays with its photos to say why.
    func testAnImageMessageWhoseUploadTimesOutStaysVisibleWithItsError() async throws {
        uploadsTimeOut = true
        try await sendTwoImages().value

        XCTAssertTrue(sentAttachmentIDs.isEmpty)
        let live = try XCTUnwrap(streams.liveTurn(for: "thread-1"))
        XCTAssertEqual(live.error, URLError(.timedOut).localizedDescription)
        XCTAssertEqual(try attachmentsShownInBotChat(for: live).count, 2)
        XCTAssertFalse(streams.isStreaming(sessionID: "thread-1"))
    }

    func testTwoImageUploadsReconcileWhenTheStoredMessageBeatsTheAcknowledgement() async throws {
        sendFrames = ""
        let send = try sendTwoImages()
        try await waitUntil { self.openStreams.count == 1 }
        storedAttachmentIDs = sentAttachmentIDs
        openStreams.removeFirst().resume()
        await send.value

        XCTAssertEqual(sentAttachmentIDs, ["image-1", "image-2"])
        XCTAssertNil(streams.liveTurn(for: "thread-1"))
        XCTAssertTrue(toasts.toasts.isEmpty)
        XCTAssertEqual(sessions.details["thread-1"]?.messages.last?.blocks.compactMap(\.id), sentAttachmentIDs)
    }

    func testFollowUpDoesNotCancelAdmissionForTheImageMessage() async throws {
        let imageSend = try sendTwoImages()
        try await waitUntil { self.openStreams.count == 1 }
        let followUp = streams.sendMessage(sessionID: "thread-1", text: "Look at the back first", planRequested: false)
        openStreams.removeFirst().resume()
        try await waitUntil { self.openStreams.count == 1 }
        await imageSend.value
        openStreams.removeFirst().resume()
        await followUp?.value

        XCTAssertEqual(acceptedMessages, ["", "Look at the back first"])
        XCTAssertEqual(storedAttachmentIDs, ["image-1", "image-2"])
    }

    func testImageMessageKeepsTheBackendAdmissionError() async throws {
        sendFrames = "data: {\"type\":\"error\",\"error\":\"The live agent rejected the message\"}\n\n"
        let send = try sendTwoImages()
        try await waitUntil { self.openStreams.count == 1 }
        openStreams.removeFirst().resume()
        await send.value

        XCTAssertEqual(streams.liveTurn(for: "thread-1")?.error, "The live agent rejected the message")
        XCTAssertEqual(streams.liveTurn(for: "thread-1")?.attachments.map(\.id), ["image-1", "image-2"])
    }

    func testAcceptedImageMessageStaysVisibleUntilItsTranscriptArrives() async throws {
        storesAcceptedImages = false
        let send = try sendTwoImages()
        try await waitUntil { self.openStreams.count == 1 }
        openStreams.removeFirst().resume()
        await send.value

        let live = try XCTUnwrap(streams.liveTurn(for: "thread-1"))
        XCTAssertEqual(live.attachments.map(\.id), sentAttachmentIDs)
        XCTAssertNil(live.error)
        XCTAssertFalse(live.isWorking)
        XCTAssertFalse(streams.isStreaming(sessionID: "thread-1"))

        storedAttachmentIDs = sentAttachmentIDs
        await sessions.loadThread(id: "thread-1", force: true)
        XCTAssertNil(streams.liveTurn(for: "thread-1"))
    }

    func testAConfirmedTranscriptClearsAnEarlierUnconfirmedError() async throws {
        sendFrames = ""
        let send = try sendTwoImages()
        try await waitUntil { self.openStreams.count == 1 }
        openStreams.removeFirst().resume()
        await send.value
        XCTAssertNotNil(streams.liveTurn(for: "thread-1")?.error)

        storedAttachmentIDs = sentAttachmentIDs
        await sessions.loadThread(id: "thread-1", force: true)
        XCTAssertNil(streams.liveTurn(for: "thread-1"))
    }

    func testClearingWhileAnUnconfirmedSendReloadsSuppressesItsError() async throws {
        refusesSends = true
        holdsReloads = true
        let send = try sendTwoImages()
        try await waitUntil { self.heldReloads.count == 1 }

        streams.clear()
        heldReloads.removeFirst().resume()
        await send.value

        XCTAssertTrue(toasts.toasts.isEmpty)
        XCTAssertNil(streams.liveTurn(for: "thread-1"))
        XCTAssertNil(sessions.detailErrors["thread-1"])
    }

    func testFollowUpDoesNotWaitForTheFailedSendToReload() async throws {
        sendFrames = ""
        holdsReloads = true
        let imageSend = try sendTwoImages()
        try await waitUntil { self.openStreams.count == 1 }
        let next = streams.sendMessage(sessionID: "thread-1", text: "Follow-up", planRequested: false)
        openStreams.removeFirst().resume()
        try await waitUntil { self.heldReloads.count == 1 && self.openStreams.count == 1 }

        holdsReloads = false
        heldReloads.removeFirst().resume()
        await imageSend.value
        XCTAssertEqual(toasts.toasts.map(\.message), ["The server didn’t confirm this message."])

        sendFrames = "data: {\"type\":\"accepted\"}\n\n"
        openStreams.removeFirst().resume()
        await next?.value
        XCTAssertEqual(acceptedMessages, ["Follow-up"])
    }

    /// The photos the bot chat draws for a send it has no stored copy of.
    private func attachmentsShownInBotChat(for live: LiveTurn) throws -> [MessageAttachmentItem] {
        let detail = try XCTUnwrap(sessions.details["thread-1"])
        let chat = BotChatBuilder.build(messages: detail.messages, events: detail.events, live: live)
        guard case let .user(_, attachments) = chat.entries.first(where: { $0.localSentAt == live.at })?.content else {
            XCTFail("The bot chat must still show a send it has no stored copy of")
            return []
        }
        return attachments
    }

    private func sendTwoImages() throws -> Task<Void, Never> {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).jpegData(withCompressionQuality: 0.8) { _ in }
        let attachments = ["front.jpeg", "back.jpeg"].map {
            AttachmentUpload(name: $0, mimeType: "image/jpeg", size: image.count, data: image)
        }
        return try XCTUnwrap(streams.sendMessage(sessionID: "thread-1", text: "", planRequested: false, attachments: attachments))
    }

    /// The open thread draws a failed turn's error in its transcript, so a
    /// toast over it would show the same error twice.
    func testAFailedSendToastsOnlyWhileItsThreadIsOffScreen() async throws {
        refusesSends = true
        streams.subscribeEvents(for: "thread-1", afterSeq: nil)
        await streams.sendMessage(sessionID: "thread-1", text: "Check the press line", planRequested: false)?.value
        XCTAssertEqual(streams.liveTurn(for: "thread-1")?.error, "Backend unavailable")
        XCTAssertTrue(toasts.toasts.isEmpty, "The thread on screen shows its own error")

        await streams.sendMessage(sessionID: "thread-2", text: "And the paint shop", planRequested: false)?.value
        XCTAssertEqual(toasts.toasts.map(\.message), ["Backend unavailable"], "A thread off screen has nowhere else to say so")
    }

    func testAMessageSentWhileTheLastSendReloadsKeepsItsTurn() async throws {
        holdsReloads = true
        let first = streams.sendMessage(sessionID: "thread-1", text: "Is the press line done?", planRequested: false)
        try await waitUntil { self.openStreams.count == 1 }
        openStreams.removeFirst().resume()
        try await waitUntil { self.heldReloads.count == 1 }

        streams.sendMessage(sessionID: "thread-1", text: "Thanks", planRequested: false)
        try await waitUntil { self.openStreams.count == 1 }
        holdsReloads = false
        heldReloads.removeFirst().resume()
        await first?.value

        XCTAssertEqual(streams.liveTurn(for: "thread-1")?.user, "Thanks", "The finished send's reload leaves the newer message in place")
        XCTAssertTrue(streams.isStreaming(sessionID: "thread-1"))
    }

    func testASendInAnotherThreadLeavesItsSendAlone() async throws {
        let first = streams.sendMessage(sessionID: "thread-1", text: "Check the press line", planRequested: false)
        try await waitUntil { self.openStreams.count == 1 }

        streams.sendMessage(sessionID: "thread-2", text: "Book the delivery", planRequested: false)
        try await waitUntil { self.openStreams.count == 2 }
        XCTAssertTrue(streams.isStreaming(sessionID: "thread-1"), "Another thread must not cancel this send")
        openStreams.removeFirst().resume()
        await first?.value

        XCTAssertTrue(streams.isStreaming(sessionID: "thread-2"), "The other thread's send is still under way")
        XCTAssertEqual(streams.liveTurn(for: "thread-2")?.user, "Book the delivery")
        XCTAssertNil(streams.liveTurn(for: "thread-1"), "The first thread settles on its stored messages")
    }

    func testAMessageSentWhileAStopIsUnderWayFinishesItsSend() async throws {
        streams.sendMessage(sessionID: "thread-1", text: "Check the press line", planRequested: false)
        try await waitUntil { self.openStreams.count == 1 }
        let stopping = Task {
            await streams.cancel(sessionID: "thread-1")
        }
        try await waitUntil { self.heldCancels.count == 1 }

        let next = streams.sendMessage(sessionID: "thread-1", text: "Only the paint shop", planRequested: false)
        try await waitUntil { self.openStreams.count == 2 }
        heldCancels.removeFirst().resume()
        await stopping.value
        XCTAssertEqual(streams.liveTurn(for: "thread-1")?.user, "Only the paint shop", "The stop clears only the turn it stopped")
        openStreams.removeLast().resume()
        await next?.value

        XCTAssertFalse(streams.isStreaming(sessionID: "thread-1"), "Once its stream ends, the send is over")
    }

    /// A run reports usage many times a minute, each as a "session" event.
    /// Those refresh the thread's record alone, one fetch at a time, and
    /// never reload its transcript.
    func testUsageReportsDuringARunRefreshOnlyTheThreadsRecord() async throws {
        eventTypes = Array(repeating: "session", count: 5)
        await sessions.loadThread(id: "thread-1")
        streams.subscribeEvents(for: "thread-1", afterSeq: nil)
        try await waitUntil { self.heldEventStreams.count == 1 && self.records.count == 2 }
        try await waitUntil { self.sessions.details["thread-1"]?.session.usage?.totalTokens == 2000 }

        XCTAssertEqual(records.count, 2, "One fetch, and one more for the reports that arrived during it")
        XCTAssertEqual(reloads.count, 2, "The transcript loads only to open the thread and when its event stream reconnects")
    }

    /// A switched agent brings its own modes and plan, which load with the
    /// thread, so the switch reloads it.
    func testASwitchedAgentReloadsTheThread() async throws {
        eventTypes = ["agent_switch", "session"]
        await sessions.loadThread(id: "thread-1")
        streams.subscribeEvents(for: "thread-1", afterSeq: nil)
        try await waitUntil { self.heldEventStreams.count == 1 && self.records.count == 1 }
        XCTAssertEqual(reloads.count, 3, "Opening, the switch and the reconnecting event stream each load the thread")
    }

    private func waitUntil(_ condition: @escaping () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !condition() {
            guard ContinuousClock.now < deadline else {
                throw TimedOut()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func respond(to request: URLRequest) async throws -> (Int, Data) {
        let parts = (request.url?.path ?? "").split(separator: "/").map(String.init)
        if request.httpMethod == "GET", parts.count == 3 {
            records.append(parts[2])
            // The record crosses the relay while further reports arrive.
            try await Task.sleep(for: .milliseconds(300))
            return (200, Data(Self.session(parts[2], totalTokens: records.count * 1000).utf8))
        }
        switch (request.httpMethod ?? "GET", parts.count == 4 ? parts[3] : "") {
        case ("GET", "events"):
            guard !eventTypes.isEmpty else {
                await withCheckedContinuation { stream in
                    heldEventStreams.append(stream)
                }
                return (200, Data())
            }
            let body = eventTypes.map { type in
                #"data: {"session_id":"\#(parts[2])","type":"\#(type)","at":"2026-10-19T09:00:01Z"}"# + "\n\n"
            }.joined()
            eventTypes = []
            return (200, Data(body.utf8))
        case ("POST", "attachments"):
            if uploadsTimeOut {
                throw URLError(.timedOut)
            }
            if holdsUploads {
                await withCheckedContinuation { upload in
                    heldUploads.append(upload)
                }
            }
            let body = String(decoding: try request.bodyData(), as: UTF8.self)
            let name = try XCTUnwrap(["front.jpeg", "back.jpeg"].first { body.contains("filename=\"\($0)\"") })
            uploads.append(name)
            return (200, Data(#"{"id":"image-\#(uploads.count)","name":"\#(name)","mime_type":"image/jpeg"}"#.utf8))
        case ("POST", "messages:stream"):
            if refusesSends {
                return (503, Data(#"{"error":"Backend unavailable"}"#.utf8))
            }
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: request.bodyData()) as? [String: Any])
            let attachmentIDs = payload["attachment_ids"] as? [String] ?? []
            sentAttachmentIDs = attachmentIDs
            await withCheckedContinuation { stream in
                openStreams.append(stream)
            }
            try Task.checkCancellation()
            if sendFrames.contains("\"accepted\"") {
                acceptedMessages.append(try XCTUnwrap(payload["message"] as? String))
                if storesAcceptedImages, !attachmentIDs.isEmpty { storedAttachmentIDs = attachmentIDs }
            }
            return (200, Data(sendFrames.utf8))
        case ("POST", "cancel"):
            await withCheckedContinuation { cancel in
                heldCancels.append(cancel)
            }
            return (200, Data(#"{"ok":true}"#.utf8))
        case ("GET", "messages"):
            reloads.append(parts[2])
            if holdsReloads {
                await withCheckedContinuation { reload in
                    heldReloads.append(reload)
                }
            }
            return (200, Data(Self.thread(parts[2], attachmentIDs: storedAttachmentIDs).utf8))
        default:
            return (200, Data(#"{"sessions":[]}"#.utf8))
        }
    }

    private static func thread(_ id: String, attachmentIDs: [String]) -> String {
        let blocks = attachmentIDs.map { #"{"type":"attachment","id":"\#($0)","mime_type":"image/jpeg"}"# }.joined(separator: ",")
        let message = attachmentIDs.isEmpty ? "" : #"{"seq":1,"role":"user","content":"","blocks":[\#(blocks)],"created_at":"2026-11-27T12:19:30Z"}"#
        return #"{"session":\#(session(id, totalTokens: 0)),"messages":[\#(message)],"events":[]}"#
    }

    private static func session(_ id: String, totalTokens: Int) -> String {
        #"{"id":"\#(id)","slug":"\#(id)","title":"Press line","status":"running","runtime":"acp","usage":{"total_tokens":\#(totalTokens)},"created_at":"2026-10-19T09:00:00Z","updated_at":"2026-10-19T09:00:00Z","last_attention_at":"2026-10-19T09:00:00Z"}"#
    }
}
