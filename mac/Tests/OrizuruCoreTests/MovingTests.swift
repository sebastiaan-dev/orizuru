import Foundation
import Testing
@testable import OrizuruCore

@MainActor @Suite struct MovingIn {
    private let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private var old: URL { root.appending(path: "Cairn") }
    private var new: URL { root.appending(path: "Orizuru") }

    /// A library with a paper, as the app left it before it got its new name. Not everything is merged into the database yet.
    private func library(at folder: URL, _ title: String) throws -> Library {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let library = try Library(database: Database(path: folder.appending(path: "library.db").path))
        var details = Details()
        details.title = title
        library.addPaper(details)
        return library
    }

    @Test func everythingMovesAlong() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        var before: Library? = try library(at: old, "Database Cracking")
        let papers = before?.papers
        try Data("x".utf8).write(to: old.appending(path: "openalex-key"))
        // Finder likes to leave something in empty folders.
        try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
        try Data().write(to: new.appending(path: ".DS_Store"))
        before = nil
        #expect(try Moving.library(from: old, to: new))
        #expect(!FileManager.default.fileExists(atPath: old.path) && FileManager.default.fileExists(atPath: new.appending(path: "openalex-key").path))
        #expect(try Library(database: Database(path: new.appending(path: "library.db").path)).papers == papers)
        #expect(try !Moving.library(from: old, to: new), "only once")
    }

    @Test func nothingIsReplaced() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try library(at: old, "An old one")
        _ = try library(at: new, "A new one")
        #expect(try !Moving.library(from: old, to: new))
        #expect(try Library(database: Database(path: new.appending(path: "library.db").path)).papers.values.map(\.title) == ["A new one"])
        #expect(FileManager.default.fileExists(atPath: old.appending(path: "library.db").path))
        // Something else that's called the same.
        try FileManager.default.removeItem(at: new)
        try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
        try Data().write(to: new.appending(path: "holiday.txt"))
        #expect(throws: LookupError.self) { try Moving.library(from: old, to: new) }
        #expect(FileManager.default.fileExists(atPath: old.appending(path: "library.db").path) && FileManager.default.fileExists(atPath: new.appending(path: "holiday.txt").path))
    }

    @Test func settingsMadeSinceWin() throws {
        let name = "orizuru-test-\(UUID().uuidString)", settings = try #require(UserDefaults(suiteName: name))
        defer { settings.removePersistentDomain(forName: name) }
        settings.set("light", forKey: "appearance")
        Moving.settings(["appearance": "dark", "order": "Year"], to: settings, existing: settings.persistentDomain(forName: name) ?? [:])
        #expect(settings.string(forKey: "appearance") == "light" && settings.string(forKey: "order") == "Year")
    }

    @Test func oldBackupsAreStillBackups() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let library = try library(at: old, "Database Cracking"), files = try FileStore(folder: old.appending(path: "files")), shelf = BackupShelf(folder: root.appending(path: "Backups"))
        try shelf.save(library.everything, files: files, on: Date(timeIntervalSince1970: 1_798_500_000))
        let made = try #require(shelf.copies.first).url
        #expect(made.lastPathComponent.hasPrefix("Orizuru 2026-12-") && made.pathExtension == "orizuru")
        // As one from before looks.
        let text = try String(contentsOf: made, encoding: .utf8).replacing("\"app\":\"orizuru\"", with: "\"app\":\"cairn\"")
        #expect(text.contains("cairn"))
        try text.write(to: shelf.folder.appending(path: "Cairn 2026-11-05.cairn"), atomically: true, encoding: .utf8)
        #expect(shelf.copies.map(\.url.pathExtension) == ["orizuru", "cairn"])
        #expect(try BackupShelf.read(shelf.copies[1].url, files: files).count == 1)
    }
}
