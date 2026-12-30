import Foundation
import Testing
@testable import OrizuruCore

func paper(_ change: (inout Details) -> Void) -> Paper {
    var d = Details()
    change(&d)
    return Paper(Rec(kind: .paper, id: UUID().uuidString, fields: d.fields.merging(["key": .string(CitationKey.make(for: d))]) { $1 }))
}

let leis = paper {
    $0.type = .article
    $0.title = "How Good Are Query Optimizers, Really?"
    $0.authors = [Author("Leis, Viktor"), Author("Andrey Gubichev"), Author("Atanas Mirchev"), Author("Boncz, Peter")]
    ($0.date, $0.venue, $0.volume, $0.issue, $0.pages, $0.doi) = ("2015-11", "Proceedings of the VLDB Endowment", "9", "3", "204-215", "10.14778/2850583.2850594")
}

@Test func namesAreUnderstoodEitherWay() {
    #expect(Author("Ludwig van Beethoven") == Author(family: "van Beethoven", given: "Ludwig"))
    #expect(Author("Leis, Viktor") == Author("Viktor Leis"))
    let team = Author(family: "The DuckDB Team")
    #expect(Author(team.text) == team)
    #expect(Author("Plato").text == "Plato")
}

@Test func referencesAreRecognised() {
    #expect(Reference("10.14778/2850583.2850594") == .doi("10.14778/2850583.2850594"))
    #expect(Reference("https://dl.acm.org/doi/pdf/10.1145/3725283") == .doi("10.1145/3725283"))
    #expect(Reference("https://doi.org/10.1002/(SICI)1097-024X(199601)26:1<1::AID>3.0.CO;2-A").map { if case .doi = $0 { true } else { false } } == true)
    #expect(Reference("doi: 10.1145/3725283.") == .doi("10.1145/3725283"))
    #expect(Reference("https://arxiv.org/abs/2504.15247v2") == .arxiv("2504.15247"))
    #expect(Reference("2504.15247") == .arxiv("2504.15247"))
    #expect(Reference("arXiv:cs/0112017") == .arxiv("cs/0112017"))
    #expect(Reference("https://duckdb.org/library/") == .web(URL(string: "https://duckdb.org/library/")!))
    #expect(Reference("How good are query optimizers, really?") == .words("How good are query optimizers, really?"))
    #expect(Reference("  ") == nil)
}

@Test func citationKeysAreReadable() {
    #expect(leis.key == "leis2015how")
    #expect(paper { $0.title = "The Émigré"; $0.authors = [Author("Müller, Jörg")]; $0.date = "1999" }.key == "muller1999emigre")
    #expect([0, 25, 26, 27].map(CitationKey.suffix) == ["a", "z", "aa", "ab"])
}

@Test func bibTeXSurvivesTheRoundTrip() throws {
    let text = BibTeX.write([leis])
    #expect(text.hasPrefix("@article{leis2015how,"))
    #expect(text.contains("month = nov") && text.contains("pages = {204--215}"))
    let back = try #require(BibTeX.read(text).first)
    #expect(back.key == "leis2015how")
    var expected = leis.details
    expected.date = "2015-11"
    #expect(back.details == expected)
}

@Test func bibTeXFromTheWildIsRead() throws {
    let found = BibTeX.read(#"""
    @string{pvldb = "Proc. {VLDB} Endow."}
    @comment{ignore me}
    @article{ DBLP:journals/pvldb/X,
      author = {J{\"{o}}rg M\"uller and {The DuckDB Team} and Mark Raasveldt and others},
      title  = "{DuckDB}: {\'E}tude of \emph{fast} joins \& more",
      journal = pvldb # { (PVLDB)},
      year = 2019, month = "Aug", pages = {1--12}, keywords = {joins, olap}
    }
    @misc{vaswani, title={Attention}, author={Vaswani, Ashish}, eprint={1706.03762}, archivePrefix={arXiv}, year={2017}}
    """#)
    #expect(found.count == 2)
    let first = try #require(found.first)
    #expect(first.key == "DBLP:journals/pvldb/X")
    #expect(first.details.authors == [Author(family: "Müller", given: "Jörg"), Author(family: "The DuckDB Team"), Author(family: "Raasveldt", given: "Mark")])
    #expect(first.details.title == "DuckDB: Étude of fast joins & more")
    #expect(first.details.venue == "Proc. VLDB Endow. (PVLDB)")
    #expect(first.details.date == "2019-08" && first.tags == ["joins", "olap"])
    #expect(found[1].details.arxiv == "1706.03762" && found[1].details.type == .preprint)
}

@Test func risIsRead() throws {
    let found = RIS.read("TY  - JOUR\r\nAU  - Leis, Viktor\r\nTI  - Morsels\r\nPY  - 2014/06/18\r\nSP  - 743\r\nEP  - 754\r\nDO  - 10.1145/2588555.2610507\r\nER  - \r\n")
    #expect(found.first?.details.title == "Morsels" && found.first?.details.pages == "743-754" && found.first?.details.date == "2014-06-18")
}

@MainActor @Test func citationsFollowTheStyle() throws {
    let styles = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Resources/Styles").standardizedFileURL
    let citer = Citer(builtIn: styles, own: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    #expect(try citer.citation([leis], style: "apa").plain == "(Leis et al., 2015)")
    let apa = try #require(try citer.bibliography([leis], style: "apa").first)
    #expect(apa.plain == "Leis, V., Gubichev, A., Mirchev, A., & Boncz, P. (2015). How Good Are Query Optimizers, Really? Proceedings of the VLDB Endowment, 9(3), 204–215. https://doi.org/10.14778/2850583.2850594")
    #expect(apa.html.contains("<i>Proceedings of the VLDB Endowment</i>"))
    #expect(try citer.citation([leis], style: "ieee").plain == "[1]")
    for style in citer.styles { #expect(try citer.bibliography([leis, leis], style: style.id).first?.plain.contains("Leis") == true, "\(style.name)") }
    #expect(throws: LookupError.self) { try citer.citation([leis], style: "nonsense") }
}

@MainActor @Test func changesCanBeUndone() throws {
    let library = try Library(database: Database(path: ":memory:"))
    let (outer, inner) = (library.addCollection("Databases"), "")
    _ = inner
    let id = library.addPaper(leis.details, collection: outer)
    let second = library.addPaper(leis.details)
    #expect(library.papers[id]?.key == "leis2015how" && library.papers[second]?.key == "leis2015howa")
    #expect(library.papers[id]?.collections == [outer])
    library.set(.highlight, "h", Highlight.fields(paper: id, file: "f.pdf", page: 2, rects: [CGRect(x: 1, y: 2, width: 3.456, height: 4)], start: 9, ink: .blue, text: "t"))
    #expect(library.highlights["h"]?.rects == [CGRect(x: 1, y: 2, width: 3.46, height: 4)])
    let before = library.papers
    let undo = library.reversing { library.delete(.paper, [id]) }
    #expect(library.papers[id] == nil && library.highlights.isEmpty)
    let redo = library.reversing { library.change(undo) }
    #expect(library.papers == before && library.highlights.count == 1)
    library.change(redo)
    #expect(library.papers[id] == nil && library.knows(.paper, id))
    #expect(library.twin(of: leis.details)?.id == second)
}

@MainActor @Test func backupsBringBackDeletedPapers() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let files = try FileStore(folder: root.appending(path: "files"))
    let source = root.appending(path: "a paper.PDF")
    try Data("%PDF-1.4".utf8).write(to: source)
    let name = try files.add(source)
    #expect(try files.add(source) == name && name.hasSuffix(".pdf"))
    #expect(files.url("../library.db") == nil)
    let library = try Library(database: Database(path: ":memory:"))
    let id = library.addPaper(leis.details, files: [.init(name: name, title: "a paper.PDF")])
    let shelf = BackupShelf(folder: root.appending(path: "Backups"))
    try shelf.save(library.everything, files: files)
    let before = library.papers
    library.delete(.paper, [id])
    try FileManager.default.removeItem(at: files.url(name)!)
    library.change(try BackupShelf.read(try #require(shelf.copies.first).url, files: files))
    #expect(library.papers == before && files.url(name) != nil)
}

@Test func zoteroNotesBecomeMarkdown() {
    #expect(Zotero.markdown(#"<div class="zotero-note znv1"><h1>Joins</h1><p>A <b>good</b> <a href="https://x.org">one</a> &amp; more</p><ul><li><p>first</p></li><li>second</li></ul></div>"#)
        == "# Joins\n\nA **good** [one](https://x.org) & more\n\n- first\n\n- second")
}
