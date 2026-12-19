import Foundation
import SQLite3

struct HistoryError: LocalizedError {
    var errorDescription: String?
}

/// Thin synchronous SQLite wrapper. Not thread-safe: only `HistoryWorker` touches it, on its serial queue.
final class HistoryDatabase {
    let url: URL
    private var handle: OpaquePointer?
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(url: URL) throws {
        self.url = url
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            sqlite3_close(handle)
            throw HistoryError(errorDescription: "Couldn't open history database: \(message)")
        }
        try exec("""
            PRAGMA journal_mode = WAL;
            PRAGMA synchronous = NORMAL;
            CREATE TABLE IF NOT EXISTS usage_minute(
                ts INTEGER PRIMARY KEY, down INTEGER NOT NULL, up INTEGER NOT NULL);
            CREATE TABLE IF NOT EXISTS host_minute(
                ts INTEGER NOT NULL, host TEXT NOT NULL, host_name TEXT, process TEXT NOT NULL,
                down INTEGER NOT NULL, up INTEGER NOT NULL, PRIMARY KEY(ts, host, process)) WITHOUT ROWID;
            """)
    }

    deinit { sqlite3_close(handle) }

    /// Adds counts to existing minute rows (upsert), atomically.
    func add(usage: [Int64: HistoryCounts], hosts: [HistoryHostKey: HistoryHostCounts]) throws {
        guard !usage.isEmpty || !hosts.isEmpty else { return }
        try exec("BEGIN")
        do {
            try run("""
                INSERT INTO usage_minute(ts, down, up) VALUES(?, ?, ?)
                ON CONFLICT(ts) DO UPDATE SET down = down + excluded.down, up = up + excluded.up
                """, usage.map { [$0.key, $0.value.down, $0.value.up] as [Any?] })
            try run("""
                INSERT INTO host_minute(ts, host, host_name, process, down, up) VALUES(?, ?, ?, ?, ?, ?)
                ON CONFLICT(ts, host, process) DO UPDATE SET down = down + excluded.down, up = up + excluded.up,
                    host_name = COALESCE(excluded.host_name, host_name)
                """, hosts.map { [$0.key.ts, $0.key.host, $0.value.hostName, $0.key.process, $0.value.counts.down, $0.value.counts.up] as [Any?] })
            try exec("COMMIT")
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    func usage(in interval: DateInterval) throws -> HistoryCounts {
        var counts = HistoryCounts()
        try select("SELECT COALESCE(SUM(down), 0), COALESCE(SUM(up), 0) FROM usage_minute WHERE ts >= ? AND ts < ?", bounds(interval)) {
            counts = HistoryCounts(down: sqlite3_column_int64($0, 0), up: sqlite3_column_int64($0, 1))
        }
        return counts
    }

    func topProcesses(in interval: DateInterval, limit: Int) throws -> [HistoryUsageRow] {
        try rows("""
            SELECT process, SUM(down) AS d, SUM(up) AS u FROM host_minute WHERE ts >= ? AND ts < ?
            GROUP BY process ORDER BY d + u DESC, process LIMIT ?
            """, bounds(interval) + [Int64(limit)])
    }

    /// Per-host totals keyed by reverse-DNS name when known, else IP.
    func hostTotals(in interval: DateInterval) throws -> [HistoryUsageRow] {
        try rows("""
            SELECT COALESCE(NULLIF(host_name, ''), host) AS name, SUM(down), SUM(up) FROM host_minute
            WHERE ts >= ? AND ts < ? GROUP BY name
            """, bounds(interval))
    }

    func prune(before ts: Int64) throws {
        try run("DELETE FROM usage_minute WHERE ts < ?", [[ts]])
        try run("DELETE FROM host_minute WHERE ts < ?", [[ts]])
    }

    func clear() throws {
        try exec("DELETE FROM usage_minute; DELETE FROM host_minute; VACUUM; PRAGMA wal_checkpoint(TRUNCATE);")
    }

    var sizeOnDisk: Int64 {
        [url.path, url.path + "-wal"].reduce(0) { sum, path in
            sum + ((try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int64) ?? 0)
        }
    }

    func exportCSV(to destination: URL) throws {
        try Data().write(to: destination)
        let out = try FileHandle(forWritingTo: destination)
        defer { try? out.close() }
        let iso = ISO8601DateFormatter()
        var buffer = "timestamp,type,host,host_name,process,bytes_in,bytes_out\n"
        func emit(_ fields: [String]) throws {
            buffer += fields.map(HistoryText.csvField).joined(separator: ",") + "\n"
            if buffer.utf8.count > 1 << 16 {
                try out.write(contentsOf: Data(buffer.utf8))
                buffer = ""
            }
        }
        let time = { (s: OpaquePointer) in iso.string(from: Date(timeIntervalSince1970: TimeInterval(sqlite3_column_int64(s, 0)))) }
        try select("SELECT ts, down, up FROM usage_minute ORDER BY ts") { s in
            try emit([time(s), "total", "", "", "", String(sqlite3_column_int64(s, 1)), String(sqlite3_column_int64(s, 2))])
        }
        try select("SELECT ts, host, host_name, process, down, up FROM host_minute ORDER BY ts, host, process") { s in
            try emit([time(s), "host", text(s, 1), text(s, 2), text(s, 3), String(sqlite3_column_int64(s, 4)), String(sqlite3_column_int64(s, 5))])
        }
        try out.write(contentsOf: Data(buffer.utf8))
    }

    // MARK: - SQLite plumbing

    private func bounds(_ interval: DateInterval) -> [Any?] {
        [Int64(interval.start.timeIntervalSince1970), Int64(interval.end.timeIntervalSince1970)]
    }

    private func rows(_ sql: String, _ args: [Any?]) throws -> [HistoryUsageRow] {
        var result: [HistoryUsageRow] = []
        try select(sql, args) { s in
            result.append(HistoryUsageRow(name: text(s, 0), counts: HistoryCounts(down: sqlite3_column_int64(s, 1), up: sqlite3_column_int64(s, 2))))
        }
        return result
    }

    private func text(_ s: OpaquePointer, _ column: Int32) -> String {
        sqlite3_column_text(s, column).map { String(cString: $0) } ?? ""
    }

    private func failure() -> HistoryError {
        HistoryError(errorDescription: "History database error: \(String(cString: sqlite3_errmsg(handle)))")
    }

    private func exec(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw failure() }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw failure() }
        return stmt
    }

    private func bind(_ stmt: OpaquePointer, _ args: [Any?]) {
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)
        for (i, arg) in args.enumerated() {
            let index = Int32(i + 1)
            switch arg {
            case let v as Int64: sqlite3_bind_int64(stmt, index, v)
            case let v as String: sqlite3_bind_text(stmt, index, v, -1, Self.transient)
            default: sqlite3_bind_null(stmt, index)
            }
        }
    }

    /// Prepares once and executes for each argument list.
    private func run(_ sql: String, _ argLists: [[Any?]]) throws {
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        for args in argLists {
            bind(stmt, args)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw failure() }
        }
    }

    private func select(_ sql: String, _ args: [Any?] = [], _ row: (OpaquePointer) throws -> Void) throws {
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bind(stmt, args)
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: try row(stmt)
            case SQLITE_DONE: return
            default: throw failure()
            }
        }
    }
}

/// Confines the database handle to one serial queue; opens it lazily on first use.
final class HistoryWorker: @unchecked Sendable {
    let url: URL
    private let queue = DispatchQueue(label: "netcat.history.sqlite", qos: .utility)
    private var db: HistoryDatabase?

    init(url: URL) { self.url = url }

    func submit<T>(_ work: @escaping (HistoryDatabase) throws -> T, completion: @escaping (Result<T, Error>) -> Void) {
        queue.async { completion(Result { try work(self.database()) }) }
    }

    func sync<T>(_ work: (HistoryDatabase) throws -> T) throws -> T {
        try queue.sync { try work(database()) }
    }

    private func database() throws -> HistoryDatabase {
        if let db { return db }
        let opened = try HistoryDatabase(url: url)
        db = opened
        return opened
    }
}
