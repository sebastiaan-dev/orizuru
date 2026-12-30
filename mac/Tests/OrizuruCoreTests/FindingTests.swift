import Foundation
import Testing
@testable import OrizuruCore

/// Asks the real services: `ORIZURU_ONLINE=1 ./test.sh --filter Finding`.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["ORIZURU_ONLINE"] != nil), .serialized) struct Finding {
    /// From CIDR, which doesn't give out DOIs. Free copies are at cidrdb.org, CWI and Brown.
    @Test func findsPapersWithoutADOI() async throws {
        var d = Details()
        (d.title, d.date, d.url) = ("MonetDB/X100: Hyper-Pipelining Query Execution", "2005", "https://ir.cwi.nl/pub/16497")
        d.authors = [Author("Boncz, Peter"), Author("Zukowski, Marcin"), Author("Nes, Niels")]
        let file = try #require(await Lookup().openCopy(of: d).file)
        #expect(Identify.clues(file)?.text.contains("Hyper-Pipelining") == true)
        // Nor does it take knowing where to look.
        d.url = ""
        #expect(await Lookup().openCopy(of: d).file != nil)
    }
}

@Test func linksAreFoundByTitle() {
    let base = URL(string: "https://www.cidrdb.org/cidr2005/program.html")!
    let program = """
        <a href="papers/P18.pdf">A Different Paper</a> <TD><STRONG><a href="papers/P19.pdf">MonetDB/X100: Hyper-Pipelining Query
            Execution</a><BR> <a href="slides.html">MonetDB/X100: Hyper-Pipelining Query Execution</a>
        """
    #expect(PageLinks.titled("MonetDB/X100: Hyper-Pipelining Query Execution", in: program, at: base) == [URL(string: "https://www.cidrdb.org/cidr2005/papers/P19.pdf")!])
    #expect(PageLinks.titled("MonetDB", in: program, at: base).isEmpty)
    let volume = #"[{"issue":0,"title":"What's \"New\"?","authors":"A","pdf":"https://vldb.org/pvldb/vol1/1.pdf"},{"title":"Hermes: Off-the-Shelf \u0026 Real-Time","authors":"B","start_page":3,"pdf":"https://vldb.org/pvldb/vol1/2.pdf"}]"#
    #expect(PageLinks.titled("Hermes: Off-the-Shelf & Real-Time", in: volume, at: base) == [URL(string: "https://vldb.org/pvldb/vol1/2.pdf")!])
    #expect(PageLinks.titled("What's \"New\"?", in: volume, at: base) == [URL(string: "https://vldb.org/pvldb/vol1/1.pdf")!])
    let landing = #"<a href="/terms.pdf">Terms</a> <a class="b" href="/pub/16497/16497B.pdf?x=1&amp;y=2"><i></i> Download</a>"#
    #expect(PageLinks.pdfs(in: landing, at: URL(string: "https://ir.cwi.nl/pub/16497")!).first == URL(string: "https://ir.cwi.nl/pub/16497/16497B.pdf?x=1&y=2")!)
}

extension Finding {
    @Test func linksPeopleFindAreUnderstood() async throws {
        var d = Details()
        d.title = "MonetDB/X100: Hyper-Pipelining Query Execution"
        for link in ["https://www.cidrdb.org/cidr2005/papers/P19.pdf", "http://cs.brown.edu/courses/cs227/archives/2008/Papers/ColumnStores/MonetDB.pdf", "https://ir.cwi.nl/pub/16497/"] {
            #expect(await Lookup().copy(at: URL(string: link)!, of: d).file != nil, "\(link)")
        }
        // Pasted as a new paper, the PDF itself has to say what it is.
        let found = try #require(try await Lookup().find(Reference("https://www.cidrdb.org/cidr2005/papers/P19.pdf")!).first)
        #expect(found.details.title == d.title && found.details.year == "2005" && found.pdf?.isFileURL == true)
        #expect(found.details.authors.contains { $0.family == "Boncz" })
    }
}

private extension Copy {
    var file: URL? { if case .file(let url) = self { url } else { nil } }
}

extension Finding {
    /// ACM turns most apps away. Then it has to say where the PDF is, not that there is none.
    @Test func closedDoorsAreRemembered() async {
        var d = Details()
        (d.title, d.date, d.doi) = ("Boosting data filtering on columnar encoding with SIMD", "2018", "10.1145/3211922.3211932")
        #expect(await Lookup().openCopy(of: d) != .nowhere)
        #expect(await Lookup().copy(at: URL(string: "https://example.com/")!, of: d) == .nowhere)
    }
}
