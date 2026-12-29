import Foundation
import PDFKit

/// The words inside every PDF, for searching. It can always be made again from the files.
public actor TextIndex {
    public struct Hit: Hashable, Sendable {
        public var file: String
        public var page: Int
        /// The words around it, with what was found between ‹ and ›.
        public var snippet: String
    }

    private let connection: Connection

    public init(path: String) throws {
        connection = try Connection(path: path)
        for sql in ["PRAGMA journal_mode = WAL", "PRAGMA synchronous = OFF",
                    "CREATE TABLE IF NOT EXISTS files (name TEXT PRIMARY KEY) WITHOUT ROWID",
                    "CREATE VIRTUAL TABLE IF NOT EXISTS pages USING fts5(text, file UNINDEXED, page UNINDEXED, tokenize = 'porter unicode61 remove_diacritics 2')"] {
            _ = try connection.query(sql) { _ in }
        }
    }

    public func missing(from names: [String]) throws -> [String] {
        let known = Set(try connection.query("SELECT name FROM files") { $0.text(0) })
        return names.filter { !known.contains($0) }
    }

    public func add(_ name: String, at url: URL) async throws {
        // Reading takes a while, so searches may go ahead in the meantime.
        let pages = await Task.detached(priority: .utility) { Self.read(url) }.value
        try run("BEGIN")
        do {
            try run("DELETE FROM pages WHERE file = ?", [name])
            for (i, text) in pages.enumerated() where !text.isEmpty { try run("INSERT INTO pages VALUES (?, ?, ?)", [text, name, String(i)]) }
            try run("INSERT OR REPLACE INTO files VALUES (?)", [name])
            try run("COMMIT")
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    private static func read(_ url: URL) -> [String] {
        guard let document = PDFDocument(url: url) else { return [] }
        return (0..<document.pageCount).map { i in
            autoreleasepool {
                (document.page(at: i)?.string ?? "")
                    // Words split at the end of a line belong together, and so do ligatures.
                    .replacing(/(\p{L})-\n(\p{Ll})/) { "\($0.1)\($0.2)" }.precomposedStringWithCompatibilityMapping
            }
        }
    }

    /// The best page of each file that has all the words, best first.
    public func search(_ query: String, limit: Int = 60) throws -> [Hit] {
        let words = query.split { !$0.isLetter && !$0.isNumber }
        guard !words.isEmpty, words.contains(where: { $0.count > 1 }) else { return [] }
        // Only the last word may still be unfinished.
        let match = words.dropLast().map { "\"\($0)\"" } + ["\"\(words[words.count - 1])\"*"]
        let rows = try connection.query("SELECT file, page, snippet(pages, 0, '‹', '›', '…', 18) FROM pages WHERE pages MATCH ? ORDER BY rank LIMIT 600", [match.joined(separator: " AND ")]) {
            Hit(file: $0.text(0), page: Int($0.int(1)), snippet: Self.trim($0.text(2)))
        }
        var seen: Set<String> = []
        return Array(rows.filter { seen.insert($0.file).inserted }.prefix(limit))
    }

    /// Starts a few words before what was found, so it's in view even where there's little room.
    static func trim(_ snippet: String) -> String {
        let words = snippet.split(whereSeparator: \.isWhitespace)
        let first = words.firstIndex { $0.contains("‹") } ?? 0
        return (first > 4 ? "…" : "") + words.dropFirst(max(0, first - 4)).joined(separator: " ")
    }

    private func run(_ sql: String, _ values: [String] = []) throws { _ = try connection.query(sql, values) { _ in } }
}

/// Finds papers by their details. Every word has to appear, in any order. Case and accents don't matter.
@MainActor
public final class PaperSearch {
    private var kept: [String: (paper: Paper, bytes: [UInt8])] = [:]
    public init() {}

    public func matches(_ query: String, in papers: [Paper]) -> [Paper] {
        let words = query.split(whereSeparator: \.isWhitespace).map { Self.fold($0.hasPrefix("#") && $0.count > 1 ? String($0.dropFirst()) : String($0)) }.filter { !$0.isEmpty }
        guard !words.isEmpty else { return papers }
        return papers.filter { paper in
            let text = bytes(of: paper)
            return words.allSatisfy { word in text.withUnsafeBytes { a in word.withUnsafeBytes { b in memmem(a.baseAddress, a.count, b.baseAddress, b.count) != nil } } }
        }
    }

    private func bytes(of paper: Paper) -> [UInt8] {
        if let known = kept[paper.id], known.paper.details == paper.details, known.paper.tags == paper.tags, known.paper.note == paper.note, known.paper.key == paper.key { return known.bytes }
        let d = paper.details
        let bytes = Self.fold(([d.title, d.venue, d.date, d.doi, d.arxiv, d.abstract, paper.key, paper.note] + (d.authors + d.editors).map(\.name) + paper.tags).joined(separator: "\n"))
        kept[paper.id] = (paper, bytes)
        return bytes
    }

    private static func fold(_ text: String) -> [UInt8] { Array(text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).utf8) }
}
