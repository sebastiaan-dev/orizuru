import Foundation

public struct LookupError: LocalizedError, Sendable {
    public let errorDescription: String?
    public init(_ message: String) { errorDescription = message }
}

/// Something that points at a paper, recognised in whatever was typed or pasted.
public enum Reference: Hashable, Sendable {
    case doi(String), arxiv(String), web(URL), words(String)

    public init?(_ text: String) {
        let text = text.trimmed
        guard !text.isEmpty else { return nil }
        if let id = Self.arxiv(in: text), !text.contains(" ") || text.lowercased().hasPrefix("arxiv") { self = .arxiv(id) }
        else if let doi = Self.dois(in: text).first, !text.contains(" ") || text.lowercased().hasPrefix("doi") { self = .doi(doi) }
        else if let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased()), url.host() != nil { self = .web(url) }
        else { self = .words(text) }
    }

    /// Whether it names exactly one paper.
    public var isExact: Bool { if case .words = self { false } else { true } }

    static func dois(in text: String) -> [String] {
        text.matches(of: /10\.\d{4,9}\/[^\s"<>{}|\\^`?#]+/).map { match in
            var doi = String(match.0)
            // Web addresses continue past the DOI, and sentences end after it.
            for tail in ["/full", "/abstract", "/pdf", "/epdf", ".pdf"] where doi.lowercased().hasSuffix(tail) { doi.removeLast(tail.count) }
            while let last = doi.last, ".,;:'’”*".contains(last) || (last == ")" && !doi.contains("(")) || (last == "]" && !doi.contains("[")) { doi.removeLast() }
            return doi.removingPercentEncoding ?? doi
        }
    }

    /// New ids like 2504.15247 and old ones like cs/0112017, without the version.
    static func arxiv(in text: String) -> String? {
        let lower = text.lowercased()
        if let match = lower.firstMatch(of: /(?:arxiv\.org\/(?:abs|pdf|html)\/|arxiv[:.]\s*)(\d{4}\.\d{4,5}|[a-z\-]+(?:\.[a-z]{2})?\/\d{7})/) { return String(match.1) }
        return lower.wholeMatch(of: /(\d{4}\.\d{4,5})(?:v\d+)?/).map { String($0.1) }
    }
}

public struct Found: Hashable, Sendable {
    public var details: Details
    /// Where its PDF can be downloaded, if anywhere is known.
    public var pdf: URL?
    public init(details: Details, pdf: URL? = nil) { (self.details, self.pdf) = (details, pdf) }
}

/// Finds out about papers from Crossref, DataCite, arXiv, Semantic Scholar and publishers' own pages. OpenAlex knows much too,
/// but without a key gives away only about a hundred searches a day. Asking it for one paper by its DOI is always free.
public struct Lookup: Sendable {
    let session: URLSession
    let openAlexKey: @Sendable () async -> String?

    public init(openAlexKey: @escaping @Sendable () async -> String? = { ProcessInfo.processInfo.environment["OPENALEX_API_KEY"] }) { self.init(.ephemeral, openAlexKey: openAlexKey) }

    init(_ configuration: URLSessionConfiguration, openAlexKey: @escaping @Sendable () async -> String?) {
        self.openAlexKey = openAlexKey
        #if REMOTE
        configuration.protocolClasses = [SavedAnswers.self]
        #endif
        configuration.timeoutIntervalForRequest = 25
        configuration.httpAdditionalHeaders = ["User-Agent": "Orizuru/0.1 (Macintosh; reference manager)"]
        session = URLSession(configuration: configuration)
    }

    public func find(_ reference: Reference) async throws -> [Found] {
        switch reference {
        case .doi(let doi):
            if let id = doi.lowercased().firstMatch(of: /^10\.48550\/arxiv\.(.+)$/) { return [try await arxiv(String(id.1))] }
            return [try await self.doi(doi)]
        case .arxiv(let id): return [try await arxiv(id)]
        case .web(let url): return [try await page(url)]
        case .words(let words):
            let found = try await search(words)
            // Many workshops and smaller conferences never register with Crossref.
            if found.contains(where: { $0.details.title.letters.hasPrefix(words.letters) }) { return found }
            if let known = try? await titled(words), known.details.title.letters.hasPrefix(words.letters) { return [known] + found }
            return ((try? await openAlex(words)) ?? []) + found
        }
    }

    // MARK: Sources

    func doi(_ doi: String) async throws -> Found {
        let path = doi.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? doi
        if let data = try await get("https://api.crossref.org/works/\(path)") {
            struct Answer: Decodable { var message: Crossref }
            return Found(details: try JSONDecoder().decode(Answer.self, from: data).message.details)
        }
        // Datasets, theses and software are often registered there instead.
        if let data = try await get("https://api.datacite.org/dois/\(path)") {
            struct Answer: Decodable { struct Item: Decodable { var attributes: DataCite }; var data: Item }
            return Found(details: try JSONDecoder().decode(Answer.self, from: data).data.attributes.details)
        }
        throw LookupError("No paper is registered under \(doi).")
    }

    func arxiv(_ id: String) async throws -> Found {
        guard let data = try await get("https://export.arxiv.org/api/query?id_list=\(id)"), var details = ArXiv.read(data) else { throw LookupError("arXiv doesn't have a paper \(id).") }
        details.arxiv = id
        // Once it's published somewhere, that's what should be cited.
        if !details.doi.isEmpty, let published = try? await doi(details.doi), published.details.title.letters == details.title.letters {
            details = published.details.filled(from: details)
        }
        return Found(details: details, pdf: URL(string: "https://arxiv.org/pdf/\(id)"))
    }

    public func search(_ words: String, limit: Int = 8) async throws -> [Found] {
        guard let query = words.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
              let data = try await get("https://api.crossref.org/works?query.bibliographic=\(query)&rows=\(limit)") else { return [] }
        struct Answer: Decodable { struct List: Decodable { var items: [Crossref] }; var message: List }
        return try JSONDecoder().decode(Answer.self, from: data).message.items.map(\.details).filter { !$0.title.isEmpty }.map { Found(details: $0) }
    }

    /// Knows papers from conferences that Crossref doesn't, though with fewer details.
    func openAlex(_ title: String, limit: Int = 3) async throws -> [Found] {
        guard let query = title.query,
              let data = try await get("https://api.openalex.org/works?filter=title.search:\(query)&per_page=\(limit)") else { return [] }
        struct Answer: Decodable { var results: [OpenAlex] }
        var found: [Found] = []
        for work in try JSONDecoder().decode(Answer.self, from: data).results {
            // Whoever published it knows it better.
            if let doi = work.doi.flatMap({ Reference.dois(in: $0).first }), let better = try? await find(.doi(doi)).first { found.append(better) } else { found.append(Found(details: work.details)) }
        }
        return found.filter { !$0.details.title.isEmpty }
    }

    /// Publishers describe the paper in their page's header, for Google Scholar's sake.
    func page(_ url: URL) async throws -> Found {
        if url.pathExtension.lowercased() == "pdf" { return try await pdf(url) }
        guard let data = try await get(url.absoluteString) else { throw LookupError("That page can't be opened.") }
        let page = WebPage(url: url, html: String(decoding: data, as: UTF8.self))
        if let found = await paper(on: page) { return found }
        guard !page.details.title.isEmpty else { throw LookupError("There's nothing on that page to cite.") }
        return Found(details: page.details, pdf: page.pdf)
    }

    /// The paper a page is about, or nil when it's about something else.
    public func paper(on page: WebPage) async -> Found? {
        let tags = page.tags
        let described = tags["citation_title"] != nil
        let doi = (tags["citation_doi"] ?? tags["dc.identifier"] ?? tags["prism.doi"]).flatMap { Reference.dois(in: $0).first }
        for reference in [page.reference, doi.map(Reference.doi)].compactMap(\.self) {
            guard let found = try? await find(reference).first else { continue }
            return Found(details: described ? found.details.filled(from: tags.details) : found.details, pdf: page.pdf ?? found.pdf)
        }
        if described { return Found(details: page.details, pdf: page.pdf) }
        // Others only mention the DOI, perhaps among those of papers they cite. The right one has the page's title.
        let title = tags.details.title.letters
        for doi in page.dois.prefix(3) {
            if let found = try? await self.doi(doi), found.details.title.letters.count > 12, title.contains(found.details.title.letters) { return Found(details: found.details, pdf: page.pdf) }
        }
        return nil
    }

    /// The paper in a PDF that came from `url`. Its address may say which it is, and otherwise the PDF has to.
    public func paper(in file: URL, from url: URL) async throws -> Details {
        if let reference = WebPage(url: url).reference, let found = try? await find(reference).first { return found.details }
        if let found = try await Identify.paper(file, with: self) { return found.details }
        var details = Identify.guess(file, name: url.deletingPathExtension().lastPathComponent)
        details.url = url.absoluteString
        return details
    }

    /// A link straight to a PDF. What it is has to come from the PDF itself.
    private func pdf(_ url: URL) async throws -> Found {
        guard let file = try await download(url) else { throw LookupError("There's no PDF at that address.") }
        return Found(details: try await paper(in: file, from: url), pdf: file)
    }

    /// Nil when there's no such thing; an error when it couldn't be asked.
    func get(_ address: String) async throws -> Data? {
        guard let url = URL(string: address) else { return nil }
        let busy = LookupError("\(url.host() ?? "The site") is busy. Try again later.")
        if Pauses.shared.isPaused(url.host()) { throw busy }
        for attempt in 0..<4 {
            let (data, response) = try await ask(url)
            switch response?.statusCode ?? 0 {
            case 200: return data
            case 404, 400, 410: return nil
            case 429, 503:
                if Pauses.shared.isPaused(url.host()) { throw busy }
                let wait = response?.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init) ?? Double(1 + attempt)
                if attempt < 3 { try await Task.sleep(for: .seconds(min(wait, 12))) }
            case 401, 403: throw LookupError("\(url.host() ?? "That site") doesn't let apps in. Try the paper's DOI or title instead.")
            case let status: throw LookupError("\(url.host() ?? "The site") answered with an error (\(status)).")
            }
        }
        throw busy
    }
}

// MARK: Answers

struct Crossref: Decodable {
    struct Person: Decodable { var family, given, name: String?; var author: Author? { family.map { Author(family: $0, given: given ?? "") } ?? name.map { Author(family: $0) } } }
    struct Day: Decodable {
        var parts: [[Int?]]?
        enum CodingKeys: String, CodingKey { case parts = "date-parts" }
        var text: String? {
            guard let day = parts?.first?.compactMap(\.self), let year = day.first else { return nil }
            return String(format: "%04d", year) + day.dropFirst().prefix(2).map { String(format: "-%02d", $0) }.joined()
        }
    }
    var DOI, type, publisher, volume, issue, page, abstract: String?
    var title, subtitle, containerTitle, ISBN: [String]?
    var author, editor: [Person]?
    var issued, print: Day?
    enum CodingKeys: String, CodingKey { case DOI, type, publisher, volume, issue, page, abstract, title, subtitle, ISBN, author, editor, issued, containerTitle = "container-title", print = "published-print" }

    var details: Details {
        var d = Details()
        d.type = switch type ?? "" {
        case "journal-article": .article
        case "proceedings-article": .conference
        case "posted-content": .preprint
        case "book", "monograph", "edited-book", "reference-book", "proceedings": .book
        case "book-chapter", "book-section", "book-part", "reference-entry": .chapter
        case "dissertation": .thesis
        case "report", "report-component", "standard": .report
        case "dataset": .dataset
        default: .other
        }
        d.title = (title?.first ?? "").unmarked
        if let more = subtitle?.first?.unmarked, !more.isEmpty, !d.title.letters.contains(more.letters) { d.title += ": " + more }
        d.authors = (author ?? []).compactMap(\.author)
        d.editors = (editor ?? []).compactMap(\.author)
        d.date = issued?.text ?? print?.text ?? ""
        // Book series come first and the actual proceedings last.
        d.venue = (containerTitle?.last ?? "").unmarked
        (d.volume, d.issue, d.pages) = (volume ?? "", issue ?? "", page ?? "")
        (d.publisher, d.doi, d.isbn) = (publisher ?? "", DOI ?? "", ISBN?.first ?? "")
        d.url = d.doi.isEmpty ? "" : "https://doi.org/\(d.doi)"
        d.abstract = (abstract ?? "").unmarked.replacing(/^Abstract[:.\s]*/, with: "")
        return d
    }
}

struct DataCite: Decodable {
    struct Creator: Decodable { var name, givenName, familyName: String? }
    struct Title: Decodable { var title: String }
    struct Kind: Decodable { var resourceTypeGeneral: String? }
    struct Text: Decodable { var description: String?; var descriptionType: String? }
    struct Day: Decodable { var date, dateType: String? }
    var doi, url: String?
    var creators: [Creator]?
    var titles: [Title]?
    var publicationYear: Int?
    var types: Kind?
    var descriptions: [Text]?
    var dates: [Day]?

    var details: Details {
        var d = Details()
        d.type = switch types?.resourceTypeGeneral ?? "" {
        case "Dataset": .dataset
        case "Preprint": .preprint
        case "Dissertation": .thesis
        case "Book": .book
        case "Report": .report
        case "JournalArticle", "Text": .article
        case "ConferencePaper": .conference
        default: .other
        }
        d.title = (titles?.first?.title ?? "").unmarked
        d.authors = (creators ?? []).compactMap { c in c.familyName.map { Author(family: $0, given: c.givenName ?? "") } ?? c.name.map(Author.init) }
        d.date = dates?.first { $0.dateType == "Issued" }?.date.map { String($0.prefix(10)) } ?? publicationYear.map(String.init) ?? ""
        d.doi = doi ?? ""
        d.url = d.doi.isEmpty ? url ?? "" : "https://doi.org/\(d.doi)"
        d.abstract = (descriptions?.first { $0.descriptionType == "Abstract" }?.description ?? "").unmarked
        return d
    }
}

struct OpenAlex: Decodable {
    struct Work: Decodable { struct Person: Decodable { var display_name: String? }; var author: Person }
    struct Place: Decodable { struct Source: Decodable { var display_name, type: String? }; var source: Source?; var landing_page_url: String? }
    struct Numbers: Decodable { var volume, issue, first_page, last_page: String? }
    var title, doi, type, publication_date: String?
    var authorships: [Work]?
    var primary_location: Place?
    var biblio: Numbers?
    var abstract_inverted_index: [String: [Int]]?

    var details: Details {
        var d = Details()
        let source = primary_location?.source
        d.type = switch type ?? "" {
        case "article": source?.type == "conference" ? .conference : .article
        case "preprint": .preprint
        case "book": .book
        case "book-chapter": .chapter
        case "dissertation": .thesis
        case "report": .report
        case "dataset": .dataset
        default: .other
        }
        d.title = (title ?? "").unmarked
        d.authors = (authorships ?? []).compactMap(\.author.display_name).map(Author.init)
        d.date = publication_date ?? ""
        // The first of January means only the year is known.
        if d.date.hasSuffix("-01-01") { d.date = d.year }
        // An archive that keeps a copy isn't where it appeared.
        if source?.type != "repository" { d.venue = source?.display_name ?? "" }
        (d.volume, d.issue) = (biblio?.volume ?? "", biblio?.issue ?? "")
        d.pages = [biblio?.first_page, biblio?.last_page].compactMap(\.self).joined(separator: "-")
        d.url = primary_location?.landing_page_url ?? ""
        d.abstract = (abstract_inverted_index ?? [:]).flatMap { word, places in places.map { ($0, word) } }.sorted { $0.0 < $1.0 }.map(\.1).joined(separator: " ").unmarked
        return d
    }
}

enum ArXiv {
    static func read(_ data: Data) -> Details? { entries(data).first }

    static func entries(_ data: Data) -> [Details] { (try? XMLDocument(data: data))?.rootElement()?.elements(forName: "entry").compactMap(details) ?? [] }

    private static func details(_ entry: XMLElement) -> Details? {
        func text(_ name: String) -> String { entry.elements(forName: name).first?.stringValue?.split(whereSeparator: \.isWhitespace).joined(separator: " ") ?? "" }
        // Unknown ids come back as an entry about the error.
        guard !text("title").isEmpty, !text("id").contains("/api/errors") else { return nil }
        var d = Details()
        d.type = .preprint
        d.title = text("title")
        d.authors = entry.elements(forName: "author").compactMap { $0.elements(forName: "name").first?.stringValue }.map(Author.init)
        d.date = String(text("published").prefix(10))
        d.venue = "arXiv"
        d.abstract = text("summary")
        d.doi = text("arxiv:doi")
        d.url = text("id").replacing(/^http:/, with: "https:").replacing(/v\d+$/, with: "")
        d.arxiv = Reference.arxiv(in: d.url) ?? ""
        return d
    }
}

/// A web page as it was served, or as someone's browser shows it.
public struct WebPage: Sendable {
    public let url: URL
    let html: String
    let tags: MetaTags

    public init(url: URL, html: String = "") { (self.url, self.html, tags) = (url, html, MetaTags(html)) }

    /// The page itself, for citing something that isn't a paper.
    public var details: Details {
        var details = tags.details
        details.url = url.absoluteString
        return details
    }

    /// The PDF the page says is its own.
    var pdf: URL? { tags["citation_pdf_url"].flatMap { URL(string: $0, relativeTo: url)?.absoluteURL } }

    /// The paper its address names.
    var reference: Reference? {
        switch Reference(url.absoluteString) {
        case .doi(let doi): .doi(doi)
        case .arxiv(let id): .arxiv(id)
        default: nil
        }
    }

    var dois: [String] {
        var seen: Set<String> = []
        return Reference.dois(in: html).filter { seen.insert($0.lowercased()).inserted }
    }
}

/// The `<meta>` tags of a web page.
struct MetaTags {
    private var values: [String: [String]] = [:]
    private var pageTitle = ""

    init(_ html: String) {
        for tag in html.matches(of: /<meta\s[^>]*>/.ignoresCase()) {
            func attribute(_ names: String...) -> String? {
                for name in names {
                    if let regex = try? Regex("\\b\(name)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)')", as: (Substring, Substring?, Substring?).self).ignoresCase(), let match = tag.0.firstMatch(of: regex) {
                        return (match.output.1 ?? match.output.2).map { String($0).unmarked }
                    }
                }
                return nil
            }
            if let name = attribute("name", "property")?.lowercased(), let content = attribute("content"), !content.isEmpty { values[name, default: []].append(content) }
        }
        if let match = html.firstMatch(of: /<title[^>]*>([^<]*)<\/title>/.ignoresCase()) { pageTitle = String(match.1).unmarked }
    }

    subscript(name: String) -> String? { values[name]?.first }

    var details: Details {
        var d = Details()
        let journal = self["citation_journal_title"], conference = self["citation_conference_title"]
        d.type = journal != nil ? .article : conference != nil ? .conference : self["citation_title"] != nil ? .other : .web
        d.title = self["citation_title"] ?? self["og:title"] ?? pageTitle
        d.authors = (values["citation_author"] ?? values["author"] ?? []).map(Author.init)
        d.date = (self["citation_publication_date"] ?? self["citation_date"] ?? self["article:published_time"] ?? "").replacing("/", with: "-").prefix(10).description
        d.venue = journal ?? conference ?? self["og:site_name"] ?? ""
        (d.volume, d.issue) = (self["citation_volume"] ?? "", self["citation_issue"] ?? "")
        d.pages = [self["citation_firstpage"], self["citation_lastpage"]].compactMap(\.self).joined(separator: "-")
        d.publisher = self["citation_publisher"] ?? ""
        d.abstract = self["citation_abstract"] ?? self["og:description"] ?? self["description"] ?? ""
        return d
    }
}

extension String {
    /// Without HTML or XML tags and entities, and with single spaces.
    var unmarked: String {
        var text = replacing(/<\/?(?:p|div|br|title|sec|li)\b[^>]*>/.ignoresCase(), with: " ").replacing(/<\/?[A-Za-z][^>]*>/, with: "")
        if text.contains("&") {
            // Some publishers escape twice.
            for _ in 0..<2 {
                text = text.replacing(/&#(x?)([0-9a-fA-F]+);/) { UInt32($0.2, radix: $0.1.isEmpty ? 10 : 16).flatMap(UnicodeScalar.init).map { String(Character($0)) } ?? "" }
                for (name, sign) in [("lt", "<"), ("gt", ">"), ("quot", "\""), ("apos", "'"), ("nbsp", " "), ("ndash", "–"), ("mdash", "—"), ("rsquo", "’"), ("lsquo", "‘"), ("amp", "&")] { text = text.replacing("&\(name);", with: sign) }
            }
        }
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
