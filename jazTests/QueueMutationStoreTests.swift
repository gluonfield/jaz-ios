import XCTest
@testable import jaz

@MainActor
final class QueueMutationStoreTests: XCTestCase {
    private var connection: ConnectionStore!
    private var store: SessionStore!
    private var streams: StreamCoordinator!
    private var transport: URLSession!
    private var server: QueueTestServer!

    override func setUp() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [QueueTestURLProtocol.self]
        transport = URLSession(configuration: configuration)
        server = QueueTestServer()
        QueueTestURLProtocol.handler = { [server] request in
            try await server!.respond(to: request)
        }
        let defaults = UserDefaults(suiteName: "QueueMutationStoreTests.\(UUID().uuidString)")!
        connection = ConnectionStore(
            settings: BackendSettings(defaults: defaults),
            session: transport
        )
        let target = "https://\(UUID().uuidString.lowercased()).queue.invalid"
        let error = await connection.connect(rawURL: target + "/#/connect?key=test-root")
        XCTAssertNil(error)
        XCTAssertNotNil(connection.repository)
        store = SessionStore(connection: connection, cache: InMemoryThreadCache())
        streams = StreamCoordinator(connection: connection, sessionStore: store, toastStore: ToastStore())
        store.setDetail(ThreadDetail(payload: SessionMessagesPayload(session: server.session)), for: "thread")
        store.applySessionUpdate(server.session)
    }

    override func tearDown() async throws {
        server.gate?.release()
        streams.clear()
        store.reset()
        connection.signOut()
        transport.invalidateAndCancel()
        QueueTestURLProtocol.handler = nil
    }

    func testRapidReorderAndEditSerializeAndTargetStableIdentity() async throws {
        let gate = QueueTestGate()
        server.gate = gate
        let reorder = Task { await store.reorderQueuedPrompts(sessionID: "thread", ids: ["b", "a", "c"]) }
        try await waitUntil { gate.started }
        XCTAssertEqual(ids, ["b", "a", "c"], "The first request updates local order immediately")
        let edit = Task { await store.editQueuedPrompt(sessionID: "thread", id: "a", text: "Changed first duplicate") }
        for _ in 0..<10 {
            await Task.yield()
        }
        XCTAssertEqual(server.mutations.count, 1, "A second request must wait for the first response")
        gate.release()
        let reorderError = await reorder.value
        let editError = await edit.value
        XCTAssertNil(reorderError)
        XCTAssertNil(editError)
        XCTAssertEqual(server.mutations.map { $0["op"] as? String }, ["reorder", "edit"])
        XCTAssertEqual(server.mutations.last?["id"] as? String, "a")
        XCTAssertEqual(ids, ["b", "a", "c"])
        XCTAssertEqual(store.queuedMessages(for: "thread").map(\.text), ["Duplicate", "Changed first duplicate", "Third"])
    }

    func testNormalSendStaysInTranscriptAcrossAnEarlySnapshotAndQueuedReceipt() async throws {
        let gate = QueueTestGate()
        server.gate = gate
        let send = streams.sendMessage(sessionID: "thread", text: "Duplicate", planRequested: false)
        let id = try XCTUnwrap(streams.sends(for: "thread").first?.sendID)
        try await waitUntil { gate.started }
        let index = try XCTUnwrap(server.session.queuedMessages?.firstIndex { $0.id == "appended" })
        server.session.queuedMessages?[index].clientRequestID = id.uuidString.lowercased()
        let refreshed = await store.refreshSession(id: "thread")
        XCTAssertTrue(refreshed)
        XCTAssertEqual(ids, ["a", "b", "c"])
        XCTAssertEqual(streams.sends(for: "thread").map(\.sendID), [id])
        XCTAssertEqual(streams.sends(for: "thread").first?.delivery, .accepted,
                       "The matching queue entry confirms delivery before the POST returns")

        gate.release()
        let error = await send.value
        XCTAssertNil(error)
        XCTAssertEqual(server.mutations.count, 1)
        XCTAssertEqual(server.mutations.first?["mode"] as? String, "steer")
        XCTAssertEqual(ids, ["a", "b", "c"])
        XCTAssertEqual(streams.sends(for: "thread").first?.delivery, .accepted)
        XCTAssertEqual(streams.sends(for: "thread").map(\.sendID), [id])
    }

    func testQueueConfirmsASendBeforeTheFirstTranscriptLoads() async throws {
        store.replaceScopeLists(active: [server.session], archived: [])
        let gate = QueueTestGate()
        server.gate = gate
        let send = streams.sendMessage(sessionID: "thread", text: "First", planRequested: false)
        try await waitUntil { gate.started }
        let refreshed = await store.refreshSession(id: "thread")
        XCTAssertTrue(refreshed)
        XCTAssertNil(store.details["thread"])
        XCTAssertEqual(streams.liveTurn(for: "thread")?.delivery, .accepted)
        gate.release()
        _ = await send.value
    }

    func testEarlyExplicitQueueSnapshotDoesNotDuplicateASlowSubmissionInTheTranscript() async throws {
        let gate = QueueTestGate()
        server.gate = gate
        let send = streams.sendMessage(sessionID: "thread", text: "Do this later", planRequested: false, route: .queue)
        try await waitUntil { gate.started }
        let refreshed = await store.refreshSession(id: "thread")
        XCTAssertTrue(refreshed)
        XCTAssertEqual(ids, ["a", "b", "c", "appended"])
        try await Task.sleep(for: .milliseconds(750))
        XCTAssertTrue(streams.sends(for: "thread").isEmpty)
        gate.release()
        let error = await send.value
        XCTAssertNil(error)
        XCTAssertTrue(streams.sends(for: "thread").isEmpty)
        XCTAssertEqual(ids, ["a", "b", "c", "appended"])
    }

    func testLateQueueConfirmationRetiresOnlyItsOwnFailedBubble() async throws {
        server.mutationStatus = 502
        let error = await streams.sendMessage(sessionID: "thread", text: "Duplicate", planRequested: false, route: .queue).value
        let reason = try XCTUnwrap(error)
        let failed = try XCTUnwrap(streams.sends(for: "thread").first)
        XCTAssertEqual(failed.delivery, .failed(reason))
        server.session.queuedMessages?.append(QueuedMessage(id: "another", text: "Duplicate", clientRequestID: "other"))
        store.applySessionUpdate(server.session)
        XCTAssertEqual(streams.sends(for: "thread").map(\.sendID), [failed.sendID])
        server.session.queuedMessages?.append(QueuedMessage(
            id: "confirmed", text: "Duplicate", clientRequestID: failed.sendID.uuidString
        ))
        store.applySessionUpdate(server.session)
        XCTAssertTrue(streams.sends(for: "thread").isEmpty)
        XCTAssertEqual(ids, ["a", "b", "c", "another", "confirmed"])
    }

    func testPromotedQueueEntryLeavesOnlyOneCopyAsHistoryOvertakesThePendingSteer() throws {
        let requestID = "666AAABB-3333-4444-5555-666666666666"
        server.session.queuedMessages?.append(
            QueuedMessage(id: "distinct", text: "Duplicate", clientRequestID: requestID.lowercased())
        )
        let promoted = QueuedMessage(id: "moving", text: "Duplicate", clientRequestID: requestID)
        server.session.queuedMessages?.append(promoted)
        store.applySessionUpdate(server.session)
        XCTAssertEqual(ids, ["a", "b", "c", "distinct", "moving"])

        server.session.pendingSteers = [promoted]
        store.applySessionUpdate(server.session)
        XCTAssertEqual(ids, ["a", "b", "c", "distinct"])
        XCTAssertEqual(store.visibleQueue(for: "thread").pending.map(\.id), ["moving"])

        var detail = try XCTUnwrap(store.details["thread"])
        detail.messages = [ChatMessage(
            seq: 5, role: "user", content: "Duplicate", createdAt: server.session.updatedAt, clientMessageID: requestID
        )]
        store.setDetail(detail, for: "thread")
        XCTAssertEqual(ids, ["a", "b", "c", "distinct"])
        XCTAssertTrue(store.visibleQueue(for: "thread").pending.isEmpty)
        store.applySessionUpdate(server.session)
        XCTAssertEqual(ids, ["a", "b", "c", "distinct"])
        XCTAssertTrue(store.visibleQueue(for: "thread").pending.isEmpty)
    }

    func testFailedSteerLeavesTheChosenPromptQueued() async {
        server.failingOperation = "steer"
        let error = await store.steerQueuedPrompt(sessionID: "thread", id: "b")
        XCTAssertNotNil(error)
        XCTAssertEqual(ids, ["a", "b", "c"])
    }

    func testFailedReorderKeepsNewerQueueWhenRecoveryIsOffline() async throws {
        let gate = QueueTestGate()
        server.gate = gate
        server.mutationStatus = 400
        server.recoveryOffline = true
        let task = Task { await store.reorderQueuedPrompts(sessionID: "thread", ids: ["c", "a", "b"]) }
        try await waitUntil { gate.started }
        server.session.queuedMessages?.removeAll { $0.id == "b" }
        store.applySessionUpdate(server.session)
        gate.release()
        let error = await task.value
        XCTAssertNotNil(error)
        XCTAssertEqual(ids, ["a", "c"], "A failed old request must not resurrect a consumed prompt")
        XCTAssertEqual(server.mutations.count, 1)
        XCTAssertEqual(server.recoveryReads, 1)
    }

    func testFailedReorderRestoresPreviousQueueWhenNothingElseChanged() async {
        server.mutationStatus = 500
        server.recoveryOffline = true
        let error = await store.reorderQueuedPrompts(sessionID: "thread", ids: ["c", "a", "b"])
        XCTAssertNotNil(error)
        XCTAssertEqual(ids, ["a", "b", "c"])
        XCTAssertEqual(server.mutations.count, 1, "A failed POST is never automatically repeated")
    }

    func testEmptyLoadedQueueWinsOverStaleSessionList() {
        let staleListSession = server.session
        server.session.queuedMessages = nil
        store.applySessionUpdate(server.session)
        store.upsertSession(staleListSession)
        XCTAssertTrue(store.queuedMessages(for: "thread").isEmpty)
        XCTAssertNil(store.details["thread"]?.session.queuedMessages)
    }

    func testLateSuccessCannotOverwriteNewerSessionUpdate() async throws {
        let gate = QueueTestGate()
        server.gate = gate
        let task = Task { await store.reorderQueuedPrompts(sessionID: "thread", ids: ["b", "a", "c"]) }
        try await waitUntil { gate.started }
        server.session.title = "A newer live title"
        server.session.queuedMessages?.removeAll { $0.id == "b" }
        server.save()
        store.applySessionUpdate(server.session)
        gate.release()
        let error = await task.value
        XCTAssertNil(error)
        XCTAssertEqual(ids, ["a", "c"])
        XCTAssertEqual(store.sessions.first?.title, "A newer live title")
    }

    func testAppendShowsItsServerIDWhileLiveEventsArrive() async {
        server.liveEvent = { [store] in
            store!.updateSessionStatus(sessionID: "thread", status: "running")
        }
        let error = await streams.sendMessage(sessionID: "thread", text: "Next", planRequested: false, route: .queue).value
        XCTAssertNil(error)
        XCTAssertEqual(ids, ["a", "b", "c", "appended"])
    }

    func testDirectSendRecoveredFromTheQueueKeepsItsTranscriptRow() async {
        server.losesMutationResponse = true
        let result = await streams.sendMessage(sessionID: "thread", text: "Next", planRequested: false).value
        XCTAssertNil(result)
        XCTAssertEqual(streams.sends(for: "thread").map(\.delivery), [.accepted])
        XCTAssertEqual(ids, ["a", "b", "c"])
    }

    func testAppendSavedBeforeItsResponseWasLostShowsQueuedWithoutError() async {
        server.losesMutationResponse = true
        server.liveEvent = { [store] in
            store!.updateSessionStatus(sessionID: "thread", status: "running")
        }
        let error = await streams.sendMessage(sessionID: "thread", text: "Next", planRequested: false, route: .queue).value
        XCTAssertNil(error)
        XCTAssertEqual(ids, ["a", "b", "c", "appended"])
        XCTAssertEqual(server.mutations.count, 1, "A lost response is never answered by sending again")
    }

    func testDeleteSavedBeforeItsResponseWasLostShowsDeletedWithoutError() async {
        server.losesMutationResponse = true
        let error = await store.deleteQueuedPrompt(sessionID: "thread", id: "b")
        XCTAssertNil(error)
        XCTAssertEqual(ids, ["a", "c"])
        XCTAssertEqual(server.mutations.count, 1, "A lost response is never answered by sending again")
    }

    func testAppendTheServerNeverSavedStillFails() async {
        server.mutationStatus = 502
        let error = await streams.sendMessage(sessionID: "thread", text: "Next", planRequested: false, route: .queue).value
        XCTAssertNotNil(error)
        XCTAssertEqual(ids, ["a", "b", "c"])
        XCTAssertEqual(store.queuedMessages(for: "thread").count, 3)
    }

    func testThreadLoadReadBeforeAnAppendKeepsTheAppendedPrompt() async throws {
        let gate = QueueTestGate()
        server.threadLoadGate = gate
        let load = Task { await store.loadThread(id: "thread", force: true) }
        try await waitUntil { gate.started }
        let error = await streams.sendMessage(sessionID: "thread", text: "Next", planRequested: false, route: .queue).value
        XCTAssertNil(error)
        gate.release()
        _ = await load.value
        XCTAssertEqual(ids, ["a", "b", "c", "appended"])
    }

    func testResetIgnoresInFlightResponseAndCancelsWaitingMutation() async throws {
        let gate = QueueTestGate()
        server.gate = gate
        let first = Task { await store.reorderQueuedPrompts(sessionID: "thread", ids: ["b", "a", "c"]) }
        try await waitUntil { gate.started }
        let second = Task { await store.deleteQueuedPrompt(sessionID: "thread", id: "c") }
        for _ in 0..<10 {
            await Task.yield()
        }
        store.reset()
        gate.release()
        _ = await first.value
        _ = await second.value
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertTrue(store.details.isEmpty)
        XCTAssertEqual(server.mutations.count, 1)
    }

    func testMissingOrInvalidPermutationNeverSendsMutation() async {
        for requested in [["a", "b"], ["a", "a", "c"], ["a", "b", "unknown"], ["", "b", "c"]] {
            let error = await store.reorderQueuedPrompts(sessionID: "thread", ids: requested)
            XCTAssertNotNil(error)
        }
        let deleteError = await store.deleteQueuedPrompt(sessionID: "thread", id: "")
        XCTAssertNotNil(deleteError)
        let goneError = await store.editQueuedPrompt(sessionID: "thread", id: "gone", text: "Update")
        XCTAssertNotNil(goneError)
        XCTAssertTrue(server.mutations.isEmpty)
    }

    func testReorderRetainsBlankTextPublicActionsAndContextRows() async throws {
        // storage.QueuedMessage always emits text, including the empty string.
        // These are the public action/attachment/context payloads, not client encodings.
        let payload = Data(#"[{"id":"attachment","text":"","attachment_ids":["upload"]},{"id":"context","text":"","contexts":[{"type":"selection","text":"Selected code"}]},{"id":"action","text":"","action":"compact"}]"#.utf8)
        server.session.queuedMessages = try JSONDecoder().decode([QueuedMessage].self, from: payload)
        store.applySessionUpdate(server.session)
        let error = await store.reorderQueuedPrompts(sessionID: "thread", ids: ["action", "context", "attachment"])
        XCTAssertNil(error)
        XCTAssertEqual(ids, ["action", "context", "attachment"])
        XCTAssertEqual(server.mutations.first?["ids"] as? [String], ids)
        XCTAssertEqual(store.queuedMessages(for: "thread").first?.action, "compact")
        XCTAssertEqual(store.queuedMessages(for: "thread").last?.attachmentIDs, ["upload"])
    }

    private var ids: [String] {
        store.queuedMessages(for: "thread").map(\.id)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() {
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Queue request did not reach the fixture")
        throw URLError(.timedOut)
    }
}

@MainActor
private final class QueueTestServer {
    var session = JazSession(
        id: "thread",
        slug: "queue-test",
        status: "running",
        runtime: "acp",
        queuedMessages: [
            QueuedMessage(id: "a", text: "Duplicate"),
            QueuedMessage(id: "b", text: "Duplicate"),
            QueuedMessage(id: "c", text: "Third")
        ],
        createdAt: "2026-09-12T12:00:00Z",
        updatedAt: "2026-09-12T12:00:00Z",
        lastAttentionAt: "2026-09-12T12:00:00Z"
    )
    var gate: QueueTestGate?
    var threadLoadGate: QueueTestGate?
    var mutationStatus = 200
    var failingOperation: String?
    var losesMutationResponse = false
    var recoveryOffline = false
    /// A running turn's event, arriving while each request is in flight.
    var liveEvent: (@MainActor () -> Void)?
    private(set) var mutations: [[String: Any]] = []
    private(set) var recoveryReads = 0

    func respond(to request: URLRequest) async throws -> (Int, Data) {
        switch request.url!.path {
        case "/.well-known/jaz-server":
            return (200, Data(#"{"ok":true,"mode":"local","auth":"bearer","capabilities":{"queue_mutations":true,"pagination":true}}"#.utf8))
        case "/health":
            return (200, Data(#"{"ok":true,"auth_required":true}"#.utf8))
        case "/v1/auth/check":
            return (200, Data(#"{"ok":true,"auth_kind":"bearer"}"#.utf8))
        case "/v1/threads/thread/queue" where request.httpMethod == "GET":
            return (200, try snapshot())
        case "/v1/threads/thread/turns", "/v1/threads/thread/queue":
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requestData(request)) as? [String: Any])
            let append = request.url?.lastPathComponent == "turns"
            mutations.append(body)
            let status = (append ? "append" : body["op"] as? String) == failingOperation ? 400 : mutationStatus
            if status == 200 {
                if append {
                    let message = try JSONDecoder().decode(SubmitTurn.self, from: requestData(request))
                    session.queuedMessages?.append(
                        QueuedMessage(id: "appended", text: message.text, clientRequestID: message.clientRequestID)
                    )
                    save()
                } else {
                    apply(body)
                }
            }
            liveEvent?()
            if losesMutationResponse {
                throw URLError(.timedOut)
            }
            let response: Data
            if status != 200 {
                response = Data(#"{"error":"queued prompt order changed; refresh and try again"}"#.utf8)
            } else if append {
                let id = try XCTUnwrap(body["client_request_id"] as? String)
                response = Data(ThreadWireFixture.admission("appended", request: id, queued: true).utf8)
            } else {
                response = try snapshot()
            }
            if mutations.count == 1, let gate {
                await gate.wait()
            }
            return (status, response)
        case "/v1/threads/thread":
            recoveryReads += 1
            liveEvent?()
            if recoveryOffline {
                throw URLError(.notConnectedToInternet)
            }
            return (200, try JSONEncoder().encode(session))
        case "/v1/threads/thread/messages":
            liveEvent?()
            let payload = try JSONEncoder().encode(SessionMessagesPayload(session: session))
            if let gate = threadLoadGate {
                threadLoadGate = nil
                await gate.wait()
            }
            return (200, payload)
        default:
            throw URLError(.badURL)
        }
    }

    private func snapshot() throws -> Data {
        let rows = try (session.queuedMessages ?? []).map { item in
            let body = String(decoding: try JSONEncoder().encode(item), as: UTF8.self)
            return ThreadWireFixture.row(item.id, message: body, request: item.clientRequestID)
        }
        return Data(ThreadWireFixture.queue(rows).utf8)
    }

    private func apply(_ body: [String: Any]) {
        var queue = session.queuedMessages ?? []
        switch body["op"] as? String {
        case "reorder":
            let ids = body["ids"] as? [String] ?? []
            XCTAssertEqual(Set(ids), Set(queue.map(\.id)))
            queue = ids.compactMap { id in queue.first { $0.id == id } }
        case "edit":
            if let index = queue.firstIndex(where: { $0.id == body["id"] as? String }) {
                queue[index].text = (body["message"] as? [String: Any])?["text"] as? String ?? ""
            }
        case "delete", "steer":
            queue.removeAll { $0.id == body["id"] as? String }
        default:
            XCTFail("Unexpected queue mutation")
        }
        session.queuedMessages = queue
        save()
    }

    /// Stamps the thread as the backend does whenever it saves it.
    func save() {
        let stamp = ISODate.parse(session.updatedAt) ?? Date()
        session.updatedAt = ISODate.format(stamp.addingTimeInterval(1))
    }

    private func requestData(_ request: URLRequest) throws -> Data {
        if let data = request.httpBody {
            return data
        }
        let stream = try XCTUnwrap(request.httpBodyStream)
        stream.open()
        defer { stream.close() }
        var data = Data()
        var bytes = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&bytes, maxLength: bytes.count)
            guard count >= 0 else {
                throw stream.streamError ?? URLError(.cannotDecodeContentData)
            }
            if count == 0 {
                break
            }
            data.append(contentsOf: bytes.prefix(count))
        }
        return data
    }
}

@MainActor
private final class QueueTestGate {
    private(set) var started = false
    private var continuation: CheckedContinuation<Void, Never>?

    func wait() async {
        started = true
        await withCheckedContinuation { continuation = $0 }
    }

    func release() {
        continuation?.resume()
        continuation = nil
    }
}

private final class QueueTestURLProtocol: URLProtocol, @unchecked Sendable {
    @MainActor static var handler: ((URLRequest) async throws -> (Int, Data))?

    nonisolated override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host?.hasSuffix(".queue.invalid") == true
    }

    nonisolated override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    nonisolated override func startLoading() {
        Task { @MainActor in
            do {
                let handler = try XCTUnwrap(Self.handler)
                let (status, data) = try await handler(request)
                let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
            }
        }
    }

    nonisolated override func stopLoading() {}
}
