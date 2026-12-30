import Foundation

/// The browsers Orizuru has a button for, and how they find Orizuru.
public struct Browser: Identifiable, Hashable, Sendable {
    public enum Family: Sendable { case mozilla, chromium }
    public var name: String
    /// Its bundle identifier.
    public var id: String
    public var family: Family
    /// Where it keeps its settings, inside Application Support.
    var folder: String

    public static let all = [
        Browser(name: "Zen", id: "app.zen-browser.zen", family: .mozilla, folder: "Mozilla"),
        Browser(name: "Firefox", id: "org.mozilla.firefox", family: .mozilla, folder: "Mozilla"),
        Browser(name: "Chrome", id: "com.google.Chrome", family: .chromium, folder: "Google/Chrome"),
        Browser(name: "Brave", id: "com.brave.Browser", family: .chromium, folder: "BraveSoftware/Brave-Browser"),
        Browser(name: "Edge", id: "com.microsoft.edgemac", family: .chromium, folder: "Microsoft Edge"),
        Browser(name: "Vivaldi", id: "com.vivaldi.Vivaldi", family: .chromium, folder: "Vivaldi"),
        Browser(name: "Arc", id: "company.thebrowser.Browser", family: .chromium, folder: "Arc/User Data"),
    ]

    static let host = "app.orizuru.mac"

    /// The note that tells the browser which program to start, and that only Orizuru's own button may.
    private func note(in support: URL) -> URL { support.appending(path: "\(folder)/NativeMessagingHosts/\(Self.host).json") }

    public func isConnected(in support: URL = .applicationSupportDirectory) -> Bool { FileManager.default.fileExists(atPath: note(in: support).path) }

    public func connect(to bridge: URL, in support: URL = .applicationSupportDirectory) throws {
        struct Note: Encodable {
            var name = Browser.host, description = "Saves papers to Orizuru", path: String, type = "stdio"
            var allowed_extensions, allowed_origins: [String]?
        }
        var note = Note(path: bridge.path)
        switch family {
        case .mozilla: note.allowed_extensions = ["button@app.orizuru.mac"]
        // Follows from the key in the button's manifest.
        case .chromium: note.allowed_origins = ["chrome-extension://pekohkogdnmkmijbncjagmdmocbenmlf/"]
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(note), file = self.note(in: support)
        guard (try? Data(contentsOf: file)) != data else { return }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
    }
}
