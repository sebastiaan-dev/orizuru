import CoreGraphics
import Foundation

/// Reads a Zotero data folder. Nothing in it is ever changed.
public enum Zotero {
    public struct Result: Sendable {
        public var records: [Rec] = []
        public var papers = 0, files = 0, highlights = 0
        /// Files Zotero knows about but that aren't on this Mac.
        public var missing = 0
        /// Notes that don't belong to a paper, and drawings.
        public var skipped = 0
    }

    public static var folder: URL? {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Zotero")
        return FileManager.default.fileExists(atPath: folder.appending(path: "zotero.sqlite").path) ? folder : nil
    }

    /// Every record gets an id made from Zotero's own, so importing again only brings in what's new.
    public static func read(_ folder: URL, files store: FileStore) throws -> Result {
        let copy = FileManager.default.temporaryDirectory.appending(path: "zotero-\(UUID().uuidString).sqlite")
        defer { for end in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: copy.path + end) } }
        // Zotero keeps its database locked while it's open, so work on a copy, with the changes it hasn't merged yet.
        do { try FileManager.default.copyItem(at: folder.appending(path: "zotero.sqlite"), to: copy) } catch { throw LookupError("There's no Zotero library in that folder.") }
        try? FileManager.default.copyItem(atPath: folder.appending(path: "zotero.sqlite-wal").path, toPath: copy.path + "-wal")
        return try read(try Connection(path: copy.path), folder, store)
    }

    private struct Item { var id: Int64; var ref: String; var type: String; var added: Int64; var values: [String: String] = [:]; var authors: [Author] = []; var editors: [Author] = []; var tags: [String] = [] }

    private static func read(_ db: Connection, _ folder: URL, _ store: FileStore) throws -> Result {
        var result = Result()
        let gone = Set(try db.query("SELECT itemID FROM deletedItems") { $0.int(0) })
        // Group libraries and feeds belong to others.
        var items: [Int64: Item] = [:]
        for item in try db.query("SELECT i.itemID, i.libraryID, i.key, t.typeName, strftime('%s', i.dateAdded) FROM items i JOIN itemTypes t USING (itemTypeID) JOIN libraries l USING (libraryID) WHERE l.type = 'user'", [], {
            Item(id: $0.int(0), ref: "zotero-\($0.int(1))-\($0.text(2).lowercased())", type: $0.text(3), added: $0.int(4) * 1000)
        }) where !gone.contains(item.id) { items[item.id] = item }
        for (id, name, value) in try db.query("SELECT d.itemID, f.fieldName, v.value FROM itemData d JOIN fields f USING (fieldID) JOIN itemDataValues v USING (valueID)", [], { ($0.int(0), $0.text(1), $0.text(2)) }) { items[id]?.values[name] = value }
        for (id, role, last, first, single) in try db.query("SELECT ic.itemID, t.creatorType, c.lastName, c.firstName, c.fieldMode FROM itemCreators ic JOIN creators c USING (creatorID) JOIN creatorTypes t USING (creatorTypeID) ORDER BY ic.itemID, ic.orderIndex", [], { ($0.int(0), $0.text(1), $0.text(2), $0.text(3), $0.int(4)) }) {
            let person = Author(family: last, given: single == 1 ? "" : first)
            if role == "editor" || role == "seriesEditor" { items[id]?.editors.append(person) } else if role != "translator", role != "reviewedAuthor" { items[id]?.authors.append(person) }
        }
        for (id, tag) in try db.query("SELECT it.itemID, t.name FROM itemTags it JOIN tags t USING (tagID)", [], { ($0.int(0), $0.text(1)) }) { items[id]?.tags.append(tag) }

        var papers: [Int64: [String: Json]] = [:]
        for item in items.values where !["attachment", "note", "annotation"].contains(item.type) {
            let details = details(item)
            papers[item.id] = details.fields.merging(["added": .number(Double(item.added)), "tags": Paper.tidy(tags: item.tags)]) { $1 }
            if let key = (item.values["citationKey"] ?? item.values["extra"]?.firstMatch(of: /(?m)^Citation Key:\s*(\S+)/).map { String($0.1) }), !key.isEmpty { papers[item.id]?["key"] = .string(key) }
        }

        // MARK: Attachments
        var holders: [Int64: (paper: Int64, file: String)] = [:]
        var attached: [Int64: [Paper.File]] = [:]
        for (id, parent, mode, path) in try db.query("SELECT itemID, parentItemID, linkMode, path FROM itemAttachments ORDER BY itemID", [], { ($0.int(0), $0.int(1), $0.int(2), $0.text(3)) }) {
            // Mode 3 is a link to a web page rather than a file.
            guard let item = items[id], mode != 3, !path.isEmpty, parent == 0 || papers[parent] != nil else { continue }
            let key = item.ref.split(separator: "-").last.map { $0.uppercased() } ?? ""
            let file = path.hasPrefix("storage:") ? folder.appending(path: "storage/\(key)/\(path.dropFirst(8))") : URL(filePath: path)
            guard !path.hasPrefix("attachments:"), FileManager.default.fileExists(atPath: file.path) else { result.missing += 1; continue }
            let kept = Paper.File(name: try store.add(file), title: file.lastPathComponent)
            result.files += 1
            var owner = parent
            if parent == 0 {
                // A PDF without a paper around it becomes one.
                var details = Details()
                (details.type, details.title) = (.other, file.deletingPathExtension().lastPathComponent)
                papers[id] = details.fields.merging(["added": .number(Double(item.added)), "tags": Paper.tidy(tags: item.tags)]) { $1 }
                owner = id
            }
            holders[id] = (owner, kept.name)
            attached[owner, default: []].append(kept)
        }
        for (id, files) in attached { papers[id]?["files"] = .array(files.map(\.json)) }

        // MARK: Notes and highlights
        var notes: [Int64: [String]] = [:]
        for (id, parent, html) in try db.query("SELECT itemID, parentItemID, note FROM itemNotes ORDER BY itemID", [], { ($0.int(0), $0.int(1), $0.text(2)) }) where items[id] != nil {
            let text = markdown(html)
            if text.isEmpty { continue }
            if papers[parent] != nil { notes[parent, default: []].append(text) } else { result.skipped += 1 }
        }
        for (id, texts) in notes { papers[id]?["note"] = .string(texts.joined(separator: "\n\n")) }

        for (id, parent, type, text, comment, color, sort, position) in try db.query("SELECT itemID, parentItemID, type, text, comment, color, sortIndex, position FROM itemAnnotations", [], { ($0.int(0), $0.int(1), $0.int(2), $0.text(3), $0.text(4), $0.text(5), $0.text(6), $0.text(7)) }) {
            guard let item = items[id], let holder = holders[parent], let owner = items[holder.paper] else { continue }
            struct Position: Decodable { var pageIndex: Int; var rects: [[Double]]? }
            // Highlights, notes on the page and underlines. Pictures and drawings have nowhere to go yet.
            guard [1, 2, 5].contains(type), let place = try? JSONDecoder().decode(Position.self, from: Data(position.utf8)), let rects = place.rects, !rects.isEmpty else { result.skipped += 1; continue }
            let start = sort.split(separator: "|").dropFirst().first.flatMap { Int($0) } ?? 0
            let boxes = rects.filter { $0.count == 4 }.map { CGRect(x: $0[0], y: $0[1], width: $0[2] - $0[0], height: $0[3] - $0[1]) }
            result.records.append(Rec(kind: .highlight, id: item.ref, fields: Highlight.fields(paper: owner.ref, file: holder.file, page: place.pageIndex, rects: boxes, start: start, ink: ink(color), text: text, comment: comment, created: item.added)))
            result.highlights += 1
        }

        // MARK: Collections
        let trash = Set((try? db.query("SELECT collectionID FROM deletedCollections") { $0.int(0) }) ?? [])
        let folders = try db.query("SELECT c.collectionID, c.collectionName, c.parentCollectionID, c.key, c.libraryID FROM collections c JOIN libraries l USING (libraryID) WHERE l.type = 'user'", [], { (id: $0.int(0), name: $0.text(1), parent: $0.int(2), ref: "zotero-\($0.int(4))-\($0.text(3).lowercased())") }).filter { !trash.contains($0.id) }
        let refs = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0.ref) })
        result.records += folders.map { Rec(kind: .collection, id: $0.ref, fields: ["name": .string($0.name), "parent": refs[$0.parent].map(Json.string) ?? .null]) }
        for (collection, item) in try db.query("SELECT collectionID, itemID FROM collectionItems", [], { ($0.int(0), $0.int(1)) }) { if let ref = refs[collection] { papers[item]?[Paper.membership(ref)] = .bool(true) } }

        result.records += papers.compactMap { id, fields in items[id].map { Rec(kind: .paper, id: $0.ref, fields: fields) } }
        result.papers = papers.count
        return result
    }

    private static func details(_ item: Item) -> Details {
        var d = Details()
        func get(_ names: String...) -> String { names.lazy.compactMap { item.values[$0] }.first { !$0.isEmpty } ?? "" }
        d.type = switch item.type {
        case "journalArticle", "magazineArticle", "newspaperArticle": .article
        case "conferencePaper", "presentation": .conference
        case "preprint": .preprint
        case "book": .book
        case "bookSection", "encyclopediaArticle", "dictionaryEntry": .chapter
        case "thesis": .thesis
        case "report", "standard": .report
        case "webpage", "blogPost", "forumPost": .web
        case "dataset": .dataset
        default: .other
        }
        d.title = get("title", "caseName", "nameOfAct", "subject").unmarked
        (d.authors, d.editors) = (item.authors, item.editors)
        // Stored as "2023-07-00 07/2023": a sortable date, then what was typed.
        d.date = String(get("date").prefix { $0 != " " }).replacing(/(?:-00)+$/, with: "")
        if d.date.hasPrefix("0000") { d.date = "" }
        d.venue = get("publicationTitle", "proceedingsTitle", "bookTitle", "conferenceName", "repository", "websiteTitle", "blogTitle", "encyclopediaTitle")
        (d.volume, d.issue, d.pages) = (get("volume"), get("issue"), get("pages"))
        d.publisher = get("publisher", "university", "institution")
        (d.isbn, d.url, d.abstract) = (get("ISBN"), get("url"), get("abstractNote"))
        let extra = get("extra")
        d.doi = Reference.dois(in: get("DOI")).first ?? extra.firstMatch(of: /(?m)^DOI:\s*(\S+)/).map { String($0.1) } ?? ""
        d.arxiv = Reference.arxiv(in: get("archiveID")) ?? Reference.arxiv(in: extra) ?? Reference.arxiv(in: d.url) ?? ""
        return d
    }

    private static func ink(_ color: String) -> Ink {
        switch color.lowercased() {
        case "#5fb236": .green
        case "#2ea8e5": .blue
        case "#ff6666", "#e56eee", "#f19837": .pink
        case "#a28ae5": .purple
        default: .yellow
        }
    }

    /// Zotero's notes are simple HTML.
    static func markdown(_ html: String) -> String {
        var text = html.replacing(/\s*\n\s*/, with: " ")
        text = text.replacing(/<h([1-6])[^>]*>(.*?)<\/h[1-6]>/.ignoresCase()) { "\n\n\(String(repeating: "#", count: Int($0.1) ?? 1)) \($0.2)\n\n" }
            .replacing(/<a\s[^>]*href="([^"]*)"[^>]*>(.*?)<\/a>/.ignoresCase()) { "[\($0.2)](\($0.1))" }
            .replacing(/<\/?(?:b|strong)>/.ignoresCase(), with: "**").replacing(/<\/?(?:i|em)>/.ignoresCase(), with: "*").replacing(/<\/?code>/.ignoresCase(), with: "`")
            .replacing(/<li[^>]*>\s*(?:<p[^>]*>)?/.ignoresCase(), with: "\n- ").replacing(/<br\s*\/?>/.ignoresCase(), with: "\n").replacing(/<\/?(?:p|div|ul|ol|blockquote)\b[^>]*>/.ignoresCase(), with: "\n\n")
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { String($0).unmarked }
        return lines.joined(separator: "\n").replacing(/\n{3,}/, with: "\n\n").trimmed
    }
}
