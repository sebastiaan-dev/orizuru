import Foundation

/// A folder with a dated copy of the library for each day it changed, and one of every PDF beside them.
public struct BackupShelf: Sendable {
    public struct Copy: Identifiable, Hashable, Sendable {
        public let url: URL
        public let day: Date
        public var id: URL { url }
    }

    private struct Contents: Codable {
        struct Item: Codable { var kind: Kind; var id: String; var fields: [String: Json] }
        var app = "orizuru"
        var version = 1
        var records: [Item]
    }

    public let folder: URL
    public init(folder: URL) { self.folder = folder }

    /// Newest first. The oldest may still have the app's first name.
    public var copies: [Copy] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { url in
            guard let match = url.lastPathComponent.wholeMatch(of: /(?:Orizuru (\d{4})-(\d\d)-(\d\d)\.orizuru|Cairn (\d{4})-(\d\d)-(\d\d)\.cairn)/), let year = (match.1 ?? match.4).flatMap({ Int($0) }), let month = (match.2 ?? match.5).flatMap({ Int($0) }), let day = (match.3 ?? match.6).flatMap({ Int($0) }) else { return nil }
            return Calendar.current.date(from: DateComponents(year: year, month: month, day: day)).map { Copy(url: url, day: $0) }
        }
        .sorted { $0.day > $1.day }
    }

    public func hasCopy(of day: Date) -> Bool { copies.contains { Calendar.current.isDate($0.day, inSameDayAs: day) } }

    public func save(_ records: [Rec], files: FileStore, on day: Date = .now) throws {
        let beside = folder.appending(path: "files")
        try FileManager.default.createDirectory(at: beside, withIntermediateDirectories: true)
        let live = records.filter { $0.fields["deleted"] != .bool(true) }
        // Files are named by their content, so each is copied once. On the Mac's own disk a copy takes no extra space.
        for name in Self.names(in: live) {
            let kept = beside.appending(path: name)
            if let file = files.url(name), !FileManager.default.fileExists(atPath: kept.path) { try FileManager.default.copyItem(at: file, to: kept) }
        }
        let date = Calendar.current.dateComponents([.year, .month, .day], from: day)
        let json = try JSONEncoder().encode(Contents(records: live.map { .init(kind: $0.kind, id: $0.id, fields: $0.fields) }))
        try json.write(to: folder.appending(path: String(format: "Orizuru %04d-%02d-%02d.orizuru", date.year ?? 0, date.month ?? 0, date.day ?? 0)), options: .atomic)
        for old in Self.surplus(copies) { try? FileManager.default.removeItem(at: old.url) }
    }

    /// Restoring brings things back even if they were deleted after the backup was made.
    public static func read(_ url: URL, files: FileStore) throws -> [Rec] {
        guard let contents = try? JSONDecoder().decode(Contents.self, from: Data(contentsOf: url)), ["orizuru", "cairn"].contains(contents.app) else { throw LookupError("This file isn't an Orizuru backup.") }
        guard contents.version == 1 else { throw LookupError("This backup was made by a newer version of Orizuru.") }
        let records = contents.records.map { Rec(kind: $0.kind, id: $0.id, fields: $0.fields.merging(["deleted": .bool(false)]) { $1 }) }
        let beside = url.deletingLastPathComponent().appending(path: "files")
        for name in names(in: records) where files.url(name) == nil { try? FileManager.default.copyItem(at: beside.appending(path: name), to: files.folder.appending(path: name)) }
        return records
    }

    private static func names(in records: [Rec]) -> Set<String> { Set(records.lazy.filter { $0.kind == .paper }.flatMap { Paper($0).files.map(\.name) }) }

    /// Keeps the last 14 copies, and before that the first of each month for a year.
    static func surplus(_ copies: [Copy]) -> [Copy] {
        let older = copies.dropFirst(14)
        let months = Dictionary(grouping: older) { Calendar.current.dateComponents([.year, .month], from: $0.day) }
        let kept = months.compactMap { $0.value.min { $0.day < $1.day } }.sorted { $0.day > $1.day }.prefix(12)
        return older.filter { !kept.contains($0) }
    }
}
