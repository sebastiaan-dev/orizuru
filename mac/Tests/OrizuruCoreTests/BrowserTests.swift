import CryptoKit
import Foundation
import Testing
@testable import OrizuruCore

@Test func messagesArriveWhole() async throws {
    let folder = URL(filePath: "/tmp/\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let path = Wire.address(in: folder)
    #expect(Wire.connect(to: path) == nil, "nobody is there yet")
    try Wire.listen(at: path) { wire in while let message = wire.next() { wire.send(message + Data("!".utf8)) } }
    // Only for you.
    #expect(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int == 0o600)
    let wire = Wire(socket: try #require(Wire.connect(to: path)))
    let pdf = Data((0..<5_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
    let answers = await Task.detached {
        // A big one while the other side is still answering must not get stuck.
        Thread.detachNewThread { for message in [Data("{}".utf8), pdf, Data()] { wire.send(message) } }
        return (0..<3).map { _ in wire.next() }
    }.value
    #expect(answers == [Data("{}!".utf8), pdf + Data("!".utf8), Data("!".utf8)])
    // Starting again takes over from an Orizuru that crashed.
    try Wire.listen(at: path) { $0.send(Data("new".utf8)) }
    #expect(Wire(socket: try #require(Wire.connect(to: path))).next() == Data("new".utf8))
    #expect(throws: POSIXError.self) { try Wire.listen(at: "/tmp/" + String(repeating: "long", count: 40)) { _ in } }
}

@Test func browsersOnlyLetTheButtonIn() throws {
    struct Manifest: Decodable { struct Settings: Decodable { struct Gecko: Decodable { var id: String }; var gecko: Gecko }; var key: String; var browser_specific_settings: Settings }
    struct Note: Decodable { var name, path, type: String; var allowed_extensions, allowed_origins: [String]? }
    let button = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../browser/manifest.json")
    let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: button))
    // Chrome makes the id from the key, in letters of its own.
    let hash = SHA256.hash(data: try #require(Data(base64Encoded: manifest.key))).prefix(16).flatMap { [$0 >> 4, $0 & 15] }.map { String(UnicodeScalar(97 + $0)) }.joined()

    let support = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: support) }
    func note(_ folder: String) throws -> Note { try JSONDecoder().decode(Note.self, from: Data(contentsOf: support.appending(path: "\(folder)/NativeMessagingHosts/app.orizuru.mac.json"))) }
    let (zen, chrome) = (Browser.all[0], try #require(Browser.all.first { $0.name == "Chrome" }))
    #expect(!zen.isConnected(in: support))
    for browser in [zen, chrome] { try browser.connect(to: URL(filePath: "/Applications/Orizuru.app/Contents/MacOS/orizuru-bridge"), in: support) }
    #expect(zen.isConnected(in: support) && chrome.isConnected(in: support))
    let (mozilla, google) = (try note("Mozilla"), try note("Google/Chrome"))
    #expect(mozilla.allowed_extensions == [manifest.browser_specific_settings.gecko.id] && mozilla.allowed_origins == nil)
    #expect(google.allowed_origins == ["chrome-extension://\(hash)/"] && google.allowed_extensions == nil)
    #expect(mozilla.path == "/Applications/Orizuru.app/Contents/MacOS/orizuru-bridge" && mozilla.type == "stdio")
    // Orizuru was moved.
    try zen.connect(to: URL(filePath: "/tmp/orizuru-bridge"), in: support)
    #expect(try note("Mozilla").path == "/tmp/orizuru-bridge")
}

@Test func pagesSayWhatTheyAre() async throws {
    let page = WebPage(url: URL(string: "https://journal.example/papers/7")!, html: """
        <head><title>Fast Joins - Example</title><meta name="citation_title" content="Fast Joins"><meta name="citation_author" content="Doe, Jane">
        <meta name="citation_publication_date" content="2023/04/01"><meta name="citation_pdf_url" content="/papers/7.pdf"></head>
        <a href="/cited.pdf">Slow Joins</a> <a href="/copy/7.pdf?a=1&amp;b=2">Fast Joins</a> <a href="/papers/7.pdf">PDF</a>
        """)
    // Without a DOI there's nothing to look up, so this works offline too.
    let found = try #require(await Lookup().paper(on: page))
    #expect(found.details.title == "Fast Joins" && found.details.date == "2023-04-01" && found.details.url == "https://journal.example/papers/7")
    // Its own PDF first, then links with its title. The others have to prove themselves.
    let copies = Lookup().copies(on: page, of: found.details)
    #expect(copies.map(\.url.absoluteString) == ["https://journal.example/papers/7.pdf", "https://journal.example/copy/7.pdf?a=1&b=2", "https://journal.example/cited.pdf"])
    #expect(copies.map(\.sure) == [true, false, false])
    // ACM's pages don't say where the PDF is.
    var acm = Details()
    acm.doi = "10.1145/3654954"
    #expect(Lookup().copies(on: WebPage(url: URL(string: "https://dl.acm.org/doi/10.1145/3654954")!), of: acm).first == .init(url: URL(string: "https://dl.acm.org/doi/pdf/10.1145/3654954")!, sure: true))
    #expect(WebPage(url: URL(string: "https://dl.acm.org/doi/pdf/10.1145/3654954")!).reference == .doi("10.1145/3654954"))
    // A page about something else isn't taken for a paper.
    #expect(await Lookup().paper(on: WebPage(url: URL(string: "https://example.com/blog")!, html: "<title>My blog</title><p>Nothing to cite</p>")) == nil)
}
