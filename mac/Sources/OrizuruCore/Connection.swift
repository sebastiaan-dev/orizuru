import Foundation
import SQLite3

public struct DatabaseError: LocalizedError {
    public let errorDescription: String?
}

/// A thin wrapper around one SQLite connection.
final class Connection {
    private let handle: OpaquePointer

    init(path: String) throws {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            throw DatabaseError(errorDescription: "Couldn't open the database at \(path).")
        }
        self.handle = handle
        sqlite3_busy_timeout(handle, 3000)
    }

    deinit { sqlite3_close(handle) }

    struct Row {
        fileprivate let statement: OpaquePointer?
        func int(_ i: Int32) -> Int64 { sqlite3_column_int64(statement, i) }
        func text(_ i: Int32) -> String { String(decoding: data(i), as: UTF8.self) }
        func data(_ i: Int32) -> Data {
            guard let bytes = sqlite3_column_blob(statement, i) else { return Data() }
            return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, i)))
        }
    }

    func query<T>(_ sql: String, _ values: [String] = [], _ map: (Row) throws -> T) throws -> [T] {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { throw failure() }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, value) in values.enumerated() { sqlite3_bind_text(statement, Int32(i + 1), value, Int32(value.utf8.count), copy) }
        var rows: [T] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: rows.append(try map(Row(statement: statement)))
            case SQLITE_DONE: return rows
            default: throw failure()
            }
        }
    }

    private func failure() -> DatabaseError { DatabaseError(errorDescription: "The database reported: \(String(cString: sqlite3_errmsg(handle)))") }
}
