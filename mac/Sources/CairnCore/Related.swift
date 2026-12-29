import Foundation

/// The papers around one: what it cites, and what cites it.
public struct Related: Codable, Sendable {
    public var cites: [Details] = []
    /// Those cited most themselves come first.
    public var citedBy: [Details] = []
    public var citedCount = 0
    public var asked = Date.now
    public init() {}
}

extension Lookup {
    /// Nil when nobody could be asked. A paper nobody knows has nothing around it.
    public func related(to details: Details) async -> Related? {
        do {
            guard let id = try await scholarly(details) else { return Related() }
            let fields = "title,year,publicationDate,venue,authors,externalIds,citationCount"
            struct Citing: Decodable { struct Item: Decodable { var citingPaper: Scholar }; var data: [Item]? }
            async let citing = scholar("\(id)/citations?fields=\(fields)&limit=1000", Citing.self)
            guard let paper = try await scholar("\(id)?fields=citationCount," + fields.split(separator: ",").map { "references.\($0)" }.joined(separator: ","), Scholar.self) else { return Related() }
            var related = Related()
            related.cites = (paper.references ?? []).map(\.details).filter { !$0.title.isEmpty }
            related.citedCount = paper.citationCount ?? 0
            related.citedBy = (try await citing?.data ?? []).map(\.citingPaper).sorted { $0.citationCount ?? 0 > $1.citationCount ?? 0 }.prefix(100).map(\.details).filter { !$0.title.isEmpty }
            return related
        } catch { return nil }
    }

    /// The paper a reference is about. The text itself has to name it, so a search can't lead astray.
    public func paper(cited text: String, among known: [Details] = []) async -> Found? {
        if let i = CitedPapers(known.enumerated().map { (String($0), $1) }).paper(in: text).flatMap({ Int($0) }) { return await complete(known[i]) }
        let fits = { (found: Found) in CitedPapers([("", found.details)]).paper(in: text) != nil }
        let named = Reference.arxiv(in: text).map(Reference.arxiv) ?? Reference.dois(in: text).first.map(Reference.doi)
        if let named, let found = try? await find(named).first, fits(found) { return found }
        let title = Citation(text).title
        return try? await paper(titled: title.count > 10 ? title : String(text.prefix(200)), in: text, fits: fits)
    }

    /// The paper that comes closest to a title, with all its details. It may still be another one.
    func titled(_ title: String) async throws -> Found? {
        guard let query = title.query else { return nil }
        struct Match: Decodable { var data: [Scholar] }
        let fields = "title,year,publicationDate,venue,authors,externalIds,abstract"
        guard let paper = try await scholar("search/match?query=\(query)&fields=\(fields)", Match.self)?.data.first else { return nil }
        return await complete(paper.details)
    }

    /// Where Semantic Scholar knows a free copy, and where the paper appeared.
    func freeCopy(of details: Details) async -> (pdf: URL?, venue: String, year: String)? {
        guard let id = try? await scholarly(details), let paper = try? await scholar("\(id)?fields=openAccessPdf,venue,year", Scholar.self) else { return nil }
        return (paper.openAccessPdf?.url.flatMap { URL(string: $0) }, paper.venue ?? "", paper.year.map(String.init) ?? "")
    }

    /// Lists leave out the abstract and more. Whoever published it has the rest.
    public func complete(_ details: Details) async -> Found {
        let reference = details.doi.isEmpty ? details.arxiv.isEmpty ? nil : Reference.arxiv(details.arxiv) : Reference.doi(details.doi)
        guard let reference, let found = try? await find(reference).first else { return Found(details: details) }
        return Found(details: found.details.filled(from: details), pdf: found.pdf)
    }

    // MARK: Asking Semantic Scholar

    private func scholarly(_ details: Details) async throws -> String? {
        if let doi = details.doi.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed), !doi.isEmpty { return "DOI:\(doi)" }
        if !details.arxiv.isEmpty { return "ARXIV:\(details.arxiv)" }
        guard let query = details.title.query else { return nil }
        struct Match: Decodable { var data: [Scholar] }
        return try await scholar("search/match?query=\(query)&fields=title", Match.self)?.data.first { ($0.title ?? "").letters == details.title.letters }?.paperId
    }

    /// Everyone without a key shares one allowance, so it's often busy for a moment.
    private func scholar<Answer: Decodable>(_ path: String, _: Answer.Type) async throws -> Answer? {
        guard let data = try await get("https://api.semanticscholar.org/graph/v1/paper/\(path)") else { return nil }
        return try JSONDecoder().decode(Answer.self, from: data)
    }
}

/// A paper as Semantic Scholar knows it.
struct Scholar: Decodable {
    struct Person: Decodable { var name: String? }
    struct Names: Decodable { var DOI, ArXiv, DBLP: String? }
    struct Copy: Decodable { var url: String? }
    var paperId, title, publicationDate, venue, abstract: String?
    var year, citationCount: Int?
    var authors: [Person]?
    var externalIds: Names?
    var openAccessPdf: Copy?
    var references: [Scholar]?

    var details: Details {
        var d = Details()
        let dblp = externalIds?.DBLP ?? ""
        (d.doi, d.arxiv) = (externalIds?.DOI ?? "", externalIds?.ArXiv ?? "")
        // A DOI of arXiv's own says nothing the id doesn't.
        if d.doi.lowercased().hasPrefix("10.48550/") { d.doi = "" }
        d.type = dblp.hasPrefix("conf/") ? .conference : d.doi.isEmpty && !d.arxiv.isEmpty ? .preprint : dblp.hasPrefix("journals/") || !d.doi.isEmpty ? .article : .other
        d.title = (title ?? "").unmarked
        d.authors = (authors ?? []).compactMap(\.name).map(Author.init)
        d.date = publicationDate ?? year.map(String.init) ?? ""
        d.venue = venue ?? ""
        d.abstract = abstract ?? ""
        d.url = d.doi.isEmpty ? d.arxiv.isEmpty ? "" : "https://arxiv.org/abs/\(d.arxiv)" : "https://doi.org/\(d.doi)"
        return d
    }
}

/// Services that asked to be left alone for a while. Asking again would only make everything slower.
final class Pauses: @unchecked Sendable {
    static let shared = Pauses()
    private let lock = NSLock()
    private var until: [String: Date] = [:]

    func isPaused(_ host: String?) -> Bool { lock.withLock { until[host ?? ""].map { $0 > .now } ?? false } }
    func resume(_ host: String) { lock.withLock { until[host] = nil } }
    func pause(_ host: String?, for time: TimeInterval) { lock.withLock { until[host ?? ""] = .now + min(time, 24 * 3600) } }
}
