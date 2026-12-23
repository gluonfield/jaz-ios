import SwiftUI
import UIKit
import XCTest
@testable import jaz

@MainActor
final class LocalCacheAndIncrementalSyncTests: XCTestCase {
    private var tempDir: URL!
    private var dbURL: URL!
    private var transport: URLSession!
    private var defaults: UserDefaults!
    private var suite: String!
    private var endpoint: String!
    private var window: UIWindow?

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory
            .appending(path: "LocalCacheSyncTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        dbURL = tempDir.appending(path: "cache.sqlite")
        suite = "LocalCacheSyncTests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        endpoint = "https://\(UUID().uuidString.lowercased()).cache-sync.invalid"
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CloudParityURLProtocol.self]
        transport = URLSession(configuration: configuration)
    }

    override func tearDown() async throws {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        BackendSettings(defaults: defaults).setToken(nil, for: endpoint)
        defaults.removePersistentDomain(forName: suite)
        transport.invalidateAndCancel()
        CloudParityURLProtocol.handler = nil
        try? FileManager.default.removeItem(at: tempDir)
    }

    // MARK: - 1. SQLite3 WAL Mode, Migration & Corruption Recovery

    func testSQLiteWALModeSchemaVersionAndCorruptionRecovery() async throws {
        let session = makeSession(id: "t1", updatedAt: "2026-11-30T10:00:00Z")
        let detail = makeDetail(session: session, messageSeqs: [1, 2], eventSeqs: [3], historyRevision: 1, latestEventSeq: 3)

        do {
            let initial = SQLiteThreadCache(fileURL: dbURL, scope: { "local|http://127.0.0.1:8080" }, coalesceInterval: 0)
            let stats = initial.database.stats()
            XCTAssertEqual(stats.schemaVersion, LocalCacheDatabase.currentSchemaVersion)
            XCTAssertEqual(stats.journalMode.lowercased(), "wal")

            initial.setSessions([session])
            initial.setDetail(detail, for: "t1")
            await initial.flush()
        }

        do {
            let reopened = SQLiteThreadCache(fileURL: dbURL, scope: { "local|http://127.0.0.1:8080" }, coalesceInterval: 0)
            XCTAssertEqual(reopened.sessions().map(\.id), ["t1"])
            XCTAssertEqual(reopened.detail(for: "t1")?.messages.map(\.seq), [1, 2])
            XCTAssertEqual(reopened.detail(for: "t1")?.historyRevision, 1)
            XCTAssertEqual(reopened.detail(for: "t1")?.latestEventSeq, 3)
        }

        // Overwrite DB file (and remove any WAL sidecar) with garbage bytes to verify clean self-recovery.
        try? FileManager.default.removeItem(atPath: dbURL.path + "-wal")
        try? FileManager.default.removeItem(atPath: dbURL.path + "-shm")
        try Data("not-a-valid-sqlite-database".utf8).write(to: dbURL, options: .atomic)
        let recovered = SQLiteThreadCache(fileURL: dbURL, scope: { "local|http://127.0.0.1:8080" }, coalesceInterval: 0)
        XCTAssertEqual(recovered.database.stats().schemaVersion, LocalCacheDatabase.currentSchemaVersion)
        XCTAssertEqual(recovered.database.stats().journalMode.lowercased(), "wal")
        XCTAssertTrue(recovered.sessions().isEmpty)

        recovered.setDetail(detail, for: "t1")
        await recovered.flush()
        XCTAssertEqual(recovered.detail(for: "t1")?.messages.map(\.seq), [1, 2])
    }

    func testSQLiteProtectsExistingDatabaseAndLiveWALFiles() async throws {
        do {
            let existing = LocalCacheDatabase(fileURL: dbURL)
            existing.writeThreadList(scopeKey: "scope", payload: Data([1]))
            await existing.flush()
        }
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.none], ofItemAtPath: dbURL.path)
        let reopened = LocalCacheDatabase(fileURL: dbURL)
        XCTAssertEqual(reopened.readThreadList(scopeKey: "scope"), Data([1]))
        reopened.writeThreadList(scopeKey: "scope", payload: Data([2]))
        await reopened.flush()
        XCTAssertEqual(reopened.readThreadList(scopeKey: "scope"), Data([2]))
        XCTAssertEqual(try tempDir.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        for suffix in ["", "-wal", "-shm"] {
            let path = dbURL.path + suffix
            XCTAssertTrue(FileManager.default.fileExists(atPath: path))
            #if !targetEnvironment(simulator)
            let attributes = try FileManager.default.attributesOfItem(atPath: path)
            XCTAssertEqual(
                attributes[.protectionKey] as? String,
                FileProtectionType.completeUntilFirstUserAuthentication.rawValue,
                suffix
            )
            #endif
        }
    }

    func testSignOutClearsTheURLCache() async throws {
        let previousCache = URLCache.shared
        let directory = tempDir.appending(path: "http-cache", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let cache = URLCache(memoryCapacity: 0, diskCapacity: 16 * 1_024 * 1_024, directory: directory)
        URLCache.shared = cache
        defer { URLCache.shared = previousCache }
        let services = AppServices(defaults: defaults, session: transport, cacheFileURL: dbURL)
        let url = try XCTUnwrap(URL(string: endpoint + "/image.png"))
        let request = URLRequest(url: url)
        let response = try XCTUnwrap(HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "image/png", "Cache-Control": "public, max-age=3600", "Content-Length": "256"]
        ))
        cache.storeCachedResponse(CachedURLResponse(response: response, data: Data(repeating: 1, count: 256)), for: request)
        let stored = await settles { cache.currentDiskUsage > 0 && cache.cachedResponse(for: request) != nil }
        XCTAssertTrue(stored, "The fixture must be readable from the disk-only cache")
        await services.signOut().value
        let cleared = await settles { cache.cachedResponse(for: request) == nil }
        XCTAssertTrue(cleared)
    }

    // MARK: - 2. Strict Workspace / Server / Account Isolation

    func testStrictIsolationAcrossServersWorkspacesAndAccounts() async throws {
        let localA = try XCTUnwrap(CacheScopeKey.make(mode: .local, baseURL: "http://127.0.0.1:8080"))
        let localB = try XCTUnwrap(CacheScopeKey.make(mode: .local, baseURL: "http://127.0.0.1:9090"))
        let cloudOrg1UserA = try XCTUnwrap(CacheScopeKey.make(
            mode: .cloud, baseURL: "https://cloud.example", orgID: "org-1", userID: "user-a"
        ))
        let cloudOrg1UserB = try XCTUnwrap(CacheScopeKey.make(
            mode: .cloud, baseURL: "https://cloud.example", orgID: "org-1", userID: "user-b"
        ))
        let cloudOrg2UserA = try XCTUnwrap(CacheScopeKey.make(
            mode: .cloud, baseURL: "https://cloud.example", orgID: "org-2", userID: "user-a"
        ))
        XCTAssertEqual(Set([localA, localB, cloudOrg1UserA, cloudOrg1UserB, cloudOrg2UserA]).count, 5)

        var activeScope: String? = localA
        let cache = SQLiteThreadCache(fileURL: dbURL, scope: { activeScope }, coalesceInterval: 0)

        cache.setSessions([makeSession(id: "shared-id", title: "Local A Title")])
        cache.setBots([makeBot(id: "bot-1", name: "Local Bot")])
        cache.setDetail(
            makeDetail(session: makeSession(id: "shared-id", title: "Local A Title"), messageSeqs: [1], eventSeqs: [], contentPrefix: "LocalA"),
            for: "shared-id"
        )

        activeScope = cloudOrg1UserA
        cache.switchScope()
        XCTAssertTrue(cache.sessions().isEmpty)
        XCTAssertTrue(cache.bots().isEmpty)
        XCTAssertNil(cache.detail(for: "shared-id"))

        cache.setSessions([makeSession(id: "shared-id", title: "Cloud Org1 UserA")])
        cache.setBots([makeBot(id: "bot-1", name: "Cloud Bot A")])
        cache.setDetail(
            makeDetail(session: makeSession(id: "shared-id", title: "Cloud Org1 UserA"), messageSeqs: [10], eventSeqs: [], contentPrefix: "CloudUserA"),
            for: "shared-id"
        )

        activeScope = cloudOrg1UserB
        cache.switchScope()
        XCTAssertTrue(cache.sessions().isEmpty)
        XCTAssertNil(cache.detail(for: "shared-id"))
        cache.setDetail(
            makeDetail(session: makeSession(id: "shared-id", title: "Cloud Org1 UserB"), messageSeqs: [20], eventSeqs: [], contentPrefix: "CloudUserB"),
            for: "shared-id"
        )

        activeScope = cloudOrg2UserA
        cache.switchScope()
        XCTAssertNil(cache.detail(for: "shared-id"))

        await cache.flush()

        // Re-open fresh instance and verify switching back preserves each scope cleanly.
        var freshScope: String? = localA
        let reopened = SQLiteThreadCache(fileURL: dbURL, scope: { freshScope }, coalesceInterval: 0)
        XCTAssertEqual(reopened.sessions().first?.title, "Local A Title")
        XCTAssertEqual(reopened.bots().first?.name, "Local Bot")
        XCTAssertEqual(reopened.detail(for: "shared-id")?.messages.first?.content, "LocalA-1")

        freshScope = cloudOrg1UserA
        reopened.switchScope()
        XCTAssertEqual(reopened.sessions().first?.title, "Cloud Org1 UserA")
        XCTAssertEqual(reopened.bots().first?.name, "Cloud Bot A")
        XCTAssertEqual(reopened.detail(for: "shared-id")?.messages.first?.content, "CloudUserA-10")

        freshScope = cloudOrg1UserB
        reopened.switchScope()
        XCTAssertEqual(reopened.detail(for: "shared-id")?.messages.first?.content, "CloudUserB-20")

        // Purging the cloud server removes all cloud org/account scopes while preserving Local A.
        reopened.purgeServer("https://cloud.example")
        await reopened.flush()

        freshScope = cloudOrg1UserA
        reopened.switchScope()
        XCTAssertNil(reopened.detail(for: "shared-id"))
        XCTAssertTrue(reopened.sessions().isEmpty)

        freshScope = cloudOrg1UserB
        reopened.switchScope()
        XCTAssertNil(reopened.detail(for: "shared-id"))

        freshScope = localA
        reopened.switchScope()
        XCTAssertEqual(reopened.detail(for: "shared-id")?.messages.first?.content, "LocalA-1")

        // Loopback URLs without a scheme normalize to http:// consistently with BackendSettings,
        // and SQL prefix purging treats `_` literally rather than as a LIKE wildcard.
        XCTAssertEqual(
            CacheScopeKey.make(mode: .local, baseURL: "localhost:8080"),
            "local|http://localhost:8080"
        )
        let underscoreScope = try XCTUnwrap(CacheScopeKey.make(mode: .cloud, baseURL: "https://cloud_a.example", orgID: "o1", userID: "u1"))
        let siblingScope = try XCTUnwrap(CacheScopeKey.make(mode: .cloud, baseURL: "https://cloudXa.example", orgID: "o1", userID: "u1"))
        freshScope = underscoreScope
        reopened.switchScope()
        reopened.setDetail(makeDetail(session: makeSession(id: "wc-1"), messageSeqs: [1], contentPrefix: "Under"), for: "wc-1")
        freshScope = siblingScope
        reopened.switchScope()
        reopened.setDetail(makeDetail(session: makeSession(id: "wc-1"), messageSeqs: [1], contentPrefix: "Sibling"), for: "wc-1")
        await reopened.flush()

        reopened.purgeServer("https://cloud_a.example")
        await reopened.flush()

        let verifyWildcard = SQLiteThreadCache(fileURL: dbURL, scope: { siblingScope }, coalesceInterval: 0)
        XCTAssertEqual(verifyWildcard.detail(for: "wc-1")?.messages.first?.content, "Sibling-1")
        let verifyPurged = SQLiteThreadCache(fileURL: dbURL, scope: { underscoreScope }, coalesceInterval: 0)
        XCTAssertNil(verifyPurged.detail(for: "wc-1"))
    }

    // MARK: - 3. Bounded LRU Eviction & Transcript Slicing

    func testBoundedLRUEvictionAndRecentTranscriptSlicing() async throws {
        let limits = LocalCacheDatabase.Limits(
            maxThreadsPerScope: 3,
            maxTotalThreads: 4,
            maxTotalBytes: 64 * 1024,
            maxMessagesPerThread: 5,
            maxEventsPerThread: 6,
            maxActivityPerThread: 4,
            maxBytesPerThread: 16 * 1024
        )
        let cache = SQLiteThreadCache(
            fileURL: dbURL,
            scope: { "local|http://127.0.0.1:8080" },
            limits: limits,
            coalesceInterval: 0
        )

        // Write 4 threads sequentially, touching "t1" so "t2" becomes the LRU victim.
        cache.setDetail(makeDetail(session: makeSession(id: "t1"), messageSeqs: [1]), for: "t1")
        await cache.flush()
        try await Task.sleep(for: .milliseconds(10))
        cache.setDetail(makeDetail(session: makeSession(id: "t2"), messageSeqs: [1]), for: "t2")
        await cache.flush()
        try await Task.sleep(for: .milliseconds(10))
        cache.setDetail(makeDetail(session: makeSession(id: "t3"), messageSeqs: [1]), for: "t3")
        await cache.flush()
        try await Task.sleep(for: .milliseconds(10))

        // Touch t1 via fresh reader so t1 becomes most recently accessed.
        let reader = SQLiteThreadCache(fileURL: dbURL, scope: { "local|http://127.0.0.1:8080" }, limits: limits, coalesceInterval: 0)
        XCTAssertNotNil(reader.detail(for: "t1"))
        await reader.flush()
        try await Task.sleep(for: .milliseconds(10))

        // Writing t4 exceeds maxThreadsPerScope = 3, so t2 must be evicted while t1, t3, t4 remain.
        let oversized = makeDetail(
            session: makeSession(id: "t4"),
            messageSeqs: Array(1...12),
            eventSeqs: Array(1...12),
            historyRevision: 3,
            latestEventSeq: 12
        )
        cache.setDetail(oversized, for: "t4")
        await cache.flush()

        let verify = SQLiteThreadCache(fileURL: dbURL, scope: { "local|http://127.0.0.1:8080" }, limits: limits, coalesceInterval: 0)
        XCTAssertEqual(verify.database.stats().threadCount, 3)
        XCTAssertNotNil(verify.detail(for: "t1"))
        XCTAssertNil(verify.detail(for: "t2"))
        XCTAssertNotNil(verify.detail(for: "t3"))

        let sliced = try XCTUnwrap(verify.detail(for: "t4"))
        XCTAssertEqual(sliced.messages.map(\.seq), [8, 9, 10, 11, 12])
        XCTAssertEqual(sliced.events.compactMap(\.seq), [7, 8, 9, 10, 11, 12])
        XCTAssertTrue(sliced.hasEarlier)
        XCTAssertNil(sliced.historyCursor)
        XCTAssertNil(sliced.replayCursor, "A truncated snapshot needs the server's page boundary")
    }

    // MARK: - 4. Rapid Streaming Write Safety (Zero Main-Thread Blocking & Clear Race)

    func testRapidStreamingWritesDoNotBlockMainThreadAndCoalesceCleanly() async throws {
        let cache = SQLiteThreadCache(
            fileURL: dbURL,
            scope: { "local|http://127.0.0.1:8080" },
            coalesceInterval: 0.08
        )
        let session = makeSession(id: "stream-thread", status: "running")
        let baseDetail = makeDetail(session: session, messageSeqs: [1], eventSeqs: [], historyRevision: 1, latestEventSeq: 1)
        cache.setDetail(baseDetail, for: "stream-thread", coalesced: false)
        var liveEvents: [SessionEvent] = []

        let start = ContinuousClock.now
        for seq in 2...121 {
            let chunk = SessionEvent(
                seq: seq,
                sessionID: "stream-thread",
                type: "acp_message",
                content: "chunk-\(seq) ",
                acp: ACPEvent(id: "stream-thread", slug: "stream-thread", agent: "codex", sessionID: "stream-thread", state: "running", assistant: "chunk-\(seq) "),
                at: "2026-11-30T10:00:00Z",
                projectionKey: "acp_text:stream-thread:live",
                projectionOp: "append"
            )
            liveEvents.append(chunk)
            cache.persistStreamingEvents(liveEvents, cursor: seq, onto: baseDetail, for: "stream-thread")
        }
        let dispatchElapsed = start.duration(to: .now)
        let dispatchMS = milliseconds(dispatchElapsed)
        XCTAssertLessThan(dispatchMS, 50, "120 streaming cache updates took \(dispatchMS) ms on main thread")

        await cache.flush()

        let reopened = SQLiteThreadCache(fileURL: dbURL, scope: { "local|http://127.0.0.1:8080" })
        let persisted = try XCTUnwrap(reopened.detail(for: "stream-thread"))
        XCTAssertEqual(persisted.latestEventSeq, 121)
        XCTAssertTrue(persisted.events.last?.content?.contains("chunk-121") == true)

        // Verify clear() cancels pending debounced writes so cleared scopes cannot resurrect.
        let racing = SQLiteThreadCache(fileURL: dbURL, scope: { "local|http://127.0.0.1:8080" }, coalesceInterval: 0.2)
        racing.persistStreamingEvents(liveEvents, cursor: 121, onto: baseDetail, for: "stream-thread")
        racing.clear()
        try await Task.sleep(for: .milliseconds(260))
        await racing.flush()

        let afterClear = SQLiteThreadCache(fileURL: dbURL, scope: { "local|http://127.0.0.1:8080" })
        XCTAssertNil(afterClear.detail(for: "stream-thread"))
    }

    // MARK: - 5. Instant Frame-1 Cache Hit & Latency Measurement Across Relaunch

    func testColdRelaunchCachedThreadRendersOnFrameOneWhileNetworkIsDelayed() async throws {
        // Seed SQLite cache from a prior session with a 20-exchange (40-message) thread and a bot.
        let scope = try XCTUnwrap(CacheScopeKey.make(mode: .local, baseURL: endpoint))
        let seedCache = SQLiteThreadCache(fileURL: dbURL, scope: { scope }, coalesceInterval: 0)
        let seededSession = makeSession(id: "thread-fast", title: "Cached Thread", updatedAt: "2026-11-30T10:00:00Z")
        let seededDetail = makeDetail(
            session: seededSession,
            messageSeqs: Array(1...40),
            eventSeqs: [],
            historyRevision: 1,
            latestEventSeq: 40,
            replayCursor: 40,
            contentPrefix: "CachedMsg"
        )
        let seededBot = makeBot(id: "bot-fast", name: "Prime")
        seedCache.setSessions([seededSession])
        seedCache.setBots([seededBot])
        seedCache.setDetail(seededDetail, for: "thread-fast")
        await seedCache.flush()

        // Simulate cold relaunch with a slow 500ms backend to prove frame 1 never waits for network.
        var messagesRequestCount = 0
        let connection = try await connectLocal { request in
            switch request.url?.path {
            case "/v1/threads/thread-fast":
                try await Task.sleep(for: .milliseconds(500))
                return Self.json(Self.sessionJSON(id: "thread-fast", updatedAt: "2026-11-30T10:00:00Z", status: "idle"))
            case "/v1/threads/thread-fast/queue":
                return Self.json(ThreadWireFixture.queue())
            case "/v1/threads/thread-fast/messages":
                messagesRequestCount += 1
                try await Task.sleep(for: .milliseconds(500))
                return Self.json(Self.localMessagesJSON(id: "thread-fast", messageSeqs: Array(1...40), historyRevision: 1, latestEventSeq: 40))
            case "/v1/threads/thread-fast/events":
                try await Task.sleep(for: .milliseconds(500))
                return (200, "text/event-stream", ": connected\n\n")
            default:
                return Self.json("{}")
            }
        }

        let relaunchedCache = SQLiteThreadCache(fileURL: dbURL, scope: { connection.cacheScopeKey }, coalesceInterval: 0)
        let sessions = SessionStore(connection: connection, cache: relaunchedCache)
        let toasts = ToastStore()
        let streams = StreamCoordinator(connection: connection, sessionStore: sessions, toastStore: toasts)
        let bots = BotStore(connection: connection, sessions: sessions, toasts: toasts, cache: relaunchedCache)
        let navigation = NavigationStore(defaults: defaults)
        navigation.onWillOpenThread = { [weak sessions] id in
            sessions?.hydrateCachedThread(id: id)
        }
        defer { streams.clear() }

        // Bot list and thread list are already available synchronously on relaunch.
        XCTAssertEqual(sessions.sessions.map(\.id), ["thread-fast"])
        XCTAssertEqual(bots.bots.map(\.id), ["bot-fast"])

        // Measure tap -> SQLite WAL hydration + prepared timeline -> frame 1 render latency.
        let tapStart = ContinuousClock.now
        navigation.selectSession("thread-fast")
        let hydrateMS = milliseconds(tapStart.duration(to: .now))

        XCTAssertNotNil(sessions.details["thread-fast"])
        XCTAssertLessThan(hydrateMS, 50, "SQLite WAL hydration + timeline prep took \(hydrateMS) ms")

        let shown = try showInWindow(
            chatView(sessionID: "thread-fast", connection: connection, sessions: sessions, streams: streams, toasts: toasts, defaults: defaults),
            size: CGSize(width: 402, height: 874)
        )
        window = shown.window
        shown.window.layoutIfNeeded()
        let frameOneMS = milliseconds(tapStart.duration(to: .now))

        // Verify the last cached message is already rendered immediately (before the 500ms network response).
        let renderedText = shown.window
            .descendants(of: UITextView.self)
            .map(\.attributedText.string)
            .joined(separator: "\n")
        XCTAssertTrue(
            renderedText.contains("CachedMsg-40"),
            "Cached message 40 did not render on frame 1 (frameOneMS=\(frameOneMS)ms)"
        )
        XCTAssertLessThan(frameOneMS, 250, "Frame 1 render took \(frameOneMS) ms, must not wait for 500ms network")
        XCTAssertEqual(messagesRequestCount, 0)
    }

    // MARK: - 6. Incremental Delta Append (Cloud & Local)

    func testCloudWarmRelaunchResumesWithAfterSeqAndPersistsIncrementalEvents() async throws {
        var messagesFetches = 0
        var eventQueries: [String?] = []
        var replayHeaders: [String?] = []
        let connection = try await connectCloud(#"{"pagination":true,"sse_resume":true}"#) { request in
            switch request.url?.path {
            case "/v1/threads/cloud-t1/messages":
                messagesFetches += 1
                return Self.json(Self.cloudHistoryJSON(id: "cloud-t1", messageSeqs: [1, 2], checkpoint: 20, revision: 1))
            case "/v1/threads/cloud-t1/events":
                eventQueries.append(request.url?.query)
                replayHeaders.append(request.value(forHTTPHeaderField: "Last-Event-ID"))
                if eventQueries.count == 1 {
                    let body = ": connected\r\n\r\n" + Self.sseFrame(seq: 21, sessionID: "cloud-t1", text: "Delta 21")
                        + Self.sseFrame(seq: 22, sessionID: "cloud-t1", text: "Delta 22")
                    return (200, "text/event-stream", body)
                }
                return (200, "text/event-stream", ": connected\r\n\r\n")
            default:
                throw URLError(.unsupportedURL)
            }
        }

        // First open: cold miss fetches messages once and persists to SQLite.
        let cache1 = SQLiteThreadCache(fileURL: dbURL, scope: { connection.cacheScopeKey }, coalesceInterval: 0)
        let sessions1 = SessionStore(connection: connection, cache: cache1)
        let loaded = await sessions1.loadThread(id: "cloud-t1")
        XCTAssertTrue(loaded)
        XCTAssertEqual(messagesFetches, 1)
        await cache1.flush()

        // Relaunch: opens from SQLite with 0 `/messages` fetches, receives delta seq 21 & 22 over SSE.
        let cache2 = SQLiteThreadCache(fileURL: dbURL, scope: { connection.cacheScopeKey }, coalesceInterval: 0)
        let sessions2 = SessionStore(connection: connection, cache: cache2)
        let streams2 = StreamCoordinator(connection: connection, sessionStore: sessions2, toastStore: ToastStore())
        await streams2.openThread("cloud-t1")

        for _ in 0..<100 where streams2.events(for: "cloud-t1").last?.seq != 22 {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(messagesFetches, 1, "Warm Cloud relaunch must not re-fetch /messages")
        XCTAssertEqual(replayHeaders.first, "20")
        XCTAssertEqual(eventQueries.first, "format=session&after_seq=20")

        // Leaving the thread folds numbered live events into SQLite and advances replayCursor to 22.
        streams2.disconnectEvents(for: "cloud-t1")
        await cache2.flush()

        // Second relaunch: frame 1 already holds delta seq 22 and resumes SSE at after_seq=22.
        let cache3 = SQLiteThreadCache(fileURL: dbURL, scope: { connection.cacheScopeKey }, coalesceInterval: 0)
        let sessions3 = SessionStore(connection: connection, cache: cache3)
        let streams3 = StreamCoordinator(connection: connection, sessionStore: sessions3, toastStore: ToastStore())
        defer { streams3.clear() }

        let hydrated = sessions3.hydrateCachedThread(id: "cloud-t1")
        XCTAssertEqual(hydrated?.replayCursor, 22)
        XCTAssertTrue(hydrated?.events.contains(where: { $0.seq == 22 }) == true)

        await streams3.openThread("cloud-t1")
        for _ in 0..<50 where eventQueries.count < 2 {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(messagesFetches, 1)
        XCTAssertEqual(eventQueries.last, "format=session&after_seq=22")
    }

    func testLocalWarmRelaunchSkipsFullMessagesWhenUnchangedAndStreamsDeltaEvents() async throws {
        var messagesFetches = 0
        var sessionChecks = 0
        var eventQueries: [String?] = []
        let connection = try await connectLocal { request in
            switch request.url?.path {
            case "/v1/threads/local-t1/queue":
                return Self.json(ThreadWireFixture.queue())
            case "/v1/threads/local-t1/messages":
                messagesFetches += 1
                return Self.json(Self.localMessagesJSON(
                    id: "local-t1",
                    messageSeqs: [1, 2],
                    historyRevision: 1,
                    latestEventSeq: 15,
                    updatedAt: "2026-11-30T10:00:00Z"
                ))
            case "/v1/threads/local-t1":
                sessionChecks += 1
                return Self.json(Self.sessionJSON(id: "local-t1", updatedAt: "2026-11-30T10:00:00Z", status: "idle"))
            case "/v1/threads/local-t1/events":
                eventQueries.append(request.url?.query)
                try await Task.sleep(for: .milliseconds(150))
                let body = Self.sseFrame(seq: 16, sessionID: "local-t1", text: "Incremental Local 16")
                return (200, "text/event-stream", body)
            default:
                return Self.json("{}")
            }
        }

        let cache1 = SQLiteThreadCache(fileURL: dbURL, scope: { connection.cacheScopeKey }, coalesceInterval: 0)
        let sessions1 = SessionStore(connection: connection, cache: cache1)
        let loaded = await sessions1.loadThread(id: "local-t1")
        XCTAssertTrue(loaded)
        XCTAssertEqual(messagesFetches, 1)
        await cache1.flush()

        let cache2 = SQLiteThreadCache(fileURL: dbURL, scope: { connection.cacheScopeKey }, coalesceInterval: 0)
        let sessions2 = SessionStore(connection: connection, cache: cache2)
        let streams2 = StreamCoordinator(connection: connection, sessionStore: sessions2, toastStore: ToastStore())
        defer { streams2.clear() }

        await streams2.openThread("local-t1")
        XCTAssertEqual(sessionChecks, 0, "A canonical checkpoint resumes without a metadata request")
        XCTAssertEqual(messagesFetches, 1, "Unchanged idle Local thread must skip full /messages re-fetch")
        XCTAssertEqual(sessions2.details["local-t1"]?.messages.map(\.seq), [1, 2])

        for _ in 0..<100 where streams2.events(for: "local-t1").last?.seq != 16 {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(eventQueries.first, "format=session&after_seq=15")
        XCTAssertEqual(streams2.events(for: "local-t1").last?.seq, 16)
    }

    func testLocalBotSignalsConfirmFourSendsBeforeAnyHTTPResponse() async throws {
        // Local publishes an unnumbered assistant frame for a new message.
        // The request ID lives in /messages, not in that frame.
        var bot = makeSession(id: "bot", status: "running")
        bot.sourceType = "bot"
        let record = String(decoding: try JSONEncoder().encode(bot), as: UTF8.self)
        var submissions: [SubmitTurn] = []
        var held: [CheckedContinuation<Void, Never>] = []
        let connection = try await connectLocal { request in
            switch request.url?.path {
            case "/v1/threads/bot/turns":
                let turn = try JSONDecoder().decode(SubmitTurn.self, from: request.bodyData())
                submissions.append(turn)
                await withCheckedContinuation { held.append($0) }
                throw URLError(.timedOut)
            case "/v1/threads/bot/events":
                let signal = #"data: {"seq":0,"session_id":"bot","type":"assistant","at":"0001-01-01T00:00:00Z"}"#
                return (200, "text/event-stream", "event: assistant\n" + signal + "\n\n")
            case "/v1/threads/bot/messages":
                let query = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems
                let after = query?.first { $0.name == "after_seq" }?.value.flatMap(Int.init) ?? 0
                let rows = submissions.enumerated().filter { 22 + $0.offset * 2 > after }.map { index, turn in
                    #"{"seq":\#(1050 + index),"role":"user","content":"\#(turn.text)","client_message_id":"\#(turn.clientRequestID)","created_at":"2026-11-30T10:00:0\#(index)Z"}"#
                }
                let cursor = 20 + submissions.count * 2
                return Self.json(#"""
                {"session":\#(record),"messages":[\#(rows.joined(separator: ","))],"events":[],
                 "history_revision":1,"replay_cursor":\#(cursor),"server_head_seq":\#(cursor)}
                """#)
            default:
                XCTFail("Unexpected bot request \(request.url?.path ?? "")")
                throw URLError(.unsupportedURL)
            }
        }
        let sessions = SessionStore(connection: connection, cache: InMemoryThreadCache())
        let streams = StreamCoordinator(connection: connection, sessionStore: sessions, toastStore: ToastStore())
        defer {
            streams.clear()
            for request in held { request.resume() }
        }
        await sessions.loadThread(id: bot.id)
        let words = ["First", "Second", "Third", "Fourth"]
        let tasks = words.map { streams.sendMessage(sessionID: bot.id, text: $0, planRequested: false) }
        let ids = streams.sends(for: bot.id).map(\.sendID)
        // Reconnect at each message, with all POST responses still missing.
        for count in 1...words.count {
            let posted = await settles { held.count == count }
            guard posted else { return XCTFail("Send \(count) never reached the server") }
            XCTAssertEqual(submissions.map(\.text), Array(words.prefix(count)))
            let cursor = sessions.details[bot.id]?.replayCursor
            streams.subscribeEvents(for: bot.id, afterSeq: cursor)
            let received = await settles { sessions.details[bot.id]?.messages.count == count }
            guard received else { return XCTFail("Send \(count) never reconciled") }
            streams.disconnectEvents(for: bot.id)
        }
        XCTAssertEqual(submissions.map(\.text), words)
        XCTAssertEqual(submissions.map(\.clientRequestID), ids.map(\.uuidString))
        let log = BotChatBuilder.build(
            messages: sessions.details[bot.id]?.messages ?? [], events: [],
            sends: streams.sends(for: bot.id), sentIdentities: streams.sentIdentities(for: bot.id)
        )
        XCTAssertEqual(log.entries.map(\.id), ids.map(BotChatBuilder.sentEntryID))
        XCTAssertTrue(log.entries.compactMap(\.delivery).isEmpty)
        XCTAssertEqual(streams.sends(for: bot.id).map(\.delivery), Array(repeating: .accepted, count: words.count))
        for request in held { request.resume() }
        held.removeAll()
        for task in tasks {
            let failure = await task.value
            XCTAssertNil(failure)
        }
        XCTAssertTrue(streams.sends(for: bot.id).isEmpty)
    }

    func testReopeningLocalThreadRechecksARejectionDiscardedOnDesktop() async throws {
        let id = "plan"
        let timestamp = "2026-11-30T10:00:00Z"
        let connection = try await connectLocal { request in
            switch request.url?.path {
            case "/v1/threads/plan/messages":
                return Self.json(Self.localMessagesJSON(id: id, messageSeqs: [2], historyRevision: 2, latestEventSeq: 15))
            case "/v1/threads/plan":
                return Self.json(Self.sessionJSON(id: id, updatedAt: timestamp, status: "idle"))
            case "/v1/threads/plan/queue":
                return Self.json(ThreadWireFixture.queue())
            default:
                return Self.json("{}")
            }
        }
        let cache = SQLiteThreadCache(fileURL: dbURL, scope: { connection.cacheScopeKey }, coalesceInterval: 0)
        let session = makeSession(id: id, title: "Plan", updatedAt: timestamp)
        var cached = makeDetail(session: session, messageSeqs: [1, 2], latestEventSeq: 15)
        cached.messages[0].clientMessageID = "discarded"
        cached.outbox = [OutboxEntry(clientRequestID: "discarded", text: "Message-1", createdAt: timestamp, error: "Plan unavailable")]
        cache.setDetail(cached, for: id)
        await cache.flush()
        let sessions = SessionStore(connection: connection, cache: cache)
        let streams = StreamCoordinator(connection: connection, sessionStore: sessions, toastStore: ToastStore())
        defer { streams.clear() }
        await streams.openThread(id)
        XCTAssertEqual(sessions.details[id]?.messages.map(\.seq), [2])
        XCTAssertNil(sessions.details[id]?.outbox)
    }

    // MARK: - 7. Revision-Mismatch Clean Resync

    func testRevisionMismatchCleanlyResyncsCachedTranscriptWithoutMergingStaleHistory() async throws {
        var revision = 1
        var currentSeqs = [1, 2, 3]
        var updatedAt = "2026-11-30T10:00:00Z"
        let connection = try await connectLocal { request in
            switch request.url?.path {
            case "/v1/threads/rev-t1/queue":
                return Self.json(ThreadWireFixture.queue())
            case "/v1/threads/rev-t1/messages":
                if let query = request.url?.query, query.contains("before_seq") {
                    return Self.json(#"{"error":"session history changed"}"#, status: 409)
                }
                return Self.json(Self.localMessagesJSON(
                    id: "rev-t1",
                    messageSeqs: currentSeqs,
                    historyRevision: revision,
                    latestEventSeq: currentSeqs.last ?? 0,
                    updatedAt: updatedAt,
                    hasEarlier: revision == 1,
                    oldestSeq: revision == 1 ? 1 : 0
                ))
            case "/v1/threads/rev-t1":
                return Self.json(Self.sessionJSON(id: "rev-t1", updatedAt: updatedAt, status: "idle"))
            default:
                return Self.json("{}")
            }
        }

        let cache = SQLiteThreadCache(fileURL: dbURL, scope: { connection.cacheScopeKey }, coalesceInterval: 0)
        let sessions = SessionStore(connection: connection, cache: cache)

        let initialLoad = await sessions.loadThread(id: "rev-t1")
        XCTAssertTrue(initialLoad)
        XCTAssertEqual(sessions.details["rev-t1"]?.messages.map(\.seq), [1, 2, 3])
        XCTAssertEqual(sessions.details["rev-t1"]?.historyRevision, 1)
        await cache.flush()

        // Server compacts/rewrites history and bumps transcript_revision -> 2.
        revision = 2
        currentSeqs = [10, 11]
        updatedAt = "2026-11-30T10:05:00Z"

        // Trigger via 409 on earlier history pagination.
        await sessions.loadEarlierMessages(id: "rev-t1")
        await cache.flush()

        let resynced = try XCTUnwrap(sessions.details["rev-t1"])
        XCTAssertEqual(resynced.historyRevision, 2)
        XCTAssertEqual(resynced.messages.map(\.seq), [10, 11], "Stale revision-1 messages must not leak into revision-2 resync")
        XCTAssertFalse(resynced.hasEarlier)

        // Verify SQLite cache row was cleanly replaced as well.
        let reopened = SQLiteThreadCache(fileURL: dbURL, scope: { connection.cacheScopeKey }, coalesceInterval: 0)
        let persisted = try XCTUnwrap(reopened.detail(for: "rev-t1"))
        XCTAssertEqual(persisted.historyRevision, 2)
        XCTAssertEqual(persisted.messages.map(\.seq), [10, 11])
    }

    // MARK: - 8. Fast Thread-Safe ISODate Parser

    func testFastISODateParserMatchesStandardFormatsAndIsThreadSafe() async throws {
        let samples = [
            "2026-11-30T10:15:30Z",
            "2026-11-30T10:15:30.123456Z",
            "2026-11-30T18:15:30+08:00",
            "2026-11-30T05:15:30.500-05:00",
            "2024-02-29T23:59:59Z",
        ]
        let reference = ISO8601DateFormatter()
        reference.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plainReference = ISO8601DateFormatter()
        plainReference.formatOptions = [.withInternetDateTime]

        for sample in samples {
            let parsed = try XCTUnwrap(ISODate.parse(sample), "Failed to parse \(sample)")
            let expected = try XCTUnwrap(reference.date(from: sample) ?? plainReference.date(from: sample))
            XCTAssertEqual(parsed.timeIntervalSince1970, expected.timeIntervalSince1970, accuracy: 0.001, "Mismatch for \(sample)")
        }
        XCTAssertNil(ISODate.parse("2026-02-30T00:00:00Z"))
        XCTAssertNil(ISODate.parse("not-a-date"))

        await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    for _ in 0..<500 {
                        guard ISODate.parse("2026-11-30T10:15:30.123Z") != nil else {
                            return false
                        }
                    }
                    return true
                }
            }
            for await ok in group {
                XCTAssertTrue(ok)
            }
        }
    }

    // MARK: - Helpers

    private func connectLocal(
        handler: @escaping (URLRequest) async throws -> (Int, String, String)
    ) async throws -> ConnectionStore {
        CloudParityURLProtocol.handler = { request in
            switch request.url?.path {
            case "/.well-known/jaz-server":
                return Self.json(#"{"ok":true,"mode":"local","auth":"bearer","capabilities":{"pagination":true,"sse_resume":true,"queue_mutations":true}}"#)
            case "/health":
                return Self.json(#"{"ok":true,"auth_required":true}"#)
            case "/v1/auth/check":
                return Self.json(#"{"ok":true,"auth_kind":"bearer"}"#)
            default:
                return try await handler(request)
            }
        }
        let connection = ConnectionStore(settings: BackendSettings(defaults: defaults), session: transport)
        let error = await connection.connect(rawURL: endpoint, bearerToken: "local-token")
        XCTAssertNil(error)
        XCTAssertFalse(connection.isCloud)
        return connection
    }

    private func connectCloud(
        _ features: String,
        handler: @escaping (URLRequest) async throws -> (Int, String, String)
    ) async throws -> ConnectionStore {
        CloudParityURLProtocol.handler = { request in
            switch request.url?.path {
            case "/.well-known/jaz-server":
                return Self.json(#"{"ok":true,"mode":"cloud","auth":"bearer","capabilities":\#(features)}"#)
            case "/v1/auth/me":
                return Self.json(#"{"user_id":"user-1","org_id":"org-1","org_name":"Test Org","email":"user@example.invalid","role":"member"}"#)
            default:
                return try await handler(request)
            }
        }
        let connection = ConnectionStore(settings: BackendSettings(defaults: defaults), session: transport)
        let error = await connection.connect(rawURL: endpoint, bearerToken: "cloud-token")
        XCTAssertNil(error)
        XCTAssertTrue(connection.isCloud)
        return connection
    }

    private func makeSession(
        id: String,
        title: String? = nil,
        status: String = "idle",
        updatedAt: String = "2026-11-30T10:00:00Z"
    ) -> JazSession {
        JazSession(
            id: id,
            slug: id,
            title: title,
            status: status,
            runtime: "acp",
            createdAt: "2026-11-30T09:00:00Z",
            updatedAt: updatedAt,
            lastAttentionAt: updatedAt
        )
    }

    private func makeBot(id: String, name: String) -> Bot {
        Bot(
            id: id,
            kind: "bot",
            name: name,
            avatar: BotAvatar(shape: .blob, color: .teal),
            updatedAt: "2026-11-30T10:00:00Z"
        )
    }

    private func makeDetail(
        session: JazSession,
        messageSeqs: [Int],
        eventSeqs: [Int] = [],
        historyRevision: Int? = 1,
        latestEventSeq: Int? = nil,
        replayCursor: Int? = nil,
        contentPrefix: String = "Message"
    ) -> ThreadDetail {
        let messages = messageSeqs.map { seq in
            ChatMessage(
                seq: seq,
                role: seq.isMultiple(of: 2) ? "assistant" : "user",
                content: "\(contentPrefix)-\(seq)",
                createdAt: "2026-11-30T10:00:\(String(format: "%02d", seq % 60))Z"
            )
        }
        let events = eventSeqs.map { seq in
            SessionEvent(
                seq: seq,
                sessionID: session.id,
                type: "acp_thought",
                acp: ACPEvent(id: session.id, slug: session.id, agent: "codex", sessionID: session.id, state: "idle", thought: "Thought \(seq)"),
                at: "2026-11-30T10:00:\(String(format: "%02d", seq % 60))Z"
            )
        }
        return ThreadDetail(payload: SessionMessagesPayload(
            session: session,
            messages: messages,
            activity: [],
            events: events,
            acpState: session.status,
            hasEarlier: false,
            historyRevision: historyRevision,
            latestEventSeq: latestEventSeq ?? eventSeqs.last ?? messageSeqs.last,
            oldestSeq: eventSeqs.first,
            serverHead: replayCursor ?? latestEventSeq,
            replayCursor: replayCursor
        ))
    }

    private func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1_000.0 + Double(duration.components.attoseconds) / 1e15
    }

    private static func json(_ data: String, status: Int = 200) -> (Int, String, String) {
        (status, "application/json", data)
    }

    private static func sessionJSON(id: String, updatedAt: String, status: String) -> String {
        #"{"id":"\#(id)","slug":"\#(id)","status":"\#(status)","runtime":"acp","created_at":"2026-11-30T09:00:00Z","updated_at":"\#(updatedAt)","last_attention_at":"\#(updatedAt)"}"#
    }

    private static func localMessagesJSON(
        id: String,
        messageSeqs: [Int],
        historyRevision: Int,
        latestEventSeq: Int,
        updatedAt: String = "2026-11-30T10:00:00Z",
        hasEarlier: Bool = false,
        oldestSeq: Int = 0
    ) -> String {
        let msgs = messageSeqs.map { seq in
            let role = seq.isMultiple(of: 2) ? "assistant" : "user"
            return #"{"seq":\#(seq),"role":"\#(role)","content":"Msg \#(seq)","blocks":[],"created_at":"2026-11-30T10:00:\#(String(format: "%02d", seq % 60))Z"}"#
        }.joined(separator: ",")
        return """
        {"session":\(sessionJSON(id: id, updatedAt: updatedAt, status: "idle")),
         "messages":[\(msgs)],"events":[],"has_earlier":\(hasEarlier),
         "oldest_seq":\(oldestSeq),"replay_cursor":\(latestEventSeq),"server_head_seq":\(latestEventSeq),
         "history_revision":\(historyRevision),"latest_event_seq":\(latestEventSeq),"acp_state":"idle"}
        """
    }

    private static func cloudHistoryJSON(id: String, messageSeqs: [Int], checkpoint: Int, revision: Int) -> String {
        let msgs = messageSeqs.map { seq in
            #"{"seq":\#(seq),"role":"user","content":"Cloud \#(seq)","blocks":[],"created_at":"2026-11-30T10:00:00Z"}"#
        }.joined(separator: ",")
        return """
        {"session":{"id":"\(id)","slug":"\(id)","status":"idle","runtime":"acp","backend":"cloud",
         "created_at":"2026-11-30T09:00:00Z","updated_at":"2026-11-30T10:00:00Z","last_attention_at":"2026-11-30T10:00:00Z"},
         "messages":[\(msgs)],"events":[],"has_earlier":false,"oldest_seq":1,"server_head_seq":\(checkpoint),
         "replay_cursor":\(checkpoint),"last_seq":\(checkpoint),"latest_event_seq":\(checkpoint),
         "history_revision":\(revision),"acp_state":"idle"}
        """
    }

    private static func sseFrame(seq: Int, sessionID: String, text: String) -> String {
        "id: \(seq)\r\nevent: acp_thought\r\n"
            + #"data: {"seq":\#(seq),"session_id":"\#(sessionID)","type":"acp_thought","acp":{"id":"\#(sessionID)","slug":"\#(sessionID)","agent":"codex","session_id":"\#(sessionID)","state":"running","thought":"\#(text)"},"at":"2026-11-30T10:01:00Z"}"#
            + "\r\n\r\n"
    }
}
