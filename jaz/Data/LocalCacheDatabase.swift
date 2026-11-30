import Foundation
import os
import SQLite3

private let cacheDatabaseLog = Logger(subsystem: "jaz.ios", category: "LocalCacheDatabase")
private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Zero-dependency SQLite3 WAL cache backing thread lists, bot directories,
/// and bounded recent transcript slices with strict per-scope isolation.
///
/// Concurrency model:
/// - Writes serialize on a dedicated `.utility` background queue against `writerDB`.
/// - Reads use a separate `readerDB` connection in WAL `query_only` mode guarded
///   by an unfair lock, so point reads never wait on background streaming writes.
final class LocalCacheDatabase: @unchecked Sendable {
    static let currentSchemaVersion: Int32 = 1

    struct Limits: Equatable, Sendable {
        var maxThreadsPerScope: Int
        var maxTotalThreads: Int
        var maxTotalBytes: Int
        var maxMessagesPerThread: Int
        var maxEventsPerThread: Int
        var maxActivityPerThread: Int
        var maxBytesPerThread: Int

        static let `default` = Limits(
            maxThreadsPerScope: 100,
            maxTotalThreads: 250,
            maxTotalBytes: 48 * 1024 * 1024,
            maxMessagesPerThread: 120,
            maxEventsPerThread: 300,
            maxActivityPerThread: 100,
            maxBytesPerThread: 2 * 1024 * 1024
        )
    }

    struct TranscriptRow: Sendable {
        var scopeKey: String
        var threadID: String
        var isBot: Bool
        var historyRevision: Int?
        var latestEventSeq: Int?
        var serverHead: Int?
        var replayCursor: Int?
        var latestPageEventBoundary: Int
        var hasEarlier: Bool
        var beforeMessageSeq: Int?
        var beforeEventSeq: Int?
        var beforeSeq: Int?
        var sessionUpdatedAt: String
        var payload: Data
        var updatedAt: TimeInterval
    }

    struct Stats: Equatable, Sendable {
        var threadCount: Int
        var totalPayloadBytes: Int
        var schemaVersion: Int32
        var journalMode: String
    }

    let fileURL: URL
    let limits: Limits

    private let writerQueue = DispatchQueue(label: "jaz.sqlite-cache.writer", qos: .utility)
    private let readerLock = OSAllocatedUnfairLock<OpaquePointer?>(initialState: nil)
    private var writerDB: OpaquePointer?

    init(fileURL: URL, limits: Limits = .default) {
        self.fileURL = fileURL
        self.limits = limits
        openAndMigrate()
    }

    deinit {
        let reader = readerLock.withLock { pointer -> OpaquePointer? in
            let existing = pointer
            pointer = nil
            return existing
        }
        if let reader {
            sqlite3_close_v2(reader)
        }
        let writer = writerDB
        writerDB = nil
        if let writer {
            sqlite3_close_v2(writer)
        }
    }

    // MARK: - Synchronous WAL Reads

    func readThreadList(scopeKey: String, kind: String = "active") -> Data? {
        readerLock.withLock { db in
            guard let db else {
                return nil
            }
            let sql = "SELECT payload FROM thread_lists WHERE scope_key = ? AND kind = ?;"
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                return nil
            }
            defer {
                sqlite3_finalize(statement)
            }
            Self.bindText(statement, index: 1, value: scopeKey)
            Self.bindText(statement, index: 2, value: kind)
            guard sqlite3_step(statement) == SQLITE_ROW else {
                return nil
            }
            return Self.columnBlob(statement, index: 0)
        }
    }

    func readBotList(scopeKey: String) -> Data? {
        readerLock.withLock { db in
            guard let db else {
                return nil
            }
            let sql = "SELECT payload FROM bot_lists WHERE scope_key = ?;"
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                return nil
            }
            defer {
                sqlite3_finalize(statement)
            }
            Self.bindText(statement, index: 1, value: scopeKey)
            guard sqlite3_step(statement) == SQLITE_ROW else {
                return nil
            }
            return Self.columnBlob(statement, index: 0)
        }
    }

    func readTranscript(scopeKey: String, threadID: String, touchAccessTime: Bool = true) -> Data? {
        let data: Data? = readerLock.withLock { db in
            guard let db else {
                return nil
            }
            let sql = "SELECT payload FROM thread_transcripts WHERE scope_key = ? AND thread_id = ?;"
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                return nil
            }
            defer {
                sqlite3_finalize(statement)
            }
            Self.bindText(statement, index: 1, value: scopeKey)
            Self.bindText(statement, index: 2, value: threadID)
            guard sqlite3_step(statement) == SQLITE_ROW else {
                return nil
            }
            return Self.columnBlob(statement, index: 0)
        }
        if data != nil && touchAccessTime {
            let now = Date().timeIntervalSince1970
            writerQueue.async { [weak self] in
                self?.touchTranscriptOnWriterQueue(scopeKey: scopeKey, threadID: threadID, accessedAt: now)
            }
        }
        return data
    }

    func stats() -> Stats {
        readerLock.withLock { db in
            guard let db else {
                return Stats(threadCount: 0, totalPayloadBytes: 0, schemaVersion: 0, journalMode: "")
            }
            let count = Self.scalarInt(db, sql: "SELECT COUNT(*) FROM thread_transcripts;") ?? 0
            let bytes = Self.scalarInt(db, sql: "SELECT COALESCE(SUM(payload_bytes), 0) FROM thread_transcripts;") ?? 0
            let version = Int32(Self.scalarInt(db, sql: "PRAGMA user_version;") ?? 0)
            let mode = Self.scalarText(db, sql: "PRAGMA journal_mode;") ?? ""
            return Stats(threadCount: count, totalPayloadBytes: bytes, schemaVersion: version, journalMode: mode)
        }
    }

    // MARK: - Asynchronous Serialized Writes

    func writeThreadList(scopeKey: String, kind: String = "active", payload: Data, updatedAt: TimeInterval = Date().timeIntervalSince1970) {
        writerQueue.async { [weak self] in
            self?.writeThreadListOnWriterQueue(scopeKey: scopeKey, kind: kind, payload: payload, updatedAt: updatedAt)
        }
    }

    func writeBotList(scopeKey: String, payload: Data, updatedAt: TimeInterval = Date().timeIntervalSince1970) {
        writerQueue.async { [weak self] in
            self?.writeBotListOnWriterQueue(scopeKey: scopeKey, payload: payload, updatedAt: updatedAt)
        }
    }

    func writeTranscript(_ row: TranscriptRow) {
        writerQueue.async { [weak self] in
            self?.writeTranscriptOnWriterQueue(row)
        }
    }

    func deleteTranscript(scopeKey: String, threadID: String) {
        writerQueue.async { [weak self] in
            self?.deleteTranscriptOnWriterQueue(scopeKey: scopeKey, threadID: threadID)
        }
    }

    func deleteScope(_ scopeKey: String) {
        writerQueue.async { [weak self] in
            self?.deleteScopeOnWriterQueue(scopeKey)
        }
    }

    func deleteScopes(matchingServer baseURL: String) {
        let normalized = BackendSettings.normalizeBaseURL(baseURL)
        guard !normalized.isEmpty else {
            return
        }
        let localScope = "local|\(normalized)"
        let cloudPrefix = "cloud|\(normalized)|"
        writerQueue.async { [weak self] in
            self?.deleteServerScopesOnWriterQueue(localScope: localScope, cloudPrefix: cloudPrefix)
        }
    }

    func deleteAll() {
        writerQueue.async { [weak self] in
            self?.deleteAllOnWriterQueue()
        }
    }

    /// Waits until all queued background writes have committed to SQLite.
    func flush() async {
        await withCheckedContinuation { continuation in
            writerQueue.async {
                continuation.resume()
            }
        }
    }

    // MARK: - Setup & Migrations

    private func openAndMigrate() {
        writerQueue.sync {
            if !configureConnections() {
                cacheDatabaseLog.error("sqlite_cache_recovering path=\(self.fileURL.lastPathComponent, privacy: .public)")
                removeDatabaseFiles()
                _ = configureConnections()
            }
        }
    }

    private func configureConnections() -> Bool {
        closeConnections()
        let directory = fileURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            cacheDatabaseLog.error("sqlite_mkdir_failed error=\(error.localizedDescription, privacy: .public)")
            return false
        }

        var writer: OpaquePointer?
        let openFlags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(fileURL.path, &writer, openFlags, nil) == SQLITE_OK, let writer else {
            if let writer {
                sqlite3_close_v2(writer)
            }
            return false
        }

        let setupPRAGMAs = """
        PRAGMA busy_timeout = 2000;
        PRAGMA journal_mode = WAL;
        PRAGMA synchronous = NORMAL;
        PRAGMA temp_store = MEMORY;
        PRAGMA foreign_keys = ON;
        """
        guard Self.exec(writer, sql: setupPRAGMAs) else {
            sqlite3_close_v2(writer)
            return false
        }

        guard migrateSchema(writer) else {
            sqlite3_close_v2(writer)
            return false
        }

        var reader: OpaquePointer?
        let readerFlags = SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(fileURL.path, &reader, readerFlags, nil) == SQLITE_OK, let reader else {
            if let reader {
                sqlite3_close_v2(reader)
            }
            sqlite3_close_v2(writer)
            return false
        }

        guard Self.exec(reader, sql: "PRAGMA busy_timeout = 500; PRAGMA query_only = ON;") else {
            sqlite3_close_v2(reader)
            sqlite3_close_v2(writer)
            return false
        }

        writerDB = writer
        readerLock.withLock { $0 = reader }
        return true
    }

    private func closeConnections() {
        let reader = readerLock.withLock { pointer -> OpaquePointer? in
            let existing = pointer
            pointer = nil
            return existing
        }
        if let reader {
            sqlite3_close_v2(reader)
        }
        if let writer = writerDB {
            writerDB = nil
            sqlite3_close_v2(writer)
        }
    }

    private func removeDatabaseFiles() {
        closeConnections()
        let manager = FileManager.default
        let paths = [
            fileURL.path,
            fileURL.path + "-wal",
            fileURL.path + "-shm",
        ]
        for path in paths {
            try? manager.removeItem(atPath: path)
        }
    }

    private func migrateSchema(_ db: OpaquePointer) -> Bool {
        guard let versionValue = Self.scalarInt(db, sql: "PRAGMA user_version;") else {
            return false
        }
        let version = Int32(versionValue)
        if version == Self.currentSchemaVersion {
            return verifyTablesExist(db)
        }
        if version > Self.currentSchemaVersion {
            return false
        }

        guard Self.exec(db, sql: "BEGIN IMMEDIATE;") else {
            return false
        }
        var succeeded = false
        defer {
            if !succeeded {
                _ = Self.exec(db, sql: "ROLLBACK;")
            }
        }

        if version < 1 {
            let v1SQL = """
            CREATE TABLE IF NOT EXISTS thread_lists (
                scope_key TEXT NOT NULL,
                kind TEXT NOT NULL,
                payload BLOB NOT NULL,
                payload_bytes INTEGER NOT NULL,
                updated_at REAL NOT NULL,
                PRIMARY KEY (scope_key, kind)
            );
            CREATE TABLE IF NOT EXISTS bot_lists (
                scope_key TEXT NOT NULL PRIMARY KEY,
                payload BLOB NOT NULL,
                payload_bytes INTEGER NOT NULL,
                updated_at REAL NOT NULL
            );
            CREATE TABLE IF NOT EXISTS thread_transcripts (
                scope_key TEXT NOT NULL,
                thread_id TEXT NOT NULL,
                is_bot INTEGER NOT NULL DEFAULT 0,
                history_revision INTEGER,
                latest_event_seq INTEGER,
                server_head INTEGER,
                replay_cursor INTEGER,
                latest_page_event_boundary INTEGER NOT NULL DEFAULT 0,
                has_earlier INTEGER NOT NULL DEFAULT 0,
                before_message_seq INTEGER,
                before_event_seq INTEGER,
                before_seq INTEGER,
                session_updated_at TEXT NOT NULL DEFAULT '',
                payload BLOB NOT NULL,
                payload_bytes INTEGER NOT NULL,
                last_accessed_at REAL NOT NULL,
                updated_at REAL NOT NULL,
                PRIMARY KEY (scope_key, thread_id)
            );
            CREATE INDEX IF NOT EXISTS idx_thread_transcripts_lru
                ON thread_transcripts (last_accessed_at ASC);
            CREATE INDEX IF NOT EXISTS idx_thread_transcripts_scope_lru
                ON thread_transcripts (scope_key, last_accessed_at ASC);
            PRAGMA user_version = 1;
            """
            guard Self.exec(db, sql: v1SQL) else {
                return false
            }
        }

        guard Self.exec(db, sql: "COMMIT;") else {
            return false
        }
        succeeded = true
        return true
    }

    private func verifyTablesExist(_ db: OpaquePointer) -> Bool {
        let count = Self.scalarInt(
            db,
            sql: "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name IN ('thread_lists', 'bot_lists', 'thread_transcripts');"
        )
        return count == 3
    }

    // MARK: - Writer Queue Operations

    private func writeThreadListOnWriterQueue(scopeKey: String, kind: String, payload: Data, updatedAt: TimeInterval) {
        guard let db = writerDB else {
            return
        }
        let sql = """
        INSERT INTO thread_lists (scope_key, kind, payload, payload_bytes, updated_at)
        VALUES (?, ?, ?, ?, ?)
        ON CONFLICT(scope_key, kind) DO UPDATE SET
            payload = excluded.payload,
            payload_bytes = excluded.payload_bytes,
            updated_at = excluded.updated_at;
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            return
        }
        defer {
            sqlite3_finalize(statement)
        }
        Self.bindText(statement, index: 1, value: scopeKey)
        Self.bindText(statement, index: 2, value: kind)
        Self.bindBlob(statement, index: 3, data: payload)
        sqlite3_bind_int64(statement, 4, Int64(payload.count))
        sqlite3_bind_double(statement, 5, updatedAt)
        _ = sqlite3_step(statement)
    }

    private func writeBotListOnWriterQueue(scopeKey: String, payload: Data, updatedAt: TimeInterval) {
        guard let db = writerDB else {
            return
        }
        let sql = """
        INSERT INTO bot_lists (scope_key, payload, payload_bytes, updated_at)
        VALUES (?, ?, ?, ?)
        ON CONFLICT(scope_key) DO UPDATE SET
            payload = excluded.payload,
            payload_bytes = excluded.payload_bytes,
            updated_at = excluded.updated_at;
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            return
        }
        defer {
            sqlite3_finalize(statement)
        }
        Self.bindText(statement, index: 1, value: scopeKey)
        Self.bindBlob(statement, index: 2, data: payload)
        sqlite3_bind_int64(statement, 3, Int64(payload.count))
        sqlite3_bind_double(statement, 4, updatedAt)
        _ = sqlite3_step(statement)
    }

    private func writeTranscriptOnWriterQueue(_ row: TranscriptRow) {
        guard let db = writerDB else {
            return
        }
        guard Self.exec(db, sql: "BEGIN IMMEDIATE;") else {
            return
        }
        var committed = false
        defer {
            if !committed {
                _ = Self.exec(db, sql: "ROLLBACK;")
            }
        }

        let sql = """
        INSERT INTO thread_transcripts (
            scope_key, thread_id, is_bot, history_revision, latest_event_seq,
            server_head, replay_cursor, latest_page_event_boundary, has_earlier,
            before_message_seq, before_event_seq, before_seq, session_updated_at,
            payload, payload_bytes, last_accessed_at, updated_at
        )
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(scope_key, thread_id) DO UPDATE SET
            is_bot = excluded.is_bot,
            history_revision = excluded.history_revision,
            latest_event_seq = excluded.latest_event_seq,
            server_head = excluded.server_head,
            replay_cursor = excluded.replay_cursor,
            latest_page_event_boundary = excluded.latest_page_event_boundary,
            has_earlier = excluded.has_earlier,
            before_message_seq = excluded.before_message_seq,
            before_event_seq = excluded.before_event_seq,
            before_seq = excluded.before_seq,
            session_updated_at = excluded.session_updated_at,
            payload = excluded.payload,
            payload_bytes = excluded.payload_bytes,
            last_accessed_at = excluded.last_accessed_at,
            updated_at = excluded.updated_at;
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            return
        }
        defer {
            sqlite3_finalize(statement)
        }
        Self.bindText(statement, index: 1, value: row.scopeKey)
        Self.bindText(statement, index: 2, value: row.threadID)
        sqlite3_bind_int(statement, 3, row.isBot ? 1 : 0)
        Self.bindOptionalInt(statement, index: 4, value: row.historyRevision)
        Self.bindOptionalInt(statement, index: 5, value: row.latestEventSeq)
        Self.bindOptionalInt(statement, index: 6, value: row.serverHead)
        Self.bindOptionalInt(statement, index: 7, value: row.replayCursor)
        sqlite3_bind_int64(statement, 8, Int64(row.latestPageEventBoundary))
        sqlite3_bind_int(statement, 9, row.hasEarlier ? 1 : 0)
        Self.bindOptionalInt(statement, index: 10, value: row.beforeMessageSeq)
        Self.bindOptionalInt(statement, index: 11, value: row.beforeEventSeq)
        Self.bindOptionalInt(statement, index: 12, value: row.beforeSeq)
        Self.bindText(statement, index: 13, value: row.sessionUpdatedAt)
        Self.bindBlob(statement, index: 14, data: row.payload)
        sqlite3_bind_int64(statement, 15, Int64(row.payload.count))
        sqlite3_bind_double(statement, 16, row.updatedAt)
        sqlite3_bind_double(statement, 17, row.updatedAt)
        guard sqlite3_step(statement) == SQLITE_DONE else {
            return
        }

        evictIfNeeded(db, scopeKey: row.scopeKey)
        if Self.exec(db, sql: "COMMIT;") {
            committed = true
        }
    }

    private func touchTranscriptOnWriterQueue(scopeKey: String, threadID: String, accessedAt: TimeInterval) {
        guard let db = writerDB else {
            return
        }
        let sql = "UPDATE thread_transcripts SET last_accessed_at = ? WHERE scope_key = ? AND thread_id = ?;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            return
        }
        defer {
            sqlite3_finalize(statement)
        }
        sqlite3_bind_double(statement, 1, accessedAt)
        Self.bindText(statement, index: 2, value: scopeKey)
        Self.bindText(statement, index: 3, value: threadID)
        _ = sqlite3_step(statement)
    }

    private func deleteTranscriptOnWriterQueue(scopeKey: String, threadID: String) {
        guard let db = writerDB else {
            return
        }
        let sql = "DELETE FROM thread_transcripts WHERE scope_key = ? AND thread_id = ?;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            return
        }
        defer {
            sqlite3_finalize(statement)
        }
        Self.bindText(statement, index: 1, value: scopeKey)
        Self.bindText(statement, index: 2, value: threadID)
        _ = sqlite3_step(statement)
    }

    private func deleteScopeOnWriterQueue(_ scopeKey: String) {
        guard let db = writerDB else {
            return
        }
        guard Self.exec(db, sql: "BEGIN IMMEDIATE;") else {
            return
        }
        let tables = ["thread_lists", "bot_lists", "thread_transcripts"]
        for table in tables {
            let sql = "DELETE FROM \(table) WHERE scope_key = ?;"
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                _ = Self.exec(db, sql: "ROLLBACK;")
                return
            }
            Self.bindText(statement, index: 1, value: scopeKey)
            _ = sqlite3_step(statement)
            sqlite3_finalize(statement)
        }
        _ = Self.exec(db, sql: "COMMIT;")
    }

    private func deleteServerScopesOnWriterQueue(localScope: String, cloudPrefix: String) {
        guard let db = writerDB else {
            return
        }
        guard Self.exec(db, sql: "BEGIN IMMEDIATE;") else {
            return
        }
        let pattern = cloudPrefix + "%"
        let tables = ["thread_lists", "bot_lists", "thread_transcripts"]
        for table in tables {
            let sql = "DELETE FROM \(table) WHERE scope_key = ? OR scope_key LIKE ?;"
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                _ = Self.exec(db, sql: "ROLLBACK;")
                return
            }
            Self.bindText(statement, index: 1, value: localScope)
            Self.bindText(statement, index: 2, value: pattern)
            _ = sqlite3_step(statement)
            sqlite3_finalize(statement)
        }
        _ = Self.exec(db, sql: "COMMIT;")
    }

    private func deleteAllOnWriterQueue() {
        guard let db = writerDB else {
            return
        }
        let sql = """
        BEGIN IMMEDIATE;
        DELETE FROM thread_lists;
        DELETE FROM bot_lists;
        DELETE FROM thread_transcripts;
        COMMIT;
        """
        _ = Self.exec(db, sql: sql)
    }

    private func evictIfNeeded(_ db: OpaquePointer, scopeKey: String) {
        if limits.maxThreadsPerScope > 0 {
            let sql = """
            DELETE FROM thread_transcripts
            WHERE rowid IN (
                SELECT rowid FROM thread_transcripts
                WHERE scope_key = ?
                ORDER BY last_accessed_at DESC
                LIMIT -1 OFFSET ?
            );
            """
            var statement: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement {
                Self.bindText(statement, index: 1, value: scopeKey)
                sqlite3_bind_int64(statement, 2, Int64(limits.maxThreadsPerScope))
                _ = sqlite3_step(statement)
                sqlite3_finalize(statement)
            }
        }

        if limits.maxTotalThreads > 0 {
            let sql = """
            DELETE FROM thread_transcripts
            WHERE rowid IN (
                SELECT rowid FROM thread_transcripts
                ORDER BY last_accessed_at DESC
                LIMIT -1 OFFSET ?
            );
            """
            var statement: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement {
                sqlite3_bind_int64(statement, 1, Int64(limits.maxTotalThreads))
                _ = sqlite3_step(statement)
                sqlite3_finalize(statement)
            }
        }

        if limits.maxTotalBytes > 0 {
            evictToByteBudget(db, maxBytes: limits.maxTotalBytes)
        }
    }

    private func evictToByteBudget(_ db: OpaquePointer, maxBytes: Int) {
        guard var totalBytes = Self.scalarInt(db, sql: "SELECT COALESCE(SUM(payload_bytes), 0) FROM thread_transcripts;"),
              totalBytes > maxBytes
        else {
            return
        }
        let selectSQL = "SELECT rowid, payload_bytes FROM thread_transcripts ORDER BY last_accessed_at ASC;"
        var selectStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, selectSQL, -1, &selectStmt, nil) == SQLITE_OK, let selectStmt else {
            return
        }
        var rowIDsToDelete: [Int64] = []
        while totalBytes > maxBytes && sqlite3_step(selectStmt) == SQLITE_ROW {
            let rowID = sqlite3_column_int64(selectStmt, 0)
            let rowBytes = Int(sqlite3_column_int64(selectStmt, 1))
            rowIDsToDelete.append(rowID)
            totalBytes -= rowBytes
        }
        sqlite3_finalize(selectStmt)

        guard !rowIDsToDelete.isEmpty else {
            return
        }
        let deleteSQL = "DELETE FROM thread_transcripts WHERE rowid = ?;"
        var deleteStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, deleteSQL, -1, &deleteStmt, nil) == SQLITE_OK, let deleteStmt else {
            return
        }
        defer {
            sqlite3_finalize(deleteStmt)
        }
        for rowID in rowIDsToDelete {
            sqlite3_reset(deleteStmt)
            sqlite3_bind_int64(deleteStmt, 1, rowID)
            _ = sqlite3_step(deleteStmt)
        }
    }

    // MARK: - SQLite Helpers

    private static func exec(_ db: OpaquePointer, sql: String) -> Bool {
        sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    }

    private static func scalarInt(_ db: OpaquePointer, sql: String) -> Int? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            return nil
        }
        defer {
            sqlite3_finalize(statement)
        }
        guard sqlite3_step(statement) == SQLITE_ROW else {
            return nil
        }
        return Int(sqlite3_column_int64(statement, 0))
    }

    private static func scalarText(_ db: OpaquePointer, sql: String) -> String? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            return nil
        }
        defer {
            sqlite3_finalize(statement)
        }
        guard sqlite3_step(statement) == SQLITE_ROW, let raw = sqlite3_column_text(statement, 0) else {
            return nil
        }
        return String(cString: raw)
    }

    private static func bindText(_ statement: OpaquePointer, index: Int32, value: String) {
        value.withCString { pointer in
            _ = sqlite3_bind_text(statement, index, pointer, -1, sqliteTransient)
        }
    }

    private static func bindOptionalInt(_ statement: OpaquePointer, index: Int32, value: Int?) {
        if let value {
            sqlite3_bind_int64(statement, index, Int64(value))
        } else {
            sqlite3_bind_null(statement, index)
        }
    }

    private static func bindBlob(_ statement: OpaquePointer, index: Int32, data: Data) {
        if data.isEmpty {
            sqlite3_bind_blob(statement, index, nil, 0, sqliteTransient)
            return
        }
        data.withUnsafeBytes { rawBuffer in
            _ = sqlite3_bind_blob(statement, index, rawBuffer.baseAddress, Int32(rawBuffer.count), sqliteTransient)
        }
    }

    private static func columnBlob(_ statement: OpaquePointer, index: Int32) -> Data? {
        let count = Int(sqlite3_column_bytes(statement, index))
        guard count > 0, let bytes = sqlite3_column_blob(statement, index) else {
            return count == 0 ? Data() : nil
        }
        return Data(bytes: bytes, count: count)
    }
}
