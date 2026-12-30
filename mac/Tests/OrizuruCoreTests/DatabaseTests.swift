import Foundation
import Testing
@testable import OrizuruCore

@Test func recordsSurviveReopening() throws {
    let path = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).db").path
    defer { for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) } }
    let card = Rec(kind: .paper, id: "c1", fields: ["title": .string("食べる 'quoted' 🍞"), "position": .number(3), "deleted": .bool(false)], clocks: ["title": "1", "position": "1", "deleted": "1"])
    do {
        let db = try Database(path: path)
        try db.save([card], unsynced: true)
        db["cursor"] = "42"
    }
    let db = try Database(path: path)
    #expect(try db.records() == [card])
    #expect(db["cursor"] == "42")
    #expect(db["missing"] == nil)
}

@Test func editsMadeDuringAnUploadStayUnsynced() throws {
    let db = try Database(path: ":memory:")
    let sent = [Rec(kind: .paper, id: "a", fields: ["title": .string("1")], clocks: ["title": "1"]),
                Rec(kind: .paper, id: "b", fields: ["title": .string("1")], clocks: ["title": "1"])]
    try db.save(sent, unsynced: true)
    let edited = Rec(kind: .paper, id: "b", fields: ["title": .string("2")], clocks: ["title": "2"])
    try db.save([edited], unsynced: true)
    try db.confirm(sent)
    #expect(try db.unsynced(limit: 10) == [edited])
}
