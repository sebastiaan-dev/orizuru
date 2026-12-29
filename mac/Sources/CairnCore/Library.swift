import Foundation
import Observation

/// The working copy of everything the user owns. Every change is stamped, saved, then shown.
@MainActor @Observable
public final class Library {
    public private(set) var collections: [String: Collection] = [:]
    public private(set) var papers: [String: Paper] = [:]
    public private(set) var highlights: [String: Highlight] = [:]
    public private(set) var failure: String?
    /// Goes up whenever anything changes.
    public private(set) var revision = 0

    @ObservationIgnored private var records: [Kind: [String: Rec]] = [:]
    @ObservationIgnored private var clock: Clock
    /// While set, every change notes down how to reverse it.
    @ObservationIgnored private var journal: [Rec]?
    @ObservationIgnored public let database: Database

    public init(database: Database) throws {
        self.database = database
        let device = database["device"] ?? UUID().uuidString.lowercased()
        database["device"] = device
        clock = Clock(device: device)
        for record in try database.records() { admit(record) }
    }

    // MARK: Changing

    @discardableResult
    public func addCollection(_ name: String, in parent: String? = nil) -> String {
        create(.collection, ["name": .string(name), "parent": parent.map(Json.string) ?? .null])
    }

    @discardableResult
    public func addPaper(_ details: Details, files: [Paper.File] = [], collection: String? = nil) -> String {
        var fields = details.fields
        fields["key"] = .string(freeKey(for: details))
        fields["files"] = .array(files.map(\.json))
        fields["added"] = .number(Double(Date.now.ms))
        if let collection { fields[Paper.membership(collection)] = .bool(true) }
        return create(.paper, fields)
    }

    public func set(_ kind: Kind, _ id: String, _ fields: [String: Json]) { change([Rec(kind: kind, id: id, fields: fields)]) }

    /// Applies many edits as one save. Only `fields` matter; the stamps are added here.
    public func change(_ edits: [Rec]) {
        let stamp = clock.now()
        let stamped = edits.compactMap { edit -> Rec? in
            let current = records[edit.kind]?[edit.id]
            let changed = edit.fields.filter { current?.fields[$0.key] != $0.value }
            return changed.isEmpty ? nil : Rec(kind: edit.kind, id: edit.id, fields: changed, clocks: changed.mapValues { _ in stamp })
        }
        guard !stamped.isEmpty else { return }
        journal?.append(contentsOf: stamped.map { rec in
            guard let before = records[rec.kind]?[rec.id] else { return Rec(kind: rec.kind, id: rec.id, fields: ["deleted": .bool(true)]) }
            return Rec(kind: rec.kind, id: rec.id, fields: Dictionary(uniqueKeysWithValues: rec.fields.keys.map { ($0, before.fields[$0] ?? ($0 == "deleted" ? .bool(false) : .null)) }))
        })
        write(stamped)
    }

    /// Runs `work` and returns the edits that would put everything back as it was.
    public func reversing(_ work: () -> Void) -> [Rec] {
        let outer = journal
        journal = []
        work()
        let steps = journal ?? []
        journal = outer.map { $0 + steps }
        // One edit per record, holding the oldest value of each field.
        var merged: [String: Rec] = [:]
        for step in steps {
            let key = "\(step.kind.rawValue)/\(step.id)"
            if merged[key] == nil { merged[key] = step } else { merged[key]?.fields.merge(step.fields) { first, _ in first } }
        }
        return Array(merged.values)
    }

    /// Deleting a paper takes its highlights along. Deleting a collection takes the ones inside it, but never the papers.
    public func delete(_ kind: Kind, _ ids: [String]) {
        var doomed = ids.map { Rec(kind: kind, id: $0) }
        switch kind {
        case .collection: doomed = ids.reduce(into: Set<String>()) { $0.formUnion(family($1)) }.map { Rec(kind: .collection, id: $0) }
        case .paper:
            let papers = Set(ids)
            doomed += highlights.values.filter { papers.contains($0.paper) }.map { Rec(kind: .highlight, id: $0.id) }
        case .highlight: break
        }
        change(doomed.map { Rec(kind: $0.kind, id: $0.id, fields: ["deleted": .bool(true)]) })
    }

    // MARK: Asking

    /// Everything the user has, including deletions, for a backup.
    public var everything: [Rec] { records.values.flatMap(\.values) }

    /// Whether this was ever here, even if it has been deleted since.
    public func knows(_ kind: Kind, _ id: String) -> Bool { records[kind]?[id] != nil }

    /// Every tag in use, with how many papers carry it.
    public var tags: [String: Int] { papers.values.reduce(into: [:]) { counts, paper in for tag in paper.tags { counts[tag, default: 0] += 1 } } }

    /// A paper's highlights in reading order.
    public func highlights(of paper: String) -> [Highlight] {
        highlights.values.filter { $0.paper == paper }.sorted { ($0.page, $0.start, $0.created, $0.id) < ($1.page, $1.start, $1.created, $1.id) }
    }

    /// A collection and all those inside it.
    public func family(_ collection: String) -> Set<String> {
        var found: Set = [collection]
        var frontier = [collection]
        while let next = frontier.popLast() {
            for child in collections.values where child.parent == next && found.insert(child.id).inserted { frontier.append(child.id) }
        }
        return found
    }

    /// The paper these details describe, if it's already here.
    public func twin(of details: Details) -> Paper? {
        let title = details.title.letters
        return papers.values.first { paper in
            if !details.doi.isEmpty, paper.doi.lowercased() == details.doi.lowercased() { return true }
            if !details.arxiv.isEmpty, paper.arxiv == details.arxiv { return true }
            // Web pages have nothing else to go by.
            if details.type == .web, !details.url.isEmpty, paper.url == details.url { return true }
            // Short titles like "Introduction" say too little.
            return title.count > 20 && paper.title.letters == title && (paper.year == details.year || details.year.isEmpty || paper.year.isEmpty)
        }
    }

    /// A citation key nobody has yet, like `leis2015howgood`.
    public func freeKey(for details: Details, besides taken: Set<String> = []) -> String {
        let used = taken.union(papers.values.map(\.key))
        let base = CitationKey.make(for: details)
        if !used.contains(base) { return base }
        return (0...).lazy.map { base + CitationKey.suffix($0) }.first { !used.contains($0) } ?? base
    }

    // MARK: Internals

    private func create(_ kind: Kind, _ fields: [String: Json]) -> String {
        let id = UUID().uuidString.lowercased()
        set(kind, id, fields)
        return id
    }

    private func write(_ incoming: [Rec]) {
        var saved: [Kind: [String: Rec]] = [:]
        for rec in incoming {
            let current = saved[rec.kind]?[rec.id] ?? records[rec.kind]?[rec.id]
            let merged = current?.merging(rec) ?? rec
            if merged != current { saved[rec.kind, default: [:]][rec.id] = merged }
        }
        let changed = saved.values.flatMap(\.values)
        guard !changed.isEmpty else { return }
        do {
            try database.save(changed, unsynced: true)
            failure = nil
        } catch {
            failure = error.localizedDescription
            return
        }
        for record in changed { admit(record) }
        revision += 1
    }

    private func admit(_ r: Rec) {
        records[r.kind, default: [:]][r.id] = r
        let gone = r.fields["deleted"] == .bool(true)
        switch r.kind {
        case .collection: collections[r.id] = gone ? nil : Collection(id: r.id, name: r.fields["name"]?.text ?? "Untitled", parent: r.fields["parent"]?.text)
        case .paper: papers[r.id] = gone ? nil : Paper(r)
        case .highlight: highlights[r.id] = gone ? nil : Highlight(r)
        }
    }
}

public enum CitationKey {
    private static let small: Set = ["a", "an", "the", "on", "in", "of", "for", "and", "to", "with", "from", "is", "are", "at", "by"]

    /// First author, year, and the first word of the title that says something.
    public static func make(for details: Details) -> String {
        let name = (details.authors.first ?? details.editors.first)?.family.ascii ?? ""
        let words = details.title.split { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "’" }.map { String($0).ascii }.filter { !$0.isEmpty }
        let key = name + details.year + (words.first { !small.contains($0) } ?? words.first ?? "")
        return key.isEmpty ? "untitled" : key
    }

    /// a, b, … z, aa, ab, …
    static func suffix(_ n: Int) -> String { (n >= 26 ? suffix(n / 26 - 1) : "") + String(UnicodeScalar(UInt8(97 + n % 26))) }
}

extension String {
    fileprivate var ascii: String {
        let latin = applyingTransform(.toLatin, reverse: false)?.applyingTransform(.init("Latin-ASCII"), reverse: false) ?? self
        return String(latin.lowercased().unicodeScalars.filter { $0.isASCII && CharacterSet.alphanumerics.contains($0) })
    }
}
