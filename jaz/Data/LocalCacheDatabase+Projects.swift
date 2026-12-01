import Foundation
import os
import SQLite3

extension LocalCacheDatabase {
    // MARK: - Synchronous WAL Project Reads

    func readProjectList(scopeKey: String, kind: String = "active") -> Data? {
        readerLock.withLock { db in
            guard let db else {
                return nil
            }
            return Self.withStatement(db, sql: "SELECT payload FROM project_lists WHERE scope_key = ? AND kind = ?;") { stmt in
                Self.bindText(stmt, index: 1, value: scopeKey)
                Self.bindText(stmt, index: 2, value: kind)
                guard sqlite3_step(stmt) == SQLITE_ROW else {
                    return nil
                }
                return Self.columnBlob(stmt, index: 0)
            } ?? nil
        }
    }

    func readProjectDetail(scopeKey: String, projectID: String) -> Data? {
        readerLock.withLock { db in
            guard let db else {
                return nil
            }
            return Self.withStatement(db, sql: "SELECT payload FROM project_details WHERE scope_key = ? AND project_id = ?;") { stmt in
                Self.bindText(stmt, index: 1, value: scopeKey)
                Self.bindText(stmt, index: 2, value: projectID)
                guard sqlite3_step(stmt) == SQLITE_ROW else {
                    return nil
                }
                return Self.columnBlob(stmt, index: 0)
            } ?? nil
        }
    }

    func readProjectDocument(scopeKey: String, projectID: String, kind: String) -> Data? {
        readerLock.withLock { db in
            guard let db else {
                return nil
            }
            return Self.withStatement(
                db,
                sql: "SELECT payload FROM project_documents WHERE scope_key = ? AND project_id = ? AND kind = ?;"
            ) { stmt in
                Self.bindText(stmt, index: 1, value: scopeKey)
                Self.bindText(stmt, index: 2, value: projectID)
                Self.bindText(stmt, index: 3, value: kind)
                guard sqlite3_step(stmt) == SQLITE_ROW else {
                    return nil
                }
                return Self.columnBlob(stmt, index: 0)
            } ?? nil
        }
    }

    func readProjectFiles(scopeKey: String, projectID: String, dirPath: String) -> Data? {
        readerLock.withLock { db in
            guard let db else {
                return nil
            }
            return Self.withStatement(
                db,
                sql: "SELECT payload FROM project_files WHERE scope_key = ? AND project_id = ? AND dir_path = ?;"
            ) { stmt in
                Self.bindText(stmt, index: 1, value: scopeKey)
                Self.bindText(stmt, index: 2, value: projectID)
                Self.bindText(stmt, index: 3, value: dirPath)
                guard sqlite3_step(stmt) == SQLITE_ROW else {
                    return nil
                }
                return Self.columnBlob(stmt, index: 0)
            } ?? nil
        }
    }

    func readProjectOverview(scopeKey: String, projectID: String) -> Data? {
        readerLock.withLock { db in
            guard let db else {
                return nil
            }
            return Self.withStatement(
                db,
                sql: "SELECT payload FROM project_overviews WHERE scope_key = ? AND project_id = ?;"
            ) { stmt in
                Self.bindText(stmt, index: 1, value: scopeKey)
                Self.bindText(stmt, index: 2, value: projectID)
                guard sqlite3_step(stmt) == SQLITE_ROW else {
                    return nil
                }
                return Self.columnBlob(stmt, index: 0)
            } ?? nil
        }
    }

    // MARK: - Asynchronous Serialized Project Writes

    func writeProjectList(
        scopeKey: String,
        kind: String = "active",
        payload: Data,
        updatedAt: TimeInterval = Date().timeIntervalSince1970
    ) {
        writerQueue.async { [weak self] in
            self?.writeProjectListOnWriterQueue(scopeKey: scopeKey, kind: kind, payload: payload, updatedAt: updatedAt)
        }
    }

    func writeProjectDetail(
        scopeKey: String,
        projectID: String,
        payload: Data,
        updatedAt: TimeInterval = Date().timeIntervalSince1970
    ) {
        writerQueue.async { [weak self] in
            self?.writeProjectDetailOnWriterQueue(scopeKey: scopeKey, projectID: projectID, payload: payload, updatedAt: updatedAt)
        }
    }

    func writeProjectDocument(
        scopeKey: String,
        projectID: String,
        kind: String,
        payload: Data,
        updatedAt: TimeInterval = Date().timeIntervalSince1970
    ) {
        writerQueue.async { [weak self] in
            self?.writeProjectDocumentOnWriterQueue(
                scopeKey: scopeKey,
                projectID: projectID,
                kind: kind,
                payload: payload,
                updatedAt: updatedAt
            )
        }
    }

    func writeProjectFiles(
        scopeKey: String,
        projectID: String,
        dirPath: String,
        payload: Data,
        updatedAt: TimeInterval = Date().timeIntervalSince1970
    ) {
        writerQueue.async { [weak self] in
            self?.writeProjectFilesOnWriterQueue(
                scopeKey: scopeKey,
                projectID: projectID,
                dirPath: dirPath,
                payload: payload,
                updatedAt: updatedAt
            )
        }
    }

    func writeProjectOverview(
        scopeKey: String,
        projectID: String,
        payload: Data,
        updatedAt: TimeInterval = Date().timeIntervalSince1970
    ) {
        writerQueue.async { [weak self] in
            self?.writeProjectOverviewOnWriterQueue(
                scopeKey: scopeKey,
                projectID: projectID,
                payload: payload,
                updatedAt: updatedAt
            )
        }
    }

    func deleteProject(scopeKey: String, projectID: String) {
        writerQueue.async { [weak self] in
            self?.deleteProjectOnWriterQueue(scopeKey: scopeKey, projectID: projectID)
        }
    }

    // MARK: - Writer Queue Implementations

    private func writeProjectListOnWriterQueue(scopeKey: String, kind: String, payload: Data, updatedAt: TimeInterval) {
        guard let db = writerDB else {
            return
        }
        let sql = """
        INSERT INTO project_lists (scope_key, kind, payload, payload_bytes, updated_at)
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

    private func writeProjectDetailOnWriterQueue(scopeKey: String, projectID: String, payload: Data, updatedAt: TimeInterval) {
        guard let db = writerDB else {
            return
        }
        let sql = """
        INSERT INTO project_details (scope_key, project_id, payload, payload_bytes, updated_at)
        VALUES (?, ?, ?, ?, ?)
        ON CONFLICT(scope_key, project_id) DO UPDATE SET
            payload = excluded.payload,
            payload_bytes = excluded.payload_bytes,
            updated_at = excluded.updated_at;
        """
        _ = Self.withStatement(db, sql: sql) { stmt in
            Self.bindText(stmt, index: 1, value: scopeKey)
            Self.bindText(stmt, index: 2, value: projectID)
            Self.bindBlob(stmt, index: 3, data: payload)
            sqlite3_bind_int64(stmt, 4, Int64(payload.count))
            sqlite3_bind_double(stmt, 5, updatedAt)
            _ = sqlite3_step(stmt)
        }
    }

    private func writeProjectDocumentOnWriterQueue(
        scopeKey: String,
        projectID: String,
        kind: String,
        payload: Data,
        updatedAt: TimeInterval
    ) {
        guard let db = writerDB else {
            return
        }
        let sql = """
        INSERT INTO project_documents (scope_key, project_id, kind, payload, payload_bytes, updated_at)
        VALUES (?, ?, ?, ?, ?, ?)
        ON CONFLICT(scope_key, project_id, kind) DO UPDATE SET
            payload = excluded.payload,
            payload_bytes = excluded.payload_bytes,
            updated_at = excluded.updated_at;
        """
        _ = Self.withStatement(db, sql: sql) { stmt in
            Self.bindText(stmt, index: 1, value: scopeKey)
            Self.bindText(stmt, index: 2, value: projectID)
            Self.bindText(stmt, index: 3, value: kind)
            Self.bindBlob(stmt, index: 4, data: payload)
            sqlite3_bind_int64(stmt, 5, Int64(payload.count))
            sqlite3_bind_double(stmt, 6, updatedAt)
            _ = sqlite3_step(stmt)
        }
    }

    private func writeProjectFilesOnWriterQueue(
        scopeKey: String,
        projectID: String,
        dirPath: String,
        payload: Data,
        updatedAt: TimeInterval
    ) {
        guard let db = writerDB else {
            return
        }
        let sql = """
        INSERT INTO project_files (scope_key, project_id, dir_path, payload, payload_bytes, updated_at)
        VALUES (?, ?, ?, ?, ?, ?)
        ON CONFLICT(scope_key, project_id, dir_path) DO UPDATE SET
            payload = excluded.payload,
            payload_bytes = excluded.payload_bytes,
            updated_at = excluded.updated_at;
        """
        _ = Self.withStatement(db, sql: sql) { stmt in
            Self.bindText(stmt, index: 1, value: scopeKey)
            Self.bindText(stmt, index: 2, value: projectID)
            Self.bindText(stmt, index: 3, value: dirPath)
            Self.bindBlob(stmt, index: 4, data: payload)
            sqlite3_bind_int64(stmt, 5, Int64(payload.count))
            sqlite3_bind_double(stmt, 6, updatedAt)
            _ = sqlite3_step(stmt)
        }
    }

    private func writeProjectOverviewOnWriterQueue(
        scopeKey: String,
        projectID: String,
        payload: Data,
        updatedAt: TimeInterval
    ) {
        guard let db = writerDB else {
            return
        }
        let sql = """
        INSERT INTO project_overviews (scope_key, project_id, payload, payload_bytes, updated_at)
        VALUES (?, ?, ?, ?, ?)
        ON CONFLICT(scope_key, project_id) DO UPDATE SET
            payload = excluded.payload,
            payload_bytes = excluded.payload_bytes,
            updated_at = excluded.updated_at;
        """
        _ = Self.withStatement(db, sql: sql) { stmt in
            Self.bindText(stmt, index: 1, value: scopeKey)
            Self.bindText(stmt, index: 2, value: projectID)
            Self.bindBlob(stmt, index: 3, data: payload)
            sqlite3_bind_int64(stmt, 4, Int64(payload.count))
            sqlite3_bind_double(stmt, 5, updatedAt)
            _ = sqlite3_step(stmt)
        }
    }

    private func deleteProjectOnWriterQueue(scopeKey: String, projectID: String) {
        guard let db = writerDB else {
            return
        }
        let tables = ["project_details", "project_documents", "project_files", "project_overviews"]
        _ = Self.inTransaction(db) {
            for table in tables {
                let sql = "DELETE FROM \(table) WHERE scope_key = ? AND project_id = ?;"
                let deleted = Self.withStatement(db, sql: sql) { stmt in
                    Self.bindText(stmt, index: 1, value: scopeKey)
                    Self.bindText(stmt, index: 2, value: projectID)
                    return sqlite3_step(stmt) == SQLITE_DONE
                } ?? false
                guard deleted else {
                    return false
                }
            }
            return true
        }
    }
}
