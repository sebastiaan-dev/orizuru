import Foundation
import Testing
@testable import OrizuruCore

/// A small library with everything the import handles: nested collections, a trashed paper, a loose PDF and note,
/// a group library, an underline and a drawing.
private func makeZotero(at root: URL) throws -> URL {
    let folder = root.appending(path: "Zotero")
    for (key, name) in [("PDFA", "Leis 2015.pdf"), ("PDFB", "loose.pdf")] {
        try FileManager.default.createDirectory(at: folder.appending(path: "storage/\(key)"), withIntermediateDirectories: true)
        try Data("%PDF \(key)".utf8).write(to: folder.appending(path: "storage/\(key)/\(name)"))
    }
    let db = try Connection(path: folder.appending(path: "zotero.sqlite").path)
    for sql in """
        CREATE TABLE libraries (libraryID INTEGER PRIMARY KEY, type TEXT)
        INSERT INTO libraries VALUES (1, 'user'), (2, 'group')
        CREATE TABLE itemTypes (itemTypeID INTEGER PRIMARY KEY, typeName TEXT)
        INSERT INTO itemTypes VALUES (1, 'annotation'), (3, 'attachment'), (11, 'conferencePaper'), (22, 'journalArticle'), (28, 'note')
        CREATE TABLE items (itemID INTEGER PRIMARY KEY, itemTypeID INT, dateAdded TEXT, libraryID INT, key TEXT)
        INSERT INTO items VALUES (1, 22, '2026-11-09 12:57:34', 1, 'AAAA'), (2, 3, '2026-11-09 12:57:34', 1, 'PDFA'), (3, 3, '2026-11-10 12:00:00', 1, 'PDFB'), (4, 28, '2026-11-09 12:57:34', 1, 'NOTA'), (5, 28, '2026-11-09 12:57:34', 1, 'NOTB'), (6, 11, '2026-11-09 12:57:34', 1, 'GONE'), (7, 22, '2026-11-09 12:57:34', 2, 'GRUP'), (8, 1, '2026-11-09 12:57:34', 1, 'UNDR'), (9, 1, '2026-11-09 12:57:34', 1, 'DRAW'), (10, 3, '2026-11-09 12:57:34', 1, 'LOST')
        CREATE TABLE deletedItems (itemID INTEGER PRIMARY KEY)
        INSERT INTO deletedItems VALUES (6)
        CREATE TABLE fields (fieldID INTEGER PRIMARY KEY, fieldName TEXT)
        INSERT INTO fields VALUES (1, 'title'), (6, 'date'), (16, 'extra'), (38, 'publicationTitle')
        CREATE TABLE itemDataValues (valueID INTEGER PRIMARY KEY, value TEXT)
        INSERT INTO itemDataValues VALUES (1, 'How <i>Good</i> Are Query Optimizers, Really?'), (2, '2015-11-00 11/2015'), (3, 'Citation Key: leisGood' || char(10) || 'arXiv:1501.01234 [cs.DB]'), (4, 'PVLDB'), (5, 'Gone'), (6, 'Someone else''s')
        CREATE TABLE itemData (itemID INT, fieldID INT, valueID INT)
        INSERT INTO itemData VALUES (1, 1, 1), (1, 6, 2), (1, 16, 3), (1, 38, 4), (6, 1, 5), (7, 1, 6)
        CREATE TABLE creators (creatorID INTEGER PRIMARY KEY, firstName TEXT, lastName TEXT, fieldMode INT)
        INSERT INTO creators VALUES (1, 'Viktor', 'Leis', 0), (2, '', 'The DuckDB Team', 1)
        CREATE TABLE creatorTypes (creatorTypeID INTEGER PRIMARY KEY, creatorType TEXT)
        INSERT INTO creatorTypes VALUES (8, 'author')
        CREATE TABLE itemCreators (itemID INT, creatorID INT, creatorTypeID INT, orderIndex INT)
        INSERT INTO itemCreators VALUES (1, 2, 8, 1), (1, 1, 8, 0)
        CREATE TABLE tags (tagID INTEGER PRIMARY KEY, name TEXT)
        INSERT INTO tags VALUES (1, 'Computer Science - Databases')
        CREATE TABLE itemTags (itemID INT, tagID INT)
        INSERT INTO itemTags VALUES (1, 1)
        CREATE TABLE itemAttachments (itemID INTEGER PRIMARY KEY, parentItemID INT, linkMode INT, path TEXT)
        INSERT INTO itemAttachments VALUES (2, 1, 0, 'storage:Leis 2015.pdf'), (3, NULL, 0, 'storage:loose.pdf'), (10, 1, 0, 'storage:not here.pdf')
        CREATE TABLE itemNotes (itemID INTEGER PRIMARY KEY, parentItemID INT, note TEXT)
        INSERT INTO itemNotes VALUES (4, 1, '<div><p>Read <b>this</b></p></div>'), (5, NULL, '<p>On its own</p>')
        CREATE TABLE itemAnnotations (itemID INTEGER PRIMARY KEY, parentItemID INT, type INT, text TEXT, comment TEXT, color TEXT, sortIndex TEXT, position TEXT)
        INSERT INTO itemAnnotations VALUES (8, 2, 5, 'cardinality', 'why?', '#5fb236', '00002|000525|00248', '{"pageIndex":2,"rects":[[10,20,110,30]]}'), (9, 2, 4, '', '', '#5fb236', '00002|000000|00000', '{"pageIndex":2,"paths":[]}')
        CREATE TABLE collections (collectionID INTEGER PRIMARY KEY, collectionName TEXT, parentCollectionID INT, libraryID INT, key TEXT)
        INSERT INTO collections VALUES (1, 'Databases', NULL, 1, 'COLA'), (2, 'Optimizers', 1, 1, 'COLB'), (3, 'Theirs', NULL, 2, 'COLC')
        CREATE TABLE collectionItems (collectionID INT, itemID INT)
        INSERT INTO collectionItems VALUES (2, 1), (1, 3)
        """.split(separator: "\n") { _ = try db.query(String(sql)) { _ in } }
    return folder
}

@MainActor @Test func everythingInZoteroComesAlong() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = try makeZotero(at: root)
    let files = try FileStore(folder: root.appending(path: "files"))
    let result = try Zotero.read(folder, files: files)
    #expect(result.papers == 2 && result.files == 2 && result.highlights == 1)
    #expect(result.missing == 1 && result.skipped == 2, "a file that isn't there, a loose note and a drawing")

    let library = try Library(database: Database(path: ":memory:"))
    library.change(result.records)
    let paper = try #require(library.papers["zotero-1-aaaa"])
    #expect(paper.title == "How Good Are Query Optimizers, Really?" && paper.date == "2015-11" && paper.venue == "PVLDB")
    #expect(paper.authors == [Author(family: "Leis", given: "Viktor"), Author(family: "The DuckDB Team")])
    #expect(paper.key == "leisGood" && paper.arxiv == "1501.01234" && paper.note == "Read **this**")
    #expect(paper.tags == ["Computer Science - Databases"] && files.url(paper.files[0].name) != nil)
    let loose = try #require(library.papers["zotero-1-pdfb"])
    #expect(loose.title == "loose" && loose.pdf != nil && loose.collections == ["zotero-1-cola"])

    #expect(Set(library.collections.values.map(\.name)) == ["Databases", "Optimizers"])
    #expect(library.collections["zotero-1-colb"]?.parent == "zotero-1-cola" && paper.collections == ["zotero-1-colb"])
    let mark = try #require(library.highlights(of: paper.id).first)
    #expect(mark.page == 2 && mark.start == 525 && mark.ink == .green && mark.comment == "why?" && mark.rects == [CGRect(x: 10, y: 20, width: 100, height: 10)])
}

@Test func snippetsStartNearTheMatch() {
    #expect(TextIndex.trim("…one two three four five six ‹bloom› ‹filter› end") == "…three four five six ‹bloom› ‹filter› end")
    #expect(TextIndex.trim("‹bloom› end") == "‹bloom› end")
}
