import Foundation
import SQLite3

/// Minimal SQLite3 wrapper. Not thread-safe on its own — always used from
/// inside the `Database` actor, which serializes access per profile.
nonisolated enum SQLiteError: Error, CustomStringConvertible {
    case open(String)
    case prepare(String, sql: String)
    case step(String, sql: String)

    var description: String {
        switch self {
        case .open(let m): return "SQLite open failed: \(m)"
        case .prepare(let m, let sql): return "SQLite prepare failed: \(m) — \(Self.snippet(sql))"
        case .step(let m, let sql): return "SQLite step failed: \(m) — \(Self.snippet(sql))"
        }
    }

    /// The file itself is broken: SQLITE_CORRUPT or SQLITE_NOTADB, and not a
    /// busy database, a full disk or one that cannot be read right now.
    var isCorruption: Bool {
        guard let code = description.firstMatch(of: /\(extended code (\d+)\)/).flatMap({ Int($0.1) }) else { return false }
        return [11, 26].contains(code & 0xff)
    }

    /// Errors surface in alert dialogs; a multi-statement script would dump
    /// pages of SQL there, and one line identifies the statement just as well.
    private static func snippet(_ sql: String) -> String {
        let flattened = sql.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .joined(separator: " ")
        return flattened.count > 120 ? flattened.prefix(120) + "…" : flattened
    }
}

nonisolated enum SQLValue: Sendable {
    case integer(Int64)
    case real(Double)
    case text(String)
    case blob(Data)
    case null

    var intValue: Int64? {
        switch self {
        case .integer(let v): return v
        case .real(let v): return v.isFinite ? Int64(exactly: v.rounded()) : nil
        case .text(let s): return Int64(s)
        default: return nil
        }
    }

    var doubleValue: Double? {
        switch self {
        case .integer(let v): return Double(v)
        case .real(let v): return v
        case .text(let s): return Double(s)
        default: return nil
        }
    }

    var stringValue: String? {
        switch self {
        case .text(let s): return s
        case .integer(let v): return String(v)
        case .real(let v): return String(v)
        default: return nil
        }
    }

    var boolValue: Bool { (intValue ?? 0) != 0 }
}

typealias SQLRow = [String: SQLValue]

private nonisolated let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

nonisolated final class SQLiteConnection {
    private var handle: OpaquePointer?

    init(path: String) throws {
        var db: OpaquePointer?
        if sqlite3_open(path, &db) != SQLITE_OK {
            let message = db.map(Self.describeError) ?? "unknown"
            sqlite3_close(db)
            throw SQLiteError.open(message)
        }
        handle = db
    }

    deinit {
        close()
    }

    /// Ends the connection; anything asked of it after fails.
    func close() {
        sqlite3_close_v2(handle)
        handle = nil
    }

    var isClosed: Bool { handle == nil }

    /// The extended result code pins down failures the base message lumps
    /// together — e.g. which WAL shared-memory step raised "disk I/O error".
    private static func describeError(_ handle: OpaquePointer) -> String {
        "\(String(cString: sqlite3_errmsg(handle))) (extended code \(sqlite3_extended_errcode(handle)))"
    }

    private var errorMessage: String {
        handle.map(Self.describeError) ?? "unknown"
    }

    private func prepare(_ sql: String, _ params: [SQLValue]) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw SQLiteError.prepare(errorMessage, sql: sql)
        }
        for (i, value) in params.enumerated() {
            let idx = Int32(i + 1)
            switch value {
            case .integer(let v): sqlite3_bind_int64(stmt, idx, v)
            case .real(let v): sqlite3_bind_double(stmt, idx, v)
            case .text(let v): sqlite3_bind_text(stmt, idx, v, -1, sqliteTransient)
            case .blob(let v):
                v.withUnsafeBytes { bytes in
                    _ = sqlite3_bind_blob(stmt, idx, bytes.baseAddress, Int32(v.count), sqliteTransient)
                }
            case .null: sqlite3_bind_null(stmt, idx)
            }
        }
        return stmt
    }

    /// Run a statement that returns no rows.
    func execute(_ sql: String, _ params: [SQLValue] = []) throws {
        let stmt = try prepare(sql, params)
        defer { sqlite3_finalize(stmt) }
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else {
            throw SQLiteError.step(errorMessage, sql: sql)
        }
    }

    /// Run several `;`-separated statements (schema creation).
    func executeScript(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
            throw SQLiteError.step(errorMessage, sql: sql)
        }
    }

    /// Wrap `body` in a single transaction — bulk writes commit once instead
    /// of once per statement, and either fully apply or roll back.
    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func query(_ sql: String, _ params: [SQLValue] = []) throws -> [SQLRow] {
        let stmt = try prepare(sql, params)
        defer { sqlite3_finalize(stmt) }
        var rows: [SQLRow] = []
        // Column names are fixed per statement — resolve them once, not per row.
        let columnCount = sqlite3_column_count(stmt)
        let names = (0..<columnCount).map { String(cString: sqlite3_column_name(stmt, $0)) }
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else {
                throw SQLiteError.step(errorMessage, sql: sql)
            }
            var row = SQLRow(minimumCapacity: names.count)
            for col in 0..<columnCount {
                let name = names[Int(col)]
                switch sqlite3_column_type(stmt, col) {
                case SQLITE_INTEGER: row[name] = .integer(sqlite3_column_int64(stmt, col))
                case SQLITE_FLOAT: row[name] = .real(sqlite3_column_double(stmt, col))
                case SQLITE_TEXT: row[name] = .text(String(cString: sqlite3_column_text(stmt, col)))
                case SQLITE_BLOB:
                    if let bytes = sqlite3_column_blob(stmt, col) {
                        row[name] = .blob(Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, col))))
                    } else {
                        row[name] = .blob(Data())
                    }
                default: row[name] = .null
                }
            }
            rows.append(row)
        }
        return rows
    }

    var lastInsertRowID: Int64 { sqlite3_last_insert_rowid(handle) }

    /// All column names of a table, from a single `PRAGMA table_info`.
    func columnNames(of table: String) throws -> Set<String> {
        Set(try query("PRAGMA table_info(\(table))").compactMap { $0["name"]?.stringValue })
    }
}
