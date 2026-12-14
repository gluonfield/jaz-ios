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
nonisolated final class LocalCacheDatabase: @unchecked Sendable {
    static let currentSchemaVersion: Int32 = 4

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
        var replayCursor: Int?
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

    let writerQueue = DispatchQueue(label: "jaz.sqlite-cache.writer", qos: .utility)
    let readerLock = OSAllocatedUnfairLock<OpaquePointer?>(initialState: nil)
    var writerDB: OpaquePointer?

    private static let scopedTables = [
        "thread_lists",
        "bot_lists",
        "thread_transcripts",
        "project_lists",
        "project_details",
        "project_documents",
        "project_files",
        "project_overviews",
    ]

    init(fileURL: URL, limits: Limits = .default) {
        self.fileURL = fileURL
        self.limits = limits
        openAndMigrate()
    }

    deinit {
        closeConnections()
    }

    // MARK: - Synchronous WAL Reads

    func readThreadList(scopeKey: String, kind: String = "active") -> Data? {
        readerLock.withLock { db in
            guard let db else {
                return nil
            }
            return Self.withStatement(db, sql: "SELECT payload FROM thread_lists WHERE scope_key = ? AND kind = ?;") { stmt in
                Self.bindText(stmt, index: 1, value: scopeKey)
                Self.bindText(stmt, index: 2, value: kind)
                guard sqlite3_step(stmt) == SQLITE_ROW else {
                    return nil
                }
                return Self.columnBlob(stmt, index: 0)
            } ?? nil
        }
    }

    func readBotList(scopeKey: String) -> Data? {
        readerLock.withLock { db in
            guard let db else {
                return nil
            }
            return Self.withStatement(db, sql: "SELECT payload FROM bot_lists WHERE scope_key = ?;") { stmt in
                Self.bindText(stmt, index: 1, value: scopeKey)
                guard sqlite3_step(stmt) == SQLITE_ROW else {
                    return nil
                }
                return Self.columnBlob(stmt, index: 0)
            } ?? nil
        }
    }

    func readTranscript(scopeKey: String, threadID: String, touchAccessTime: Bool = true) -> Data? {
        let data: Data? = readerLock.withLock { db in
            guard let db else {
                return nil
            }
            return Self.withStatement(db, sql: "SELECT payload FROM thread_transcripts WHERE scope_key = ? AND thread_id = ?;") { stmt in
                Self.bindText(stmt, index: 1, value: scopeKey)
                Self.bindText(stmt, index: 2, value: threadID)
                guard sqlite3_step(stmt) == SQLITE_ROW else {
                    return nil
                }
                return Self.columnBlob(stmt, index: 0)
            } ?? nil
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
        guard let matchers = CacheScopeKey.serverMatchers(for: baseURL) else {
            return
        }
        writerQueue.async { [weak self] in
            self?.deleteServerScopesOnWriterQueue(localScope: matchers.localScope, cloudPrefix: matchers.cloudPrefix)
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
            do {
                try prepareProtectedStorage()
                if try !configureConnections() {
                    cacheDatabaseLog.error("sqlite_cache_recovering path=\(self.fileURL.lastPathComponent, privacy: .public)")
                    removeDatabaseFiles()
                    _ = try configureConnections()
                }
            } catch {
                cacheDatabaseLog.error("sqlite_cache_protection_failed error=\(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private var databasePaths: [String] {
        ["", "-wal", "-shm", "-journal"].map { fileURL.path + $0 }
    }

    private func prepareProtectedStorage() throws {
        let manager = FileManager.default
        var directory = fileURL.deletingLastPathComponent()
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        var resources = URLResourceValues()
        resources.isExcludedFromBackup = true
        try directory.setResourceValues(resources)
        try protectDatabaseFiles()
    }

    private func protectDatabaseFiles() throws {
        let manager = FileManager.default
        for path in databasePaths where manager.fileExists(atPath: path) {
            try manager.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: path
            )
        }
    }

    private func openProtectedConnection(flags: Int32) -> OpaquePointer? {
        var connection: OpaquePointer?
        let protectedFlags = flags | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_FILEPROTECTION_COMPLETEUNTILFIRSTUSERAUTHENTICATION
        guard sqlite3_open_v2(fileURL.path, &connection, protectedFlags, nil) == SQLITE_OK else {
            if let connection {
                sqlite3_close_v2(connection)
            }
            return nil
        }
        return connection
    }

    private func configureConnections() throws -> Bool {
        guard let writer = openProtectedConnection(flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE) else {
            return false
        }
        // Until setup succeeds, this function owns both handles.
        var pendingReader: OpaquePointer?
        defer {
            if writerDB == nil {
                if let pendingReader {
                    sqlite3_close_v2(pendingReader)
                }
                sqlite3_close_v2(writer)
            }
        }
        let setupPRAGMAs = """
        PRAGMA busy_timeout = 2000;
        PRAGMA journal_mode = WAL;
        PRAGMA synchronous = NORMAL;
        PRAGMA temp_store = MEMORY;
        PRAGMA foreign_keys = ON;
        """
        guard Self.exec(writer, sql: setupPRAGMAs),
              migrateSchema(writer),
              let reader = openProtectedConnection(flags: SQLITE_OPEN_READONLY)
        else {
            return false
        }
        pendingReader = reader
        guard Self.exec(reader, sql: "PRAGMA busy_timeout = 500; PRAGMA query_only = ON;") else {
            return false
        }

        // Cover WAL sidecars created during setup. The open flags protect any
        // SQLite creates later.
        try protectDatabaseFiles()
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
        for path in databasePaths {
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
        return Self.inTransaction(db) {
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
                    replay_cursor INTEGER,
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
            if version < 2 {
                let v2SQL = """
                CREATE TABLE IF NOT EXISTS project_lists (
                    scope_key TEXT NOT NULL,
                    kind TEXT NOT NULL,
                    payload BLOB NOT NULL,
                    payload_bytes INTEGER NOT NULL,
                    updated_at REAL NOT NULL,
                    PRIMARY KEY (scope_key, kind)
                );
                CREATE TABLE IF NOT EXISTS project_details (
                    scope_key TEXT NOT NULL,
                    project_id TEXT NOT NULL,
                    payload BLOB NOT NULL,
                    payload_bytes INTEGER NOT NULL,
                    updated_at REAL NOT NULL,
                    PRIMARY KEY (scope_key, project_id)
                );
                CREATE TABLE IF NOT EXISTS project_documents (
                    scope_key TEXT NOT NULL,
                    project_id TEXT NOT NULL,
                    kind TEXT NOT NULL,
                    payload BLOB NOT NULL,
                    payload_bytes INTEGER NOT NULL,
                    updated_at REAL NOT NULL,
                    PRIMARY KEY (scope_key, project_id, kind)
                );
                CREATE TABLE IF NOT EXISTS project_files (
                    scope_key TEXT NOT NULL,
                    project_id TEXT NOT NULL,
                    dir_path TEXT NOT NULL,
                    payload BLOB NOT NULL,
                    payload_bytes INTEGER NOT NULL,
                    updated_at REAL NOT NULL,
                    PRIMARY KEY (scope_key, project_id, dir_path)
                );
                PRAGMA user_version = 2;
                """
                guard Self.exec(db, sql: v2SQL) else {
                    return false
                }
            }
            if version < 3 {
                let v3SQL = """
                CREATE TABLE IF NOT EXISTS project_overviews (
                    scope_key TEXT NOT NULL,
                    project_id TEXT NOT NULL,
                    payload BLOB NOT NULL,
                    payload_bytes INTEGER NOT NULL,
                    updated_at REAL NOT NULL,
                    PRIMARY KEY (scope_key, project_id)
                );
                PRAGMA user_version = 3;
                """
                guard Self.exec(db, sql: v3SQL) else {
                    return false
                }
            }
            if version < 4 {
                // Legacy Cloud payloads can include other members' threads without an owner field.
                let v4SQL = """
                DELETE FROM thread_lists WHERE scope_key GLOB 'cloud|*';
                DELETE FROM thread_transcripts WHERE scope_key GLOB 'cloud|*' AND is_bot = 0;
                DELETE FROM project_overviews WHERE scope_key GLOB 'cloud|*';
                PRAGMA user_version = 4;
                """
                guard Self.exec(db, sql: v4SQL) else {
                    return false
                }
            }
            return true
        }
    }

    private func verifyTablesExist(_ db: OpaquePointer) -> Bool {
        let names = Self.scopedTables.map { "'\($0)'" }.joined(separator: ", ")
        let count = Self.scalarInt(
            db,
            sql: "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name IN (\(names));"
        )
        return count == Self.scopedTables.count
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
        _ = Self.withStatement(db, sql: sql) { stmt in
            Self.bindText(stmt, index: 1, value: scopeKey)
            Self.bindText(stmt, index: 2, value: kind)
            Self.bindBlob(stmt, index: 3, data: payload)
            sqlite3_bind_int64(stmt, 4, Int64(payload.count))
            sqlite3_bind_double(stmt, 5, updatedAt)
            _ = sqlite3_step(stmt)
        }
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
        _ = Self.withStatement(db, sql: sql) { stmt in
            Self.bindText(stmt, index: 1, value: scopeKey)
            Self.bindBlob(stmt, index: 2, data: payload)
            sqlite3_bind_int64(stmt, 3, Int64(payload.count))
            sqlite3_bind_double(stmt, 4, updatedAt)
            _ = sqlite3_step(stmt)
        }
    }

    private func writeTranscriptOnWriterQueue(_ row: TranscriptRow) {
        guard let db = writerDB else {
            return
        }
        let sql = """
        INSERT INTO thread_transcripts (
            scope_key, thread_id, is_bot, history_revision, latest_event_seq,
            replay_cursor, session_updated_at, payload, payload_bytes,
            last_accessed_at, updated_at
        )
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(scope_key, thread_id) DO UPDATE SET
            is_bot = excluded.is_bot,
            history_revision = excluded.history_revision,
            latest_event_seq = excluded.latest_event_seq,
            replay_cursor = excluded.replay_cursor,
            session_updated_at = excluded.session_updated_at,
            payload = excluded.payload,
            payload_bytes = excluded.payload_bytes,
            last_accessed_at = excluded.last_accessed_at,
            updated_at = excluded.updated_at;
        """
        _ = Self.inTransaction(db) {
            let inserted = Self.withStatement(db, sql: sql) { stmt in
                Self.bindText(stmt, index: 1, value: row.scopeKey)
                Self.bindText(stmt, index: 2, value: row.threadID)
                sqlite3_bind_int(stmt, 3, row.isBot ? 1 : 0)
                Self.bindOptionalInt(stmt, index: 4, value: row.historyRevision)
                Self.bindOptionalInt(stmt, index: 5, value: row.latestEventSeq)
                Self.bindOptionalInt(stmt, index: 6, value: row.replayCursor)
                Self.bindText(stmt, index: 7, value: row.sessionUpdatedAt)
                Self.bindBlob(stmt, index: 8, data: row.payload)
                sqlite3_bind_int64(stmt, 9, Int64(row.payload.count))
                sqlite3_bind_double(stmt, 10, row.updatedAt)
                sqlite3_bind_double(stmt, 11, row.updatedAt)
                return sqlite3_step(stmt) == SQLITE_DONE
            } ?? false
            guard inserted else {
                return false
            }
            evictIfNeeded(db, scopeKey: row.scopeKey)
            return true
        }
    }

    private func touchTranscriptOnWriterQueue(scopeKey: String, threadID: String, accessedAt: TimeInterval) {
        guard let db = writerDB else {
            return
        }
        let sql = "UPDATE thread_transcripts SET last_accessed_at = ? WHERE scope_key = ? AND thread_id = ?;"
        _ = Self.withStatement(db, sql: sql) { stmt in
            sqlite3_bind_double(stmt, 1, accessedAt)
            Self.bindText(stmt, index: 2, value: scopeKey)
            Self.bindText(stmt, index: 3, value: threadID)
            _ = sqlite3_step(stmt)
        }
    }

    private func deleteTranscriptOnWriterQueue(scopeKey: String, threadID: String) {
        guard let db = writerDB else {
            return
        }
        let sql = "DELETE FROM thread_transcripts WHERE scope_key = ? AND thread_id = ?;"
        _ = Self.withStatement(db, sql: sql) { stmt in
            Self.bindText(stmt, index: 1, value: scopeKey)
            Self.bindText(stmt, index: 2, value: threadID)
            _ = sqlite3_step(stmt)
        }
    }

    private func deleteScopeOnWriterQueue(_ scopeKey: String) {
        guard let db = writerDB else {
            return
        }
        _ = Self.inTransaction(db) {
            for table in Self.scopedTables {
                let sql = "DELETE FROM \(table) WHERE scope_key = ?;"
                let deleted = Self.withStatement(db, sql: sql) { stmt in
                    Self.bindText(stmt, index: 1, value: scopeKey)
                    return sqlite3_step(stmt) == SQLITE_DONE
                } ?? false
                guard deleted else {
                    return false
                }
            }
            return true
        }
    }

    private func deleteServerScopesOnWriterQueue(localScope: String, cloudPrefix: String) {
        guard let db = writerDB else {
            return
        }
        _ = Self.inTransaction(db) {
            for table in Self.scopedTables {
                let sql = "DELETE FROM \(table) WHERE scope_key = ? OR substr(scope_key, 1, length(?)) = ?;"
                let deleted = Self.withStatement(db, sql: sql) { stmt in
                    Self.bindText(stmt, index: 1, value: localScope)
                    Self.bindText(stmt, index: 2, value: cloudPrefix)
                    Self.bindText(stmt, index: 3, value: cloudPrefix)
                    return sqlite3_step(stmt) == SQLITE_DONE
                } ?? false
                guard deleted else {
                    return false
                }
            }
            return true
        }
    }

    private func deleteAllOnWriterQueue() {
        guard let db = writerDB else {
            return
        }
        _ = Self.inTransaction(db) {
            for table in Self.scopedTables {
                guard Self.exec(db, sql: "DELETE FROM \(table);") else {
                    return false
                }
            }
            return true
        }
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
            _ = Self.withStatement(db, sql: sql) { stmt in
                Self.bindText(stmt, index: 1, value: scopeKey)
                sqlite3_bind_int64(stmt, 2, Int64(limits.maxThreadsPerScope))
                _ = sqlite3_step(stmt)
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
            _ = Self.withStatement(db, sql: sql) { stmt in
                sqlite3_bind_int64(stmt, 1, Int64(limits.maxTotalThreads))
                _ = sqlite3_step(stmt)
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
        let rowIDsToDelete: [Int64] = Self.withStatement(db, sql: selectSQL) { stmt in
            var rowIDs: [Int64] = []
            while totalBytes > maxBytes && sqlite3_step(stmt) == SQLITE_ROW {
                let rowID = sqlite3_column_int64(stmt, 0)
                let rowBytes = Int(sqlite3_column_int64(stmt, 1))
                rowIDs.append(rowID)
                totalBytes -= rowBytes
            }
            return rowIDs
        } ?? []

        guard !rowIDsToDelete.isEmpty else {
            return
        }
        _ = Self.withStatement(db, sql: "DELETE FROM thread_transcripts WHERE rowid = ?;") { stmt in
            for rowID in rowIDsToDelete {
                sqlite3_reset(stmt)
                sqlite3_bind_int64(stmt, 1, rowID)
                _ = sqlite3_step(stmt)
            }
        }
    }

    // MARK: - SQLite Helpers

    static func withStatement<T>(_ db: OpaquePointer, sql: String, _ body: (OpaquePointer) -> T) -> T? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            return nil
        }
        defer {
            sqlite3_finalize(statement)
        }
        return body(statement)
    }

    static func inTransaction(_ db: OpaquePointer, _ body: () -> Bool) -> Bool {
        guard exec(db, sql: "BEGIN IMMEDIATE;") else {
            return false
        }
        if body(), exec(db, sql: "COMMIT;") {
            return true
        }
        _ = exec(db, sql: "ROLLBACK;")
        return false
    }

    static func exec(_ db: OpaquePointer, sql: String) -> Bool {
        sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    }

    static func scalarInt(_ db: OpaquePointer, sql: String) -> Int? {
        withStatement(db, sql: sql) { stmt in
            guard sqlite3_step(stmt) == SQLITE_ROW else {
                return nil
            }
            return Int(sqlite3_column_int64(stmt, 0))
        } ?? nil
    }

    static func scalarText(_ db: OpaquePointer, sql: String) -> String? {
        withStatement(db, sql: sql) { stmt in
            guard sqlite3_step(stmt) == SQLITE_ROW, let raw = sqlite3_column_text(stmt, 0) else {
                return nil
            }
            return String(cString: raw)
        } ?? nil
    }

    static func bindText(_ statement: OpaquePointer, index: Int32, value: String) {
        value.withCString { pointer in
            _ = sqlite3_bind_text(statement, index, pointer, -1, sqliteTransient)
        }
    }

    static func bindOptionalInt(_ statement: OpaquePointer, index: Int32, value: Int?) {
        if let value {
            sqlite3_bind_int64(statement, index, Int64(value))
        } else {
            sqlite3_bind_null(statement, index)
        }
    }

    static func bindBlob(_ statement: OpaquePointer, index: Int32, data: Data) {
        if data.isEmpty {
            sqlite3_bind_blob(statement, index, nil, 0, sqliteTransient)
            return
        }
        data.withUnsafeBytes { rawBuffer in
            _ = sqlite3_bind_blob(statement, index, rawBuffer.baseAddress, Int32(rawBuffer.count), sqliteTransient)
        }
    }

    static func columnBlob(_ statement: OpaquePointer, index: Int32) -> Data? {
        let count = Int(sqlite3_column_bytes(statement, index))
        guard count > 0, let bytes = sqlite3_column_blob(statement, index) else {
            return count == 0 ? Data() : nil
        }
        return Data(bytes: bytes, count: count)
    }
}
