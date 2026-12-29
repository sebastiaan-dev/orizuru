import AppKit
import Foundation
import PDFKit
import Testing
@testable import CairnCore

/// A page with text at exact places, drawn in the given order.
private func pdf(_ pages: [[(x: Double, y: Double, text: String)]]) -> PDFDocument {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
    for page in pages {
        context.beginPDFPage(nil)
        for part in page {
            context.textPosition = CGPoint(x: part.x, y: part.y)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: part.text, attributes: [.font: NSFont(name: "Helvetica", size: 9)!])), context)
        }
        context.endPDFPage()
    }
    context.closePDF()
    return PDFDocument(data: data as Data)!
}

@Test func referencesAreReadAsTheyLook() {
    // Two columns, with the numbers drawn first and the right column before the left, as some PDFs do.
    let list = Bibliography(pdf([
        [(60, 700, "As shown before [2], this is a paper about something else entirely.")],
        [(60, 700, "[1]"), (60, 670, "[2]"), (330, 700, "[3]"), (330, 670, "[4]"),
         (345, 700, "C. Third. Another paper in the right column. 2003."), (345, 670, "D. Fourth. The last one. 2004."),
         (60, 730, "REFERENCES"), (78, 700, "A. First. A paper with a title that is split bet-"), (78, 689, "ween two lines. In VLDB, 2001."),
         (78, 670, "B. Second. 2002. https://doi.org/10.1145/"), (78, 659, "3654954")],
    ]))
    #expect(list.entries.map(\.number) == [1, 2, 3, 4])
    #expect(list.entries.map(\.text) == ["A. First. A paper with a title that is split between two lines. In VLDB, 2001.", "B. Second. 2002. https://doi.org/10.1145/3654954", "C. Third. Another paper in the right column. 2003.", "D. Fourth. The last one. 2004."])
    #expect(list.entry(3)?.page == 1 && list.entry(5) == nil)
    #expect(Bibliography(pdf([[(60, 700, "No list in here, only [1] and [2].")]])).entries.isEmpty)
}

@Test func referencesSayWhatTheyAreAbout() {
    func read(_ text: String) -> [String] { let c = Citation(text); return [c.title, c.authors, c.year] }
    #expect(read("Mark Raasveldt and Hannes Mühleisen. 2017. Don’t Hold My Data Hostage: A Case for Client Protocol Redesign. Proc. VLDB Endow. 10, 10 (2017), 1022–1033.") == ["Don’t Hold My Data Hostage: A Case for Client Protocol Redesign", "Raasveldt and Mühleisen", "2017"])
    #expect(read("G. P. Copeland and S. Khoshafian. A Decomposition Storage Model. In Proc. SIGMOD, 1985.") == ["A Decomposition Storage Model", "Copeland and Khoshafian", "1985"])
    #expect(read("T. Kraska, A. Beutel, and E. H. Chi. The case for learned index structures. In SIGMOD, Houston, TX, USA, June 10-15, 2018, pages 489–504.") == ["The case for learned index structures", "Kraska et al.", "2018"])
    #expect(read("L. Zhou, A. Jain, and J. Zou, “Benchmark of dnn model search at deployment time,” in SSDBM, 2022.") == ["Benchmark of dnn model search at deployment time", "Zhou et al.", "2022"])
    #expect(read("Katrinis K, Syrivelis D, et al. (2016) Rack-scale disaggregated cloud data centers: The dredbox project vision. In: DATE") == ["Rack-scale disaggregated cloud data centers: The dredbox project vision", "Katrinis et al.", "2016"])
    #expect(read("Apache Software Foundation. 2025. Apache Parquet Java. https://github.com/apache/parquet-java") == ["Apache Parquet Java", "Apache Software Foundation", "2025"])
}

@Test func yourPapersAreRecognisedInReferences() {
    func details(_ title: String, doi: String = "") -> Details { var d = Details(); (d.title, d.doi) = (title, doi); return d }
    let papers = CitedPapers([("cracking", details("Database Cracking")), ("stochastic", details("Stochastic Database Cracking: Towards Robust Adaptive Indexing in Main-Memory Column-Stores")), ("learned", details("Learned Indexes", doi: "10.1145/3654954"))])
    #expect(papers.paper(in: "S. Idreos, M. Kersten, and S. Manegold. Database cracking. In CIDR, 2007.") == "cracking")
    #expect(papers.paper(in: "F. Halim et al. Stochastic database cracking: Towards robust adaptive indexing in main-memory column stores. PVLDB, 2012.") == "stochastic")
    // Others that have it in their title aren't it.
    #expect(papers.paper(in: "F. Halim. Self-driving database cracking. 2020.") == nil)
    #expect(papers.paper(in: "F. Halim. Database cracking revisited. 2020.") == nil)
    #expect(papers.paper(in: "J. Doe. Something else. https://doi.org/10.1145/3654954") == "learned")
    #expect(papers.paper(like: details("Another title", doi: "10.1145/3654954")) == "learned" && papers.paper(like: details("DATABASE CRACKING")) == "cracking")
}

@Test func theIndexKnowsWhoCitesWhom() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "a.pdf")
    #expect(pdf([[(60, 700, "References"), (60, 680, "[1] S. Idreos. Database Cracking. In CIDR, 2007."), (60, 660, "[2] J. Doe. Second paper. 2008."), (60, 640, "[3] J. Doe. Third paper. 2009.")]]).write(to: file))
    let index = try TextIndex(path: folder.appending(path: "text.db").path)
    try await index.add("a.pdf", at: file)
    #expect(try await index.references(in: "a.pdf").map(\.number) == [1, 2, 3])
    var cited = Details()
    cited.title = "Database Cracking"
    #expect(try await index.files(citing: cited) == ["a.pdf"])
    cited.title = "Third paper of someone"
    #expect(try await index.files(citing: cited).isEmpty)
}

extension Finding {
    @Test func referencesLeadToPapers() async throws {
        let found = try #require(await Lookup().paper(cited: "Marcin Zukowski, Sándor Héman, Niels Nes, and Peter A. Boncz. 2006. Super-Scalar RAM-CPU Cache Compression. In ICDE. 59."))
        #expect(found.details.title.lowercased() == "super-scalar ram-cpu cache compression" && found.details.year == "2006")
        #expect(await Lookup().paper(cited: "J. Doe. 2020. A paper that nobody ever wrote about nothing in particular. In NOWHERE.") == nil)
    }
}

@Test func copiesHaveTheHighlights() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let (file, copy) = (folder.appending(path: "a.pdf"), folder.appending(path: "b.pdf"))
    #expect(pdf([[(60, 700, "The first page")], [(60, 700, "The second page has something good on it"), (60, 680, "and goes on here")]]).write(to: file))
    let before = try Data(contentsOf: file)
    func mark(_ page: Int, _ comment: String) -> Highlight {
        Highlight(Rec(kind: .highlight, id: "h\(page)", fields: Highlight.fields(paper: "p", file: "f", page: page, rects: [CGRect(x: 60, y: 698, width: 150, height: 10), CGRect(x: 60, y: 678, width: 60, height: 10)], start: 0, ink: .blue, text: "", comment: comment, created: 1_700_000_000_000)))
    }
    #expect(try Annotated.append([mark(1, "Très bien (naïve) \\ 数据库"), mark(1, "")], to: file, at: copy), "without writing it all again")
    // The original is still in there, and is untouched itself.
    #expect(try Data(contentsOf: copy).prefix(before.count) == before && Data(contentsOf: file) == before)
    let page = try #require(PDFDocument(url: copy)?.page(at: 1)), notes = page.annotations.filter { $0.type == "Highlight" }
    #expect(page.string == PDFDocument(url: file)?.page(at: 1)?.string)
    #expect(notes.count == 2 && notes.first?.contents == "Très bien (naïve) \\ 数据库" && notes.first?.quadrilateralPoints?.count == 8)
    #expect(notes.first?.bounds.insetBy(dx: -1, dy: -1).contains(CGRect(x: 60, y: 678, width: 150, height: 30)) == true)
    // Marked again, and written over the first copy.
    try Annotated.write(copy, with: [mark(0, "One more")], to: copy)
    #expect(PDFDocument(url: copy).map { d in (0..<2).map { d.page(at: $0)!.annotations.count { $0.type == "Highlight" } } } == [1, 2])
    #expect(throws: (any Error).self) { try Data("Not a PDF".utf8).write(to: file); try Annotated.write(file, with: [mark(0, "")], to: folder.appending(path: "c.pdf")) }

    var d = Details()
    (d.title, d.authors, d.date) = ("MonetDB/X100: Hyper-Pipelining?", [Author("Boncz, Peter"), Author("Zukowski, Marcin")], "2005")
    #expect(Annotated.name(for: d) == "Boncz and Zukowski 2005 - MonetDB X100 Hyper-Pipelining.pdf" && Annotated.name(for: Details()) == "Paper.pdf")
}
