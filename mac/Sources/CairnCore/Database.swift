import Foundation

/// Records on disk. The app keeps its working copy in memory and writes changes through here.
public final class Database {
    private let connection: Connection
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(path: String) throws {
        connection = try Connection(path: path)
        encoder.outputFormatting = .sortedKeys
        try run("PRAGMA journal_mode = WAL")
        try run("PRAGMA synchronous = NORMAL")
        try run("""
            CREATE TABLE IF NOT EXISTS records (kind TEXT NOT NULL, id TEXT NOT NULL, fields TEXT NOT NULL,
            clocks TEXT NOT NULL, dirty INTEGER NOT NULL, PRIMARY KEY (kind, id)) WITHOUT ROWID
            """)
        try run("CREATE INDEX IF NOT EXISTS records_dirty ON records (dirty) WHERE dirty = 1")
        try run("CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL) WITHOUT ROWID")
    }

    public func records() throws -> [Rec] { try fetch("SELECT kind, id, fields, clocks FROM records") }

    /// Changes the server has not confirmed yet.
    public func unsynced(limit: Int) throws -> [Rec] {
        try fetch("SELECT kind, id, fields, clocks FROM records WHERE dirty = 1 LIMIT \(limit)")
    }

    public func save(_ records: [Rec], unsynced: Bool) throws {
        try transaction {
            for r in records {
                try run("INSERT OR REPLACE INTO records VALUES (?, ?, ?, ?, ?)",
                        [r.kind.rawValue, r.id, try json(r.fields), try json(r.clocks), unsynced ? "1" : "0"])
            }
        }
    }

    /// Clears the unsynced mark, except on records edited again while the upload was in flight.
    public func confirm(_ records: [Rec]) throws {
        try transaction {
            for r in records {
                try run("UPDATE records SET dirty = 0 WHERE kind = ? AND id = ? AND clocks = ?", [r.kind.rawValue, r.id, try json(r.clocks)])
            }
        }
    }

    /// Queues everything for upload, for when the user connects to a server that has never seen this library.
    public func forgetSync() throws { try run("UPDATE records SET dirty = 1") }

    public subscript(key: String) -> String? {
        get { (try? connection.query("SELECT value FROM meta WHERE key = ?", [key]) { $0.text(0) })?.first }
        set {
            if let newValue { try? run("INSERT OR REPLACE INTO meta VALUES (?, ?)", [key, newValue]) }
            else { try? run("DELETE FROM meta WHERE key = ?", [key]) }
        }
    }

    private func json(_ value: some Encodable) throws -> String { String(decoding: try encoder.encode(value), as: UTF8.self) }

    private func fetch(_ sql: String) throws -> [Rec] {
        try connection.query(sql) { row in
            guard let kind = Kind(rawValue: row.text(0)) else { throw DatabaseError(errorDescription: "The library contains an unknown record type.") }
            return Rec(
                kind: kind, id: row.text(1),
                fields: try self.decoder.decode([String: Json].self, from: Data(row.text(2).utf8)),
                clocks: try self.decoder.decode([String: String].self, from: Data(row.text(3).utf8))
            )
        }
    }

    private func transaction(_ work: () throws -> Void) throws {
        try run("BEGIN IMMEDIATE")
        do {
            try work()
            try run("COMMIT")
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    private func run(_ sql: String, _ values: [String] = []) throws { _ = try connection.query(sql, values) { _ in } }
}
