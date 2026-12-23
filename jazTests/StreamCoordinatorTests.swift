import SwiftUI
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
    private var hasRejectedPlan = false
    private var deliveryActions: [[String: String]] = []
    private var uploads: [String] = []
    /// Photos never finish arriving, as over a link too slow for them.
    private var uploadsTimeOut = false
    /// Each upload waits here until the test lets it arrive.
    private var holdsUploads = false
    private var heldUploads: [CheckedContinuation<Void, Never>] = []
    private var sentAttachmentIDs: [String] = []
    private var storedAttachmentIDs: [String] = []
    private var storesAcceptedImages = true
    /// The words each thread has stored, in the order it took them.
    private var storedTexts: [String: [String]] = [:]
    /// The thread records a message as it takes it; off, its copy arrives late.
    private var storesAcceptedTexts = true
    /// Reloads fail, as over a dropped connection.
    private var failsReloads = false
    /// The queue takes no prompt.
    private var queuesSends = false
    private var queuedPrompts: [String] = []
    private var requestIDs: [String] = []
    private var acceptedMessages: [String] = []
    private var admissionError: String?
    private var heldReloads: [CheckedContinuation<Void, Never>] = []
    private var holdSessionList = false
    private var heldSessionList: CheckedContinuation<Void, Never>?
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
        heldSessionList?.resume()
        heldSessionList = nil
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
        _ = await first.value

        XCTAssertEqual(streams.sends(for: "thread-1").map(\.user), ["And the paint shop"], "The first send's ending leaves the second message in place, and the first shows as stored")
        XCTAssertTrue(streams.isStreaming(sessionID: "thread-1"), "The second send is still under way")
        XCTAssertEqual(reloads, ["thread-1"], "The thread reloads, so the first message shows as stored")
    }

    func testSendDuringListRefreshGetsItsOwnTranscriptRead() async throws {
        holdSessionList = true
        let first = streams.sendMessage(sessionID: "thread-1", text: "First", planRequested: false)
        try await waitUntil { self.openStreams.count == 1 }
        openStreams.removeFirst().resume()
        try await waitUntil { self.heldSessionList != nil }

        let second = streams.sendMessage(sessionID: "thread-1", text: "Second", planRequested: false)
        try await waitUntil { self.openStreams.count == 1 }
        openStreams.removeFirst().resume()
        try await waitUntil { self.sessions.details["thread-1"]?.messages.count == 2 }
        heldSessionList?.resume()
        heldSessionList = nil
        _ = await first.value
        _ = await second.value
        XCTAssertTrue(streams.sends(for: "thread-1").isEmpty)
    }

    /// As on desktop, a send that fails ends this device's part in the run:
    /// its turn stays only to show the error, and the next message sends.
    func testAFailedSendNoLongerHoldsTheThreadRunning() async throws {
        refusesSends = true
        let send = streams.sendMessage(sessionID: "thread-1", text: "Check the press line", planRequested: false)
        _ = await send.value

        XCTAssertEqual(streams.liveTurn(for: "thread-1")?.error, "Backend unavailable", "The failed turn stays to show the error the backend names")
        XCTAssertFalse(streams.isStreaming(sessionID: "thread-1"))
        let policy = ChatRunPolicy.current(sessionID: "thread-1", session: nil, detail: nil, streams: streams)
        XCTAssertFalse(policy.running)
    }

    func testTwoImageUploadsStayVisibleWhenTheServerNeverAcknowledgesTheMessage() async throws {
        admissionError = "The server didn’t confirm this message."
        storedAttachmentIDs = ["unrelated-image"]
        let send = sendTwoImages()
        try await waitUntil { self.openStreams.count == 1 }
        openStreams.removeFirst().resume()
        _ = await send.value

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

        let send = sendDraft()
        try await waitUntil { self.openStreams.count == 1 }
        openStreams.removeFirst().resume()
        _ = await send.value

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

        let send = sendDraft()
        XCTAssertEqual(streams.liveTurn(for: "thread-1")?.attachments.map(\.uploading), [true])
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(openStreams.isEmpty, "The message is not posted before its photo is stored")

        heldUploads.removeFirst().resume()
        try await waitUntil { self.openStreams.count == 1 }
        openStreams.removeFirst().resume()
        _ = await send.value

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
    private func sendDraft() -> Task<String?, Never> {
        streams.sendMessage(
            sessionID: "thread-1", text: "Look", planRequested: false, attachments: sessions.uploads.take("thread-1")
        )
    }

    /// Nothing of a photo that times out on its way is stored, so the
    /// message is never sent; it stays with its photos to say why.
    func testAnImageMessageWhoseUploadTimesOutStaysVisibleWithItsError() async throws {
        uploadsTimeOut = true
        _ = await sendTwoImages().value

        XCTAssertTrue(sentAttachmentIDs.isEmpty)
        let live = try XCTUnwrap(streams.liveTurn(for: "thread-1"))
        XCTAssertEqual(live.error, URLError(.timedOut).localizedDescription)
        XCTAssertEqual(try attachmentsShownInBotChat(for: live).count, 2)
        XCTAssertFalse(streams.isStreaming(sessionID: "thread-1"))
    }

    func testTwoImageUploadsReconcileWhenTheStoredMessageBeatsTheAcknowledgement() async throws {
        admissionError = "The server didn’t confirm this message."
        let send = sendTwoImages()
        try await waitUntil { self.openStreams.count == 1 }
        storedAttachmentIDs = sentAttachmentIDs
        openStreams.removeFirst().resume()
        _ = await send.value

        XCTAssertEqual(sentAttachmentIDs, ["image-1", "image-2"])
        XCTAssertNil(streams.liveTurn(for: "thread-1"))
        XCTAssertTrue(toasts.toasts.isEmpty)
        XCTAssertEqual(sessions.details["thread-1"]?.messages.last?.blocks.compactMap(\.id), sentAttachmentIDs)
    }

    func testFollowUpDoesNotCancelAdmissionForTheImageMessage() async throws {
        let imageSend = sendTwoImages()
        try await waitUntil { self.openStreams.count == 1 }
        let followUp = streams.sendMessage(sessionID: "thread-1", text: "Look at the back first", planRequested: false)
        openStreams.removeFirst().resume()
        try await waitUntil { self.openStreams.count == 1 }
        _ = await imageSend.value
        openStreams.removeFirst().resume()
        _ = await followUp.value

        XCTAssertEqual(acceptedMessages, ["", "Look at the back first"])
        XCTAssertEqual(storedAttachmentIDs, ["image-1", "image-2"])
    }

    func testImageMessageKeepsTheBackendAdmissionError() async throws {
        admissionError = "The live agent rejected the message"
        let send = sendTwoImages()
        try await waitUntil { self.openStreams.count == 1 }
        openStreams.removeFirst().resume()
        _ = await send.value

        XCTAssertEqual(streams.liveTurn(for: "thread-1")?.error, "The live agent rejected the message")
        XCTAssertEqual(streams.liveTurn(for: "thread-1")?.attachments.map(\.id), ["image-1", "image-2"])
    }

    func testAcceptedImageMessageStaysVisibleUntilItsTranscriptArrives() async throws {
        storesAcceptedImages = false
        let send = sendTwoImages()
        try await waitUntil { self.openStreams.count == 1 }
        openStreams.removeFirst().resume()
        _ = await send.value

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
        admissionError = "The server didn’t confirm this message."
        let send = sendTwoImages()
        try await waitUntil { self.openStreams.count == 1 }
        openStreams.removeFirst().resume()
        _ = await send.value
        XCTAssertNotNil(streams.liveTurn(for: "thread-1")?.error)

        storedAttachmentIDs = sentAttachmentIDs
        await sessions.loadThread(id: "thread-1", force: true)
        XCTAssertNil(streams.liveTurn(for: "thread-1"))
    }

    func testClearingWhileAnUnconfirmedSendReloadsSuppressesItsError() async throws {
        refusesSends = true
        holdsReloads = true
        let send = sendTwoImages()
        try await waitUntil { self.heldReloads.count == 1 }

        streams.clear()
        heldReloads.removeFirst().resume()
        _ = await send.value

        XCTAssertTrue(toasts.toasts.isEmpty)
        XCTAssertNil(streams.liveTurn(for: "thread-1"))
        XCTAssertNil(sessions.detailErrors["thread-1"])
    }

    func testFollowUpDoesNotWaitForTheFailedSendToReload() async throws {
        admissionError = "The server didn’t confirm this message."
        holdsReloads = true
        let imageSend = sendTwoImages()
        try await waitUntil { self.openStreams.count == 1 }
        let next = streams.sendMessage(sessionID: "thread-1", text: "Follow-up", planRequested: false)
        openStreams.removeFirst().resume()
        try await waitUntil { self.heldReloads.count == 1 && self.openStreams.count == 1 }

        holdsReloads = false
        heldReloads.removeFirst().resume()
        _ = await imageSend.value
        XCTAssertEqual(toasts.toasts.map(\.message), ["The server didn’t confirm this message."])

        admissionError = nil
        openStreams.removeFirst().resume()
        _ = await next.value
        XCTAssertEqual(acceptedMessages, ["Follow-up"])
    }

    // MARK: A sent message never leaves the screen unaccounted for

    /// Whether the person can see the message: on its way, or stored.
    private func shows(_ text: String, in sessionID: String = "thread-1") -> Bool {
        streams.sends(for: sessionID).contains { $0.user == text } ||
            sessions.details[sessionID]?.messages.contains { $0.content == text } == true
    }

    /// The reported race: the thread was already being read when the message
    /// was sent, and that read came back without it. The send used to wait
    /// on that same read and then let the message go, so it vanished until a
    /// later read brought its stored copy.
    func testAReadOfTheThreadBegunBeforeTheMessageWasStoredCannotTakeItOffScreen() async throws {
        eventTypes = ["agent_switch"]
        holdsReloads = true
        streams.subscribeEvents(for: "thread-1", afterSeq: nil)
        try await waitUntil { self.heldReloads.count == 1 }

        let send = streams.sendMessage(sessionID: "thread-1", text: "Check the press line", planRequested: false)
        try await waitUntil { self.openStreams.count == 1 }
        openStreams.removeFirst().resume()
        // The send is over and waits on the thread, which is still being read.
        try await waitUntil { !self.streams.isStreaming(sessionID: "thread-1") }
        XCTAssertEqual(acceptedMessages, ["Check the press line"])
        XCTAssertEqual(heldReloads.count, 1)

        // The read that began before the message was stored answers, and a
        // read begun after the send follows it.
        heldReloads.removeFirst().resume()
        try await waitUntil { self.heldReloads.count == 1 }
        XCTAssertEqual(sessions.details["thread-1"]?.messages.map(\.content), [], "The stale read holds no copy")
        XCTAssertEqual(streams.sends(for: "thread-1").map(\.user), ["Check the press line"], "So the message stays as sent")

        holdsReloads = false
        heldReloads.removeFirst().resume()
        _ = await send.value
        XCTAssertEqual(sessions.details["thread-1"]?.messages.map(\.content), ["Check the press line"])
        XCTAssertTrue(streams.sends(for: "thread-1").isEmpty, "Its stored copy has taken its place")
        XCTAssertEqual(streams.sentIdentities(for: "thread-1").count, 1, "As the same row")
    }

    /// A message the server took stays until the thread's stored messages
    /// hold it, however long that takes: a bot busy with another turn
    /// records it only when that turn is over.
    func testAnAcceptedMessageStaysUntilItsStoredCopyLoads() async throws {
        storesAcceptedTexts = false
        let send = streams.sendMessage(sessionID: "thread-1", text: "Check the press line", planRequested: false)
        try await waitUntil { self.openStreams.count == 1 }
        XCTAssertEqual(streams.sends(for: "thread-1").map(\.delivery), [.sending], "On its way until the server takes it")
        openStreams.removeFirst().resume()
        _ = await send.value

        let waiting = try XCTUnwrap(streams.sends(for: "thread-1").first)
        XCTAssertEqual(waiting.user, "Check the press line", "The send is over and the thread has no copy, so the message stays")
        XCTAssertEqual(waiting.delivery, .accepted)
        XCTAssertNil(SentMessageDelivery(.device(waiting.sendID), waiting.delivery), "A message the server took carries no mark")
        XCTAssertFalse(streams.isStreaming(sessionID: "thread-1"))

        storedTexts["thread-1"] = ["Check the press line"]
        await sessions.loadThread(id: "thread-1", force: true)
        XCTAssertTrue(streams.sends(for: "thread-1").isEmpty)
        XCTAssertEqual(streams.sentIdentities(for: "thread-1"), [2: waiting.sendID], "The stored message stays the row that was sent")
    }

    /// The connection drops after the server took the message: the send is
    /// over and the thread cannot be read. The message stays.
    func testAMessageStaysWhenTheThreadCannotBeReadAfterItsSend() async throws {
        failsReloads = true
        let send = streams.sendMessage(sessionID: "thread-1", text: "Check the press line", planRequested: false)
        try await waitUntil { self.openStreams.count == 1 }
        openStreams.removeFirst().resume()
        _ = await send.value

        XCTAssertEqual(streams.sends(for: "thread-1").map(\.user), ["Check the press line"])
        XCTAssertEqual(streams.sends(for: "thread-1").map(\.delivery), [.accepted])

        failsReloads = false
        await sessions.loadThread(id: "thread-1", force: true)
        XCTAssertTrue(streams.sends(for: "thread-1").isEmpty)
        XCTAssertTrue(shows("Check the press line"))
    }

    /// A second message used to take the first one's place on screen, so
    /// the first was gone until the thread reloaded.
    func testASecondMessageLeavesTheFirstOnScreen() async throws {
        streams.sendMessage(sessionID: "thread-1", text: "Check the press line", planRequested: false)
        try await waitUntil { self.openStreams.count == 1 }
        streams.sendMessage(sessionID: "thread-1", text: "And the paint shop", planRequested: false)

        XCTAssertEqual(streams.sends(for: "thread-1").map(\.user), ["Check the press line", "And the paint shop"])
        XCTAssertEqual(streams.liveTurn(for: "thread-1")?.user, "And the paint shop")
    }

    /// Two sends of the same words: the one stored copy is the first's, and
    /// the second stays until its own arrives.
    func testTheSameWordsSentTwiceEachWaitForTheirOwnCopy() async throws {
        storesAcceptedTexts = false
        let first = streams.sendMessage(sessionID: "thread-1", text: "Again", planRequested: false)
        try await waitUntil { self.openStreams.count == 1 }
        openStreams.removeFirst().resume()
        _ = await first.value
        let second = streams.sendMessage(sessionID: "thread-1", text: "Again", planRequested: false)
        try await waitUntil { self.openStreams.count == 1 }
        openStreams.removeFirst().resume()
        _ = await second.value
        XCTAssertEqual(streams.sends(for: "thread-1").count, 2)

        storedTexts["thread-1"] = ["Again"]
        await sessions.loadThread(id: "thread-1", force: true)
        XCTAssertEqual(streams.sends(for: "thread-1").count, 1, "One copy accounts for one message")

        storedTexts["thread-1"] = ["Again", "Again"]
        await sessions.loadThread(id: "thread-1", force: true)
        XCTAssertTrue(streams.sends(for: "thread-1").isEmpty)
    }

    func testStopDoesNotLeaveARetryBubbleForAMessageAlreadyInHistory() async throws {
        streams.sendMessage(sessionID: "thread-1", text: "Already recorded", planRequested: false)
        try await waitUntil { self.openStreams.count == 1 }
        let sendID = try XCTUnwrap(streams.sends(for: "thread-1").first?.sendID)
        storedTexts["thread-1"] = ["Already recorded"]
        await sessions.loadThread(id: "thread-1")
        let stopping = Task { await streams.cancel(sessionID: "thread-1") }
        try await waitUntil { self.heldCancels.count == 1 }
        heldCancels.removeFirst().resume()
        await stopping.value
        XCTAssertTrue(streams.sends(for: "thread-1").isEmpty)
        XCTAssertEqual(Array(streams.sentIdentities(for: "thread-1").values), [sendID])
    }

    /// Stop used to drop the message outright. One the server had not taken
    /// stays, marked not sent, and Retry sends it.
    func testAMessageStoppedBeforeTheServerTookItStaysToBeSentAgain() async throws {
        streams.sendMessage(sessionID: "thread-1", text: "Check the press line", planRequested: false)
        try await waitUntil { self.openStreams.count == 1 }
        let stopping = Task {
            await streams.cancel(sessionID: "thread-1")
        }
        try await waitUntil { self.heldCancels.count == 1 }
        heldCancels.removeFirst().resume()
        await stopping.value

        let stopped = try XCTUnwrap(streams.sends(for: "thread-1").first)
        XCTAssertEqual(stopped.delivery, .failed("Stopped before it was sent."))
        XCTAssertEqual(SentMessageDelivery(.device(stopped.sendID), stopped.delivery)?.state, .failed("Stopped before it was sent."))
        XCTAssertFalse(streams.isStreaming(sessionID: "thread-1"))

        streams.retry(sessionID: "thread-1", sendID: stopped.sendID)
        XCTAssertEqual(streams.sends(for: "thread-1").map(\.delivery), [.sending])
        try await waitUntil { self.openStreams.count == 2 }
        openStreams.removeLast().resume()
        try await waitUntil { self.streams.sends(for: "thread-1").isEmpty }
        XCTAssertEqual(acceptedMessages, ["Check the press line"])
        XCTAssertTrue(shows("Check the press line"))
    }

    func testStoppedAttemptFinishingItsReloadCannotEndARetryWithTheSameID() async throws {
        holdsReloads = true
        refusesSends = true
        let first = streams.sendMessage(sessionID: "thread-1", text: "Try again", planRequested: false)
        try await waitUntil { self.heldReloads.count == 1 }
        let id = try XCTUnwrap(streams.liveTurn(for: "thread-1")?.sendID)
        let stop = Task { await streams.cancel(sessionID: "thread-1") }
        try await waitUntil { self.heldCancels.count == 1 }

        refusesSends = false
        streams.retry(sessionID: "thread-1", sendID: id)
        try await waitUntil { self.openStreams.count == 1 }
        holdsReloads = false
        heldReloads.removeFirst().resume()
        _ = await first.value
        XCTAssertEqual(streams.liveTurn(for: "thread-1")?.delivery, .sending)
        XCTAssertTrue(streams.isStreaming(sessionID: "thread-1"))

        heldCancels.removeFirst().resume()
        await stop.value
        openStreams.removeFirst().resume()
        try await waitUntil { self.streams.sends(for: "thread-1").isEmpty }
        XCTAssertEqual(requestIDs, [id.uuidString, id.uuidString])
    }

    func testServerOwnedFailureMutatesTheOriginalRequestWithoutSubmittingAnotherTurn() async throws {
        hasRejectedPlan = true
        let window = try await showThread()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            AccessibilityAutomation.restore()
        }

        let retried = await window.activate("Retry")
        XCTAssertTrue(retried)
        // The agent rejects Plan again. The same request can now be deleted.
        try await waitUntil { self.reloads.count == 2 }
        let deleted = await window.activate("Delete")
        XCTAssertTrue(deleted)
        try await waitUntil { self.sessions.details["thread-1"]?.outbox == nil }
        XCTAssertEqual(deliveryActions, [
            ["op": "retry", "client_request_id": "plan"],
            ["op": "discard", "client_request_id": "plan"],
        ])
        XCTAssertTrue(requestIDs.isEmpty)
    }

    func testAMessageTheServerRefusesCanBeSentAgainOrDeleted() async throws {
        refusesSends = true
        streams.subscribeEvents(for: "thread-1", afterSeq: nil)
        _ = await streams.sendMessage(sessionID: "thread-1", text: "Check the press line", planRequested: false).value
        _ = await streams.sendMessage(sessionID: "thread-1", text: "And the paint shop", planRequested: false).value
        let refused = streams.sends(for: "thread-1")
        XCTAssertEqual(refused.map(\.delivery), [.failed("Backend unavailable"), .failed("Backend unavailable")], "Both stay, each saying why")

        streams.discard(sessionID: "thread-1", sendID: refused[1].sendID)
        XCTAssertEqual(streams.sends(for: "thread-1").map(\.user), ["Check the press line"])

        refusesSends = false
        streams.retry(sessionID: "thread-1", sendID: refused[0].sendID)
        try await waitUntil { self.openStreams.count == 1 }
        openStreams.removeFirst().resume()
        try await waitUntil { self.streams.sends(for: "thread-1").isEmpty }
        XCTAssertEqual(acceptedMessages, ["Check the press line"])
    }

    func testAPromptTheQueueRefusesStaysInTheChatToBeSentAgain() async throws {
        await sessions.loadThread(id: "thread-1")
        refusesSends = true
        queuesSends = true
        attachPhoto()
        let error = await streams.sendMessage(
            sessionID: "thread-1", text: "Then the paint shop", planRequested: false,
            attachments: sessions.uploads.take("thread-1"), route: .queue
        ).value

        XCTAssertEqual(error, "Backend unavailable")
        let kept = try XCTUnwrap(streams.sends(for: "thread-1").first)
        XCTAssertEqual(kept.user, "Then the paint shop")
        XCTAssertEqual(kept.delivery, .failed("Backend unavailable"))

        refusesSends = false
        streams.retry(sessionID: "thread-1", sendID: kept.sendID)
        XCTAssertTrue(streams.sends(for: "thread-1").isEmpty)
        try await waitUntil { self.streams.trackedSends(for: "thread-1").isEmpty }
        XCTAssertEqual(requestIDs, [kept.sendID.uuidString, kept.sendID.uuidString])
        XCTAssertEqual(uploads, ["front.jpeg"], "Retry must reuse the original server attachment ID")
        XCTAssertEqual(sessions.queuedMessages(for: "thread-1").first?.attachmentIDs, kept.attachments.map(\.id))
        XCTAssertEqual(sessions.queuedMessages(for: "thread-1").map(\.text), ["Then the paint shop"], "The queue shows it from here")
    }

    private func showThread() async throws -> UIWindow {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "StreamCoordinatorTests.view.\(UUID().uuidString)"))
        let (window, host) = try showInWindow(
            NavigationStack {
                chatView(sessionID: "thread-1", connection: connection, sessions: sessions, streams: streams, toasts: toasts, defaults: defaults)
            },
            size: CGSize(width: 402, height: 874)
        )
        window.overrideUserInterfaceStyle = .light
        let ready = await layoutSettles(host.view) {
            self.sessions.details["thread-1"] != nil
        }
        XCTAssertTrue(ready)
        return window
    }

    /// The thread draws every message sent: one on its way with a small
    /// clock beside it, one the server refused with why, Retry and Delete.
    func testTheThreadMarksAMessageOnItsWayAndOneNotSent() async throws {
        storedTexts["thread-1"] = ["Morning"]
        let window = try await showThread()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        refusesSends = true
        _ = await streams.sendMessage(sessionID: "thread-1", text: "Check the press line", planRequested: false).value
        refusesSends = false
        streams.sendMessage(sessionID: "thread-1", text: "And the paint shop", planRequested: false)
        try await waitUntil { self.openStreams.count == 1 }
        // The clock waits 400 ms, so a send the server takes at once shows none.
        try await Task.sleep(for: .milliseconds(1_000))

        let words = try recognizedText(in: window)
        for expected in ["Morning", "Check the press line", "And the paint shop", "Not sent", "Backend unavailable", "Retry", "Delete"] {
            XCTAssertTrue(words.contains(expected), "\(expected) is missing from: \(words)")
        }
        attachPicture(of: window, named: "Thread sending and not sent, light")
        window.overrideUserInterfaceStyle = .dark
        try await Task.sleep(for: .milliseconds(400))
        attachPicture(of: window, named: "Thread sending and not sent, dark")
    }

    /// Two reads of a thread can answer out of order. The older one used to
    /// be shown last, rolling the thread back to before the message.
    func testAnOlderReadOfTheThreadCannotReplaceANewerOne() async throws {
        holdsReloads = true
        let older = Task {
            await sessions.loadThread(id: "thread-1", force: true)
        }
        try await waitUntil { self.heldReloads.count == 1 }
        storedTexts["thread-1"] = ["Check the press line"]
        let newer = Task {
            await sessions.loadThread(id: "thread-1", force: true)
        }
        try await waitUntil { self.heldReloads.count == 2 }

        heldReloads.removeLast().resume()
        _ = await newer.value
        XCTAssertEqual(sessions.details["thread-1"]?.messages.map(\.content), ["Check the press line"])

        heldReloads.removeLast().resume()
        _ = await older.value
        XCTAssertEqual(sessions.details["thread-1"]?.messages.map(\.content), ["Check the press line"], "The read from before the message answered last and is not shown")
    }

    /// The photos the bot chat draws for a send it has no stored copy of.
    private func attachmentsShownInBotChat(for live: LiveTurn) throws -> [MessageAttachmentItem] {
        let detail = try XCTUnwrap(sessions.details["thread-1"])
        let chat = BotChatBuilder.build(messages: detail.messages, events: detail.events, sends: [live])
        guard case let .user(_, attachments) = chat.entries.first(where: { $0.id == BotChatBuilder.sentEntryID(live.sendID) })?.content else {
            XCTFail("The bot chat must still show a send it has no stored copy of")
            return []
        }
        return attachments
    }

    private func sendTwoImages() -> Task<String?, Never> {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).jpegData(withCompressionQuality: 0.8) { _ in }
        let attachments = ["front.jpeg", "back.jpeg"].map {
            AttachmentUpload(name: $0, mimeType: "image/jpeg", size: image.count, data: image)
        }
        return streams.sendMessage(sessionID: "thread-1", text: "", planRequested: false, attachments: attachments)
    }

    /// The open thread draws a failed turn's error in its transcript, so a
    /// toast over it would show the same error twice.
    func testAFailedSendToastsOnlyWhileItsThreadIsOffScreen() async throws {
        refusesSends = true
        streams.subscribeEvents(for: "thread-1", afterSeq: nil)
        _ = await streams.sendMessage(sessionID: "thread-1", text: "Check the press line", planRequested: false).value
        XCTAssertEqual(streams.liveTurn(for: "thread-1")?.error, "Backend unavailable")
        XCTAssertTrue(toasts.toasts.isEmpty, "The thread on screen shows its own error")

        _ = await streams.sendMessage(sessionID: "thread-2", text: "And the paint shop", planRequested: false).value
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
        _ = await first.value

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
        _ = await first.value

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
        _ = await next.value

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
        if parts == ["v1", "threads"], holdSessionList {
            holdSessionList = false
            await withCheckedContinuation { heldSessionList = $0 }
        }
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
        case ("GET", "queue"):
            return (200, Data(ThreadWireFixture.queue(queuedPrompts).utf8))
        case ("POST", "outbox"):
            XCTAssertEqual(parts, ["v1", "threads", "thread-1", "outbox"])
            let action = try JSONDecoder().decode([String: String].self, from: request.bodyData())
            deliveryActions.append(action)
            if action["op"] == "discard" { hasRejectedPlan = false }
            return (200, Data("[]".utf8))
        case ("POST", "turns"):
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: request.bodyData()) as? [String: Any])
            XCTAssertEqual(payload["mode"] as? String, queuesSends ? "queue" : "steer")
            let requestID = try XCTUnwrap(payload["client_request_id"] as? String)
            requestIDs.append(requestID)
            if refusesSends {
                return (503, Data(#"{"error":"Backend unavailable"}"#.utf8))
            }
            let message = try XCTUnwrap(payload["text"] as? String)
            if queuesSends {
                let prompt = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
                queuedPrompts.append(ThreadWireFixture.row("pending", message: prompt, request: requestID))
                return (202, Data(ThreadWireFixture.admission("pending", request: requestID, queued: true).utf8))
            }
            let attachmentIDs = payload["attachment_ids"] as? [String] ?? []
            sentAttachmentIDs = attachmentIDs
            await withCheckedContinuation { stream in
                openStreams.append(stream)
            }
            try Task.checkCancellation()
            if let admissionError {
                return (400, Data(#"{"error":"\#(admissionError)"}"#.utf8))
            }
            acceptedMessages.append(message)
            if storesAcceptedImages, !attachmentIDs.isEmpty { storedAttachmentIDs = attachmentIDs }
            if storesAcceptedTexts, !message.isEmpty { storedTexts[parts[2], default: []].append(message) }
            return (200, Data(ThreadWireFixture.admission(thread: parts[2], request: requestID).utf8))
        case ("POST", "cancel"):
            await withCheckedContinuation { cancel in
                heldCancels.append(cancel)
            }
            return (200, Data(#"{"canceled":true,"thread_id":"\#(parts[2])"}"#.utf8))
        case ("GET", "messages"):
            reloads.append(parts[2])
            if hasRejectedPlan {
                let body = #"""
                {"session":\#(Self.session(parts[2], totalTokens: 0)), "events":[],
                 "messages":[{"seq":1,"role":"user","content":"Design it","client_message_id":"plan","created_at":"2026-11-27T12:20:00Z"}],
                 "outbox":[{"client_request_id":"plan","text":"Design it","created_at":"2026-11-27T12:20:00Z","error":"Plan unavailable"}]}
                """#
                return (200, Data(body.utf8))
            }
            // The thread is read when the request arrives, so a held reload
            // answers with what was stored before whatever came after it.
            let thread = Self.thread(parts[2], attachmentIDs: storedAttachmentIDs, texts: storedTexts[parts[2]] ?? [])
            if holdsReloads {
                await withCheckedContinuation { reload in
                    heldReloads.append(reload)
                }
            }
            if failsReloads {
                throw URLError(.networkConnectionLost)
            }
            return (200, Data(thread.utf8))
        default:
            return (200, Data(#"{"threads":[]}"#.utf8))
        }
    }

    private static func thread(_ id: String, attachmentIDs: [String], texts: [String]) -> String {
        let blocks = attachmentIDs.map { #"{"type":"attachment","id":"\#($0)","mime_type":"image/jpeg"}"# }.joined(separator: ",")
        var messages = attachmentIDs.isEmpty ? [] : [#"{"seq":1,"role":"user","content":"","blocks":[\#(blocks)],"created_at":"2026-11-27T12:19:30Z"}"#]
        for (index, text) in texts.enumerated() {
            messages.append(#"{"seq":\#(index + 2),"role":"user","content":"\#(text)","blocks":[],"created_at":"2026-11-27T12:20:00Z"}"#)
        }
        return #"{"session":\#(session(id, totalTokens: 0)),"messages":[\#(messages.joined(separator: ","))],"events":[]}"#
    }

    private static func session(_ id: String, totalTokens: Int, queued: [String] = []) -> String {
        let queue = queued.enumerated().map { #"{"id":"queue-\#($0.offset)","text":"\#($0.element)"}"# }.joined(separator: ",")
        return #"{"id":"\#(id)","slug":"\#(id)","title":"Press line","status":"running","runtime":"acp","usage":{"total_tokens":\#(totalTokens)},"queued_messages":[\#(queue)],"created_at":"2026-10-19T09:00:00Z","updated_at":"2026-10-19T09:00:00Z","last_attention_at":"2026-10-19T09:00:00Z"}"#
    }
}
