import CoreGraphics
import Foundation

public struct Author: Hashable, Sendable {
    public var family, given: String
    public init(family: String, given: String = "") { (self.family, self.given) = (family, given) }

    /// Reads "Family, Given", or "Given Family" the way people write it. Organisations go in braces, as in BibTeX.
    public init(_ text: String) {
        let text = text.trimmed
        if text.hasPrefix("{"), text.hasSuffix("}") {
            self.init(family: String(text.dropFirst().dropLast()))
        } else if let comma = text.firstIndex(of: ",") {
            self.init(family: text[..<comma].trimmed, given: text[text.index(after: comma)...].trimmed)
        } else {
            var given = text.split(separator: " ").map(String.init)
            var family = given.isEmpty ? [] : [given.removeLast()]
            // "Ludwig van Beethoven": small words belong to the family name.
            while given.count > 1, given.last?.first?.isLowercase == true { family.insert(given.removeLast(), at: 0) }
            self.init(family: family.joined(separator: " "), given: given.joined(separator: " "))
        }
    }

    /// How it is stored, and what the initialiser above reads back.
    public var text: String { given.isEmpty ? (family.contains(where: \.isWhitespace) || family.contains(",") ? "{\(family)}" : family) : "\(family), \(given)" }
    public var name: String { given.isEmpty ? family : "\(given) \(family)" }
}

public enum PaperType: String, CaseIterable, Sendable { case article, conference, preprint, book, chapter, thesis, report, web, dataset, other }

/// How far along you are with a paper.
public enum Stage: String, CaseIterable, Sendable { case unread, reading, read }

/// Everything a citation is made from.
public struct Details: Codable, Hashable, Sendable {
    public var type = PaperType.article
    public var title = ""
    public var authors: [Author] = []
    public var editors: [Author] = []
    /// As much as is known: "2026", "2026-05" or "2026-05-01".
    public var date = ""
    public var venue = "", volume = "", issue = "", pages = "", publisher = ""
    public var doi = "", arxiv = "", isbn = "", url = "", abstract = ""

    public init() {}

    public var year: String { String(date.prefix(4)) }

    /// The plain text fields, by the name they are stored under.
    static var texts: [(name: String, path: WritableKeyPath<Details, String>)] {
        [("title", \.title), ("date", \.date), ("venue", \.venue), ("volume", \.volume), ("issue", \.issue), ("pages", \.pages), ("publisher", \.publisher),
         ("doi", \.doi), ("arxiv", \.arxiv), ("isbn", \.isbn), ("url", \.url), ("abstract", \.abstract)]
    }

    public var fields: [String: Json] {
        var fields = Dictionary(uniqueKeysWithValues: Self.texts.map { ($0.name, Json.string(self[keyPath: $0.path].trimmed)) })
        fields["type"] = .string(type.rawValue)
        fields["authors"] = .array(authors.map { .string($0.text) })
        fields["editors"] = .array(editors.map { .string($0.text) })
        return fields
    }

    init(_ fields: [String: Json]) {
        for (name, path) in Self.texts { self[keyPath: path] = fields[name]?.text ?? "" }
        type = fields["type"]?.text.flatMap(PaperType.init) ?? .other
        authors = (fields["authors"]?.texts ?? []).map(Author.init)
        editors = (fields["editors"]?.texts ?? []).map(Author.init)
    }

    public init(from decoder: any Decoder) throws { self.init(try [String: Json](from: decoder)) }
    public func encode(to encoder: any Encoder) throws { try fields.encode(to: encoder) }

    /// Takes over what `other` knows and this doesn't.
    public func filled(from other: Details) -> Details {
        var copy = self
        for (_, path) in Self.texts where copy[keyPath: path].isEmpty { copy[keyPath: path] = other[keyPath: path] }
        if copy.authors.isEmpty { copy.authors = other.authors }
        if copy.editors.isEmpty { copy.editors = other.editors }
        return copy
    }

    /// "Leis", "Leis and Neumann" or "Leis et al."
    public var byline: String {
        let names = (authors.isEmpty ? editors : authors).map(\.family)
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        case 2: return "\(names[0]) and \(names[1])"
        default: return "\(names[0]) et al."
        }
    }
}

@dynamicMemberLookup
public struct Paper: Identifiable, Hashable, Sendable {
    /// A PDF or other file. `name` is its content's hash, so the same file is only kept once.
    public struct File: Hashable, Sendable {
        public var name, title: String
        public init(name: String, title: String) { (self.name, self.title) = (name, title) }
        public var isPDF: Bool { name.hasSuffix(".pdf") }
        public var json: Json { .object(["name": .string(name), "title": .string(title)]) }
    }

    public var id: String
    public var details: Details
    /// What LaTeX documents cite it by.
    public var key = ""
    /// Your own notes, in Markdown.
    public var note = ""
    public var tags: [String] = []
    public var collections: Set<String> = []
    public var files: [File] = []
    /// Papers that look the same but aren't.
    public var apart: Set<String> = []
    public var stage = Stage.unread
    /// The page you were on, counted from zero, and how many there are.
    public var page = 0, pages = 0
    public var added: Int64 = 0, opened: Int64 = 0

    public subscript<T>(dynamicMember path: KeyPath<Details, T>) -> T { details[keyPath: path] }

    public var pdf: File? { files.first(where: \.isPDF) }
    /// Its id at arXiv, which some know as a DOI.
    public var preprint: String? { details.arxiv.isEmpty ? Reference.arxiv(in: details.doi.lowercased().replacing("10.48550/arxiv.", with: "arxiv:")) : details.arxiv }
    public var progress: Double { stage == .read ? 1 : stage == .unread || pages < 2 ? 0 : Double(page) / Double(pages - 1) }

    init(_ r: Rec) {
        let f = r.fields
        id = r.id
        details = Details(f)
        key = f["key"]?.text ?? ""
        note = f["note"]?.text ?? ""
        tags = f["tags"]?.texts ?? []
        // Each membership is a field of its own, so adding a paper to two collections on two devices keeps both.
        collections = Set(f.lazy.filter { $0.key.hasPrefix(Self.membership) && $0.value == .bool(true) }.map { String($0.key.dropFirst(Self.membership.count)) })
        apart = Set(f.lazy.filter { $0.key.hasPrefix(Self.apart) && $0.value == .bool(true) }.map { String($0.key.dropFirst(Self.apart.count)) })
        if case .array(let list) = f["files"] {
            files = list.compactMap { if case .object(let file) = $0, let name = file["name"]?.text { File(name: name, title: file["title"]?.text ?? "") } else { nil } }
        }
        stage = f["stage"]?.text.flatMap(Stage.init) ?? .unread
        page = Int(f["page"]?.whole ?? 0)
        pages = Int(f["pageCount"]?.whole ?? 0)
        added = f["added"]?.whole ?? 0
        opened = f["opened"]?.whole ?? 0
    }

    private static let membership = "in:"
    private static let apart = "not:"
    static func apart(_ paper: String) -> String { apart + paper }
    public static func membership(_ collection: String) -> String { membership + collection }
    public static func tidy(tags: [String]) -> Json { .array(Set(tags.map(\.trimmed).filter { !$0.isEmpty }).sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map(Json.string)) }
}

public struct Collection: Identifiable, Hashable, Sendable {
    public var id, name: String
    public var parent: String?
}

public enum Ink: String, CaseIterable, Sendable { case yellow, green, blue, pink, purple }

/// A marked passage. It lives in the library, never in the PDF itself.
public struct Highlight: Identifiable, Hashable, Sendable {
    public var id, paper, file: String
    public var page: Int
    /// One for each line, in the page's own coordinates.
    public var rects: [CGRect]
    /// Where it starts in the page's text, to list highlights in reading order.
    public var start: Int
    public var ink: Ink
    public var text, comment: String
    public var created: Int64

    init(_ r: Rec) {
        let f = r.fields
        (id, paper, file) = (r.id, f["paper"]?.text ?? "", f["file"]?.text ?? "")
        page = Int(f["page"]?.whole ?? 0)
        start = Int(f["start"]?.whole ?? 0)
        ink = f["ink"]?.text.flatMap(Ink.init) ?? .yellow
        (text, comment) = (f["text"]?.text ?? "", f["comment"]?.text ?? "")
        created = f["created"]?.whole ?? 0
        rects = []
        if case .array(let list) = f["rects"] {
            rects = list.compactMap {
                guard case .array(let sides) = $0, sides.count == 4 else { return nil }
                let v = sides.compactMap { if case .number(let n) = $0 { n } else { nil } }
                return v.count == 4 ? CGRect(x: v[0], y: v[1], width: v[2], height: v[3]) : nil
            }
        }
    }

    public static func fields(paper: String, file: String, page: Int, rects: [CGRect], start: Int, ink: Ink, text: String, comment: String = "", created: Int64 = Date.now.ms) -> [String: Json] {
        func round(_ v: CGFloat) -> Json { .number((v * 100).rounded() / 100) }
        return ["paper": .string(paper), "file": .string(file), "page": .number(Double(page)), "start": .number(Double(start)), "ink": .string(ink.rawValue),
                "rects": .array(rects.map { .array([round($0.minX), round($0.minY), round($0.width), round($0.height)]) }),
                "text": .string(text), "comment": .string(comment), "created": .number(Double(created))]
    }
}

extension Json {
    public var text: String? { if case .string(let v) = self { v } else { nil } }
    public var whole: Int64? { if case .number(let v) = self { Int64(exactly: v.rounded()) } else { nil } }
    public var texts: [String]? { if case .array(let v) = self { v.compactMap(\.text) } else { nil } }
}

extension StringProtocol {
    public var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Only letters and digits, without case, accents or ligatures: for telling whether two titles are the same.
    var letters: String {
        String(String.UnicodeScalarView(decomposedStringWithCompatibilityMapping.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) && !CharacterSet.nonBaseCharacters.contains($0) }))
    }
}

extension Details {
    public init(_ record: Rec) { self.init(record.fields) }
}
