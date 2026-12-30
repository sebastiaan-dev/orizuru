#if REMOTE
import Foundation

/// Stands in for the internet in builds for the UI tests: gives the answers in a folder, and to anything else that there's no
/// such page. So the tests don't depend on anyone's service, and don't bother one either.
final class SavedAnswers: URLProtocol, @unchecked Sendable {
    private struct Answer: Decodable { var url: String; var status: Int?; var headers: [String: String]?; var body, file: String? }

    private static let folder = ProcessInfo.processInfo.environment["ORIZURU_ANSWERS"].map { URL(filePath: $0) }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        // Read each time, so a test can change its mind.
        let known = Self.folder.flatMap { try? Data(contentsOf: $0.appending(path: "answers.json")) }.flatMap { try? JSONDecoder().decode([Answer].self, from: $0) } ?? []
        let answer = known.filter { url.absoluteString.hasPrefix($0.url) }.max { $0.url.count < $1.url.count }
        let body = answer?.file.flatMap { name in Self.folder.flatMap { try? Data(contentsOf: $0.appending(path: name)) } } ?? Data((answer?.body ?? "").utf8)
        if let response = HTTPURLResponse(url: url, statusCode: answer.map { $0.status ?? 200 } ?? 404, httpVersion: nil, headerFields: answer?.headers) { client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed) }
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}
#endif
