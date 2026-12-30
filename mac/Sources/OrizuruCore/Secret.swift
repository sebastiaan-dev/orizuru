import Foundation

/// A key for some service, in a file only you can read. The Keychain would be the place for it once Orizuru is signed with
/// a certificate: until then every build is another app to it, which has to ask for your password and can't remove the key.
public final class Secret: @unchecked Sendable {
    private let file: URL
    private let lock = NSLock()
    private var known: String??

    public init(_ name: String, in folder: URL) { file = folder.appending(path: name) }

    public var value: String? {
        lock.withLock {
            if known == nil { known = .some((try? String(contentsOf: file, encoding: .utf8))?.trimmed) }
            return known.flatMap(\.self).flatMap { $0.isEmpty ? nil : $0 }
        }
    }

    public func set(_ value: String?) throws {
        try lock.withLock {
            if let value {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                // Never readable by others, not even for a moment.
                let draft = file.appendingPathExtension("new")
                try? FileManager.default.removeItem(at: draft)
                guard FileManager.default.createFile(atPath: draft.path, contents: Data(value.utf8), attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
                guard rename(draft.path, file.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            } else if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            known = .some(value)
        }
    }
}
