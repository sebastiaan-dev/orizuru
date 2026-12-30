import Foundation
import TestPapers
import Testing
@testable import OrizuruCore

/// Orizuru as someone would use it, with an empty library and nobody else's computers to ask.
final class App {
    struct Element: Decodable { var window: Int; var role, label: String; var value: String?; var enabled: Bool; var x, y, width, height: Double }
    private struct Order: Encodable { var act: String; var text: String?; var number: Int?; var x, y, toX, toY: Double? }
    private struct Reply: Decodable { var problem, text: String?; var elements: [Element]? }
    struct Lost: Error, CustomStringConvertible { var description: String }

    static let bundle = ProcessInfo.processInfo.environment["ORIZURU_UI"].map { URL(filePath: $0) }
    let folder: URL
    private let wire: Wire

    /// Runs `work` in a new Orizuru. If it fails, a picture of the window ends up in build/ui.
    static func use(_ name: String = #function, _ work: (App) async throws -> Void) async throws {
        let app = try await App()
        var failure: (any Error)?
        do { try await work(app) } catch { failure = error }
        if failure != nil { app.keepPicture(name) }
        _ = try? app.ask(Order(act: "quit"))
        try? await Task.sleep(for: .milliseconds(300))
        try? FileManager.default.removeItem(at: app.folder)
        if let failure { throw failure }
    }

    private init() async throws {
        // Short, because a socket's path can't be long.
        folder = URL(filePath: "/tmp/orizuru-ui-\(UUID().uuidString.prefix(6))")
        let answers = folder.appending(path: "answers"), socket = folder.appending(path: "remote.sock").path
        try FileManager.default.createDirectory(at: answers, withIntermediateDirectories: true)
        try Self.answer(in: answers)
        let open = Process()
        open.executableURL = URL(filePath: "/usr/bin/open")
        open.arguments = ["-g", "-n", try #require(Self.bundle).path] + ["ORIZURU_DATA=\(folder.appending(path: "data").path)", "ORIZURU_REMOTE=\(socket)", "ORIZURU_ANSWERS=\(answers.path)"].flatMap { ["--env", $0] }
            // The same everywhere, whatever this Mac is set to.
            + ["--args", "-AppleLocale", "en_US", "-AppleLanguages", "(en)", "-appearance", "light"]
        try open.run()
        open.waitUntilExit()
        var found: Int32?
        for _ in 0..<300 where found == nil {
            try await Task.sleep(for: .milliseconds(100))
            found = Wire.connect(to: socket)
        }
        guard let found else { throw Lost(description: "Orizuru didn't start.") }
        wire = Wire(socket: found)
        // On GitHub nobody is using the machine, so there it can really be in front.
        if ProcessInfo.processInfo.environment["CI"] != nil { try order(Order(act: "front")) }
        try order(Order(act: "size", x: 1180, y: 740))
    }

    private func ask(_ order: Order) throws -> Reply {
        wire.send(try JSONEncoder().encode(order))
        guard let answer = wire.next() else { throw Lost(description: "Orizuru quit, or crashed, during “\(order.act)”.") }
        return try JSONDecoder().decode(Reply.self, from: answer)
    }

    @discardableResult private func order(_ order: Order) throws -> Reply {
        let reply = try ask(order)
        if let problem = reply.problem { throw Lost(description: problem) }
        return reply
    }

    // MARK: Looking

    var elements: [Element] { get throws { try order(Order(act: "look")).elements ?? [] } }

    /// Waits until something says `text`: exactly that if possible, else as a part of it.
    @discardableResult func see(_ text: String, _ role: String? = nil, within seconds: Double = 10, _ place: SourceLocation = #_sourceLocation) async throws -> Element {
        let end = Date.now + seconds
        repeat {
            let all = try elements.filter { ($0.width > 0 && $0.height > 0) && (role == nil || $0.role == role) }
            let exact = all.filter { $0.label == text || $0.value == text }, part = all.filter { $0.label.contains(text) || $0.value?.contains(text) == true }
            // The smallest one is the thing itself, rather than what it's in.
            if let found = (exact.isEmpty ? part : exact).min(by: { $0.width * $0.height < $1.width * $1.height }) { return found }
            try await Task.sleep(for: .milliseconds(150))
        } while Date.now < end
        let there = (try? elements.map { $0.label.isEmpty ? $0.value ?? "" : $0.label }.filter { !$0.isEmpty }.joined(separator: " · ")) ?? ""
        Issue.record("“\(text)” didn't show up. There was: \(there.prefix(1500))", sourceLocation: place)
        throw Lost(description: "“\(text)” didn't show up.")
    }

    func gone(_ text: String, within seconds: Double = 10, _ place: SourceLocation = #_sourceLocation) async throws {
        let end = Date.now + seconds
        while try elements.contains(where: { $0.label.contains(text) || $0.value?.contains(text) == true }) {
            guard Date.now < end else { Issue.record("“\(text)” is still there.", sourceLocation: place); throw Lost(description: "“\(text)” is still there.") }
            try await Task.sleep(for: .milliseconds(150))
        }
    }

    // MARK: Doing

    /// Presses in the middle, or somewhere else from left (0) to right (1).
    func press(_ text: String, _ role: String? = nil, at across: Double = 0.5, _ place: SourceLocation = #_sourceLocation) async throws {
        var found = try await see(text, role, within: 10, place)
        // Things may still be moving into place, or fading out on top of it. No one is quick enough to notice.
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(300))
            let now = try await see(text, role, within: 10, place)
            if now.x == found.x, now.y == found.y { break }
            found = now
        }
        guard found.enabled || found.role != "Button" else { Issue.record("“\(text)” can't be pressed.", sourceLocation: place); throw Lost(description: "“\(text)” can't be pressed.") }
        try order(Order(act: "press", number: found.window, x: found.x + found.width * across, y: found.y + found.height / 2))
    }

    /// Types into the field with this label, once that has the keyboard.
    func type(_ text: String, in field: String, _ place: SourceLocation = #_sourceLocation) async throws {
        // A field that just appeared needs a moment before it has the keyboard.
        var focus = ""
        for _ in 0..<50 {
            focus = try order(Order(act: "focus")).text ?? ""
            if focus.contains(field) { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard focus.contains(field) else { Issue.record("“\(field)” doesn't have the keyboard, but \(focus) does.", sourceLocation: place); throw Lost(description: "“\(field)” doesn't have the keyboard.") }
        try await Task.sleep(for: .milliseconds(250))
        try order(Order(act: "type", text: text))
    }
    func key(_ name: String) async throws {
        try await Task.sleep(for: .milliseconds(150))
        try order(Order(act: "key", text: name))
    }
    func menu(_ item: String) throws { try order(Order(act: "menu", text: item)) }
    func bring(_ files: [URL]) throws { try order(Order(act: "bring", text: files.map(\.path).joined(separator: "\n"))) }
    func export(to folder: URL) throws { try order(Order(act: "export", text: folder.path)) }

    private func words(_ text: String, _ number: Int) async throws -> Element {
        try await Task.sleep(for: .milliseconds(300))
        return try #require(try order(Order(act: "words", text: text, number: number)).elements?.first)
    }
    /// Presses on some words in the open PDF.
    func press(words text: String, number: Int = 0) async throws {
        let box = try await words(text, number)
        try order(Order(act: "press", x: box.x + box.width / 2, y: box.y + box.height / 2))
    }
    /// Drags over some words in the open PDF.
    func select(words text: String) async throws {
        let box = try await words(text, 0)
        try order(Order(act: "press", x: box.x + 1, y: box.y + box.height / 2, toX: box.x + box.width - 1, toY: box.y + box.height / 2))
    }

    private func keepPicture(_ name: String) {
        guard let place = Self.bundle?.deletingLastPathComponent().appending(path: "ui") else { return }
        try? FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        _ = try? ask(Order(act: "picture", text: place.appending(path: name.filter { $0.isLetter } + ".png").path))
    }

    // MARK: The internet

    /// What the services say about papers nobody wrote. 10.5555 is set aside for examples.
    private static func answer(in folder: URL) throws {
        struct Answer: Encodable { var url: String; var status: Int?; var headers: [String: String]?; var body, file: String? }
        #expect(TestPaper.stones().write(to: folder.appending(path: "stones.pdf")) && TestPaper.rivers().write(to: folder.appending(path: "rivers.pdf")))
        let crossref = "https://api.crossref.org/works", scholar = "https://api.semanticscholar.org/graph/v1/paper", openAlex = "https://api.openalex.org/works"
        let stones = #"{"message":{"DOI":"10.5555/stones","type":"journal-article","title":["Balancing Stones in Changing Winds"],"author":[{"family":"Rockwell","given":"Ada"},{"family":"Pebble","given":"Ben"}],"issued":{"date-parts":[[2024,5]]},"container-title":["Journal of Trails"],"volume":"7","abstract":"Flat stones hold longest."}}"#
        let way = #"{"message":{"DOI":"10.5555/way","type":"proceedings-article","title":["Finding the Way with Piles of Rock"],"author":[{"family":"Boulder","given":"Clay"},{"family":"Gravel","given":"Dee"}],"issued":{"date-parts":[[2011]]},"container-title":["Trails"]}}"#
        let answers = [
            Answer(url: "\(crossref)/10.5555/stones", body: stones),
            Answer(url: "\(crossref)/10.5555/way", body: way),
            Answer(url: "\(openAlex)/doi:10.5555/stones", body: #"{"title":"Balancing Stones in Changing Winds","publication_year":2024,"locations":[{"pdf_url":"https://papers.example/stones.pdf","is_oa":true}]}"#),
            Answer(url: "https://papers.example/stones.pdf", file: "stones.pdf"),
            Answer(url: "\(scholar)/search/match?query=Finding", body: #"{"data":[{"title":"Finding the Way with Piles of Rock","year":2011,"externalIds":{"DOI":"10.5555/way"}}]}"#),
            Answer(url: "\(scholar)/search/match?query=How", body: #"{"data":[{"paperId":"r","title":"How Rivers Round the Stones They Carry","year":2014,"authors":[{"name":"Emil Flint"}],"venue":"Journal of Rivers"}]}"#),
            Answer(url: "\(scholar)/DOI:10.5555/stones?", body: #"{"citationCount":2}"#),
            Answer(url: "\(scholar)/DOI:10.5555/stones/citations", body: #"{"data":[{"citingPaper":{"title":"Why Every Trail Needs a Cairn","year":2025,"citationCount":3,"authors":[{"name":"Iris Moss"}]}}]}"#),
            // Asked about a paper everyone knows, to see whether a key works.
            Answer(url: "\(openAlex)/doi:10.14778", headers: ["x-ratelimit-limit": "10000", "x-ratelimit-remaining": "9870"], body: "{}"),
        ]
        try JSONEncoder().encode(answers).write(to: folder.appending(path: "answers.json"))
    }
}
