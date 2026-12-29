import Foundation

/// What came of looking for a PDF.
public enum Copy: Hashable, Sendable {
    case file(URL)
    /// It should be here, but the site only lets people in.
    case browser(URL)
    case nowhere
}

/// Finding a paper's PDF where it's free to download.
extension Lookup {
    public struct Candidate: Codable, Hashable, Sendable {
        public var url: URL
        /// The source says this is the paper, so a scan without readable text is believed. Otherwise the title has to be in it.
        public var sure = false
    }

    /// Goes through the likeliest places first, and only returns a PDF that turns out to be this paper.
    public func openCopy(of details: Details) async -> Copy {
        var tried: Set<URL> = []
        var closed: URL?
        func first(_ candidates: [Candidate]) async -> URL? {
            for candidate in candidates where tried.insert(candidate.url).inserted {
                if Task.isCancelled { return nil }
                guard let (found, refused) = try? await get(candidate.url) else { continue }
                if refused, candidate.sure, closed == nil { closed = candidate.url }
                guard let file = found else { continue }
                if await Self.isPaper(file, details, sure: candidate.sure) { return file }
                try? FileManager.default.removeItem(at: file)
            }
            return nil
        }

        // Nothing to check here: the id says which paper it is, and its title may have changed since.
        if !details.arxiv.isEmpty, let url = URL(string: "https://arxiv.org/pdf/\(details.arxiv)"), let file = try? await download(url) { return .file(file) }
        if let file = await first(await proceedings(details)) { return .file(file) }

        // Everywhere OpenAlex has seen it. Copies it doesn't know to be free often are.
        let known = await places(of: details)
        if let file = await first(known.compactMap { $0.pdf_url.flatMap(URL.init(string:)).map { Candidate(url: $0, sure: true) } } + publisher(details)) { return .file(file) }
        let pages = ([details.url, details.doi.isEmpty ? "" : "https://doi.org/\(details.doi)"] + known.compactMap(\.landing_page_url)).compactMap(URL.init(string:))
        var visited: Set<URL> = []
        for page in pages where visited.insert(page).inserted { if let file = await first(await links(on: page, to: details)) { return .file(file) } }

        if let file = await first(await preprints(details)) { return .file(file) }
        if let known = await freeCopy(of: details) {
            var there = details
            if there.venue.isEmpty { (there.venue, there.date) = (known.venue, there.date.isEmpty ? known.year : there.date) }
            if let file = await first((known.pdf.map { [Candidate(url: $0, sure: true)] } ?? []) + (details.venue.isEmpty ? await proceedings(there) : [])) { return .file(file) }
        }
        return closed.map(Copy.browser) ?? .nowhere
    }

    /// Downloads the PDF someone pointed at, or the one behind the page they pointed at.
    public func copy(at url: URL, of details: Details) async -> Copy {
        let (file, refused) = (try? await get(url)) ?? (nil, false)
        if let file { return .file(file) }
        for candidate in await links(on: url, to: details) { if let file = try? await download(candidate.url) { return .file(file) } }
        return refused ? .browser(url) : .nowhere
    }

    /// Downloads a PDF to a temporary place, or nil if what's there isn't one.
    public func download(_ url: URL) async throws -> URL? { try await get(url).file }

    private func get(_ url: URL) async throws -> (file: URL?, refused: Bool) {
        let kept = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).pdf")
        if url.isFileURL {
            try FileManager.default.copyItem(at: url, to: kept)
            return (kept, false)
        }
        let (file, response) = try await session.download(from: url.secured)
        try FileManager.default.moveItem(at: file, to: kept)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, let head = try? FileHandle(forReadingFrom: kept).read(upToCount: 1024), head.range(of: Data("%PDF".utf8)) != nil else {
            try? FileManager.default.removeItem(at: kept)
            return (nil, [401, 403, 429, 503].contains(status))
        }
        return (kept, false)
    }

    public static func isPaper(_ file: URL, _ details: Details, sure: Bool) async -> Bool {
        await Task.detached {
            guard let clues = Identify.clues(file) else { return false }
            // A scan has next to no text to go by.
            return clues.name(details.title) || (sure && clues.letters.count < 80)
        }.value
    }

    // MARK: Places to look

    /// Conferences that put all their papers online, while their DOIs lead to a paywall or don't exist.
    private func proceedings(_ details: Details) async -> [Candidate] {
        let venue = details.venue.lowercased()
        var list: String?
        if details.doi.hasPrefix("10.14778/") || venue.contains("vldb endowment") || venue.contains("pvldb"), Int(details.volume) != nil {
            list = "https://www.vldb.org/pvldb/volumes/\(details.volume)/"
        } else if venue.contains("cidr") || venue.contains("innovative data systems"), !details.year.isEmpty {
            list = "https://www.cidrdb.org/cidr\(details.year)/program.html"
        }
        guard let page = list.flatMap(URL.init(string:)), let (html, base) = await open(page) else { return [] }
        return PageLinks.titled(details.title, in: html, at: base).map { Candidate(url: $0, sure: true) }
    }

    /// ACM has a PDF for each of its DOIs, whether or not anyone lists it. It lets a request through now and then.
    private func publisher(_ details: Details) -> [Candidate] {
        guard details.doi.hasPrefix("10.1145/"), let url = URL(string: "https://dl.acm.org/doi/pdf/\(details.doi)") else { return [] }
        return [Candidate(url: url, sure: true)]
    }

    private struct Place: Decodable { var pdf_url, landing_page_url: String?; var is_oa: Bool? }

    private func places(of details: Details) async -> [Place] {
        struct Work: Decodable { var title: String?; var publication_year: Int?; var locations: [Place]? }
        struct Answer: Decodable { var results: [Work] }
        var works: [Work] = []
        if let doi = details.doi.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed), !doi.isEmpty, let (data, _) = await fetch("https://api.openalex.org/works/doi:\(doi)?select=title,publication_year,locations") {
            works = (try? JSONDecoder().decode(Work.self, from: data)).map { [$0] } ?? []
        }
        // Without a DOI, or when that version isn't free, another one may be listed under the title.
        if !works.contains(where: { $0.locations?.contains { $0.pdf_url != nil } == true }), let words = details.title.query, let (data, _) = await fetch("https://api.openalex.org/works?filter=title.search:\(words)&per_page=5&select=title,publication_year,locations") {
            works += ((try? JSONDecoder().decode(Answer.self, from: data).results) ?? []).filter { work in
                (work.title ?? "").unmarked.letters == details.title.letters && (work.publication_year.flatMap { year in Int(details.year).map { abs($0 - year) <= 3 } } ?? true)
            }
        }
        return works.flatMap { $0.locations ?? [] }.enumerated().sorted { ($0.element.is_oa == true ? 0 : 1, $0.offset) < ($1.element.is_oa == true ? 0 : 1, $1.offset) }.map(\.element)
    }

    /// Repositories, publishers and authors' own pages all link to the PDF from the paper's page.
    private func links(on page: URL, to details: Details) async -> [Candidate] {
        if page.pathExtension.lowercased() == "pdf" { return [Candidate(url: page)] }
        guard let (html, base) = await open(page) else { return [] }
        return links(on: WebPage(url: base, html: html), to: details)
    }

    private func links(on page: WebPage, to details: Details) -> [Candidate] {
        own(page) + (PageLinks.titled(details.title, in: page.html, at: page.url) + PageLinks.pdfs(in: page.html, at: page.url).prefix(4)).map { Candidate(url: $0) }
    }

    private func own(_ page: WebPage) -> [Candidate] { page.pdf.map { [Candidate(url: $0, sure: true)] } ?? [] }

    /// Where someone's browser may find the PDF of the paper it shows.
    public func copies(on page: WebPage, of details: Details) -> [Candidate] {
        var seen: Set<URL> = []
        return (own(page) + publisher(details) + links(on: page, to: details)).filter { seen.insert($0.url).inserted }
    }

    /// Authors often put their paper on arXiv too, without the published version saying so.
    private func preprints(_ details: Details) async -> [Candidate] {
        guard details.arxiv.isEmpty, let words = details.title.query, let (data, _) = await fetch("https://export.arxiv.org/api/query?search_query=ti:%22\(words)%22&max_results=5") else { return [] }
        let family = details.authors.first?.family.letters
        return ArXiv.entries(data).filter { found in
            found.title.letters == details.title.letters && (family == nil || found.authors.contains { $0.family.letters == family })
        }
        .compactMap { URL(string: "https://arxiv.org/pdf/\($0.arxiv)") }.map { Candidate(url: $0, sure: true) }
    }

    // MARK: Asking

    private func open(_ page: URL) async -> (html: String, base: URL)? {
        guard ["http", "https"].contains(page.scheme?.lowercased()), let (data, base) = await fetch(page.secured.absoluteString), data.prefix(5) != Data("%PDF-".utf8) else { return nil }
        return (String(decoding: data, as: UTF8.self), base)
    }

    /// Asks once. There's always another place to look.
    private func fetch(_ address: String) async -> (Data, URL)? {
        guard let url = URL(string: address), !Pauses.shared.isPaused(url.host()), let (data, response) = try? await ask(url), response?.statusCode == 200 else { return nil }
        return (data, response?.url ?? url)
    }
}

/// The links to PDFs on a web page.
enum PageLinks {
    /// Those that carry the paper's title, as on a list of accepted papers.
    static func titled(_ title: String, in html: String, at base: URL) -> [URL] {
        let wanted = title.letters
        guard wanted.count >= 6 else { return [] }
        let fits = { (text: String) in let text = text.unmarked.letters; return text == wanted || (wanted.count > 40 && text.hasPrefix(wanted.prefix(36))) }
        // Some sites hand their list to a script instead of writing it out.
        struct Item: Decodable { var title, pdf: String }
        let listed = matches(#"\{[^{}]*"pdf":[^{}]*\}"#, in: html).compactMap { try? JSONDecoder().decode(Item.self, from: Data($0[0].utf8)) }.filter { fits($0.title) }.map(\.pdf)
        return unique((listed + pdfLinks(html).filter { fits($0.text) }.map(\.link)), at: base)
    }

    /// All of them, those that offer a download first.
    static func pdfs(in html: String, at base: URL) -> [URL] {
        let found = pdfLinks(html)
        let offers = { (text: String) in ["pdf", "download", "full text", "fulltext"].contains { text.lowercased().contains($0) } }
        return unique(found.filter { offers($0.text) }.map(\.link) + found.filter { !offers($0.text) }.map(\.link), at: base)
    }

    private static func pdfLinks(_ html: String) -> [(link: String, text: String)] {
        matches(#"<a\s[^>]*?href\s*=\s*["']([^"']+)["'][^>]*>(.*?)</a>"#, in: html).filter { isPDF($0[1]) }.map { ($0[1].unmarked, $0[2].unmarked) }
    }

    private static func isPDF(_ link: String) -> Bool {
        let path = link.prefix { $0 != "?" && $0 != "#" }.lowercased()
        return path.hasSuffix(".pdf") || path.hasSuffix("/pdf") || path.contains("/pdf/")
    }

    private static func unique(_ links: [String], at base: URL) -> [URL] {
        var seen: Set<URL> = []
        return links.compactMap { link in (URL(string: link, relativeTo: base) ?? link.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap { URL(string: $0, relativeTo: base) })?.absoluteURL }.filter { seen.insert($0).inserted }
    }

    /// Lists of papers run into megabytes, which is too much for Swift's own expressions.
    private static func matches(_ pattern: String, in text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return [] }
        let whole = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: whole.length)).map { match in (0..<match.numberOfRanges).map { match.range(at: $0).location == NSNotFound ? "" : whole.substring(with: match.range(at: $0)) } }
    }
}

extension URL {
    /// macOS doesn't let apps use plain HTTP, and nearly every site that still links to it has moved on.
    fileprivate var secured: URL { scheme?.lowercased() == "http" ? URL(string: "https" + absoluteString.dropFirst(4)) ?? self : self }
}

extension String {
    /// Its words, ready to put in an address. Signs often mean something to a search.
    var query: String? {
        let words = map { $0.isLetter || $0.isNumber ? $0 : " " }.split(separator: " ").map { String($0) }.joined(separator: " ")
        return words.isEmpty ? nil : words.addingPercentEncoding(withAllowedCharacters: .alphanumerics)
    }
}
