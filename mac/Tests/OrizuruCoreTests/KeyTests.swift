import Foundation
import Testing
@testable import OrizuruCore

/// Answers in place of the internet.
private final class Stub: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var answer: (URLRequest) -> (Int, [String: String], String) = { _ in (404, [:], "") }
    nonisolated(unsafe) static var asked: [URLRequest] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        Self.asked.append(request)
        let (status, headers, body) = Self.answer(request)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized) struct Keys {
    private func lookup(_ key: String?, _ answer: @escaping (URLRequest) -> (Int, [String: String], String)) -> Lookup {
        (Stub.asked, Stub.answer) = ([], answer)
        Pauses.shared.resume(Lookup.openAlex)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Stub.self]
        return Lookup(configuration) { key }
    }
    private func key(_ request: URLRequest) -> String? { request.value(forHTTPHeaderField: "Authorization") }
    private let cracking = #"{"results":[{"title":"Database Cracking","publication_date":"2007-01-01"}]}"#

    @Test func onlyOpenAlexGetsTheKey() async throws {
        let lookup = lookup("secret") { [cracking] in ($0.url!.host() == Lookup.openAlex ? 200 : 404, [:], cracking) }
        #expect(try await lookup.openAlex("Database Cracking").first?.details.title == "Database Cracking")
        _ = try await lookup.search("Database Cracking")
        _ = try? await lookup.titled("Database Cracking")
        _ = try? await lookup.download(URL(string: "https://example.com/a.pdf")!)
        #expect(Stub.asked.count >= 4)
        for request in Stub.asked { #expect(key(request) == (request.url?.host() == Lookup.openAlex ? "Bearer secret" : nil)) }
        // It's in no address, where it could end up in someone's logs.
        #expect(!Stub.asked.contains { $0.url!.absoluteString.contains("secret") })
    }

    @Test func aRefusedKeyIsLeftOut() async throws {
        let lookup = lookup("old") { [cracking] in $0.value(forHTTPHeaderField: "Authorization") == nil ? (200, [:], cracking) : (401, [:], "{}") }
        #expect(try await lookup.openAlex("Database Cracking").count == 1)
        #expect(Stub.asked.map(key) == ["Bearer old", nil])
    }

    @Test func theKeyDecidesWhoIsAskedFirst() async throws {
        let answer: (URLRequest) -> (Int, [String: String], String) = { [cracking] in $0.url!.host() == Lookup.openAlex ? (200, [:], cracking) : (404, [:], "") }
        let fits = { (found: Found) in found.details.title == "Database Cracking" }
        #expect(try await lookup("secret", answer).paper(titled: "Database Cracking", fits: fits) != nil)
        #expect(Stub.asked.map { $0.url?.host() } == [Lookup.openAlex])
        #expect(try await lookup(nil, answer).paper(titled: "Database Cracking", fits: fits) != nil)
        #expect(Stub.asked.count > 1 && Stub.asked.last?.url?.host() == Lookup.openAlex)
        // Clicking around in references doesn't use up what everyone shares.
        #expect(try await lookup(nil, answer).paper(titled: "Database Cracking", in: "S. Idreos. Database Cracking. 2007.", fits: fits) == nil)
        #expect(!Stub.asked.contains { $0.url?.host() == Lookup.openAlex })
    }

    @Test func aNewKeyEndsTheWait() async throws {
        let lookup = lookup(nil) { _ in (429, ["Retry-After": "17000"], "") }
        for _ in 0..<2 { await #expect(throws: LookupError.self) { try await lookup.openAlex("Database Cracking") } }
        #expect(Stub.asked.count == 1, "it said when to come back")
        lookup.openAlexKeyChanged()
        Stub.answer = { [cracking] _ in (200, [:], cracking) }
        #expect(try await lookup.openAlex("Database Cracking").count == 1)
    }

    @Test func keysAreChecked() async {
        func state(_ status: Int, _ headers: [String: String] = [:]) async -> KeyState { await lookup(nil) { _ in (status, headers, "{}") }.check(openAlexKey: "new") }
        #expect(await state(200, ["x-ratelimit-limit": "10000", "x-ratelimit-remaining": "9870"]) == .works(left: 987, daily: 1000))
        #expect(key(Stub.asked[0]) == "Bearer new")
        #expect(await state(200) == .works(left: nil, daily: nil))
        #expect(await state(401) == .unknown)
        #expect(await state(403) == .waiting)
        #expect(await state(500) == .unchecked)
    }

    @Test func onlyYouCanReadIt() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), secret = Secret("key", in: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(secret.value == nil)
        try secret.set("secret")
        try secret.set("another")
        #expect(try FileManager.default.attributesOfItem(atPath: folder.appending(path: "key").path)[.posixPermissions] as? Int == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["key"])
        // Read anew, as after a restart.
        #expect(secret.value == "another" && Secret("key", in: folder).value == "another")
        try secret.set(nil)
        #expect(secret.value == nil && Secret("key", in: folder).value == nil)
    }
}
