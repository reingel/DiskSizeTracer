import Foundation
import SQLite3

public enum StoreError: Error, CustomStringConvertible {
    case sqlite(String)
    public var description: String {
        switch self { case .sqlite(let m): return "SQLite: \(m)" }
    }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// 스냅샷을 SQLite에 저장/조회한다.
public actor SnapshotStore {
    // init 이후 변경되지 않으며 actor 안에서만 사용한다.
    nonisolated(unsafe) private let db: OpaquePointer?

    public static var defaultURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("DiskSizeTracer/snapshots.sqlite")
    }

    public init(url: URL = SnapshotStore.defaultURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        var handle: OpaquePointer?
        guard sqlite3_open(url.path, &handle) == SQLITE_OK else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            sqlite3_close(handle)
            throw StoreError.sqlite(msg)
        }
        db = handle
        try Self.exec(handle, """
            PRAGMA journal_mode=WAL;
            CREATE TABLE IF NOT EXISTS snapshots(
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                taken_at REAL NOT NULL,
                duration REAL NOT NULL,
                total_size INTEGER NOT NULL,
                skipped INTEGER NOT NULL);
            CREATE TABLE IF NOT EXISTS entries(
                snapshot_id INTEGER NOT NULL,
                path TEXT NOT NULL,
                size INTEGER NOT NULL,
                file_count INTEGER NOT NULL,
                depth INTEGER NOT NULL,
                birthtime REAL NOT NULL,
                PRIMARY KEY(snapshot_id, path)) WITHOUT ROWID;
            """)
        // v2: 부분 스캔 범위(NULL = 전체 스캔)
        if !Self.hasColumn(handle, table: "snapshots", column: "scope") {
            try Self.exec(handle, "ALTER TABLE snapshots ADD COLUMN scope TEXT")
        }
    }

    private static func hasColumn(_ db: OpaquePointer?, table: String, column: String) -> Bool {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(\(table))", -1, &stmt, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            if String(cString: sqlite3_column_text(stmt, 1)) == column { return true }
        }
        return false
    }

    deinit { sqlite3_close(db) }

    private static func exec(_ db: OpaquePointer?, _ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "exec failed"
            sqlite3_free(err)
            throw StoreError.sqlite(msg)
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw StoreError.sqlite(String(cString: sqlite3_errmsg(db)))
        }
        return stmt
    }

    @discardableResult
    public func insert(_ result: ScanResult, takenAt: Date = Date(), scope: String? = nil) throws -> Snapshot {
        try Self.exec(db, "BEGIN")
        do {
            let s = try prepare("INSERT INTO snapshots(taken_at, duration, total_size, skipped, scope) VALUES(?,?,?,?,?)")
            defer { sqlite3_finalize(s) }
            sqlite3_bind_double(s, 1, takenAt.timeIntervalSince1970)
            sqlite3_bind_double(s, 2, result.duration)
            sqlite3_bind_int64(s, 3, result.totalSize)
            sqlite3_bind_int64(s, 4, Int64(result.skipped))
            if let scope { sqlite3_bind_text(s, 5, scope, -1, SQLITE_TRANSIENT) } else { sqlite3_bind_null(s, 5) }
            guard sqlite3_step(s) == SQLITE_DONE else { throw StoreError.sqlite(String(cString: sqlite3_errmsg(db))) }
            let id = sqlite3_last_insert_rowid(db)

            let e = try prepare("INSERT INTO entries(snapshot_id, path, size, file_count, depth, birthtime) VALUES(?,?,?,?,?,?)")
            defer { sqlite3_finalize(e) }
            for entry in result.entries {
                sqlite3_reset(e)
                sqlite3_bind_int64(e, 1, id)
                sqlite3_bind_text(e, 2, entry.path, -1, SQLITE_TRANSIENT)
                sqlite3_bind_int64(e, 3, entry.size)
                sqlite3_bind_int64(e, 4, entry.fileCount)
                sqlite3_bind_int64(e, 5, Int64(entry.depth))
                sqlite3_bind_double(e, 6, entry.birthtime)
                guard sqlite3_step(e) == SQLITE_DONE else { throw StoreError.sqlite(String(cString: sqlite3_errmsg(db))) }
            }
            try Self.exec(db, "COMMIT")
            return Snapshot(id: id, takenAt: takenAt, duration: result.duration,
                            totalSize: result.totalSize, skipped: result.skipped, scope: scope)
        } catch {
            try? Self.exec(db, "ROLLBACK")
            throw error
        }
    }

    /// 최신순
    public func snapshots() throws -> [Snapshot] {
        let s = try prepare("SELECT id, taken_at, duration, total_size, skipped, scope FROM snapshots ORDER BY taken_at DESC, id DESC")
        defer { sqlite3_finalize(s) }
        var out: [Snapshot] = []
        while sqlite3_step(s) == SQLITE_ROW {
            out.append(Snapshot(id: sqlite3_column_int64(s, 0),
                                takenAt: Date(timeIntervalSince1970: sqlite3_column_double(s, 1)),
                                duration: sqlite3_column_double(s, 2),
                                totalSize: sqlite3_column_int64(s, 3),
                                skipped: Int(sqlite3_column_int64(s, 4)),
                                scope: sqlite3_column_text(s, 5).map { String(cString: $0) }))
        }
        return out
    }

    public func entries(of snapshotID: Int64) throws -> [FolderEntry] {
        let s = try prepare("SELECT path, size, file_count, depth, birthtime FROM entries WHERE snapshot_id=?")
        defer { sqlite3_finalize(s) }
        sqlite3_bind_int64(s, 1, snapshotID)
        var out: [FolderEntry] = []
        while sqlite3_step(s) == SQLITE_ROW {
            out.append(FolderEntry(path: String(cString: sqlite3_column_text(s, 0)),
                                   size: sqlite3_column_int64(s, 1),
                                   fileCount: sqlite3_column_int64(s, 2),
                                   depth: Int(sqlite3_column_int64(s, 3)),
                                   birthtime: sqlite3_column_double(s, 4)))
        }
        return out
    }

    /// base 스냅샷을 복사하되 folder 하위는 새 스캔 결과로 바꾼 부분 스냅샷을 만든다.
    /// folder의 상위 폴더들과 전체 합계는 크기 변화량만큼 조정한다.
    @discardableResult
    public func derive(from base: Snapshot, folder: String, result: ScanResult,
                       takenAt: Date = Date()) throws -> Snapshot {
        let baseEntries = try entries(of: base.id)
        let old = baseEntries.first { $0.path == folder }
        let newRoot = result.entries.first { $0.path == folder }
        let sizeDelta = result.totalSize - (old?.size ?? 0)
        let filesDelta = result.fileCount - (old?.fileCount ?? 0)

        var ancestors = Set<String>()
        var p = Paths.parent(of: folder)
        while let cur = p { ancestors.insert(cur); p = Paths.parent(of: cur) }

        var merged: [FolderEntry] = []
        merged.reserveCapacity(baseEntries.count + result.entries.count)
        for var e in baseEntries where !Paths.isUnder(e.path, folder) {
            if ancestors.contains(e.path) {
                e.size += sizeDelta
                e.fileCount += filesDelta
            }
            merged.append(e)
        }
        merged.append(contentsOf: result.entries)
        if newRoot == nil, let old {
            // 스캔 결과에 루트가 빠지는 경우는 없지만 방어적으로 유지
            merged.append(old)
        }

        let derived = ScanResult(entries: merged, totalSize: base.totalSize + sizeDelta,
                                 fileCount: 0, skipped: result.skipped, duration: result.duration)
        return try insert(derived, takenAt: takenAt, scope: folder)
    }

    /// 최신 keep개만 남기고 삭제
    public func prune(keep: Int) throws {
        let keep = max(keep, 2)
        try Self.exec(db, """
            BEGIN;
            DELETE FROM entries WHERE snapshot_id NOT IN
                (SELECT id FROM snapshots ORDER BY taken_at DESC, id DESC LIMIT \(keep));
            DELETE FROM snapshots WHERE id NOT IN
                (SELECT id FROM snapshots ORDER BY taken_at DESC, id DESC LIMIT \(keep));
            COMMIT;
            """)
    }
}
