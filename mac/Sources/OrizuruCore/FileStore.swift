import CryptoKit
import Foundation

/// PDFs and other files, named by their content so the same file is only ever kept once.
public struct FileStore: Sendable {
    public let folder: URL

    public init(folder: URL) throws {
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// Returns the name it is kept under. On the Mac's own disk the copy takes no extra space.
    public func add(_ file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hash.update(data: chunk) }
        let type = file.pathExtension.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        let name = hash.finalize().map { String(format: "%02x", $0) }.joined() + "." + (type.isEmpty ? "bin" : type)
        let kept = folder.appending(path: name)
        if !FileManager.default.fileExists(atPath: kept.path) {
            // Copied under another name first, so a half-written file never passes for a whole one.
            let draft = folder.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: draft) }
            try FileManager.default.copyItem(at: file, to: draft)
            do { try FileManager.default.moveItem(at: draft, to: kept) } catch where FileManager.default.fileExists(atPath: kept.path) {}
        }
        return name
    }

    public func url(_ name: String) -> URL? {
        guard !name.isEmpty, !name.contains("/"), name.first != "." else { return nil }
        let url = folder.appending(path: name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}
