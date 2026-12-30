import Foundation

/// What OpenAlex says about a key.
public enum KeyState: Hashable, Sendable {
    /// How many searches are left today, and how many there are each day, if it says so.
    case works(left: Int?, daily: Int?)
    /// It was asked for by email, and still has to be confirmed there.
    case waiting
    case unknown
    /// It couldn't be asked.
    case unchecked
}

extension Lookup {
    static let openAlex = "api.openalex.org"

    /// Asks about a paper everyone knows, which costs nothing.
    public func check(openAlexKey key: String) async -> KeyState {
        var request = URLRequest(url: URL(string: "https://\(Self.openAlex)/works/doi:10.14778/2850583.2850594?select=id")!)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        guard let (_, response) = try? await session.data(for: request), let answer = response as? HTTPURLResponse else { return .unchecked }
        switch answer.statusCode {
        case 200:
            // Counted in credits, of which a search takes ten.
            func searches(_ name: String) -> Int? { answer.value(forHTTPHeaderField: name).flatMap(Double.init).map { Int($0 / 10) } }
            return .works(left: searches("x-ratelimit-remaining"), daily: searches("x-ratelimit-limit"))
        case 401: return .unknown
        case 403: return .waiting
        default: return .unchecked
        }
    }

    /// Call this after changing the key, which has an allowance of its own.
    public func openAlexKeyChanged() { Pauses.shared.resume(Self.openAlex) }

    /// Asks a service, with your key if it's OpenAlex. A key it refuses is left out, because it still answers some things without.
    func ask(_ url: URL) async throws -> (Data, HTTPURLResponse?) {
        var request = URLRequest(url: url)
        if url.scheme == "https", url.host() == Self.openAlex, let key = await openAlexKey() { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        var (data, response) = try await session.data(for: request)
        if [401, 403].contains((response as? HTTPURLResponse)?.statusCode), request.value(forHTTPHeaderField: "Authorization") != nil {
            request.setValue(nil, forHTTPHeaderField: "Authorization")
            (data, response) = try await session.data(for: request)
        }
        let answer = response as? HTTPURLResponse
        // Some say how long to wait, which can be until tomorrow.
        if answer?.statusCode == 429, let wait = answer?.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init), wait > 12 { Pauses.shared.pause(url.host(), for: wait) }
        return (data, answer)
    }

    /// Asks one after the other who knows a paper by this title. OpenAlex is the quickest, but without a key it only answers
    /// about a hundred searches a day, so then it comes last, and is spared altogether when you're only looking around.
    func paper(titled title: String, in reference: String? = nil, fits: (Found) -> Bool) async throws -> Found? {
        let keyed = await openAlexKey() != nil
        let alex = { try await self.openAlex(title) }, scholar = { try await self.titled(title).map { [$0] } ?? [] }
        let crossref = { try await self.search(reference.map { String($0.prefix(300)) } ?? title, limit: 5) }
        for way in keyed ? [alex, scholar, crossref] : [scholar, crossref] + (reference == nil ? [alex] : []) {
            // One that doesn't know is no reason to give up; no connection is.
            do { if let found = try await way().first(where: fits) { return found } } catch is LookupError {} catch is DecodingError {}
        }
        return nil
    }
}
