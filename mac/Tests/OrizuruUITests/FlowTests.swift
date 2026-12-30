import Foundation
import PDFKit
import TestPapers
import Testing

/// What people do with Orizuru, in the app itself: `mac/test.sh ui`.
@Suite(.serialized, .enabled(if: App.bundle != nil)) struct Flows {
    private let title = "Balancing Stones in Changing Winds"

    /// Adds the paper about stones by its DOI, and waits for its PDF.
    private func addStones(_ app: App) async throws {
        try await app.press("Add a paper", "Button")
        try await app.see("Paste a link or DOI, or type a title")
        try await app.type("10.5555/stones", in: "Paste a link")
        try await app.press("Rockwell and Pebble")
        try await app.see("Journal of Trails, 7, 2024")
        try await app.see("Read, R", "Button")
    }

    @Test func addingAPaper() async throws {
        try await App.use { app in
            try await addStones(app)
            for text in [title, "Ada Rockwell", "Flat stones hold longest.", "10.5555/stones", "rockwell2024balancing"] { try await app.see(text) }
            // Adding it again leads to the one that's there.
            try await app.press("All papers", "Button")
            try await app.press("Add", "Button")
            try await app.see("Paste a link or DOI, or type a title")
            try await app.type("https://doi.org/10.5555/stones", in: "Paste a link")
            try await app.press("In your library")
            try await app.see("Already in your library")
        }
    }

    @Test func writingNotes() async throws {
        try await App.use { app in
            try await addStones(app)
            try await app.press("What do you make of it?")
            try await app.type("Try this **at home**", in: "What do you make of it?")
            try await app.key("Escape")
            try await app.see("Try this at home")
            // Finished text can be picked up again.
            try await app.press("Try this at home")
            try await app.see("Try this **at home**")
            try await app.type("Soon. ", in: "What do you make of it?")
            try await app.key("Escape")
            try await app.see("Soon. ")
        }
    }

    @Test func highlighting() async throws {
        try await App.use { app in
            try await addStones(app)
            try await app.press("Read, R", "Button")
            try await app.see("Nothing marked yet")
            try await app.select(words: "flat stones hold longest")
            try await app.press("Highlight in green")
            try await app.gone("Nothing marked yet")
            try await app.see("flat stones hold longest")
            // A press on it brings up its own bar.
            try await app.press(words: "stones hold")
            try await app.press("Add a comment")
            try await app.type("Really?", in: "Add a comment")
            try await app.key("Escape")
            try await app.gone("Delete")
            try await app.see("Really?")

            let folder = app.folder.appending(path: "out")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try app.export(to: folder)
            try await app.see("Exported with 1 highlight")
            let copy = try #require(PDFDocument(url: folder.appending(path: "Rockwell and Pebble 2024 - \(title).pdf")))
            #expect(copy.page(at: 0)?.annotations.filter { $0.type == "Highlight" }.map(\.contents) == ["Really?"])
        }
    }

    @Test func followingACitation() async throws {
        try await App.use { app in
            try await addStones(app)
            try await app.press("Read, R", "Button")
            try await app.see("1 of 2")
            // This one is a link in the PDF.
            try await app.press(words: "[1]")
            try await app.see("Finding the Way with Piles of Rock")
            try await app.see("1 of 2")
            try await app.press("Add", "Button")
            try await app.see("In your library")
            try await app.press("Open", "Button")
            try await app.see("Boulder", within: 5)
            try await app.key("Escape")
            try await app.see("1 of 2")
            // And these are only numbers.
            try await app.press(words: "3]")
            try await app.see("Counting Pebbles by Moonlight")
            try await app.see("Search the web")
            try await app.key("Escape")
            try await app.gone("Search the web")
        }
    }

    @Test func whatCitesWhat() async throws {
        try await App.use { app in
            try await addStones(app)
            try await app.see("Cites 3")
            let file = app.folder.appending(path: "rivers.pdf")
            #expect(TestPaper.rivers().write(to: file))
            try app.bring([file])
            // Recognised by what's printed on it.
            try await app.see("Emil Flint")
            try await app.press("Cited by")
            try await app.press(title)
            try await app.see("Ada Rockwell")
            try await app.press("Cited by")
            try await app.see("Why Every Trail Needs a Cairn")
        }
    }

    @Test func mergingDuplicates() async throws {
        try await App.use { app in
            try await addStones(app)
            let file = app.folder.appending(path: "more.bib")
            try """
                @article{stones, title = {Balancing Stones in Changing Winds}, author = {Rockwell, Ada}, year = {2023}, keywords = {wind}}
                @article{other, title = {A Paper about Something Else}, author = {Moss, Iris}, year = {2020}}
                """.write(to: file, atomically: true, encoding: .utf8)
            try app.bring([file])
            try await app.see("Added 2 papers")
            try await app.press("All papers", "Button")
            try await app.press("1 duplicate")
            try await app.see("Its details are used")
            try await app.press("Merge", "Button")
            try await app.see("No duplicates")
            try await app.press("Undo", "Button")
            try await app.see("Its details are used")
            try await app.press("Keep both")
            try await app.see("No duplicates")
            try await app.press("All papers", "Button")
            try await app.gone("1 duplicate")
        }
    }

    @Test func searching() async throws {
        try await App.use { app in
            try await addStones(app)
            try await app.press("Search", "Button")
            try await app.see("Search or run a command")
            // Only the PDF says this.
            try await app.type("wide base matters", in: "Search or run a command")
            try await app.press("page says that a wide base matters", "Button")
            try await app.see("2 of 2")
        }
    }

    @Test func collections() async throws {
        try await App.use { app in
            try await app.press("New Collection", "Button")
            try await app.see("Create", "Button")
            try await app.type("Trails", in: "Name")
            try await app.key("Return")
            try await app.see("Nothing in here yet")
            try await addStones(app)
            try await app.press("Trails", "Button")
            try await app.see(title)
        }
    }

    @Test func aKeyForOpenAlex() async throws {
        try await App.use { app in
            try app.menu("Settings…")
            try await app.press("General", "Button")
            try await app.press("Paste your key")
            try await app.type("not-a-real-key-1234", in: "Paste your key")
            try await app.press("Use Key")
            try await app.see("It works. 987 of today's 1,000 searches are left.")
            try await app.see("1234")
            let file = app.folder.appending(path: "data/openalex-key")
            #expect(try String(contentsOf: file, encoding: .utf8) == "not-a-real-key-1234")
            try await app.press("Remove", "Button")
            try await app.see("Get a Key")
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }
    }

    @Test func menusAndUndo() async throws {
        try await App.use { app in
            try await addStones(app)
            try await app.press("Edit details", "Button")
            try await app.see("Look up again")
            try await app.key("Escape")
            try await app.gone("Look up again")
            try app.menu("Go to Highlights")
            try await app.see("Nothing marked yet")
            try app.menu("Undo Add Paper")
            try await app.see("Undone: Add Paper")
            try app.menu("Go to All Papers")
            try await app.see("No papers yet")
            try app.menu("Redo Add Paper")
            try await app.see(title)
        }
    }

    /// Every part of the sidebar reacts, also next to the painting on the first page.
    @Test func nothingCoversTheSidebar() async throws {
        try await App.use { app in
            try await app.see("Bring your papers.")
            for name in ["All papers", "Highlights", "Reading"] {
                try await app.press(name, "Button", at: 0.95)
                try await app.see(name, "StaticText")
            }
        }
    }
}
