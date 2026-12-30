import AppKit
import OrizuruCore

/// The button in your browser hands over the page you're on, and fetches the PDF where only a browser gets in.
extension AppModel {
    /// What the button asks for.
    private struct Ask: Decodable, Sendable {
        enum Want: String, Decodable { case page, part, pdf, look, collect, show }
        var id: Int
        var want: Want
        var url: URL?
        var html, data, paper, collection: String?
        var sure, on: Bool?
    }

    /// Everything its panel shows, sent back after each step.
    private struct Answer: Encodable, Sendable {
        struct Shown: Encodable { var id, title, byline: String; var hasPDF, isPage: Bool }
        struct Shelf: Encodable { var id, name: String; var depth: Int; var on: Bool }
        enum Outcome: String, Encodable { case added, known, unsure, other, done }
        var id = 0
        var outcome = Outcome.done
        var paper: Shown?
        var collections: [Shelf] = []
        /// Where the browser can try to get the PDF.
        var copies: [Lookup.Candidate] = []
        /// A site that has the PDF for people only.
        var closed: String?
        var problem: String?
    }

    func listenToBrowsers() {
        do { try Wire.listen(at: Wire.address(in: .orizuru)) { wire in Self.serve(wire) { await self.answer($0, $1) } } } catch { NSLog("The browser button can't reach Orizuru: %@", "\(error)") }
        // Orizuru may have moved since. A copy that's being tried out leaves the browsers alone.
        guard ProcessInfo.processInfo.environment["ORIZURU_DATA"] == nil, FileManager.default.fileExists(atPath: Self.bridge.path) else { return }
        for browser in Browser.all where browser.isConnected() { try? browser.connect(to: Self.bridge) }
    }

    static var bridge: URL { Bundle.main.bundleURL.appending(path: "Contents/MacOS/orizuru-bridge") }

    private nonisolated static func serve(_ wire: Wire, _ answer: @escaping @Sendable (Ask, URL?) async -> Answer) {
        // PDFs come in parts, because browsers limit how long a message can be.
        var draft: URL?
        defer { if let draft { try? FileManager.default.removeItem(at: draft) } }
        while let message = wire.next() {
            guard let ask = try? JSONDecoder().decode(Ask.self, from: message) else { continue }
            if ask.want == .part {
                let file = draft ?? FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).pdf")
                if draft == nil { FileManager.default.createFile(atPath: file.path, contents: nil) }
                draft = file
                guard let data = ask.data.flatMap({ Data(base64Encoded: $0) }), let handle = try? FileHandle(forWritingTo: file) else { continue }
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
                continue
            }
            let file = ask.want == .pdf ? draft : nil
            if file != nil { draft = nil }
            // One at a time would make collections wait for a slow search.
            Task {
                defer { if let file { try? FileManager.default.removeItem(at: file) } }
                var reply = await answer(ask, file)
                reply.id = ask.id
                if let data = try? JSONEncoder().encode(reply) { wire.send(data) }
            }
        }
    }

    private func answer(_ ask: Ask, _ file: URL?) async -> Answer {
        do {
            switch ask.want {
            case .page: return try await keep(ask)
            case .pdf: return try await keep(file, ask)
            case .look:
                guard let id = ask.paper else { break }
                await fetchPDF(id)?.value
                var answer = shown(id)
                if case .browser(let url) = unavailable[id] { answer.closed = url.site }
                return answer
            case .collect:
                guard let id = ask.paper, let collection = ask.collection, library.collections[collection] != nil else { break }
                setCollection(collection, [id], ask.on ?? true)
                return shown(id)
            case .show:
                guard let id = ask.paper, library.papers[id] != nil else { break }
                (overlay, place) = (nil, .paper(id))
                NSApp.windows.first { $0.isMiniaturized }?.deminiaturize(nil)
                // macOS only lets an app come forward by itself when it's opened.
                _ = try? await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: .init())
                return shown(id)
            case .part: break
            }
            return Answer(problem: "Orizuru didn't understand the button. Are both up to date?")
        } catch { return Answer(problem: error.localizedDescription) }
    }

    private func keep(_ ask: Ask) async throws -> Answer {
        guard let url = ask.url else { throw LookupError("That page has no address.") }
        let html = ask.html ?? ""
        let page = await Task.detached { WebPage(url: url, html: html) }.value
        guard let found = await lookup.paper(on: page) else {
            // Only asks about pages that weren't saved before.
            guard ask.sure == true || library.twin(of: page.details)?.type == .web else { return Answer(outcome: .unsure) }
            guard !page.details.title.isEmpty else { throw LookupError("There's nothing on that page to cite.") }
            return keep(page.details)
        }
        var answer = keep(found.details)
        if answer.paper?.hasPDF == false { answer.copies = await Task.detached { [lookup] in lookup.copies(on: page, of: found.details) }.value }
        return answer
    }

    private func keep(_ file: URL?, _ ask: Ask) async throws -> Answer {
        guard let file, let url = ask.url else { throw LookupError("The PDF didn't come through.") }
        guard let id = ask.paper else { return keep(try await lookup.paper(in: file, from: url), try files.add(file)) }
        guard let details = library.papers[id]?.details else { throw LookupError("That paper isn't in Orizuru anymore.") }
        // The page's own PDF is believed. Any other link has to lead to the right paper.
        if ask.sure != true, await !Lookup.isPaper(file, details, sure: false) { return Answer(outcome: .other) }
        return keep(details, try files.add(file))
    }

    /// Adds the paper, or the PDF to the one that was here already.
    private func keep(_ details: Details, _ file: String? = nil) -> Answer {
        let attached = { (paper: Paper) in Paper.File(name: file ?? "", title: "\(paper.key).pdf") }
        if let twin = library.twin(of: details) {
            if file != nil, twin.pdf == nil {
                act("Add PDF", say: "PDF added") { attach([attached(twin)], to: twin) }
                unavailable[twin.id] = nil
            }
            return shown(twin.id, .known)
        }
        var id = ""
        act("Add Paper", say: "Added from your browser") {
            id = library.addPaper(details, collection: currentCollection)
            if file != nil, let paper = library.papers[id] { attach([attached(paper)], to: paper) }
        }
        return shown(id, .added)
    }

    private func shown(_ id: String, _ outcome: Answer.Outcome = .done) -> Answer {
        guard let paper = library.papers[id] else { return Answer(problem: "That paper isn't in Orizuru anymore.") }
        return Answer(
            outcome: outcome,
            paper: .init(id: id, title: paper.title, byline: [paper.details.byline, paper.year].filter { !$0.isEmpty }.joined(separator: ", "), hasPDF: paper.pdf != nil, isPage: paper.type == .web),
            collections: outline().map { .init(id: $0.collection.id, name: $0.collection.name, depth: $0.depth, on: paper.collections.contains($0.collection.id)) }
        )
    }
}
