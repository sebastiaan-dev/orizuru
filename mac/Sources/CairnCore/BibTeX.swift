import Foundation

/// A paper as it comes out of someone else's file.
public struct Entry: Hashable, Sendable {
    public var details: Details
    public var key = ""
    public var tags: [String] = []
}

public enum BibTeX {
    // MARK: Writing

    public static func write(_ papers: [Paper]) -> String {
        papers.sorted { ($0.key, $0.id) < ($1.key, $1.id) }.map(entry).joined(separator: "\n\n") + (papers.isEmpty ? "" : "\n")
    }

    public static func entry(_ paper: Paper) -> String {
        let d = paper.details
        let kind = switch d.type {
        case .article: "article"
        case .conference: "inproceedings"
        case .book: "book"
        case .chapter: "incollection"
        case .thesis: "phdthesis"
        case .report: "techreport"
        case .preprint, .web, .dataset, .other: "misc"
        }
        let venue = switch d.type {
        case .article: "journal"
        case .conference, .chapter: "booktitle"
        default: d.arxiv.isEmpty ? "howpublished" : ""
        }
        var lines: [(String, String)] = [("title", "{\(escape(protect(d.title)))}"), ("author", people(d.authors)), ("editor", people(d.editors)), (venue, escape(d.venue)), ("year", d.year)]
        if let month = Int(d.date.dropFirst(5).prefix(2)), (1...12).contains(month) { lines.append(("month", months[month - 1])) }
        lines += [("volume", d.volume), ("number", d.issue), ("pages", d.pages.replacing(/\s*[-–—]+\s*/, with: "--")),
                  (d.type == .thesis ? "school" : d.type == .report ? "institution" : "publisher", escape(d.publisher)), ("isbn", d.isbn), ("doi", d.doi)]
        if !d.arxiv.isEmpty { lines += [("eprint", d.arxiv), ("archiveprefix", "arXiv")] }
        // The DOI already leads there.
        if d.doi.isEmpty { lines.append(("url", d.url)) }
        let body = lines.filter { !$0.0.isEmpty && !$0.1.isEmpty && $0.1 != "{}" }.map { name, value in "  \(name) = \(name == "month" ? value : "{\(value)}")" }
        return "@\(kind){\(paper.key),\n\(body.joined(separator: ",\n"))\n}"
    }

    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    private static func people(_ people: [Author]) -> String { people.map { escape($0.text, keepingBraces: true) }.joined(separator: " and ") }

    /// Styles lowercase titles, which would spoil names like DuckDB. `entry` puts the whole title in braces as
    /// well, which is what keeps it as it is; here only stray braces are removed.
    private static func protect(_ title: String) -> String { title.replacing(/[{}]/, with: "") }

    private static func escape(_ text: String, keepingBraces: Bool = false) -> String {
        var out = ""
        for c in text {
            switch c {
            case "&", "%", "$", "#", "_": out += "\\\(c)"
            case "\\": out += "\\textbackslash{}"
            case "~": out += "\\textasciitilde{}"
            case "^": out += "\\textasciicircum{}"
            case "{", "}": if keepingBraces { out.append(c) }
            default: out.append(c)
            }
        }
        return out
    }

    // MARK: Reading

    public static func read(_ source: String) -> [Entry] {
        var reader = Reader(source)
        return reader.entries()
    }

    private struct Reader {
        let text: [Character]
        var at = 0
        var strings = Dictionary(uniqueKeysWithValues: months.enumerated().map { ($1, String($0 + 1)) })

        init(_ source: String) { text = Array(source.replacing("\r\n", with: "\n")) }

        mutating func entries() -> [Entry] {
            var found: [Entry] = []
            while let start = text[at...].firstIndex(of: "@") {
                at = start + 1
                let kind = word().lowercased()
                skipSpace()
                guard at < text.count, text[at] == "{" || text[at] == "(" else { continue }
                at += 1
                if kind == "comment" || kind == "preamble" { continue }
                if kind == "string" {
                    for (name, value) in fields() { strings[name] = value }
                    continue
                }
                let key = String(text[at...].prefix { $0 != "," && $0 != "}" && $0 != "\n" })
                at += key.count
                let values = fields()
                if !values.isEmpty { found.append(entry(kind, key.trimmed, Dictionary(values) { first, _ in first })) }
            }
            return found
        }

        private mutating func skipSpace() { while at < text.count, text[at].isWhitespace || text[at] == "," { at += 1 } }
        private mutating func word() -> String {
            let word = text[at...].prefix { $0.isLetter || $0.isNumber || "-_:.+".contains($0) }
            at += word.count
            return String(word)
        }

        private mutating func fields() -> [(String, String)] {
            var found: [(String, String)] = []
            while true {
                skipSpace()
                guard at < text.count, text[at] != "}", text[at] != ")" else { at += 1; return found }
                let name = word().lowercased()
                skipSpace()
                guard !name.isEmpty, at < text.count, text[at] == "=" else { return found }
                at += 1
                found.append((name, value()))
            }
        }

        /// Braced, quoted or bare, possibly glued together with #.
        private mutating func value() -> String {
            var out = ""
            while true {
                while at < text.count, text[at].isWhitespace { at += 1 }
                guard at < text.count else { return out }
                if text[at] == "{" || text[at] == "\"" {
                    let quoted = text[at] == "\""
                    at += 1
                    var depth = 0
                    while at < text.count {
                        let c = text[at]
                        if c == "\\", at + 1 < text.count { out += [c, text[at + 1]]; at += 2; continue }
                        if depth == 0, c == (quoted ? "\"" : "}") { break }
                        depth += c == "{" ? 1 : c == "}" ? -1 : 0
                        out.append(c)
                        at += 1
                    }
                    at += 1
                } else {
                    let name = word()
                    if name.isEmpty { return out }
                    out += strings[name.lowercased()] ?? name
                }
                while at < text.count, text[at].isWhitespace { at += 1 }
                guard at < text.count, text[at] == "#" else { return out }
                at += 1
            }
        }

        private func entry(_ kind: String, _ key: String, _ f: [String: String]) -> Entry {
            var d = Details()
            func get(_ names: String...) -> String { names.lazy.compactMap { f[$0] }.first.map(TeX.plain) ?? "" }
            d.type = switch kind {
            case "article": .article
            case "inproceedings", "conference": .conference
            case "book", "proceedings", "collection": .book
            case "incollection", "inbook": .chapter
            case "phdthesis", "mastersthesis", "thesis": .thesis
            case "techreport", "report", "manual": .report
            case "online", "electronic", "www": .web
            case "dataset": .dataset
            default: .other
            }
            d.title = get("title")
            let more = get("subtitle")
            if !more.isEmpty { d.title += ": " + more }
            d.authors = Self.people(f["author"] ?? "")
            d.editors = Self.people(f["editor"] ?? "")
            d.date = get("date").isEmpty ? get("year") : get("date")
            if d.date.count == 4, let month = f["month"].map(TeX.plain).flatMap({ m in Int(m) ?? months.firstIndex(of: String(m.lowercased().prefix(3))).map { $0 + 1 } }), (1...12).contains(month) { d.date += String(format: "-%02d", month) }
            d.venue = get("journal", "journaltitle", "booktitle", "howpublished")
            (d.volume, d.issue, d.pages) = (get("volume"), get("number", "issue"), get("pages").replacing(/\s*[-–—]+\s*/, with: "-"))
            d.publisher = get("publisher", "school", "institution", "organization")
            (d.isbn, d.url, d.abstract) = (get("isbn"), get("url"), get("abstract"))
            d.doi = Reference.dois(in: get("doi")).first ?? ""
            if f["archiveprefix", default: f["eprinttype"] ?? ""].lowercased() == "arxiv" { d.arxiv = get("eprint") } else if let id = Reference.arxiv(in: [d.url, d.venue].joined(separator: " ")) { d.arxiv = id }
            if !d.arxiv.isEmpty, d.type == .other || d.venue.lowercased().contains("arxiv") { (d.type, d.venue) = (.preprint, "arXiv") }
            if d.venue.wholeMatch(of: /(?:\\url)?\{?https?:.*/) != nil { d.venue = "" }
            return Entry(details: d, key: key, tags: get("keywords").split { $0 == "," || $0 == ";" }.map(\.trimmed).filter { !$0.isEmpty })
        }

        /// Splits on "and", but not inside braces.
        private static func people(_ list: String) -> [Author] {
            var (names, name, depth): ([String], [Substring], Int) = ([], [], 0)
            for word in list.split(whereSeparator: \.isWhitespace) {
                if depth == 0, word.lowercased() == "and" { names.append(name.joined(separator: " ")); name = []; continue }
                depth += word.count { $0 == "{" } - word.count { $0 == "}" }
                name.append(word)
            }
            names.append(name.joined(separator: " "))
            return names.map(\.trimmed).filter { !$0.isEmpty && $0.lowercased() != "others" }.map { name in
                name.hasPrefix("{") && name.hasSuffix("}") && !name.contains(",") ? Author(family: TeX.plain(name)) : Author(TeX.plain(name))
            }
        }
    }
}

/// LaTeX's way of writing letters, turned into the letters.
enum TeX {
    private static let accents: [Character: String] = ["\"": "\u{308}", "'": "\u{301}", "`": "\u{300}", "^": "\u{302}", "~": "\u{303}", "=": "\u{304}", ".": "\u{307}", "c": "\u{327}", "v": "\u{30C}", "u": "\u{306}", "H": "\u{30B}", "k": "\u{328}", "r": "\u{30A}"]
    private static let letters = ["ss": "ß", "o": "ø", "O": "Ø", "l": "ł", "L": "Ł", "ae": "æ", "AE": "Æ", "oe": "œ", "OE": "Œ", "aa": "å", "AA": "Å", "i": "i", "j": "j", "textendash": "–", "textemdash": "—", "textbackslash": "\\", "textasciitilde": "~", "textasciicircum": "^"]

    static func plain(_ source: String) -> String {
        guard source.contains(where: { "\\{}~\n-".contains($0) }) else { return source.trimmed }
        var out = source.replacing(/\\(["'`^~=.])\s*\{?\\?([A-Za-z])\}?/) { String($0.2) + (accents[$0.1.first ?? " "] ?? "") }
            .replacing(/\\([cvuHkr])(?:\s+|\s*\{)\\?([A-Za-z])\}?/) { String($0.2) + (accents[$0.1.first ?? " "] ?? "") }
            .replacing(/\\(?:emph|textit|textbf|texttt|textsc|textrm|mathrm|url)\s*\{([^{}]*)\}/) { String($0.1) }
            .replacing(/\\([A-Za-z]+)(?:\s+|\{\})?/) { letters[String($0.1)] ?? String($0.0) }
            .replacing(/\\([&%$#_{}])/) { $0.1 == "{" || $0.1 == "}" ? "" : String($0.1) }
        out = out.replacing(/[{}]/, with: "").replacing("~", with: " ").replacing("---", with: "—").replacing("--", with: "–")
        return out.split(whereSeparator: \.isWhitespace).joined(separator: " ").precomposedStringWithCanonicalMapping
    }
}

/// The tagged format most publishers offer next to BibTeX.
public enum RIS {
    public static func read(_ source: String) -> [Entry] {
        var (found, fields): ([Entry], [String: [String]]) = ([], [:])
        for line in source.split(whereSeparator: \.isNewline) {
            guard let match = line.wholeMatch(of: /\s*([A-Z][A-Z0-9])  ?-\s?(.*)/) else { continue }
            let (tag, value) = (String(match.1), match.2.trimmed)
            if tag == "ER" {
                if !fields.isEmpty { found.append(entry(fields)) }
                fields = [:]
            } else if !value.isEmpty { fields[tag, default: []].append(value) }
        }
        return found
    }

    private static func entry(_ f: [String: [String]]) -> Entry {
        func get(_ tags: String...) -> String { tags.lazy.compactMap { f[$0]?.first }.first ?? "" }
        var d = Details()
        d.type = switch get("TY") {
        case "JOUR", "MGZN", "EJOUR": .article
        case "CONF", "CPAPER": .conference
        case "BOOK", "EDBOOK": .book
        case "CHAP", "ECHAP": .chapter
        case "THES": .thesis
        case "RPRT": .report
        case "ELEC", "BLOG": .web
        case "DATA": .dataset
        case "UNPB": .preprint
        default: .other
        }
        d.title = get("TI", "T1")
        d.authors = (f["AU"] ?? f["A1"] ?? []).map(Author.init)
        d.editors = (f["ED"] ?? []).map(Author.init)
        d.date = get("DA", "PY", "Y1").split(separator: "/").prefix(3).joined(separator: "-")
        d.venue = get("T2", "JO", "JF", "BT")
        (d.volume, d.issue, d.pages) = (get("VL"), get("IS"), [get("SP"), get("EP")].filter { !$0.isEmpty }.joined(separator: "-"))
        (d.publisher, d.url, d.abstract) = (get("PB"), get("UR"), get("AB", "N2"))
        d.doi = Reference.dois(in: get("DO")).first ?? ""
        if d.type == .chapter || d.type == .book { d.isbn = get("SN") }
        return Entry(details: d, tags: f["KW"] ?? [])
    }
}
