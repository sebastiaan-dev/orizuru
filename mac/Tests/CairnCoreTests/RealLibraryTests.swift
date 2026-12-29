import Foundation
import PDFKit
import Testing
@testable import CairnCore

/// Checks against the Zotero library on this Mac, when asked to: `CAIRN_ZOTERO=~/Zotero ./test.sh --filter RealLibrary`.
/// Reads it, and never writes to it. `CAIRN_LOOKUP=20` also looks up that many of its PDFs online, without any hints.
private let real = ProcessInfo.processInfo.environment["CAIRN_ZOTERO"].map { URL(filePath: $0) }
private let lookups = ProcessInfo.processInfo.environment["CAIRN_LOOKUP"].flatMap(Int.init) ?? 0

private let finds = ProcessInfo.processInfo.environment["CAIRN_FIND"].flatMap(Int.init) ?? 0

@MainActor @Suite(.enabled(if: real != nil), .serialized) struct RealLibrary {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    @Test func importsOnceAndCanBeSearched() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let files = try FileStore(folder: root)
        let clock = ContinuousClock()
        var result = Zotero.Result()
        print("import", try clock.measure { result = try Zotero.read(real!, files: files) })
        print("papers \(result.papers), files \(result.files), highlights \(result.highlights), missing \(result.missing), skipped \(result.skipped)")
        let library = try Library(database: Database(path: ":memory:"))
        library.change(result.records)
        #expect(library.papers.count == result.papers && library.highlights.count == result.highlights)
        let revision = library.revision
        library.change(try Zotero.read(real!, files: files).records)
        #expect(library.revision == revision, "importing again changes nothing")

        let index = try TextIndex(path: root.appending(path: "text.db").path)
        let names = library.papers.values.flatMap(\.files).map(\.name)
        let took = try await clock.measure { for name in names { try await index.add(name, at: files.url(name)!) } }
        print("indexed \(names.count) in", took)
        #expect(try await index.missing(from: names).isEmpty)
        for query in ["morsel driven parallelism", "hash join", "bloom filt"] {
            var hits: [TextIndex.Hit] = []
            let took = try await clock.measure { hits = try await index.search(query) }
            print(query, hits.count, took, hits.first?.snippet ?? "-")
        }
    }

    @Test(.enabled(if: lookups > 0)) func recognisesPDFs() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let files = try FileStore(folder: root)
        let papers = try Zotero.read(real!, files: files).records.filter { $0.kind == .paper }.map(Paper.init).filter { $0.pdf != nil && !$0.authors.isEmpty }.sorted { $0.id < $1.id }
        var (right, wrong, unknown) = (0, 0, 0)
        for paper in papers.prefix(lookups) {
            let found = try await Identify.paper(files.url(paper.pdf!.name)!, with: Lookup())
            if let found, found.details.title.letters.prefix(30) == paper.title.letters.prefix(30) || (!paper.doi.isEmpty && found.details.doi.lowercased() == paper.doi.lowercased()) { right += 1 }
            // Zotero can have it wrong too. What's printed on the page decides.
            else if let found, Identify.clues(files.url(paper.pdf!.name)!)?.text.letters.contains(found.details.title.letters) == true { right += 1; print("MISFILED  \(paper.title)\n    is \(found.details.title)") }
            else if let found { wrong += 1; print("WRONG  \(paper.title)\n    -> \(found.details.title) \(found.details.doi)") }
            else { unknown += 1; print("UNKNOWN  \(paper.title)  clues: \(Identify.clues(files.url(paper.pdf!.name)!).map { "\($0.dois.prefix(3)) \($0.title.prefix(90))" } ?? "none")") }
        }
        print("recognised \(right), wrong \(wrong), unknown \(unknown)")
        #expect(wrong == 0)
    }

    /// Pretends the papers have no PDF and looks for one: `CAIRN_FIND=3` tries every third paper.
    @Test(.enabled(if: finds > 0)) func findsPDFs() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let files = try FileStore(folder: root)
        let papers = try Zotero.read(real!, files: files).records.filter { $0.kind == .paper }.map(Paper.init).filter { $0.pdf != nil && !$0.authors.isEmpty }.sorted { $0.id < $1.id }
        var (found, missed, wrong, closed) = (0, 0, 0, 0)
        for (i, paper) in papers.enumerated() where i % finds == 0 {
            let start = Date.now
            let copy = await Lookup().openCopy(of: paper.details)
            if case .browser(let url) = copy { closed += 1; print("BROWSER  \(paper.title) | \(url)"); continue }
            guard case .file(let file) = copy else { missed += 1; print("MISSED  \(paper.title) | \(paper.venue) \(paper.year) | \(paper.doi)"); continue }
            defer { try? FileManager.default.removeItem(at: file) }
            // Another edition is fine, another paper isn't.
            let same = Identify.clues(file)?.text.letters.contains(paper.title.letters.prefix(36)) == true
            if same { found += 1 } else { wrong += 1; print("CHECK  \(paper.title) -> \(Identify.clues(file)?.title.prefix(100) ?? "")") }
            print(String(format: "  %.1f s", Date.now.timeIntervalSince(start)), paper.key, paper.title.prefix(60))
        }
        print("pdfs: found \(found), to check \(wrong), only in a browser \(closed), missed \(missed)")
    }

    /// Compares each PDF's references with the highest number it cites.
    @Test func readsReferences() async throws {
        let folder = real!.appending(path: "storage")
        let pdfs = (FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "pdf" }.sorted { $0.path < $1.path }
        var (complete, partly, none, entries) = (0, 0, 0, 0)
        let clock = ContinuousClock(), start = clock.now
        for url in pdfs {
            guard let document = PDFDocument(url: url) else { continue }
            let list = Bibliography(document)
            entries += list.entries.count
            let first = list.entries.first?.page ?? document.pageCount - 1
            var cited = 0
            for i in 0...max(0, first) { for match in (document.page(at: i)?.string ?? "").matches(of: /\[(?:\d{1,3}\s*[,–-]\s*)*(\d{1,3})\]/) { if let n = Int(match.1), n < 250 { cited = max(cited, n) } } }
            let name = url.lastPathComponent.prefix(60)
            let longest = list.entries.map(\.text.count).max() ?? 0
            if list.entries.isEmpty { none += 1; print("NONE  cites to \(cited)  \(name)") }
            else if list.entries.count >= cited, longest < 900 { complete += 1 } else { partly += 1; print("PARTLY  \(list.entries.count) of \(cited), longest \(longest)  \(name)") }
        }
        print("references: complete \(complete), partly \(partly), none \(none), entries \(entries), took \(clock.now - start)")
    }
}
