import Foundation
import Testing
@testable import OrizuruCore

@MainActor @Suite struct Duplicates {
    let library = try! Library(database: Database(path: ":memory:"))

    private func add(_ title: String, by author: String = "Pace, Weston", _ date: String = "2025", type: PaperType = .preprint, doi: String = "", arxiv: String = "", files: [String] = [], _ more: [String: Json] = [:]) -> String {
        var d = Details()
        (d.title, d.authors, d.date, d.type, d.doi, d.arxiv) = (title, [Author(author)], date, type, doi, arxiv)
        let id = library.addPaper(d, files: files.map { .init(name: $0, title: $0) })
        library.set(.paper, id, more)
        return id
    }

    @Test func findsTheSamePaperTwice() {
        let title = "Lance: Efficient Random Access in Columnar Storage"
        let preprint = add(title, arxiv: "2504.15247"), published = add("LANCE – Efficient random access in columnar storage", "2026", type: .conference, doi: "10.1145/1")
        // The same PDF under another name, and the same DOI in capitals.
        let a = add("Something", files: ["x.pdf"]), b = add("scan0012", by: "Unknown", files: ["x.pdf"]), c = add("Something, revised", doi: "10.1145/ABC"), d = add("Other", by: "Doe, J", doi: "10.1145/abc", files: ["x.pdf"])
        // These only share a title.
        _ = (add("Introduction to Databases", by: "Doe, Jane", "1990"), add("Introduction to Databases", by: "Roe, Richard", "1991"), add("Introduction to Databases", by: "Doe, Jane", "2020"))
        let groups = library.duplicates.map { $0.map(\.id) }
        #expect(groups.count == 2)
        #expect(groups.first == [published, preprint], "what was published is the one to cite")
        #expect(groups.last.map(Set.init) == [a, b, c, d])
        library.keepApart([preprint, published])
        #expect(library.duplicates.count == 1)
        // arXiv's own DOI says the same as its id.
        let again = add("Known by its DOI", doi: "10.48550/arXiv.2504.15247")
        #expect(library.duplicates.contains { Set($0.map(\.id)) == [preprint, again] })
    }

    @Test func mergingKeepsWhatYouDid() throws {
        let shelf = library.addCollection("Storage"), other = library.addCollection("Thesis")
        let preprint = add("Lance: Efficient Random Access", arxiv: "2504.15247", files: ["arxiv.pdf"], ["note": "Read this first", "tags": .array([.string("storage")]), "stage": "read", "page": 7, "pageCount": 13, "added": 1000, "opened": 500, Paper.membership(shelf): true])
        let published = add("Lance: Efficient Random Access", "2026", type: .conference, doi: "10.1145/1", files: ["acm.pdf"], ["note": "Published version", "tags": .array([.string("formats"), .string("storage")]), "added": 2000, "page": 2, "pageCount": 14, Paper.membership(other): true])
        library.set(.highlight, "h1", Highlight.fields(paper: preprint, file: "arxiv.pdf", page: 3, rects: [], start: 0, ink: .blue, text: "Good point"))
        let key = try #require(library.papers[preprint]?.key), before = library.papers

        let undo = library.reversing { library.merge([preprint, published], into: published) }
        #expect(library.papers.count == 1 && library.duplicates.isEmpty)
        let paper = try #require(library.papers[published])
        #expect(paper.doi == "10.1145/1" && paper.arxiv == "2504.15247" && paper.year == "2026" && paper.type == .conference)
        #expect(paper.note == "Published version\n\nRead this first" && paper.tags == ["formats", "storage"] && paper.collections == [shelf, other])
        #expect(paper.key == key && paper.added == 1000 && paper.opened == 500 && paper.stage == .read)
        // The highlights are in the preprint's PDF, so that one opens first, where you were.
        #expect(paper.files.map(\.name) == ["arxiv.pdf", "acm.pdf"] && paper.page == 7 && paper.pages == 13)
        #expect(library.highlights(of: published).map(\.file) == ["arxiv.pdf"])

        library.change(undo)
        #expect(library.papers == before && library.highlights["h1"]?.paper == preprint)
    }
}

extension Json: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
}
