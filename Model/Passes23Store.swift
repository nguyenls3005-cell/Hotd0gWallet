import Foundation
import SQLite3

enum Passes23Error: LocalizedError {
    case open(String)
    case prepare(String)
    case step(String)

    var errorDescription: String? {
        switch self {
        case .open(let s): return "Không mở được passes23.sqlite: \(s)"
        case .prepare(let s): return "prepare lỗi: \(s)"
        case .step(let s): return "step lỗi: \(s)"
        }
    }
}

/// Thin wrapper over passes23.sqlite. `pass` table holds one row per enrolled
/// pass keyed by `serial_number`. Visible suffix lives in `primary_account_suffix`.
struct Passes23Store {
    let dbPath: String

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func open(readOnly: Bool) throws -> OpaquePointer {
        var db: OpaquePointer?
        let flags = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE
        let rc = sqlite3_open_v2(dbPath, &db, flags, nil)
        guard rc == SQLITE_OK, let opened = db else {
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "rc=\(rc)"
            if let db { sqlite3_close(db) }
            throw Passes23Error.open("\(msg) [\(dbPath)]")
        }
        sqlite3_busy_timeout(opened, 3000)
        return opened
    }

    func readSuffix(serialNumber: String) throws -> String? {
        let db = try open(readOnly: true)
        defer { sqlite3_close(db) }

        let sql = "SELECT primary_account_suffix FROM pass WHERE serial_number = ? LIMIT 1"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw Passes23Error.prepare(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, serialNumber, -1, Self.transient)

        let rc = sqlite3_step(stmt)
        if rc == SQLITE_DONE { return nil }
        guard rc == SQLITE_ROW else {
            throw Passes23Error.step(String(cString: sqlite3_errmsg(db)))
        }
        if sqlite3_column_type(stmt, 0) == SQLITE_NULL { return nil }
        return String(cString: sqlite3_column_text(stmt, 0))
    }

    /// nil → ghi NULL; string (kể cả rỗng) → ghi text.
    func writeSuffix(serialNumber: String, newSuffix: String?) throws {
        let db = try open(readOnly: false)
        defer { sqlite3_close(db) }

        let sql = "UPDATE pass SET primary_account_suffix = ? WHERE serial_number = ?"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw Passes23Error.prepare(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        if let s = newSuffix {
            sqlite3_bind_text(stmt, 1, s, -1, Self.transient)
        } else {
            sqlite3_bind_null(stmt, 1)
        }
        sqlite3_bind_text(stmt, 2, serialNumber, -1, Self.transient)

        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE else {
            throw Passes23Error.step(String(cString: sqlite3_errmsg(db)))
        }
        if sqlite3_changes(db) == 0 {
            throw Passes23Error.step("Không có row nào khớp serial_number='\(serialNumber)' — serial sai hoặc schema khác")
        }
    }
}