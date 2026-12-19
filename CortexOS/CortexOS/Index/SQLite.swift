import Foundation
import SQLite3

/// Camada mínima sobre a SQLite do sistema (que já vem com FTS5). Sem dependências externas.
nonisolated struct SQLiteError: Error, CustomStringConvertible {
    let code: Int32
    let message: String
    var description: String { "SQLite \(code): \(message)" }
}

nonisolated enum SQLiteValue {
    case text(String)
    case int(Int64)
    case double(Double)
    case null
}

/// Não é thread-safe: quem usa (o `VaultIndex`, um actor) garante acesso serial.
nonisolated final class SQLiteDatabase {
    private var handle: OpaquePointer?
    private var cache: [String: SQLiteStatement] = [:]

    init(path: String) throws {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX
        let rc = sqlite3_open_v2(path, &db, flags, nil)
        guard rc == SQLITE_OK, let db else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "não abriu"
            sqlite3_close_v2(db)
            throw SQLiteError(code: rc, message: message)
        }
        handle = db
    }

    deinit {
        cache.removeAll()
        sqlite3_close_v2(handle)
    }

    var lastInsertRowID: Int64 { sqlite3_last_insert_rowid(handle) }

    func execute(_ sql: String) throws {
        var error: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql, nil, nil, &error)
        if rc != SQLITE_OK {
            let message = error.map { String(cString: $0) } ?? "erro"
            sqlite3_free(error)
            throw SQLiteError(code: rc, message: message)
        }
    }

    /// Comando preparado e guardado para reutilizar.
    func statement(_ sql: String) throws -> SQLiteStatement {
        if let cached = cache[sql] { return cached }
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else { throw error(rc) }
        let statement = SQLiteStatement(stmt, db: self)
        cache[sql] = statement
        return statement
    }

    func run(_ sql: String, _ values: [SQLiteValue] = []) throws {
        let stmt = try statement(sql)
        try stmt.bind(values)
        while try stmt.step() {}
    }

    func query<T>(_ sql: String, _ values: [SQLiteValue] = [], _ row: (SQLiteStatement) -> T) throws -> [T] {
        let stmt = try statement(sql)
        try stmt.bind(values)
        var rows: [T] = []
        while try stmt.step() { rows.append(row(stmt)) }
        return rows
    }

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

    fileprivate func error(_ rc: Int32) -> SQLiteError {
        SQLiteError(code: rc, message: String(cString: sqlite3_errmsg(handle)))
    }
}

nonisolated final class SQLiteStatement {
    private let stmt: OpaquePointer
    private unowned let db: SQLiteDatabase
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    fileprivate init(_ stmt: OpaquePointer, db: SQLiteDatabase) {
        self.stmt = stmt
        self.db = db
    }

    deinit { sqlite3_finalize(stmt) }

    func bind(_ values: [SQLiteValue]) throws {
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let rc: Int32 = switch value {
            case .text(let text): sqlite3_bind_text(stmt, index, text, -1, Self.transient)
            case .int(let int): sqlite3_bind_int64(stmt, index, int)
            case .double(let double): sqlite3_bind_double(stmt, index, double)
            case .null: sqlite3_bind_null(stmt, index)
            }
            if rc != SQLITE_OK { throw db.error(rc) }
        }
    }

    /// `true` enquanto houver linha para ler.
    func step() throws -> Bool {
        let rc = sqlite3_step(stmt)
        switch rc {
        case SQLITE_ROW: return true
        case SQLITE_DONE: sqlite3_reset(stmt); return false
        default:
            let error = db.error(rc)
            sqlite3_reset(stmt)
            throw error
        }
    }

    func string(_ column: Int32) -> String {
        guard let text = sqlite3_column_text(stmt, column) else { return "" }
        return String(cString: text)
    }

    func optionalString(_ column: Int32) -> String? {
        sqlite3_column_type(stmt, column) == SQLITE_NULL ? nil : string(column)
    }

    func int(_ column: Int32) -> Int64 { sqlite3_column_int64(stmt, column) }

    func double(_ column: Int32) -> Double { sqlite3_column_double(stmt, column) }
}
